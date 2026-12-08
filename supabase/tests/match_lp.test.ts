// Long-polling de la Edge Function `match` (0046): poll con `wait` y `version` espera a que OTRO cambie la partida.
// Base de datos en memoria (fakes/fake_supabase.ts) y motor Lua real (texlua, fakes/fake_lua.ts); reloj real con pasos
// cortos (MATCH_LP_STEP_MS = 50).
//   * sin cambios: responde al cabo de `wait` s, con `lp: true` y la misma versión;
//   * una acción del rival la despierta enseguida (con sus eventos);
//   * las acciones propias NO la despiertan (ya llegan en la respuesta del `act`); quién guarda queda en `state._c`;
//   * un plazo vencido la despierta (se procesa allí mismo);
//   * con `wait` renueva la presencia «en partida» (`presence_touched`); sin `wait`, ni la toca;
//   * sin `wait` (cliente viejo) responde al momento, como antes, y también lleva `lp: true`.
// Ejecutar: GAME=<carpeta game/ del juego> node --import ./supabase/tests/fakes/register_match.mjs --test supabase/tests/match_lp.test.ts
// deno-lint-ignore-file no-explicit-any
import { after, test } from "node:test";
import assert from "node:assert/strict";
import { DB, resetDb } from "./fakes/fake_supabase.ts";
import { stopLua } from "./fakes/fake_lua.ts";

let handler: ((r: Request) => Promise<Response>) | null = null;
(globalThis as any).Deno = {
  env: { get: (k: string) => (k === "SUPABASE_URL" ? "http://fake" : k === "SB_SECRET_KEY" ? "fake-secret"
                               : k === "MATCH_LP_STEP_MS" ? "50" : undefined) },
  serve: (h: (r: Request) => Promise<Response>) => { handler = h; },
};
await import("../functions/match/index.ts");
assert.ok(handler, "la función no registró su manejador");
after(() => stopLua());

const A = "11111111-1111-4111-8111-111111111111";
const B = "44444444-4444-4444-8444-444444444444";
const ROOM = "22222222-2222-4222-8222-222222222222";
const MATCH = "33333333-3333-4333-8333-333333333333";
const STARTER = ["s1_1", "s1_1", "s2_1", "s2_2", "s3_1", "s3_2", "s4_1", "s1_2", "s3_3", "s1_3", "s4_4", "s1_5", "s4_21", "s1_22", "s3_22", "s2_24", "s4_23"];

function setup(): void {
  resetDb();
  DB.tables = {
    rooms: [{ id: ROOM, code: "LPLPLP", mode: "duel", rules: { turn_seconds: 60, best_of: 1 }, bet: 0, status: "playing" }],
    room_members: [{ room_id: ROOM, user_id: A, team: 1, seat: 1 }, { room_id: ROOM, user_id: B, team: 2, seat: 2 }],
    profiles: [{ id: A, username: "aria", display_name: "Aria", avatar_path: null }, { id: B, username: "selene", display_name: "Selene", avatar_path: null }],
    stats_online: [],
    server_config: [{ key: "leagues", value: [{ name: "Bronce", min: 0 }] }],
    presence: [{ user_id: A, where: "match", detail: "En un duelo", room_id: ROOM, updated_at: "2026-01-01T00:00:00.000Z" },
               { user_id: B, where: "online", detail: null, room_id: null, updated_at: "2026-01-01T00:00:00.000Z" }],
    matches: [{ id: MATCH, room_id: ROOM, mode: "duel", version: 0, turn_user: null, deadline: null, finished: false, result: null, bot: null,
                state: { init: false, rules: { turn_seconds: 60, best_of: 1 },
                         specs: [{ user_id: A, seat: 1, team: 1, deck: "starter", poker: "clasica", mazo: STARTER },
                                 { user_id: B, seat: 2, team: 2, deck: "starter", poker: "clasica", mazo: STARTER }] } }],
    match_events: [],
  };
  DB.rpcs.match_commit = (a: any) => {
    const m = DB.tables.matches.find((x) => x.id === a.p_match)!;
    if (m.finished) throw new Error("match_finished");
    if (m.version !== a.p_expected) throw new Error("version_mismatch");
    let seq = Math.max(0, ...DB.tables.match_events.filter((e) => e.match_id === m.id).map((e) => e.seq));
    for (const ev of a.p_events ?? []) DB.tables.match_events.push({ match_id: m.id, seq: ++seq, for_user: ev.for_user ?? null, data: ev.data });
    const fin = a.p_result !== null && typeof a.p_result === "object";
    Object.assign(m, { state: structuredClone(a.p_state), version: m.version + 1, turn_user: fin ? null : a.p_turn,
                       deadline: fin ? null : a.p_deadline, finished: fin });
    if (fin) m.result = { ...a.p_result, mode: m.mode, bet: 0 };
    return { version: m.version, finished: fin };
  };
}

async function call(user: string, body: Record<string, unknown>): Promise<any> {
  const res = await handler!(new Request("http://fake/match", {
    method: "POST", headers: { Authorization: `Bearer ${user}`, "content-type": "application/json" }, body: JSON.stringify(body),
  }));
  return { status: res.status, ...(await res.json()) };
}
const row = () => DB.tables.matches[0];
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
const poll = (user: string, extra: Record<string, unknown> = {}) => call(user, { op: "poll", match_id: MATCH, since: 0, ...extra });
// acción que siempre vale para quien tiene el turno (o la ventana de instantáneos)
async function passTurn(user: string): Promise<any> {
  const v = await poll(user, { since: -1 });
  return await call(user, { op: "act", match_id: MATCH, version: row().version, action: { type: v.view.options?.react ? "react_pass" : "end_turn" } });
}

test("sin wait responde al momento (cliente viejo) y anuncia lp; sin tocar la presencia", async () => {
  setup();
  const t0 = Date.now();
  const r = await poll(A);
  assert.equal(r.ok, true, JSON.stringify(r).slice(0, 300));
  assert.equal(r.lp, true);
  assert.ok(Date.now() - t0 < 2000);
  assert.equal(r.presence_touched, undefined);
  assert.equal(DB.tables.presence[0].updated_at, "2026-01-01T00:00:00.000Z");
  assert.equal(row().state._c.sys, 1, "el inicio de la partida lo guarda «sys»");
});

test("sin cambios espera `wait` s y renueva la presencia «en partida»", async () => {
  setup();
  const r0 = await poll(A);
  const t0 = Date.now();
  const r = await poll(A, { since: r0.last_seq, wait: 0.6, version: r0.match.version });
  const took = Date.now() - t0;
  assert.equal(r.ok, true);
  assert.ok(took >= 550, `esperó ${took} ms`);
  assert.equal(r.match.version, r0.match.version);
  assert.equal(r.events.length, 0);
  assert.equal(r.presence_touched, true);
  assert.notEqual(DB.tables.presence[0].updated_at, "2026-01-01T00:00:00.000Z");
  // B no estaba «en partida»: no se le marca
  const rb = await poll(B, { since: r0.last_seq, wait: 0.2, version: r0.match.version });
  assert.equal(rb.presence_touched, undefined);
  assert.equal(DB.tables.presence[1].where, "online");
});

test("una versión vieja responde al momento", async () => {
  setup();
  const r0 = await poll(A);
  const t0 = Date.now();
  const r = await poll(A, { since: 0, wait: 5, version: r0.match.version - 1 });
  assert.ok(Date.now() - t0 < 1000);
  assert.equal(r.match.version, r0.match.version);
});

test("la acción del rival despierta la consulta; las propias no", async () => {
  setup();
  const r0 = await poll(A);
  const mover = row().turn_user as string;
  const waiter = mover === A ? B : A;
  // quien espera: se despierta con la jugada del otro
  const t0 = Date.now();
  const pending = poll(waiter, { since: r0.last_seq, wait: 5, version: r0.match.version });
  await sleep(150);
  const a = await passTurn(mover);
  assert.equal(a.ok, true, JSON.stringify(a).slice(0, 300));
  const r = await pending;
  const took = Date.now() - t0;
  assert.ok(took < 1500, `tardó ${took} ms en despertar`);
  assert.equal(r.match.version, row().version);
  assert.ok(r.events.length > 0, "trae los eventos del rival");
  assert.equal(row().state._c[mover], 1);
  // el que acaba de jugar espera tranquilo: su propia jugada no le despierta
  const now = row();
  const mover2 = now.turn_user as string;
  const t1 = Date.now();
  const mine = poll(mover2, { since: r.last_seq, wait: 0.8, version: now.version });
  await sleep(100);
  const b = await passTurn(mover2);
  assert.equal(b.ok, true);
  const rm = await mine;
  const took2 = Date.now() - t1;
  assert.ok(took2 >= 700, `su propia jugada no debía despertarle (${took2} ms)`);
  assert.equal(rm.match.version, row().version, "la respuesta trae el estado al final de la espera");
});

test("un plazo vencido despierta la consulta y se procesa allí", async () => {
  setup();
  const r0 = await poll(A);
  row().deadline = new Date(Date.now() + 300).toISOString();
  const v = row().version;
  const t0 = Date.now();
  const r = await poll(A, { since: r0.last_seq, wait: 4, version: v });
  const took = Date.now() - t0;
  assert.ok(took < 2500, `el plazo debía despertarla (${took} ms)`);
  assert.ok(row().version > v, "se procesó el plazo vencido");
  assert.equal(r.match.version, row().version);
  assert.ok(row().state._c.sys >= 2);
});

test("en el turno del bot la consulta se despierta a la hora del bot (una acción suya)", async () => {
  setup();
  const m = row();
  m.bot = { user_id: B, name: "Aldara_93", username: "aldara_93", avatar: "art/retratos/hada.png", rating: 1234, level: 2 };
  m.state.specs[1] = { user_id: B, seat: 2, team: 2, bot: true, level: 2, deck: "auto", poker: "auto", mazo: [] };
  let r = await poll(A);
  for (let i = 0; i < 20 && row().turn_user !== B; i++) {
    r = await call(A, { op: "act", match_id: MATCH, version: row().version, action: { type: r.view.options?.react ? "react_pass" : "end_turn" } });
    if (!r.ok) r = await poll(A, { since: -1 });
  }
  assert.equal(row().turn_user, B);
  row().state.bot_at = new Date(Date.now() + 300).toISOString();
  const v = row().version;
  const t0 = Date.now();
  const p = await poll(A, { since: r.last_seq ?? 0, wait: 4, version: v });
  const took = Date.now() - t0;
  assert.ok(took >= 250 && took < 2500, `la consulta debía volver cuando actuó el bot (${took} ms)`);
  assert.equal(row().version, v + 1, "una acción del bot");
  assert.equal(row().state._c[B], 1);
  assert.equal(p.match.version, v + 1);
  assert.ok(p.events.length > 0);
});
