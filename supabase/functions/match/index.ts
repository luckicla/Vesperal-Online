// Edge Function `match`: partidas autoritativas.
//   POST {op:"poll", match_id, since?}              -> eventos nuevos + vista del estado para ese jugador
//   POST {op:"act",  match_id, version, action}      -> aplica la acción, guarda y devuelve eventos + vista
// Con el token del usuario (Authorization: Bearer ...). El estado completo (con la mano del rival) nunca sale de aquí.
//
// Acciones del duelo (action):
//   {type:"play", index, uid?, target?}   jugar la carta `index` de la mano (target: {lane}, {side,lane}, {hero} o {handUid})
//   {type:"undo", uid?}                   devolver a la mano la última carta jugada este turno (regla: F.undo de fight.lua;
//                                         solo si nada ha pasado desde entonces; en relevos, solo quien la jugó)
//   {type:"poker_swap", idx:[1..5]}       cambiar cartas de póker
//   {type:"poker_play"}                   jugar la baza
//   {type:"poker_revert"}                 volver a la mano anterior tras un mal cambio
//   {type:"end_turn"}                     terminar el turno
//   {type:"surrender"}                    rendirse (vale aunque no sea tu turno)
//   {type:"react_pass"}                   no responder en la ventana de instantáneos del turno rival
// poll con since = -1: solo resincroniza (sin eventos): devuelve last_seq y la vista (para reconectar sin repetir la partida).
// La primera llamada de cada jugador (since <= 0) añade `context`: sala, normas y los dos jugadores (nombre, foto, puntuación, liga).
// Partidas contra bot (cola, migración 0027): los turnos del bot se juegan aquí, una acción por consulta cuando ya pasó
// su retardo (ver _shared/bot.ts); en el contexto el bot sale con su personaje (nombre, `avatar_art`, puntuación).
// deno-lint-ignore-file no-explicit-any
import { HttpError, serveJson } from "../_shared/cors.ts";
import { adminClient, authUser, requireUuid } from "../_shared/supa.ts";
import { handlerFor } from "../_shared/modes.ts";
import { botContextPlayer, botDue, botUser, scheduleBot } from "../_shared/bot.ts";
import type { MatchRow, Obj, StepResult } from "../_shared/types.ts";
import { VERSUS_INTRO_S } from "../_shared/intro.ts";

const MAX_EVENTS_PER_POLL = 800;
const FIRST_TURN_GRACE_S = 20 + VERSUS_INTRO_S;   // margen extra en el primer turno (carga de la pantalla + presentación «VS»)
const MAX_TIMEOUT_STEPS = 6;         // plazos vencidos que se procesan de una vez
const BOT_MIN_LEFT_S = 15;           // margen mínimo que le queda al bot para terminar su turno tras cada acción

const db = () => adminClient();

async function loadMatch(matchId: string): Promise<MatchRow> {
  const { data, error } = await db().from("matches")
    .select("id, room_id, mode, state, version, turn_user, deadline, finished, result, bot").eq("id", matchId).maybeSingle();
  if (error) throw new Error(error.message);
  if (!data) throw new HttpError(404, "match_not_found");
  return data as MatchRow;
}

async function requireMember(roomId: string, userId: string): Promise<void> {
  const { data, error } = await db().from("room_members").select("user_id").eq("room_id", roomId).eq("user_id", userId).maybeSingle();
  if (error) throw new Error(error.message);
  if (!data) throw new HttpError(403, "not_member");
}

class VersionMismatch extends Error {}

// Guarda un paso con control de versión. Cierra la partida (reparto del bote, estadísticas, Elo) si ha terminado.
async function commit(m: MatchRow, step: StepResult, deadline: Date | null): Promise<void> {
  scheduleBot(m, step);     // si el turno pasa (o sigue) en manos del bot, cuándo puede actuar
  const { error } = await db().rpc("match_commit", {
    p_match: m.id,
    p_expected: m.version,
    p_state: step.state,
    p_turn: step.turnUser,
    p_deadline: deadline ? deadline.toISOString() : null,
    p_events: step.events,
    p_result: step.finished ? step.result : null,
  });
  if (error) {
    if (error.message.includes("version_mismatch") || error.message.includes("match_finished")) throw new VersionMismatch();
    console.error("match_commit fallido", m.mode, error.message);
    throw new HttpError(500, "commit_failed", { message: String(error.message).slice(0, 300) });
  }
}

function plus(seconds: number): Date {
  return new Date(Date.now() + seconds * 1000);
}

// Próximo plazo de la partida: el exacto del modo si lo da (relevos: el reloj del relevo manda y no puede retrasarse ni
// un segundo por redondeo), o «ahora + turnSeconds» (+ margen extra del primer turno).
function nextDeadline(handler: ReturnType<typeof handlerFor>, state: Obj, extraS = 0): Date {
  const at = handler.deadlineAt ? handler.deadlineAt(state) : null;
  if (typeof at === "number" && Number.isFinite(at)) return new Date(at);
  return plus(handler.turnSeconds(state) + extraS);
}

// Carga la partida, la inicializa si es la primera vez y procesa los plazos de turno vencidos.
// Con bot (y `bots` true): si le toca y ya pasó su retardo, hace UNA acción suya.
async function loadAndAdvance(matchId: string, bots = true): Promise<MatchRow> {
  for (let guard = 0; guard < MAX_TIMEOUT_STEPS + 3; guard++) {
    const m = await loadMatch(matchId);
    const handler = handlerFor(m.mode);
    try {
      if (m.state?.init === false) {
        // primera vez: el estado inicial se crea aquí desde los mazos guardados en room_start
        const step = await handler.init(m.state);
        if (!step.ok || !step.state) {
          // el motor no pudo crear la partida: se responde con su código (sin datos de nadie) para poder diagnosticarlo
          console.error("init de partida fallido", m.mode, step.error, step.message);
          throw new HttpError(500, "init_failed", { reason: step.error ?? null, message: String(step.message ?? "").slice(0, 300) });
        }
        await commit(m, step, nextDeadline(handler, step.state, FIRST_TURN_GRACE_S));
        continue;
      }
      // turno del bot: actúa (antes que el plazo: si nadie consultó a tiempo, el bot no pierde el turno por ello;
      // le quedan al menos BOT_MIN_LEFT_S segundos para acabarlo, y su turno tiene un número acotado de acciones)
      if (bots && handler.botAct && botDue(m)) {
        const step = await handler.botAct(m.state, botUser(m)!);
        if (!step.ok || !step.state) {
          // no debería pasar (bot_act siempre tiene una salida); si pasa, el plazo del turno lo resolverá
          console.error("acción del bot fallida", m.mode, step.error, step.message);
          return m;
        }
        const keep = m.deadline ? new Date(m.deadline) : plus(handler.turnSeconds(step.state));
        const floor = plus(BOT_MIN_LEFT_S);
        await commit(m, step, step.finished ? null
          : (step.newTurn ? plus(handler.turnSeconds(step.state)) : (keep.getTime() < floor.getTime() ? floor : keep)));
        continue;
      }
      if (!m.finished && m.deadline && Date.parse(m.deadline) < Date.now()) {
        const step = await handler.timeout(m.state);
        if (!step.ok || !step.state) throw new Error("fallo al agotar el plazo: " + step.error);
        await commit(m, step, step.finished ? null : nextDeadline(handler, step.state));
        continue;
      }
    } catch (e) {
      if (e instanceof VersionMismatch) continue;     // otro jugador se nos adelantó: se recarga
      throw e;
    }
    return m;
  }
  return await loadMatch(matchId);
}

async function eventsFor(matchId: string, userId: string, since: number): Promise<{ events: Obj[]; last: number }> {
  const { data, error } = await db().from("match_events").select("seq, data")
    .eq("match_id", matchId).gt("seq", since).or(`for_user.is.null,for_user.eq.${userId}`)
    .order("seq", { ascending: true }).limit(MAX_EVENTS_PER_POLL);
  if (error) throw new Error(error.message);
  const events = (data ?? []).map((r: any) => {
    const ev: Obj = { seq: r.seq, kind: r.data?.kind, data: r.data?.data };
    if (r.data?.s) ev.s = r.data.s;     // cambios del tablero público en ese evento (ver headless.lua)
    return ev;
  });
  return { events, last: events.length ? events[events.length - 1].seq : since };
}

async function lastSeq(matchId: string): Promise<number> {
  const { data, error } = await db().from("match_events").select("seq").eq("match_id", matchId)
    .order("seq", { ascending: false }).limit(1);
  if (error) throw new Error(error.message);
  return data && data.length ? Number(data[0].seq) : 0;
}

function meta(m: MatchRow): Obj {
  return { id: m.id, room_id: m.room_id, mode: m.mode, version: m.version, finished: m.finished,
           turn_user: m.turn_user, deadline: m.deadline, result: m.result ?? null, server_time: new Date().toISOString() };
}

function leagueOf(rating: number, leagues: Obj[]): string {
  let name = String(leagues[0]?.name ?? "Bronce");
  let best = -1;
  for (const l of leagues) {
    const min = Number(l.min);
    if (rating >= min && min > best) { best = min; name = String(l.name); }
  }
  return name;
}

// Sala, normas y jugadores de la partida (nombre, foto, puntuación y liga): lo que la pantalla necesita al abrir.
async function matchContext(m: MatchRow): Promise<Obj> {
  const [room, members, cfg] = await Promise.all([
    db().from("rooms").select("id, code, mode, rules, bet, status").eq("id", m.room_id).maybeSingle(),
    db().from("room_members").select("user_id, team, seat").eq("room_id", m.room_id).order("seat", { ascending: true }),
    db().from("server_config").select("value").eq("key", "leagues").maybeSingle(),
  ]);
  const ids = ((members.data ?? []) as Obj[]).map((r) => r.user_id as string);
  const [profiles, stats] = await Promise.all([
    db().from("profiles").select("id, username, display_name, avatar_path, frame_item, title_item, emblem_item, card_back_item, background_item").in("id", ids),
    db().from("stats_online").select("user_id, rating, wins, losses").in("user_id", ids),
  ]);
  const leagues = (Array.isArray(cfg.data?.value) ? cfg.data!.value : []) as Obj[];
  const bot = botUser(m);
  const players = ((members.data ?? []) as Obj[]).map((mem) => {
    const p = ((profiles.data ?? []) as Obj[]).find((x) => x.id === mem.user_id) ?? {};
    const st = ((stats.data ?? []) as Obj[]).find((x) => x.user_id === mem.user_id) ?? {};
    const rating = Number(st.rating ?? 1000);
    const base: Obj = { user_id: mem.user_id, seat: mem.seat, team: mem.team, username: p.username ?? null, display_name: p.display_name ?? null,
             avatar_path: p.avatar_path ?? null, frame_item: p.frame_item ?? null, title_item: p.title_item ?? null,
             emblem_item: p.emblem_item ?? null, card_back_item: p.card_back_item ?? null, background_item: p.background_item ?? null,
             rating, wins: st.wins ?? 0, losses: st.losses ?? 0, league: leagueOf(rating, leagues) };
    // el bot se presenta con el personaje de esta partida, no con su cuenta interna
    return bot && mem.user_id === bot ? botContextPlayer(base, m.bot as Obj, (r) => leagueOf(r, leagues)) : base;
  });
  const r = (room.data ?? {}) as Obj;
  return { room: { id: r.id, code: r.code, mode: r.mode, rules: r.rules ?? {}, bet: r.bet ?? 0 }, players };
}

// Vista del jugador; si el motor falla se responde view_failed con el mensaje del motor (sin estado ni datos privados).
async function safeView(handler: ReturnType<typeof handlerFor>, m: MatchRow, userId: string): Promise<Obj> {
  try {
    return await handler.view(m.state, userId);
  } catch (e) {
    console.error("vista fallida", m.mode, e);
    throw new HttpError(500, "view_failed", { message: String((e as Error)?.message ?? e).slice(0, 300) });
  }
}

async function opPoll(userId: string, body: Obj): Promise<Obj> {
  const matchId = requireUuid(body.match_id, "invalid_match_id");
  const since = Number.isInteger(body.since) && (body.since as number) >= 0 ? (body.since as number) : 0;
  const first = await loadMatch(matchId);
  await requireMember(first.room_id, userId);
  const m = await loadAndAdvance(matchId);
  const handler = handlerFor(m.mode);
  // since = -1: solo resincronizar (sin repetir lo ya pasado)
  const resync = body.since === -1;
  const ev = resync ? { events: [] as Obj[], last: await lastSeq(matchId) } : await eventsFor(matchId, userId, since);
  const out: Obj = { ok: true, match: meta(m), events: ev.events, last_seq: ev.last, view: await safeView(handler, m, userId) };
  if (resync || since === 0) out.context = await matchContext(m);
  return out;
}

async function opAct(userId: string, body: Obj): Promise<Obj> {
  const matchId = requireUuid(body.match_id, "invalid_match_id");
  const version = body.version;
  const action = body.action;
  if (!Number.isInteger(version)) throw new HttpError(400, "invalid_version");
  if (action === null || typeof action !== "object" || Array.isArray(action)) throw new HttpError(400, "invalid_action");
  const first = await loadMatch(matchId);
  await requireMember(first.room_id, userId);
  // (sin acción del bot aquí: la del jugador, p. ej. rendirse en el turno del bot, no debe chocar con la versión)
  const m = await loadAndAdvance(matchId, false);
  const handler = handlerFor(m.mode);
  const resync = async (error: string, status: number, message?: string) => {
    const ev = await eventsFor(matchId, userId, Number.isInteger(body.since) ? (body.since as number) : 0);
    throw new HttpError(status, error, { message, match: meta(m), events: ev.events, last_seq: ev.last,
                                         view: await handler.view(m.state, userId) });
  };
  if (m.finished) return await resync("match_finished", 409);
  if (m.version !== version) return await resync("version_mismatch", 409);

  const before = await lastSeq(matchId);
  const step = await handler.act(m.state, userId, action as Obj);
  if (!step.ok || !step.state) return await resync(step.error ?? "invalid_action", 400, step.message);
  // el plazo del turno solo se renueva si cambia el turno (no se puede alargar jugando cartas)
  const keep = m.deadline ? new Date(m.deadline) : nextDeadline(handler, step.state);
  const deadline = step.finished ? null : (step.newTurn ? nextDeadline(handler, step.state) : keep);
  try {
    await commit(m, step, deadline);
  } catch (e) {
    if (e instanceof VersionMismatch) return await resync("version_mismatch", 409);
    throw e;
  }
  const after = await loadMatch(matchId);
  // si el cliente indica hasta dónde ha leído, se le devuelve todo desde ahí (sin huecos si todavía no había sondeado)
  const from = Number.isInteger(body.since) && (body.since as number) >= 0 ? Math.min(body.since as number, before) : before;
  const ev = await eventsFor(matchId, userId, from);
  return { ok: true, match: meta(after), events: ev.events, last_seq: ev.last, view: step.view ?? await handler.view(after.state, userId) };
}

Deno.serve(serveJson(async (req, body) => {
  const userId = await authUser(req);
  switch (body.op) {
    case "poll": return await opPoll(userId, body);
    case "act": return await opAct(userId, body);
    default: throw new HttpError(400, "invalid_op");
  }
}));
