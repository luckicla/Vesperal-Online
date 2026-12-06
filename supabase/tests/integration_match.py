#!/usr/bin/env python3
"""Integración sin Deno: juega un duelo completo uniendo el motor Lua (texlua) con las migraciones reales en Postgres.
Hace lo mismo que la Edge Function `match` (init, act con control de versión, timeout, cierre con escrow y Elo)
y comprueba que el estado sobrevive al paso por jsonb.
Uso: PGHOST=... PGPORT=... PGUSER=postgres supabase/tests/integration_match.py <game/> [db]"""
import json, os, random, subprocess, sys

GAME = sys.argv[1]
DB = sys.argv[2] if len(sys.argv) > 2 else "vtest"
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
lua = subprocess.Popen(["texlua", os.path.join(ROOT, "supabase/tests/lua_server.lua"), GAME, ROOT],
                       stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1)

def call(fn, a, b=""):
    lua.stdin.write(f"{fn}\t{a}\t{b}\n"); lua.stdin.flush()
    return json.loads(lua.stdout.readline())

def sql(script, **vars):
    args = ["psql", "-qX", "-At", "-d", DB, "-v", "ON_ERROR_STOP=1"]
    for k, v in vars.items(): args += ["-v", f"{k}={v}"]
    r = subprocess.run(args, input=script, capture_output=True, text=True)
    if r.returncode: raise RuntimeError(r.stderr.strip())
    return r.stdout.strip()

def as_user(uid, q):
    return sql(f"begin; set local role authenticated; select set_config('request.jwt.claim.sub','{uid}',true) as _x \\gset\n{q}\ncommit;")

A, B = "aaaaaaaa-0000-0000-0000-000000000001", "bbbbbbbb-0000-0000-0000-000000000002"
sql(f"insert into auth.users(id, raw_user_meta_data) values ('{A}','{{\"username\":\"ia_a\"}}'),('{B}','{{\"username\":\"ia_b\"}}') on conflict do nothing; update stats_online set rating=1000 where user_id in ('{A}','{B}'); update wallets set gold=1000 where user_id in ('{A}','{B}')")
sql(f"delete from rooms where id in (select room_id from room_members where user_id in ('{A}','{B}')); delete from match_queue where user_id in ('{A}','{B}')")
# ranked por la cola
as_user(A, "select queue_join('ranked');")
as_user(B, "select queue_join('ranked');")
mid = [l for l in as_user(A, "select queue_poll()->>'match_id';").splitlines() if l][-1]
print("match", mid)

def load():
    row = sql(f"select row_to_json(m) from (select id, state, version, turn_user, deadline, finished from matches where id = '{mid}') m")
    return json.loads(row)

def commit(m, step, finished_result=None, deadline="now() + interval '90 seconds'"):
    players = step["state"]["players"]
    events = [{"for_user": players[e["for_side"]]["user_id"] if e.get("for_side") else None, "data": {"kind": e["kind"], "data": e["data"]}} for e in step["events"]]
    turn = step.get("turn_user")
    res = json.dumps(finished_result) if finished_result else "null"
    script = ("select match_commit(:'m'::uuid, :ver, :'st'::jsonb, " + (f"'{turn}'::uuid" if turn else "null") + f", {deadline}, :'ev'::jsonb, :'res'::jsonb);")
    return sql(script, m=mid, ver=m["version"], st=json.dumps(step["state"]), ev=json.dumps(events), res=res)

# init (como hace la Edge Function)
m = load()
assert m["state"]["init"] is False
step = call("new_match", json.dumps({"specs": m["state"]["specs"], "rules": m["state"]["rules"]}))
assert step["ok"], step
commit(m, step)
print("iniciada; empieza", step["turn_side"])

random.seed(3)
n = 0
while True:
    m = load()
    if m["finished"]: break
    n += 1; assert n < 4000
    uid = m["turn_user"]
    v = call("view", json.dumps(m["state"]), uid)["view"]
    o = v["options"]; acts = []
    for h in o["hand"]:
        if h["playable"]:
            t = random.choice(h["targets"]); acts.append({"type": "play", "index": h["index"], "uid": h["uid"], **({} if t.get("none") else {"target": t})})
    if o["poker"]["canPlay"] and random.random() < .7: acts.append({"type": "poker_play"})
    act = random.choice(acts) if acts and random.random() > .15 else {"type": "end_turn"}
    out = call("act", json.dumps(m["state"]), uid + "\x01" + json.dumps(act))
    if not out["ok"]:
        out = call("act", json.dumps(m["state"]), uid + "\x01" + json.dumps({"type": "end_turn"}))
        assert out["ok"], out
    result = None
    if out["finished"]:
        result = {"winners": [out["winner_user"]], "losers": [out["loser_user"]], "reason": out["result"]["reason"]}
    commit(m, out, result)

m = load()
print("acciones:", n, "ganador:", m["state"]["winner_user"], "versión:", m["version"])
print("eventos:", sql(f"select count(*) from match_events where match_id='{mid}'"), "privados:", sql(f"select count(*) from match_events where match_id='{mid}' and for_user is not null"))
print("ratings:", sql(f"select string_agg(user_id::text || '=' || rating, ' ') from stats_online where user_id in ('{A}','{B}')"))
print("sala:", sql(f"select status from rooms where id = '{m['id'] and sql(f'select room_id from matches where id = ' + chr(39) + mid + chr(39))}'"))
assert m["state"]["over"] is True
w = m["state"]["winner_user"]
assert sql(f"select rating from stats_online where user_id = '{w}'") == "1016"
print("OK")
