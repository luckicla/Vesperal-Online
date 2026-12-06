#!/usr/bin/env python3
"""Integración sin Deno del modo FFA: juega partidas completas de 3 y 5 jugadores con apuesta uniendo el motor Lua (texlua)
con las migraciones reales en Postgres. Hace lo mismo que la Edge Function `match` (init, act con control de versión,
cierre con match_commit) y comprueba el reparto del bote por puesto y bajas, las estadísticas y la devolución del bote.
Uso: PGHOST=... PGPORT=... PGUSER=postgres supabase/tests/integration_ffa.py <game/> [db]"""
import json, os, random, subprocess, sys

GAME = sys.argv[1]
DB = sys.argv[2] if len(sys.argv) > 2 else "vtest_ffa"
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
lua = subprocess.Popen(["texlua", os.path.join(ROOT, "supabase/tests/lua_server_ffa.lua"), GAME, ROOT],
                       stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1)
FAILS = []

def ok(name, cond, extra=""):
    if not cond:
        FAILS.append(name)
        print("FALLO:", name, extra)

def call(fn, *args):
    lua.stdin.write(f"{fn}\t{json.dumps(list(args))}\n"); lua.stdin.flush()
    return json.loads(lua.stdout.readline())

def sql(script, **vars):
    args = ["psql", "-qX", "-At", "-d", DB, "-v", "ON_ERROR_STOP=1"]
    for k, v in vars.items(): args += ["-v", f"{k}={v}"]
    r = subprocess.run(args, input=script, capture_output=True, text=True)
    if r.returncode: raise RuntimeError(r.stderr.strip())
    return r.stdout.strip()

def as_user(uid, q):
    r = subprocess.run(["psql", "-qX", "-At", "-d", DB, "-v", "ON_ERROR_STOP=1"],
                       input=f"begin; set local role authenticated; select set_config('request.jwt.claim.sub','{uid}',true) as _x \\gset\n{q}\ncommit;",
                       capture_output=True, text=True)
    if r.returncode:
        return "ERROR: " + r.stderr.strip().splitlines()[0].replace("ERROR:  ", "")
    out = [l for l in r.stdout.splitlines() if l not in ("BEGIN", "SET", "COMMIT")]
    return out[-1] if out else ""

def mkusers(prefix, n):
    ids = [f"{prefix}{i:07d}-0000-0000-0000-000000000000"[:36] for i in range(1, n + 1)]
    ids = [f"{prefix}-0000-0000-0000-{i:012d}" for i in range(1, n + 1)]
    vals = ",".join(f"('{u}','{{\"username\":\"{prefix[:6]}{i}\"}}')" for i, u in enumerate(ids, 1))
    sql(f"insert into auth.users(id, raw_user_meta_data) values {vals} on conflict do nothing; update wallets set gold = 1000 where user_id in ({','.join(repr(u) for u in ids)})")
    return ids

def make_room(users, rules, bet):
    host = users[0]
    room = as_user(host, f"select room_create('ffa', '{json.dumps(rules)}', {bet})->'room'->>'id';")
    code = sql(f"select code from rooms where id = '{room}'")
    for u in users[1:]:
        as_user(u, f"select room_join('{code}');")
        as_user(u, f"select room_set_ready('{room}', true);")
    return room

def choose(view, foe_user):
    o = view.get("options")
    if not o: return {"type": "end_turn", "foe": foe_user}
    foe_idx = next(p["player"] for p in view["players"] if p["user_id"] == foe_user)
    if o["poker"]["canPlay"] and random.random() < .8: return {"type": "poker_play", "foe": foe_user}
    plays = []
    for h in o["hand"]:
        if h["playable"]:
            lst = h["targets"]
            for e in h.get("by_foe", []):
                if e["foe"] == foe_idx: lst = e["targets"]
            if lst: plays.append((h, lst))
    plays.sort(key=lambda x: -x[0]["cost"])
    if plays and random.random() < .95:
        h, lst = plays[0]
        t = random.choice(lst)
        for x in lst:
            if x.get("hero") == "e": t = x
        return {"type": "play", "index": h["index"], "uid": h["uid"], "foe": foe_user, **({} if t.get("none") else {"target": t})}
    return {"type": "end_turn", "foe": foe_user}

def play(room, label):
    mid = sql(f"select id from matches where room_id = '{room}'")
    def load():
        return json.loads(sql(f"select row_to_json(m) from (select id, state, version, turn_user, deadline, finished from matches where id = '{mid}') m"))
    def commit(m, step, result=None, deadline="now() + interval '90 seconds'"):
        events = [{"for_user": e.get("for_user"), "data": {"kind": e["kind"], "data": e["data"]}} for e in step["events"]]
        turn = step.get("turn_user")
        res = json.dumps(result) if result else "null"
        script = ("select match_commit(:'m'::uuid, :ver, :'st'::jsonb, " + (f"'{turn}'::uuid" if turn else "null") + f", {deadline}, :'ev'::jsonb, :'res'::jsonb);")
        return sql(script, m=mid, ver=m["version"], st=json.dumps(step["state"]), ev=json.dumps(events), res=res)
    m = load()
    ok(f"{label}: estado inicial sin iniciar", m["state"]["init"] is False)
    step = call("new_match", json.dumps({"specs": m["state"]["specs"], "rules": m["state"]["rules"]}))
    ok(f"{label}: new_match", step["ok"], step)
    commit(m, step)
    n = 0
    while True:
        m = load()
        if m["finished"]: break
        n += 1
        assert n < 6000, "partida sin fin"
        uid = m["turn_user"]
        v = call("view", json.dumps(m["state"]), uid)["view"]
        others = [p["user_id"] for p in v["players"] if p["alive"] and p["user_id"] != uid]
        foe = random.choice(others)
        out = call("act", json.dumps(m["state"]), uid, json.dumps(choose(v, foe)))
        if not out["ok"]:
            out = call("act", json.dumps(m["state"]), uid, json.dumps({"type": "end_turn", "foe": foe}))
            assert out["ok"], out
        result = None
        if out["finished"]:
            result = {"winners": out["winners"], "losers": out["losers"], "reason": out["reason"], "detail": out["result"]}
        commit(m, out, result)
    m = load()
    return m

random.seed(11)
sql("delete from escrow; update server_config set value = value")

# --- 3 jugadores con apuesta
U3 = mkusers("f3f3f3f3", 3)
room = make_room(U3, {"turn_seconds": 60}, 100)
ok("normas ffa limpias", json.loads(sql(f"select rules from rooms where id = '{room}'"))["guard_pct"] == 40)
as_user(U3[0], f"select room_start('{room}');")
ok("escrow bloqueado 300", sql(f"select sum(amount) from escrow where room_id = '{room}'") == "300")
m = play(room, "3 jugadores")
st = m["state"]
rank = st["ranking"]
ok("3j: clasificación completa", len(rank) == 3 and [r["place"] for r in rank] == [1, 2, 3])
pot = 300
bp = [r["bp"] for r in rank]
ok("3j: puntos básicos suman 10000", sum(bp) == 10000, bp)
expected = {}
amts = [pot * b // 10000 for b in bp]
amts[0] += pot - sum(amts)
for r, a in zip(rank, amts): expected[r["user_id"]] = 900 + a
got = {u: int(sql(f"select gold from wallets where user_id = '{u}'")) for u in U3}
ok("3j: oro por puesto y bajas", got == expected, (got, expected))
ok("3j: el oro total se conserva", sum(got.values()) == 3000, got)
ok("3j: escrow vacío", sql(f"select count(*) from escrow where room_id = '{room}'") == "0")
ok("3j: sala terminada", sql(f"select status from rooms where id = '{room}'") == "finished")
w = rank[0]["user_id"]
ok("3j: victoria sumada", sql(f"select wins from stats_online where user_id = '{w}'") == "1")
ok("3j: stats del modo (partidas)", sql(f"select data->'ffa'->>'games' from stats_online where user_id = '{w}'") == "1")
ok("3j: stats del modo (victorias)", sql(f"select data->'ffa'->>'wins' from stats_online where user_id = '{w}'") == "1")
ok("3j: libro de oro", int(sql(f"select count(*) from gold_ledger where ref = '{room}' and reason = 'bet_win'")) >= 1)
print("3 jugadores: ranking", [(r["place"], r["kills"], r["bp"]) for r in rank], "oro", sorted(got.values(), reverse=True), "acciones/versión", m["version"])

# --- 5 jugadores con apuesta
U5 = mkusers("f5f5f5f5", 5)
room5 = make_room(U5, {"turn_seconds": 45, "guard_pct": 30, "sudden_round": 6, "bounty": True}, 50)
r5 = json.loads(sql(f"select rules from rooms where id = '{room5}'"))
ok("5j: normas guardadas", r5["guard_pct"] == 30 and r5["sudden_round"] == 6 and r5["target"] == "free", r5)
as_user(U5[0], f"select room_start('{room5}');")
m5 = play(room5, "5 jugadores")
rank5 = m5["state"]["ranking"]
got5 = {u: int(sql(f"select gold from wallets where user_id = '{u}'")) for u in U5}
ok("5j: el oro total se conserva", sum(got5.values()) == 5000, got5)
ok("5j: el primero cobra más que el último", got5[rank5[0]["user_id"]] > got5[rank5[-1]["user_id"]], got5)
ok("5j: el último pierde su apuesta", got5[rank5[-1]["user_id"]] == 950 or rank5[-1]["bp"] > 0, got5)
print("5 jugadores: ranking", [(r["place"], r["kills"], r["bp"]) for r in rank5], "oro", sorted(got5.values(), reverse=True), "acciones/versión", m5["version"])

# --- partida abandonada: se devuelve el bote
U4 = mkusers("f4f4f4f4", 4)
room4 = make_room(U4, {}, 200)
as_user(U4[0], f"select room_start('{room4}');")
ok("4j: oro bloqueado", sql(f"select gold from wallets where user_id = '{U4[1]}'") == "800")
mid4 = sql(f"select id from matches where room_id = '{room4}'")
sql(f"update matches set deadline = now() - interval '20 minutes' where id = '{mid4}'; select maintenance();")
ok("4j: abandonada devuelve el bote", sql(f"select gold from wallets where user_id = '{U4[1]}'") == "1000")

# --- normas y límites desde la sala (el servidor limpia lo que llega)
Ur = mkusers("f6f6f6f6", 3)
rr = as_user(Ur[0], "select room_create('ffa', '{\"target\":\"ring\",\"guard_pct\":5,\"sudden_round\":99,\"bounty\":false,\"xx\":1}', 0, 8)->'room'->>'rules';")
rules = json.loads(rr) if rr.startswith("{") else {}
ok("normas: guard_pct 5 sube al mínimo 20", rules.get("guard_pct") == 20, rr)
ok("normas: sudden_round 99 baja al máximo 30", rules.get("sudden_round") == 30, rr)
ok("normas: target ring y bounty false se guardan", rules.get("target") == "ring" and rules.get("bounty") is False, rr)
ok("normas: claves desconocidas fuera", "xx" not in rules, rr)
ok("target inválido se rechaza", "invalid_rules" in as_user(Ur[1], "select room_create('ffa', '{\"target\":\"xx\"}');"), "")
# con 2 jugadores no empieza
Uq = mkusers("f7f7f7f7", 2)
room2 = make_room(Uq, {}, 0)
ok("ffa con 2 jugadores no empieza", "not_enough_players" in as_user(Uq[0], f"select room_start('{room2}');"), "")
ok("ffa con 2 jugadores sigue en la sala", sql(f"select status from rooms where id = '{room2}'") == "lobby", "")

print("FALLOS:", FAILS if FAILS else "ninguno")
lua.stdin.close()
sys.exit(1 if FAILS else 0)
