// Edge Function `match`: partidas autoritativas.
//   POST {op:"poll", match_id, since?}              -> eventos nuevos + vista del estado para ese jugador
//   POST {op:"act",  match_id, version, action}      -> aplica la acción, guarda y devuelve eventos + vista
// Con el token del usuario (Authorization: Bearer ...). El estado completo (con la mano del rival) nunca sale de aquí.
//
// Acciones del duelo (action):
//   {type:"play", index, uid?, target?}   jugar la carta `index` de la mano (target: {lane}, {side,lane}, {hero} o {handUid})
//   {type:"poker_swap", idx:[1..5]}       cambiar cartas de póker
//   {type:"poker_play"}                   jugar la baza
//   {type:"poker_revert"}                 volver a la mano anterior tras un mal cambio
//   {type:"end_turn"}                     terminar el turno
//   {type:"surrender"}                    rendirse (vale aunque no sea tu turno)
// deno-lint-ignore-file no-explicit-any
import { HttpError, serveJson } from "../_shared/cors.ts";
import { adminClient, authUser, requireUuid } from "../_shared/supa.ts";
import { handlerFor } from "../_shared/modes.ts";
import type { MatchRow, Obj, StepResult } from "../_shared/types.ts";

const MAX_EVENTS_PER_POLL = 500;
const FIRST_TURN_GRACE_S = 20;       // margen extra en el primer turno (carga de la pantalla)
const MAX_TIMEOUT_STEPS = 6;         // plazos vencidos que se procesan de una vez

const db = () => adminClient();

async function loadMatch(matchId: string): Promise<MatchRow> {
  const { data, error } = await db().from("matches")
    .select("id, room_id, mode, state, version, turn_user, deadline, finished").eq("id", matchId).maybeSingle();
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
    throw new Error(error.message);
  }
}

function plus(seconds: number): Date {
  return new Date(Date.now() + seconds * 1000);
}

// Carga la partida, la inicializa si es la primera vez y procesa los plazos de turno vencidos.
async function loadAndAdvance(matchId: string): Promise<MatchRow> {
  for (let guard = 0; guard < MAX_TIMEOUT_STEPS + 3; guard++) {
    const m = await loadMatch(matchId);
    const handler = handlerFor(m.mode);
    try {
      if (m.state?.init === false) {
        // primera vez: el estado inicial se crea aquí desde los mazos guardados en room_start
        const step = await handler.init(m.state);
        if (!step.ok || !step.state) throw new Error("no se pudo iniciar la partida: " + step.error + " " + (step.message ?? ""));
        await commit(m, step, plus(handler.turnSeconds(step.state) + FIRST_TURN_GRACE_S));
        continue;
      }
      if (!m.finished && m.deadline && Date.parse(m.deadline) < Date.now()) {
        const step = await handler.timeout(m.state);
        if (!step.ok || !step.state) throw new Error("fallo al agotar el plazo: " + step.error);
        await commit(m, step, step.finished ? null : plus(handler.turnSeconds(step.state)));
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
  const events = (data ?? []).map((r: any) => ({ seq: r.seq, kind: r.data?.kind, data: r.data?.data }));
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
           turn_user: m.turn_user, deadline: m.deadline, server_time: new Date().toISOString() };
}

async function opPoll(userId: string, body: Obj): Promise<Obj> {
  const matchId = requireUuid(body.match_id, "invalid_match_id");
  const since = Number.isInteger(body.since) && (body.since as number) >= 0 ? (body.since as number) : 0;
  const first = await loadMatch(matchId);
  await requireMember(first.room_id, userId);
  const m = await loadAndAdvance(matchId);
  const handler = handlerFor(m.mode);
  const ev = await eventsFor(matchId, userId, since);
  return { ok: true, match: meta(m), events: ev.events, last_seq: ev.last, view: await handler.view(m.state, userId) };
}

async function opAct(userId: string, body: Obj): Promise<Obj> {
  const matchId = requireUuid(body.match_id, "invalid_match_id");
  const version = body.version;
  const action = body.action;
  if (!Number.isInteger(version)) throw new HttpError(400, "invalid_version");
  if (action === null || typeof action !== "object" || Array.isArray(action)) throw new HttpError(400, "invalid_action");
  const first = await loadMatch(matchId);
  await requireMember(first.room_id, userId);
  const m = await loadAndAdvance(matchId);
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
  const keep = m.deadline ? new Date(m.deadline) : plus(handler.turnSeconds(step.state));
  const deadline = step.finished ? null : (step.newTurn ? plus(handler.turnSeconds(step.state)) : keep);
  try {
    await commit(m, step, deadline);
  } catch (e) {
    if (e instanceof VersionMismatch) return await resync("version_mismatch", 409);
    throw e;
  }
  const after = await loadMatch(matchId);
  const ev = await eventsFor(matchId, userId, before);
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
