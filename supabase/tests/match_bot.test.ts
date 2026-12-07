// Prueba de la Edge Function `match` con un BOT (migración 0027), con la base de datos en memoria (fakes/fake_supabase.ts)
// y el motor Lua real (headless.lua + reglas del juego) en texlua (fakes/fake_lua.ts). El reloj es falso: se controla el
// retardo del bot.
//   * el contexto presenta al bot con su personaje (nombre, retrato del juego, puntuación), no con la cuenta interna;
//   * el bot no actúa antes de su retardo y hace UNA acción por consulta; juega cartas y termina sus turnos solo;
//   * una partida entera contra el bot termina con resultado (vs_bot en el resultado del falso match_commit);
//   * rendirse en el turno del bot no choca con una acción del bot (sin version_mismatch).
// Ejecutar: GAME=<carpeta game/ del juego> node --import ./supabase/tests/fakes/register_match.mjs --test supabase/tests/match_bot.test.ts
// deno-lint-ignore-file no-explicit-any
import { after, test } from "node:test";
import assert from "node:assert/strict";
import { DB, resetDb } from "./fakes/fake_supabase.ts";
import { calls, stopLua } from "./fakes/fake_lua.ts";
import { BOT_DELAYS } from "../functions/_shared/bot.ts";

// ---- reloj y entorno de Deno simulados ------------------------------------------------------------
let NOW = Date.parse("2026-12-07T12:00:00Z");
Date.now = () => NOW;
const advance = (ms: number) => { NOW += ms; };
let handler: ((r: Request) => Promise<Response>) | null = null;
(globalThis as any).Deno = {
  env: { get: (k: string) => (k === "SUPABASE_URL" ? "http://fake" : k === "SB_SECRET_KEY" ? "fake-secret" : undefined) },
  serve: (h: (r: Request) => Promise<Response>) => { handler = h; },
};
await import("../functions/match/index.ts");
assert.ok(handler, "la función no registró su manejador");
after(() => stopLua());

const HUMAN = "11111111-1111-4111-8111-111111111111";
const BOT = "b0000000-0000-4000-8000-00000000b075";
const ROOM = "22222222-2222-4222-8222-222222222222";
const MATCH = "33333333-3333-4333-8333-333333333333";
const PERSONA = { user_id: BOT, name: "Aldara_93", username: "aldara_93", avatar: "art/retratos/hada.png", rating: 1234,
                  level: 3, wins: 40, losses: 31 };
const STARTER = ["s1_1", "s1_1", "s2_1", "s2_2", "s3_1", "s3_2", "s4_1", "s1_2", "s3_3", "s1_3", "s4_4", "s1_5", "s4_21", "s1_22", "s3_22", "s2_24", "s4_23"];

function setup(mode = "ranked"): void {
  resetDb();
  DB.tables = {
    rooms: [{ id: ROOM, code: "BOTBOT", mode, rules: { turn_seconds: 60, best_of: 1 }, bet: 0, status: "playing", vs_bot: true }],
    room_members: [{ room_id: ROOM, user_id: HUMAN, team: 1, seat: 1 }, { room_id: ROOM, user_id: BOT, team: 2, seat: 2 }],
    profiles: [{ id: HUMAN, username: "aria", display_name: "Aria", avatar_path: null },
               { id: BOT, username: "u_1a2b3c4d", display_name: "Rival", avatar_path: null, is_bot: true }],
    stats_online: [{ user_id: HUMAN, rating: 1210, wins: 3, losses: 2 }, { user_id: BOT, rating: 1000, wins: 0, losses: 0 }],
    server_config: [{ key: "leagues", value: [{ name: "Bronce", min: 0 }, { name: "Plata", min: 1100 }, { name: "Oro", min: 1300 }] }],
    matches: [{ id: MATCH, room_id: ROOM, mode, version: 0, turn_user: null, deadline: null, finished: false, result: null, bot: PERSONA,
                state: { init: false, rules: { turn_seconds: 60, best_of: 1 },
                         specs: [{ user_id: HUMAN, seat: 1, team: 1, deck: "starter", poker: "clasica", mazo: STARTER },
                                 { user_id: BOT, seat: 2, team: 2, bot: true, level: 3, deck: "auto", poker: "auto", mazo: [] }] } }],
    match_events: [],
  };
  // match_commit como el de 0027 (lo justo para la función): versión, eventos, fin y vs_bot en el resultado
  DB.rpcs.match_commit = (a: any) => {
    const m = DB.tables.matches.find((x) => x.id === a.p_match)!;
    if (m.finished) throw new Error("match_finished");
    if (m.version !== a.p_expected) throw new Error("version_mismatch");
    let seq = Math.max(0, ...DB.tables.match_events.filter((e) => e.match_id === m.id).map((e) => e.seq));
    for (const ev of a.p_events ?? []) DB.tables.match_events.push({ match_id: m.id, seq: ++seq, for_user: ev.for_user ?? null, data: ev.data });
    const fin = a.p_result !== null && typeof a.p_result === "object";
    Object.assign(m, { state: structuredClone(a.p_state), version: m.version + 1, turn_user: fin ? null : a.p_turn,
                       deadline: fin ? null : a.p_deadline, finished: fin });
    if (fin) m.result = { ...a.p_result, mode: m.mode, bet: 0, payout: null, rating: null, vs_bot: true };
    return { version: m.version, finished: fin };
  };
}

async function call(user: string, body: Record<string, unknown>): Promise<any> {
  const res = await handler!(new Request("http://fake/match", {
    method: "POST", headers: { Authorization: `Bearer ${user}`, "content-type": "application/json" }, body: JSON.stringify(body),
  }));
  return { status: res.status, ...(await res.json()) };
}
const poll = (since = 0) => call(HUMAN, { op: "poll", match_id: MATCH, since });
const act = (version: number, action: any, since?: number) => call(HUMAN, { op: "act", match_id: MATCH, version, action, since });
const row = () => DB.tables.matches[0];

test("contexto con el personaje del bot y retardo antes de su primera acción", async () => {
  setup();
  const r = await poll(0);
  assert.equal(r.ok, true, JSON.stringify(r).slice(0, 300));
  const bot = r.context.players.find((p: any) => p.user_id === BOT);
  assert.equal(bot.display_name, "Aldara_93");
  assert.equal(bot.username, "aldara_93");
  assert.equal(bot.avatar_art, "art/retratos/hada.png");
  assert.equal(bot.avatar_path, null);
  assert.equal(bot.rating, 1234);
  assert.equal(bot.league, "Plata");
  assert.equal(bot.wins, 40);
  const me = r.context.players.find((p: any) => p.user_id === HUMAN);
  assert.equal(me.display_name, "Aria");
  // la baraja del bot quedó resuelta en la vista (no "auto")
  assert.ok(["starter", "ember", "tide", "thorn", "eclipse"].includes(r.view.players[r.view.you === "p" ? "e" : "p"].deck));
  if (row().turn_user === BOT) {
    const v = row().version;
    assert.ok(Date.parse(row().state.bot_at) >= NOW + BOT_DELAYS.first[0], "primer turno con margen de carga");
    await poll(r.last_seq);
    assert.equal(row().version, v, "el bot no actúa antes de su retardo");
    advance(BOT_DELAYS.first[1] + 10);
    const r2 = await poll(r.last_seq);
    assert.equal(row().version, v + 1, "una sola acción del bot por consulta");
    assert.ok(r2.events.length > 0, "la acción del bot llega como eventos");
  }
});

test("partida entera contra el bot: juega cartas, termina turnos y acaba con resultado vs_bot", async () => {
  setup();
  let r = await poll(0);
  let since = r.last_seq;
  let botActions = 0, humanTurns = 0;
  const kinds = new Set<string>();
  for (let i = 0; i < 4000 && !row().finished; i++) {
    const m = row();
    if (m.turn_user === HUMAN) {
      const v = r.view;
      const o = v.options;
      if (!o) { r = await poll(since); since = r.last_seq; continue; }
      let a: any = { type: o.react ? "react_pass" : "end_turn" };
      const playable = (o.hand ?? []).filter((h: any) => h.playable);
      if (!o.react && o.poker?.canPlay && Math.random() < .5) a = { type: "poker_play" };
      else if (!o.react && playable.length && Math.random() < .6) {
        const h = playable[Math.floor(Math.random() * playable.length)];
        const t = h.targets[0];
        a = { type: "play", index: h.index, uid: h.uid, target: t.none ? undefined : t };
      }
      if (a.type === "end_turn") humanTurns++;
      const res = await act(m.version, a, since);
      r = res.ok ? res : await poll(since);
      since = r.last_seq ?? since;
    } else {
      const v0 = m.version;
      advance(BOT_DELAYS.start[1] + 10);
      r = await poll(since);
      since = r.last_seq;
      if (row().version > v0) {
        botActions++;
        for (const e of r.events) kinds.add(e.kind);
      }
    }
  }
  console.log(`acciones del bot ${botActions}, fines de turno del jugador ${humanTurns}, ganador ${row().result?.winners}, eventos ${[...kinds].length}`);
  assert.equal(row().finished, true, "la partida termina");
  assert.equal(row().result.vs_bot, true);
  assert.ok(row().result.winners.length === 1);
  assert.ok(botActions > 5, `el bot hizo acciones (${botActions})`);
  assert.ok(humanTurns > 0);
  assert.ok(calls.includes("bot_act"));
  assert.ok(kinds.has("play") || kinds.has("poker_play") || kinds.has("summon") || kinds.size > 3, "eventos de jugadas del bot");
});

test("rendirse en el turno del bot no choca con su acción", async () => {
  setup("duel");
  let r = await poll(0);
  // hasta que le toque al bot
  for (let i = 0; i < 20 && row().turn_user !== BOT; i++) {
    r = await act(row().version, { type: r.view.options?.react ? "react_pass" : "end_turn" }, r.last_seq);
    if (!r.ok) r = await poll(0);
  }
  assert.equal(row().turn_user, BOT);
  advance(60_000 - 1000);           // el bot ya podría actuar (y el plazo aún no ha vencido)
  const v = row().version;
  const s = await act(v, { type: "surrender" });
  assert.equal(s.ok, true, JSON.stringify(s).slice(0, 200));
  assert.equal(row().finished, true);
  assert.deepEqual(row().result.winners, [BOT]);
});

test("si nadie consulta durante el turno del bot, el bot no pierde el turno por plazo", async () => {
  setup("duel");
  let r = await poll(0);
  for (let i = 0; i < 20 && row().turn_user !== BOT; i++) {
    r = await act(row().version, { type: r.view.options?.react ? "react_pass" : "end_turn" }, r.last_seq);
    if (!r.ok) r = await poll(0);
  }
  assert.equal(row().turn_user, BOT);
  const since = r.last_seq ?? 0;
  advance(10 * 60_000);             // diez minutos sin consultas: el plazo del turno del bot ya venció
  const p = await poll(since);
  assert.equal(p.ok, true);
  assert.ok(!p.events.some((e: any) => e.kind === "timeout"), "sin evento de tiempo agotado para el bot");
  assert.ok(Date.parse(row().deadline) >= NOW + 14_000, "al bot le queda margen para acabar su turno");
  const side = row().state.players.p.user_id === BOT ? "p" : "e";
  assert.equal(row().state.timeouts[side], 0);
});
