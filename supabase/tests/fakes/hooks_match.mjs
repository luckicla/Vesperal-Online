// supabase-js -> base de datos en memoria (fake_supabase.ts); _shared/lua.ts -> motor Lua real con texlua (fake_lua.ts);
// wasmoon y el bundle (que no existe sin scripts/sync-lua.sh) -> módulos vacíos.
const FAKE = new URL("./fake_supabase.ts", import.meta.url).href;
const FAKE_LUA = new URL("./fake_lua.ts", import.meta.url).href;
export async function resolve(specifier, context, next) {
  if (specifier.startsWith("npm:@supabase/supabase-js")) return { url: FAKE, shortCircuit: true };
  if ((specifier === "./lua.ts" || specifier.endsWith("/_shared/lua.ts")) && context.parentURL && context.parentURL.includes("/functions/")) {
    return { url: FAKE_LUA, shortCircuit: true };
  }
  // ffa_lua.ts también carga wasmoon y el bundle: en esta prueba no se usan (solo duelo)
  if (specifier.startsWith("npm:wasmoon") || specifier === "./lua/bundle.ts") {
    return { url: "data:text/javascript,export const LuaFactory = class {}; export const LUA_MODULES = {}; export const LUA_SOURCE_COMMIT = '';", shortCircuit: true };
  }
  return next(specifier, context);
}
