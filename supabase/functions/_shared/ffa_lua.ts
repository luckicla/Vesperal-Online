// Motor de Lua propio del modo FFA (wasmoon, Lua 5.4 en WebAssembly).
// Va aparte del de los duelos (lua.ts) porque logic/fight.lua guarda su entorno de eventos en una variable del módulo y los
// dos modos lo configuran distinto. Los módulos viajan en bundle.ts (lo genera scripts/sync-lua.sh).
import { LuaFactory } from "npm:wasmoon@1.16.0";
import { LUA_MODULES } from "./lua/bundle.ts";
import { randomSeed } from "./lua.ts";

const SEARCHER = `
table.insert(package.searchers, 2, function(name)
  local src = __lua_source(name)
  if not src then return "\\n\\tno bundled module '" .. name .. "'" end
  local fn, err = load(src, "@" .. name, "t")
  if not fn then error(err) end
  return fn, name
end)
H = require("ffa_headless")
`;

// deno-lint-ignore no-explicit-any
type LuaEngine = any;
let enginePromise: Promise<LuaEngine> | null = null;
let engineCalls = 0;
// Cada cierto número de llamadas se estrena motor: la memoria de wasm no se devuelve y un motor muy usado acaba en
// «memory access out of bounds». Tras un error del motor también se tira (queda roto) y la llamada se repite UNA vez
// con uno nuevo: las llamadas son puras (estado en texto -> estado en texto), repetirlas no cambia nada.
const ENGINE_MAX_CALLS = 150;
function dropEngine(): void {
  enginePromise = null;
  engineCalls = 0;
}

function engine(): Promise<LuaEngine> {
  if (enginePromise && engineCalls >= ENGINE_MAX_CALLS) dropEngine();
  engineCalls++;
  if (!enginePromise) {
    enginePromise = (async () => {
      const factory = new LuaFactory();
      const lua = await factory.createEngine();
      lua.global.set("__lua_source", (name: string) => LUA_MODULES[name] ?? null);
      await lua.doString(SEARCHER);
      return lua;
    })();
    enginePromise.catch(() => {
      enginePromise = null;
    });
  }
  return enginePromise;
}

// Un solo uso a la vez del motor
let chain: Promise<unknown> = Promise.resolve();

// Llama a H.<fn>(...args) con argumentos de texto y devuelve el texto (JSON) que responde.
export function callFfa(fn: "new_match" | "bot_act" | "act" | "timeout" | "view" | "turn_seconds", ...args: string[]): Promise<string> {
  const run = async (): Promise<string> => {
    const lua = await engine();
    args.forEach((a, i) => lua.global.set(`__a${i}`, a));
    lua.global.set("__seed", randomSeed());
    const names = args.map((_, i) => `__a${i}`).join(", ");
    // el azar de la partida lo siembra el servidor en cada llamada (criptográfico, nunca el cliente)
    const out = await lua.doString(`H.seed(__seed) return H.${fn}(${names})`);
    if (typeof out !== "string") throw new Error(`H.${fn} no devolvió texto`);
    return out;
  };
  const guarded = async (): Promise<string> => {
    try {
      return await run();
    } catch (e) {
      console.error("motor Lua: se reinicia tras un error", String((e as Error)?.message ?? e).slice(0, 200));
      dropEngine();
      return await run();
    }
  };
  const next = chain.then(guarded, guarded);
  chain = next.catch(() => undefined);
  return next;
}
