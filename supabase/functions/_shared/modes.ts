// Registro de modos. Cada modo implementa ModeHandler (ver types.ts).
import { HttpError } from "./cors.ts";
import { duelHandler } from "./duel.ts";
import type { ModeHandler } from "./types.ts";

// Modos pendientes: la interfaz está lista; falta el motor de cada uno.
function notImplemented(mode: string): ModeHandler {
  const fail = (): never => {
    throw new HttpError(501, "mode_not_implemented", { mode });
  };
  return { init: fail, act: fail, timeout: fail, view: fail, turnSeconds: () => 90 };
}

export function handlerFor(mode: string): ModeHandler {
  switch (mode) {
    case "duel":
    case "ranked":
      return duelHandler;
    // TODO(coop): mesa común contra el jefe, pasar carta, cartas en pareja, póker compartido, botín por turnos.
    case "coop":
      return notImplemented("coop");
    // TODO(relay): equipos con una mesa por pareja de rivales; tras cada ronda cada uno gira a la mesa de la derecha.
    case "relay":
      return notImplemented("relay");
    // TODO(ffa): todos contra todos (3-8) con carriles compartidos.
    case "ffa":
      return notImplemented("ffa");
    default:
      throw new HttpError(400, "invalid_mode", { mode });
  }
}
