// Edge Function `tournament`.
//   POST {op:"advance",  tournament_id}   empareja lo que toque: recoge los resultados de las partidas terminadas, aplica las
//                                         incomparecencias, crea las partidas nuevas y cierra el torneo al acabar.
//   POST {op:"withdraw", tournament_id}   el jugador se retira: pierde su partida actual y todas las que le queden.
//   Es idempotente: cualquier miembro puede llamarla (el anfitrión al empezar y los clientes al ver terminar una partida).
// Devuelve {ok, tournament:{id, room_id, format, seeding, round, finished, champion, bracket, config}}.
// Los formatos (single_elim, double_elim, round_robin, swiss, groups_then_elim) viven en `_shared/bracket.ts`.
// deno-lint-ignore-file no-explicit-any
import { HttpError, serveJson } from "../_shared/cors.ts";
import { adminClient, authUser, requireUuid } from "../_shared/supa.ts";
import {
  type Bracket, type BracketMatch, DEFAULT_OPTS, createBracket, dropPlayer, eliminatedPlayers, markPlaying, payoutShares,
  readyMatches, recordResult, seedPlayers, settle,
} from "../_shared/bracket.ts";

const db = () => adminClient();
const STALE_CLAIM_MS = 30_000;       // si un `advance` quedó a medias, otro puede retomarlo pasado este tiempo

interface TournamentRow {
  id: string;
  room_id: string;
  format: string;
  seeding: string;
  bracket: Bracket;
  round: number;
}

interface Config {
  title: string;
  show_seconds: number;
  max_forfeits: number;
  payout: string;
  best_of: number;
  bet: number;
  room_status: string;
  rules: Record<string, unknown>;
}

async function loadTournament(id: string): Promise<TournamentRow> {
  const { data, error } = await db().from("tournaments").select("id, room_id, format, seeding, bracket, round").eq("id", id).maybeSingle();
  if (error) throw new Error(error.message);
  if (!data) throw new HttpError(404, "tournament_not_found");
  return data as TournamentRow;
}

async function loadConfig(roomId: string): Promise<Config> {
  const { data: room, error } = await db().from("rooms").select("rules, bet, status").eq("id", roomId).maybeSingle();
  if (error) throw new Error(error.message);
  if (!room) throw new HttpError(404, "tournament_not_found");
  const { data: c, error: e2 } = await db().from("tournament_config").select("title, show_seconds, max_forfeits, payout").eq("room_id", roomId).maybeSingle();
  if (e2) throw new Error(e2.message);
  const bo = Number((room.rules as any)?.best_of);
  return {
    title: c?.title ?? "",
    show_seconds: c?.show_seconds ?? DEFAULT_OPTS.show_seconds,
    max_forfeits: c?.max_forfeits ?? DEFAULT_OPTS.max_forfeits,
    payout: c?.payout ?? "winner",
    best_of: bo === 3 || bo === 5 ? bo : 1,
    bet: room.bet ?? 0,
    room_status: room.status,
    rules: room.rules ?? {},
  };
}

async function requireMember(roomId: string, userId: string): Promise<void> {
  const { data, error } = await db().from("room_members").select("user_id").eq("room_id", roomId).eq("user_id", userId).maybeSingle();
  if (error) throw new Error(error.message);
  if (!data) throw new HttpError(403, "not_member");
}

function publicView(t: TournamentRow, finished: boolean, cfg?: Config): Record<string, unknown> {
  return { id: t.id, room_id: t.room_id, format: t.format, seeding: t.seeding, round: t.round, finished,
           champion: t.bracket.champion ?? null, bracket: t.bracket,
           config: cfg ? { title: cfg.title, show_seconds: cfg.show_seconds, max_forfeits: cfg.max_forfeits, payout: cfg.payout } : undefined };
}

// Guarda el cuadro solo si nadie lo cambió desde `rev` (control optimista).
async function saveBracket(t: TournamentRow, next: Bracket, round: number, expectedRev: number): Promise<boolean> {
  const { data, error } = await db().from("tournaments")
    .update({ bracket: next, round })
    .eq("id", t.id).eq("bracket->>rev", String(expectedRev)).select("id");
  if (error) throw new Error(error.message);
  return (data ?? []).length === 1;
}

// Número de la ronda en curso (la última que ya tiene alguna partida creada o jugada), mínimo 1 si ya hay cuadro.
function currentRound(b: Bracket): number {
  let n = b.rounds.length ? 1 : 0;
  b.rounds.forEach((r, i) => {
    if (r.matches.some((m) => m.status === "playing" || m.status === "done")) n = i + 1;
  });
  return n;
}

// ---------------------------------------------------------------------------------------------
// Resultados de las partidas en juego
// ---------------------------------------------------------------------------------------------

interface ChildRow {
  id: string;
  room_id: string;
  finished: boolean;
  w: string | null;                       // state.winner_user
  res: { reason?: string; wins?: { p?: number; e?: number } } | null;
  pu: string | null;                      // state.players.p.user_id
}

async function loadChildren(ids: string[]): Promise<Map<string, ChildRow>> {
  const out = new Map<string, ChildRow>();
  if (!ids.length) return out;
  const { data, error } = await db().from("matches")
    .select("id, room_id, finished, w:state->>winner_user, res:state->result, pu:state->players->p->>user_id").in("id", ids);
  if (error) throw new Error(error.message);
  for (const r of data ?? []) out.set((r as any).id, r as ChildRow);
  return out;
}

// Quién ha entrado en cada partida: se presentó con `tournament_checkin` o su cliente envía la presencia de esa sala.
async function loadAttendance(children: ChildRow[], startedAt: Map<string, string>): Promise<Map<string, Set<string>>> {
  const att = new Map<string, Set<string>>();
  if (!children.length) return att;
  const ids = children.map((c) => c.id);
  const { data: ck, error } = await db().from("tournament_checkins").select("match_id, user_id").in("match_id", ids);
  if (error) throw new Error(error.message);
  for (const r of ck ?? []) {
    const s = att.get((r as any).match_id) ?? new Set<string>();
    s.add((r as any).user_id);
    att.set((r as any).match_id, s);
  }
  const rooms = children.map((c) => c.room_id);
  const { data: pr, error: e2 } = await db().from("presence").select("user_id, room_id, updated_at").in("room_id", rooms).eq("where", "match");
  if (e2) throw new Error(e2.message);
  const byRoom = new Map(children.map((c) => [c.room_id, c]));
  for (const r of pr ?? []) {
    const c = byRoom.get((r as any).room_id);
    if (!c) continue;
    const since = Date.parse(startedAt.get(c.id) ?? "");
    if (Number.isFinite(since) && Date.parse((r as any).updated_at) < since) continue;      // latido anterior a la partida
    const s = att.get(c.id) ?? new Set<string>();
    s.add((r as any).user_id);
    att.set(c.id, s);
  }
  return att;
}

async function closeChild(matchId: string, winner: string | null, reason: string): Promise<void> {
  const { error } = await db().rpc("tournament_match_close", { p_match: matchId, p_winner: winner, p_reason: reason });
  if (error && !error.message.includes("match_finished")) throw new Error(error.message);
}

// Aplica al cuadro las partidas terminadas y las incomparecencias. Devuelve true si cambió algo.
async function collectResults(work: Bracket, withdrawn: string | null): Promise<boolean> {
  let changed = false;
  const playing: BracketMatch[] = [];
  for (const r of work.rounds) for (const m of r.matches) if (m.status === "playing" && m.match_id && m.a && m.b) playing.push(m);
  if (!playing.length) return false;
  const kids = await loadChildren(playing.map((m) => m.match_id as string));
  const open = [...kids.values()].filter((k) => !k.finished);
  const started = new Map<string, string>();
  for (const m of playing) if (m.match_id && m.started_at) started.set(m.match_id, m.started_at);
  const now = Date.now();
  const late = open.filter((k) => {
    const m = playing.find((x) => x.match_id === k.id);
    return !!m && !!m.show_by && Date.parse(m.show_by) < now;
  });
  const att = await loadAttendance(late, started);

  for (const m of playing) {
    const kid = kids.get(m.match_id as string);
    const a = m.a as string, b = m.b as string;
    if (!kid) continue;
    if (kid.finished) {
      // partida jugada (o cerrada por mantenimiento sin ganador)
      if (kid.w === a || kid.w === b) {
        const wins = kid.res?.wins;
        const score = wins && kid.pu ? (kid.pu === a ? { a: wins.p ?? 0, b: wins.e ?? 0 } : { a: wins.e ?? 0, b: wins.p ?? 0 }) : null;
        const reason = kid.res?.reason === "timeout" ? "timeout" : (kid.res?.reason ?? "normal");
        const loser = kid.w === a ? b : a;
        recordResult(work, m.id, { winner: kid.w, score, reason, faults: reason === "timeout" ? [loser] : [] });
      } else {
        recordResult(work, m.id, { winner: null, reason: "abandoned", faults: [a, b] });
      }
      changed = true;
      continue;
    }
    // retirada voluntaria: pierde el que se retira
    if (withdrawn && (a === withdrawn || b === withdrawn)) {
      const winner = a === withdrawn ? b : a;
      await closeChild(kid.id, winner, "withdrawn");
      recordResult(work, m.id, { winner, reason: "withdrawn" });
      changed = true;
      continue;
    }
    // plazo para presentarse vencido
    if (m.show_by && Date.parse(m.show_by) < now) {
      const here = att.get(kid.id) ?? new Set<string>();
      const absent = [a, b].filter((u) => !here.has(u));
      if (absent.length === 2) {
        await closeChild(kid.id, null, "both_absent");
        recordResult(work, m.id, { winner: null, reason: "both_absent", faults: [a, b] });
        changed = true;
      } else if (absent.length === 1) {
        const winner = absent[0] === a ? b : a;
        await closeChild(kid.id, winner, "no_show");
        recordResult(work, m.id, { winner, reason: "no_show", faults: [absent[0]] });
        changed = true;
      }
    }
  }
  return changed;
}

// Crea la partida real de `m`. Si el mazo de alguien ya no vale, esa persona pierde por incomparecencia.
async function createOne(t: TournamentRow, work: Bracket, roundId: string, m: BracketMatch, nowIso: string): Promise<void> {
  const a = m.a as string, b = m.b as string;
  const { data, error } = await db().rpc("tournament_match_create", { p_tournament: t.id, p_a: a, p_b: b, p_info: { round: roundId, slot: m.id } });
  if (!error) {
    markPlaying(work, m.id, data as string, nowIso);
    return;
  }
  const rules = (await db().from("rooms").select("rules").eq("id", t.room_id).maybeSingle()).data?.rules ?? {};
  const bad: string[] = [];
  for (const u of [a, b]) {
    const probe = await db().rpc("_member_spec", { p_user: u, p_rules: rules });
    if (probe.error) bad.push(u);
  }
  if (!bad.length) throw new Error(error.message);
  if (bad.length === 2) recordResult(work, m.id, { winner: null, reason: "both_absent", faults: [a, b] });
  else recordResult(work, m.id, { winner: bad[0] === a ? b : a, reason: "no_show", faults: [bad[0]] });
}

// ---------------------------------------------------------------------------------------------
// Cierre
// ---------------------------------------------------------------------------------------------

async function finish(t: TournamentRow, work: Bracket, cfg: Config): Promise<void> {
  const shares = payoutShares(work, cfg.payout);
  const { error } = await db().rpc("tournament_complete", {
    p_room: t.room_id, p_users: shares.map((s) => s.user_id), p_pcts: shares.map((s) => s.pct), p_champion: work.champion ?? null,
  });
  if (error) throw new Error(error.message);
}

async function markOut(t: TournamentRow, work: Bracket): Promise<void> {
  const users = eliminatedPlayers(work);
  if (!users.length) return;
  const { error } = await db().rpc("tournament_set_out", { p_room: t.room_id, p_users: users });
  if (error) throw new Error(error.message);
}

// ---------------------------------------------------------------------------------------------
// Avance
// ---------------------------------------------------------------------------------------------

async function advance(userId: string, tournamentId: string, withdraw = false): Promise<Record<string, unknown>> {
  for (let attempt = 0; attempt < 3; attempt++) {
    const t = await loadTournament(tournamentId);
    await requireMember(t.room_id, userId);
    const cfg = await loadConfig(t.room_id);
    const b: Bracket = { ...t.bracket, rounds: t.bracket.rounds ?? [], players: t.bracket.players ?? [], format: t.format, seeding: t.seeding };
    b.rev = b.rev ?? 0;
    if (b.champion) {
      if (cfg.room_status !== "finished") {              // el cierre quedó a medias: se repite (es idempotente)
        await finish(t, b, cfg);
        await markOut(t, b);
      }
      return publicView(t, true, cfg);
    }
    // otro `advance` en curso (no vencido): se devuelve lo que hay
    if (b.advancing_at && Date.now() - Date.parse(b.advancing_at) < STALE_CLAIM_MS) return publicView(t, false, cfg);

    // reserva: quien gana esta escritura es el único que crea partidas
    const claimed: Bracket = { ...b, rev: b.rev + 1, advancing_at: new Date().toISOString() };
    if (!(await saveBracket(t, claimed, t.round, b.rev))) continue;
    let rev = claimed.rev!;
    let work: Bracket = JSON.parse(JSON.stringify(claimed));
    let saved: Bracket = JSON.parse(JSON.stringify(claimed));       // último cuadro guardado con éxito (para liberar la reserva si algo falla)
    let round = t.round;
    // guarda el avance (rev + 1) sin soltar la reserva; se usa tras cada partida creada para no perder ninguna
    const persist = async (release = false): Promise<void> => {
      work.rev = rev + 1;
      if (release) work.advancing_at = null;
      round = Math.max(round, currentRound(work));
      if (!(await saveBracket(t, work, round, rev))) throw new Error("el cuadro cambió mientras se emparejaba");
      rev += 1;
      saved = JSON.parse(JSON.stringify(work));
    };
    try {
      if (!work.rounds.length) {
        // empezar: siembra y cuadro
        if (work.players.length < 2) throw new HttpError(409, "not_enough_players");
        const { data: rows, error } = await db().from("stats_online").select("user_id, rating").in("user_id", work.players);
        if (error) throw new Error(error.message);
        const ratings: Record<string, number> = {};
        for (const r of rows ?? []) ratings[(r as any).user_id] = (r as any).rating;
        const seeds = seedPlayers(work.players, t.seeding, ratings);
        const fresh = createBracket(t.format, seeds, t.seeding, {
          best_of: cfg.best_of, show_seconds: cfg.show_seconds, max_forfeits: cfg.max_forfeits,
        });
        work = { ...fresh, players: work.players, rev: work.rev, advancing_at: work.advancing_at };
      } else {
        if (withdraw) dropPlayer(work, userId);
        if (await collectResults(work, withdraw ? userId : null)) settle(work);
        else if (withdraw) settle(work);
      }
      settle(work);
      // crea las partidas listas (varias vueltas por si una falla por el mazo de alguien y deja nuevas listas)
      const nowIso = new Date().toISOString();
      for (let pass = 0; pass < 6 && !work.champion; pass++) {
        const ready = readyMatches(work);
        if (!ready.length) break;
        for (const x of ready) {
          await createOne(t, work, x.round.id ?? String(x.round.round), x.match, nowIso);
          await persist();
        }
        settle(work);
      }
      if (work.champion) {
        await finish(t, work, cfg);                          // reparte el bote (idempotente) antes de guardar el campeón
        work.finished_at = new Date().toISOString();
      }
      await markOut(t, work);
      await persist(true);
      return publicView({ ...t, bracket: work, round }, !!work.champion, cfg);
    } catch (e) {
      // libera la reserva para que se pueda reintentar (conserva lo ya guardado, incluidas las partidas creadas)
      const released: Bracket = { ...saved, rev: rev + 1, advancing_at: null };
      await saveBracket(t, released, round, rev).catch(() => undefined);
      throw e;
    }
  }
  throw new HttpError(409, "busy");
}

Deno.serve(serveJson(async (req, body) => {
  const userId = await authUser(req);
  switch (body.op) {
    case "advance": {
      const id = requireUuid(body.tournament_id, "invalid_tournament_id");
      return { ok: true, tournament: await advance(userId, id) };
    }
    case "withdraw": {
      const id = requireUuid(body.tournament_id, "invalid_tournament_id");
      return { ok: true, tournament: await advance(userId, id, true) };
    }
    default:
      throw new HttpError(400, "invalid_op");
  }
}));
