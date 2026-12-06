-- Servidor de pruebas del modo FFA: lee líneas «función<TAB>[arg1, arg2, ...]» (los argumentos, en un JSON de textos) por la
-- entrada estándar y responde con el JSON de H.<función> de ffa_headless.lua. Lo usa integration_ffa.py (sin Deno).
local game, root = arg[1], arg[2]
package.path = game .. "/?.lua;" .. root .. "/supabase/functions/_shared/lua/?.lua;" .. package.path
local J = require("json")
local H = require("ffa_headless")
local unpack = table.unpack or unpack
for line in io.lines() do
    local fn, args = line:match("^([%w_]+)\t(.*)$")
    local list = J.decode(args)
    if fn == "new_match" then H.seed(os.time()) end
    io.write(H[fn](unpack(list)), "\n"); io.flush()
end
