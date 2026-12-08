// Presentación «VS» antes de cada partida online (cliente: game/online/versus.lua).
// Al abrir la partida, todos los clientes enseñan ~3,7 s de presentación (fichas de los jugadores, «VS», cuenta atrás 3-2-1)
// y no dejan jugar hasta que acaba. El servidor no espera a nadie, así que da ese margen en el PRIMER plazo de cada modo:
//   * match/index.ts: margen del primer turno (duelo, clasificatoria, torneos, cooperativo, todos contra todos),
//   * relay_engine.ts: primer plazo de cada mesa y primer relevo por reloj,
//   * bot.ts: primera jugada del bot de la cola (no juega mientras se presenta).
// Si cambia la duración de la presentación en el cliente (versus.lua: VS.TOTAL), cambia también este valor.
export const VERSUS_INTRO_S = 4;
