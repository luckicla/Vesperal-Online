// Como register.mjs, y además sustituye el motor Lua (wasmoon) por texlua (fake_lua.ts) para probar la función `match`.
import { register } from "node:module";
register("./hooks_match.mjs", import.meta.url);
