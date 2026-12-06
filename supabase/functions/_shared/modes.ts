// Registro de modos. Cada modo implementa ModeHandler (ver types.ts).
import { HttpError } from "./cors.ts";
import { duelHandler } from "./duel.ts";
import { coopHandler } from "./coop.ts";
import { relayHandler } from "./relay.ts";
import { ffaHandler } from "./ffa.ts";
import type { ModeHandler } from "./types.ts";

export function handlerFor(mode: string): ModeHandler {
  switch (mode) {
    case "duel":
    case "ranked":
      return duelHandler;
    case "coop":
      return coopHandler;
    case "relay":
      return relayHandler;
    case "ffa":
      return ffaHandler;
    default:
      throw new HttpError(400, "invalid_mode", { mode });
  }
}
