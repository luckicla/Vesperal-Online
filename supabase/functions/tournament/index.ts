// Edge Function `tournament`.
//   POST {op:"advance", tournament_id}   empareja la siguiente ronda cuando la actual ha terminado.
//   Es idempotente: cualquier miembro puede llamarla (el anfitrión al empezar y los clientes al ver terminar una partida).
// Devuelve {ok, tournament:{id, room_id, format, seeding, round, finished, champion, bracket}}.
// deno-lint-ignore-file no-explicit-any
import { HttpError, serveJson } from "../_shared/cors.ts";
import { adminClient, authUser, requireUuid } from "../_shared/supa.ts";
import { type Bracket, type BracketMatch, formatFor, seedPlayers } from "../_shared/bracket.ts";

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

async function loadTournament(id: string): Promise<TournamentRow> {
  const { data, error } = await db().from("tournaments").select("id, room_id, format, seeding, bracket, round").eq("id", id).maybeSingle();
  if (error) throw new Error(error.message);
  if (!data) throw new HttpError(404, "tournament_not_found");
  return data as TournamentRow;
}

async function requireMember(roomId: string, userId: string): Promise<void> {
  const { data, error } = await db().from("room_members").select("user_id").eq("room_id", roomId).eq("user_id", userId).maybeSingle();
  if (error) throw new Error(error.message);
  if (!data) throw new HttpError(403, "not_member");
}

function publicView(t: TournamentRow, finished: boolean): Record<string, unknown> {
  return { id: t.id, room_id: t.room_id, format: t.format, seeding: t.seeding, round: t.round, finished,
           champion: t.bracket.champion ?? null, bracket: t.bracket };
}

// Guarda el cuadro solo si nadie lo cambió desde `rev` (control optimista).
async function saveBracket(t: TournamentRow, next: Bracket, round: number, expectedRev: number): Promise<boolean> {
  const { data, error } = await db().from("tournaments")
    .update({ bracket: next, round })
    .eq("id", t.id).eq("bracket->>rev", String(expectedRev)).select("id");
  if (error) throw new Error(error.message);
  return (data ?? []).length === 1;
}

// Ganador de una partida terminada (state.winner_user); si se cerró sin ganador (abandono), gana el mejor sembrado.
async function winnerOf(m: BracketMatch, seeds: string[]): Promise<string | null> {
  if (!m.match_id) return null;
  const { data, error } = await db().from("matches").select("finished, state").eq("id", m.match_id).maybeSingle();
  if (error) throw new Error(error.message);
  if (!data || !data.finished) return null;
  const w = (data.state as any)?.winner_user;
  if (w === m.a || w === m.b) return w;
  const ia = seeds.indexOf(m.a ?? ""), ib = seeds.indexOf(m.b ?? "");
  return ia <= ib ? m.a : m.b;
}

async function createMatches(t: TournamentRow, round: { round: number; matches: BracketMatch[] }): Promise<void> {
  for (const m of round.matches) {
    if (m.status !== "pending" || !m.a || !m.b) continue;
    const { data, error } = await db().rpc("tournament_match_create", {
      p_tournament: t.id, p_a: m.a, p_b: m.b, p_info: { round: round.round, slot: m.slot },
    });
    if (error) throw new Error(error.message);
    m.match_id = data as string;
    m.status = "playing";
  }
}

async function finish(t: TournamentRow, champion: string): Promise<void> {
  // bote del torneo al campeón (las apuestas se bloquearon en room_start) y cierre de la sala
  const { error } = await db().rpc("escrow_settle", { p_room: t.room_id, p_winners: [champion] });
  if (error) throw new Error(error.message);
  await db().from("rooms").update({ status: "finished" }).eq("id", t.room_id);
  const { data: members } = await db().from("room_members").select("user_id").eq("room_id", t.room_id);
  const ids = (members ?? []).map((r: any) => r.user_id);
  if (ids.length) await db().from("presence").update({ where: "online", room_id: null }).in("user_id", ids).eq("room_id", t.room_id);
  // estadísticas del campeón (victoria de torneo) en stats_online.data
  const { data: st } = await db().from("stats_online").select("data").eq("user_id", champion).maybeSingle();
  const data = { ...(st?.data ?? {}), tournaments_won: ((st?.data as any)?.tournaments_won ?? 0) + 1 };
  await db().from("stats_online").update({ data }).eq("user_id", champion);
}

async function advance(userId: string, tournamentId: string): Promise<Record<string, unknown>> {
  for (let attempt = 0; attempt < 3; attempt++) {
    const t = await loadTournament(tournamentId);
    await requireMember(t.room_id, userId);
    const fmt = formatFor(t.format);          // 501 si el formato aún no está
    const b: Bracket = { ...t.bracket, rounds: t.bracket.rounds ?? [], players: t.bracket.players ?? [], format: t.format, seeding: t.seeding };
    b.rev = b.rev ?? 0;
    if (b.champion) return publicView(t, true);
    // otro `advance` en curso (no vencido): se devuelve lo que hay
    if (b.advancing_at && Date.now() - Date.parse(b.advancing_at) < STALE_CLAIM_MS) return publicView(t, false);

    // reserva: quien gana esta escritura es el único que crea partidas
    const claimed: Bracket = { ...b, rev: b.rev + 1, advancing_at: new Date().toISOString() };
    if (!(await saveBracket(t, claimed, t.round, b.rev))) continue;
    let rev = claimed.rev!;
    const work: Bracket = JSON.parse(JSON.stringify(claimed));
    try {
      let round = t.round;
      if (round === 0) {
        // empezar: siembra y primera ronda
        if (b.players.length < 2) throw new HttpError(409, "not_enough_players");
        const { data: rows, error } = await db().from("stats_online").select("user_id, rating").in("user_id", b.players);
        if (error) throw new Error(error.message);
        const ratings: Record<string, number> = {};
        for (const r of rows ?? []) ratings[(r as any).user_id] = (r as any).rating;
        work.seeds = seedPlayers(b.players, t.seeding, ratings);
        work.rounds = [fmt.start(work.seeds)];
        round = 1;
      } else {
        // ¿ha terminado la ronda actual?
        const cur = work.rounds[work.rounds.length - 1];
        for (const m of cur.matches) {
          if (m.status === "playing") {
            const w = await winnerOf(m, work.seeds ?? []);
            if (w) { m.winner = w; m.status = "done"; }
          }
        }
        if (cur.matches.some((m) => m.status === "pending" || m.status === "playing")) {
          work.advancing_at = null;
          work.rev = rev + 1;
          await saveBracket(t, work, round, rev);
          return publicView({ ...t, bracket: work, round }, false);
        }
        for (const m of cur.matches) if (m.status === "bye") m.status = "done";
        const next = fmt.next(work);
        if (!next) {
          work.champion = fmt.champion(work);
          if (!work.champion) throw new Error("torneo sin campeón");
        } else {
          work.rounds.push(next);
          round += 1;
        }
      }
      if (work.champion) {
        work.advancing_at = null;
        work.rev = rev + 1;
        await saveBracket(t, work, round, rev);
        await finish(t, work.champion);
        return publicView({ ...t, bracket: work, round }, true);
      }
      // crear las partidas de la ronda nueva (las de «bye» ya traen ganador; si toda la ronda son byes, se encadena)
      const cur = work.rounds[work.rounds.length - 1];
      await createMatches(t, cur);
      work.advancing_at = null;
      work.rev = rev + 1;
      if (!(await saveBracket(t, work, round, rev))) throw new Error("el cuadro cambió mientras se emparejaba");
      return publicView({ ...t, bracket: work, round }, false);
    } catch (e) {
      // libera la reserva para que se pueda reintentar
      const released: Bracket = { ...b, rev: rev + 1, advancing_at: null };
      await saveBracket(t, released, t.round, rev).catch(() => undefined);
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
    default:
      throw new HttpError(400, "invalid_op");
  }
}));
