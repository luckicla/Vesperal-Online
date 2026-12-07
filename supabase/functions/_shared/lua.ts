// Motor de Lua (wasmoon, Lua 5.4 en WebAssembly) con las reglas del juego.
// Los módulos Lua viajan dentro de bundle.ts (lo genera scripts/sync-lua.sh), así el despliegue no necesita archivos sueltos.
import { LuaFactory } from "npm:wasmoon@1.16.0";
import { LUA_MODULES, LUA_SOURCE_COMMIT } from "./lua/bundle.ts";

// Un `require` que lee los módulos del bundle (sin disco)
const SEARCHER = `
table.insert(package.searchers, 2, function(name)
  local src = __lua_source(name)
  if not src then return "\\n\\tno bundled module '" .. name .. "'" end
  local fn, err = load(src, "@" .. name, "t")
  if not fn then error(err) end
  return fn, name
end)
H = require("headless")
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
    // si falla la carga, la próxima petición vuelve a intentarlo
    enginePromise.catch(() => {
      enginePromise = null;
    });
  }
  return enginePromise;
}

// Un solo uso a la vez del motor (las llamadas comparten variables globales de Lua)
let chain: Promise<unknown> = Promise.resolve();

// Llama a H.<fn>(...args) con argumentos de texto y devuelve el texto (JSON) que responde.
export function callLua(fn: "new_match" | "act" | "timeout" | "view" | "bot_act", ...args: string[]): Promise<string> {
  const run = async (): Promise<string> => {
    const lua = await engine();
    args.forEach((a, i) => lua.global.set(`__a${i}`, a));
    lua.global.set("__seed", randomSeed());
    const names = args.map((_, i) => `__a${i}`).join(", ");
    // el azar del duelo lo siembra el servidor en cada llamada (criptográfico, nunca el cliente)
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

export function luaSourceCommit(): string {
  return LUA_SOURCE_COMMIT;
}

// Semilla de azar del servidor para cada partida o acción
export function randomSeed(): number {
  const a = new Uint32Array(1);
  crypto.getRandomValues(a);
  return a[0];
}

// Igual que callLua, pero con otro módulo de modo (p. ej. "coop_headless"): llama a M.<fn>(...args) con M = require(mod).
// Comparte la cola de ejecución: el motor solo hace una cosa a la vez.
export function callLuaIn(mod: string, fn: "new_match" | "act" | "timeout" | "view", ...args: string[]): Promise<string> {
  const run = async (): Promise<string> => {
    const lua = await engine();
    args.forEach((a, i) => lua.global.set(`__a${i}`, a));
    lua.global.set("__seed", randomSeed());
    lua.global.set("__mod", mod);
    const names = args.map((_, i) => `__a${i}`).join(", ");
    const out = await lua.doString(`local M = require(__mod) M.seed(__seed) return M.${fn}(${names})`);
    if (typeof out !== "string") throw new Error(`${mod}.${fn} no devolvió texto`);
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
