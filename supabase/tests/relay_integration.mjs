// Integración sin Deno: sala `relay` con apuesta -> room_start -> partida completa con el motor de relevos y el motor Lua real
// -> match_commit (versión, jsonb, eventos, escrow) en las migraciones reales de Postgres.
// Hace lo mismo que la Edge Function `match`: init, act con control de versión, timeouts y cierre.
// Uso: PGHOST=... PGPORT=... PGUSER=postgres node --experimental-strip-types supabase/tests/relay_integration.mjs <game/> [db] [jugadores] [win]
// (la base `vtest` debe existir: la crea supabase/tests/run_sql_tests.sh con todas las migraciones)
import { spawn, spawnSync } from "node:child_process";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";
import assert from "node:assert/strict";
import { createRelayHandler } from "../functions/_shared/relay_engine.ts";

const here = dirname(fileURLToPath(import.meta.url));
const ROOT = join(here, "..", "..");
const GAME = process.argv[2] ?? "/home/claude/vesperal/game";
const DB = process.argv[3] ?? "vtest";
const N = Number(process.argv[4] ?? 6);
const WIN = process.argv[5] ?? "team_hp";
const BET = 50;

function psql(script, vars = {}) {
  const args = ["-qX", "-At", "-d", DB, "-v", "ON_ERROR_STOP=1"];
  for (const [k, v] of Object.entries(vars)) args.push("-v", `${k}=${v}`);
  const r = spawnSync("psql", args, { input: script, encoding: "utf8", maxBuffer: 1 << 28 });
  if (r.status) throw new Error((r.stderr || "").trim().split("\n")[0]);
  return r.stdout.trim();
}
const asUser = (uid, q) => psql(`begin; set local role authenticated; select set_config('request.jwt.claim.sub','${uid}',true) as _x \\gset\n${q}\ncommit;`)
  .split("\n").filter((l) => l && !/^(BEGIN|SET|COMMIT)$/.test(l)).pop();
const uid = (i) => `a1a1a1a1-0000-0000-0000-${String(i).padStart(12, "0")}`;

// ---- Lua ----
const proc = spawn("texlua", [join(here, "relay_lua_server.lua"), GAME, ROOT], { stdio: ["pipe", "pipe", "inherit"] });
const rl = createInterface({ input: proc.stdout });
const waiting = [];
rl.on("line", (l) => { const w = waiting.shift(); if (w) w(l); });
const lua = (fn, a = "", b = "") => new Promise((res) => { waiting.push(res); proc.stdin.write(`${fn}\t${a}\t${b}\t${Math.floor(Math.random() * 4e9)}\n`); });
const luaCall = (fn, ...args) => fn === "act" ? lua("act", args[0], args[1] + "\x01" + args[2]) : lua(fn, args[0], args[1] ?? "");
const h = createRelayHandler({ lua: luaCall, now: () => Date.now(), random: Math.random });

// ---- sala ----
const ids = Array.from({ length: N }, (_, i) => uid(i + 1));
psql(`delete from auth.users where id in (${ids.map((x) => `'${x}'`).join(",")});
      insert into auth.users(id, raw_user_meta_data) values ${ids.map((x, i) => `('${x}','{"username":"rl_${i + 1}"}')`).join(",")};
      update wallets set gold = 1000 where user_id in (${ids.map((x) => `'${x}'`).join(",")});`);
const rules = JSON.stringify({ win: WIN, rounds: 5, round_turns: 2, team_hp: 80, turn_seconds: 60, rotation: "auto", team_names: ["Brasas", "Mareas"] });
const room = asUser(ids[0], `select room_create('relay', '${rules}', ${BET}, ${N})->'room'->>'id';`);
const code = psql(`select code from rooms where id = '${room}'`);
for (let i = 1; i < N; i++) { asUser(ids[i], `select room_join('${code}');`); asUser(ids[i], `select room_set_ready('${room}', true);`); }
const clean = JSON.parse(psql(`select rules from rooms where id = '${room}'`));
assert.equal(clean.win, WIN); assert.equal(clean.round_turns, 2); assert.equal(clean.rotation, "auto"); assert.equal(clean.rounds, 5);
assert.equal(clean.rotate_seconds, 25);          // relevo por reloj (0029) por defecto
const teams = psql(`select team, count(*) from room_members where room_id = '${room}' group by team order by team`);
assert.equal(teams, `1|${N / 2}\n2|${N / 2}`);
asUser(ids[0], `select room_start('${room}');`);
assert.equal(psql(`select sum(amount) from escrow where room_id = '${room}'`), String(BET * N));
const mid = psql(`select id from matches where room_id = '${room}'`);
console.log(`sala ${code}: ${N} jugadores, victoria ${WIN}, bote ${BET * N}`);

const load = () => JSON.parse(psql(`select row_to_json(m) from (select id, state, version, turn_user, deadline, finished from matches where id = '${mid}') m`));
function commit(m, step, deadlineSec) {
  const result = step.finished ? JSON.stringify(step.result) : "null";
  const dl = step.finished ? "null" : `now() + interval '${deadlineSec} seconds'`;
  return psql(`select match_commit(:'m'::uuid, :ver, :'st'::jsonb, null, ${dl}, :'ev'::jsonb, :'res'::jsonb);`,
    { m: mid, ver: m.version, st: JSON.stringify(step.state), ev: JSON.stringify(step.events), res: result });
}

let m = load();
assert.equal(m.state.init, false);
let step = await h.init(m.state);
assert(step.ok, step.error);
commit(m, step, h.turnSeconds(step.state) + 20);

let n = 0, rot = 0, timeouts = 0;
const afk = new Set([ids[N - 1]]);                 // el último jugador nunca actúa: los plazos lo pasan solos
while (true) {
  m = load();
  if (m.finished) break;
  assert(++n < 3000, "demasiadas iteraciones");
  const s = m.state;
  const cands = s.tables.filter((t) => t.open && !t.done && !afk.has(t.duel.players[t.pub.turn ?? t.pub.active].user_id));
  let out;
  const clockDue = s.rot_at != null && n % 12 === 0;           // relevo por reloj: cada 12 pasos vence el reloj
  if (!cands.length || clockDue) {
    // todos esperan al plazo: se fuerza vencido el de la mesa (como un poll tras el plazo) moviendo el reloj del estado
    if (clockDue) s.rot_at = Date.now() - 1;
    else for (const t of s.tables) if (t.deadline !== null) t.deadline = Date.now() - 1;
    out = await h.timeout(s); timeouts++;
  } else {
    const t = cands[Math.floor(Math.random() * cands.length)];
    const side = t.pub.turn ?? t.pub.active, u = t.duel.players[side].user_id;
    const v = await h.view(s, u);
    const o = v.my.view.options; const acts = [];
    for (const hnd of o?.hand ?? []) if (hnd.playable) { const tg = hnd.targets[Math.floor(Math.random() * hnd.targets.length)]; acts.push({ type: "play", index: hnd.index, uid: hnd.uid, ...(tg.none ? {} : { target: tg }) }); }
    if (o?.poker.canPlay && Math.random() < 0.7) acts.push({ type: "poker_play" });
    const pass = { type: o?.react ? "react_pass" : "end_turn" };   // en la ventana de instantáneos se deja pasar
    const act = acts.length && Math.random() > 0.2 ? acts[Math.floor(Math.random() * acts.length)] : pass;
    out = await h.act(s, u, act);
    if (!out.ok) out = await h.act(s, u, pass);
  }
  assert(out.ok, out.error);
  if ((out.state.relevo ?? out.state.round) !== (s.relevo ?? s.round)) rot++;
  commit(m, out, h.turnSeconds(out.state));
}
m = load();
assert.equal(m.state.over, true);
const w = m.state.winner_team;
const gold = Object.fromEntries(psql(`select user_id || '=' || gold from wallets where user_id in (${ids.map((x) => `'${x}'`).join(",")})`).split("\n").map((l) => l.split("=")));
const expectTeam = (i) => { const t = m.state.rings[0].includes(ids[i]) ? 1 : 2; return w === 0 ? 1000 : t === w ? 1000 + BET : 1000 - BET; };
ids.forEach((id, i) => assert.equal(Number(gold[id]), expectTeam(i), `oro de ${id}`));
assert.equal(psql(`select count(*) from escrow where room_id = '${room}'`), "0");
assert.equal(psql(`select status from rooms where id = '${room}'`), "finished");
const wins = psql(`select coalesce(sum(wins),0) || ',' || coalesce(sum(losses),0) from stats_online where user_id in (${ids.map((x) => `'${x}'`).join(",")})`);
assert.equal(wins, w === 0 ? "0,0" : `${N / 2},${N / 2}`);
console.log(`OK: ${n} pasos, ${rot} rotaciones, ${timeouts} plazos; ganador equipo ${w} (${m.state.result.reason}); versión ${m.version}; oro ${JSON.stringify(Object.values(gold).map(Number))}`);
console.log("eventos:", psql(`select count(*) from match_events where match_id = '${mid}'`), "estado:", Math.round(JSON.stringify(m.state).length / 1024), "KB");
proc.kill();
