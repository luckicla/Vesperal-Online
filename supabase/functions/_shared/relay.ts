// Modo `relay` (relevos por equipos): registro del manejador con el motor Lua real (wasmoon).
// Las reglas y la lógica viven en relay_engine.ts (sin dependencias de Deno, probado en supabase/tests/relay_sim.mjs).
import { callLua } from "./lua.ts";
import { createRelayHandler } from "./relay_engine.ts";

export const relayHandler = createRelayHandler({
  lua: callLua,
  now: () => Date.now(),
  random: () => {
    const a = new Uint32Array(1);
    crypto.getRandomValues(a);
    return a[0] / 4294967296;
  },
});
