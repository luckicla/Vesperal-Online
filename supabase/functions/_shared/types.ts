// Tipos comunes de las partidas y de los modos de juego.
// deno-lint-ignore-file no-explicit-any

export type Obj = Record<string, any>;

// Fila de `matches` (con `state`, que solo ve el servidor)
export interface MatchRow {
  id: string;
  room_id: string;
  mode: string;
  state: Obj;
  version: number;
  turn_user: string | null;
  deadline: string | null;
  finished: boolean;
  result?: Obj | null;         // al terminar: quién gana, Elo, premio (lo guarda match_commit)
  bot?: Obj | null;            // partida contra bot (0027): personaje {user_id, name, username, avatar, rating, level}
}

// Evento para guardar en match_events (for_user null = todos)
export interface StepEvent {
  for_user: string | null;
  data: { kind: string; data: unknown; s?: unknown };
}

// Resultado de un paso del motor de un modo (iniciar, actuar o agotar el tiempo)
export interface StepResult {
  ok: boolean;
  error?: string;
  message?: string;
  state?: Obj;
  events: StepEvent[];
  turnUser: string | null;     // de quién es el turno ahora (null = ha terminado)
  newTurn: boolean;            // cambia el turno: hay que reiniciar el plazo
  finished: boolean;
  // al terminar: quién gana (vacío = nadie, se devuelve el bote)
  result?: { winners: string[]; losers: string[]; reason: string; detail?: unknown };
  view?: unknown;
}

// Cada modo de juego implementa esta interfaz. `match/index.ts` solo sabe orquestar: autenticar, comprobar la sala,
// llamar al modo, guardar con control de versión (match_commit) y servir eventos filtrados por jugador.
export interface ModeHandler {
  // Construye el estado inicial a partir de state.specs (mazos de los miembros, instantánea de room_start) y state.rules.
  init(state: Obj): Promise<StepResult>;
  // Aplica la acción de un jugador. Si no es válida: ok = false y error = código (el estado no cambia).
  act(state: Obj, userId: string, action: Obj): Promise<StepResult>;
  // El plazo del turno ha vencido.
  timeout(state: Obj): Promise<StepResult>;
  // Vista del estado para un jugador (sin información oculta de los demás).
  view(state: Obj, userId: string): Promise<Obj>;
  // Segundos por turno (de las normas) para calcular el plazo.
  turnSeconds(state: Obj): number;
  // Opcional: instante exacto (ms) del próximo plazo, ya con sus márgenes (relevos: la mesa que antes vence o el próximo
  // relevo por reloj). Si existe, match/index.ts lo usa tal cual en vez de «ahora + turnSeconds (+ margen del primer turno)».
  deadlineAt?(state: Obj): number | null;
  // Opcional: el bot `userId` hace una acción (partidas contra bot de la cola, 0027). El duelo, FFA y relevos lo tienen (coop usa piloto automático).
  botAct?(state: Obj, userId: string): Promise<StepResult>;
  // Opcional (relevos): el siguiente bot que puede actuar y a qué hora (ms); sin él, el bot que tiene el turno (matches.turn_user).
  botNext?(state: Obj): { user: string; at: number } | null;
}
