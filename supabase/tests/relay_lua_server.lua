-- Servidor Lua de pruebas del modo relay: lee líneas «función<TAB>arg1<TAB>arg2<TAB>semilla» y responde con el JSON de H.<función>.
-- A diferencia de lua_server.lua siembra el azar en cada llamada (como lua.ts) con la semilla que manda Node.
-- Uso: texlua relay_lua_server.lua <carpeta game/> <raíz del repositorio del servidor>
local game, root = arg[1], arg[2]
package.path = game .. "/?.lua;" .. root .. "/supabase/functions/_shared/lua/?.lua;" .. package.path
local H = require("headless")
local J = require("json")
for line in io.lines() do
    local fn, a, b, seed = line:match("^([%w_]+)\t([^\t]*)\t([^\t]*)\t(%d*)$")
    local out
    H.seed(tonumber(seed) or os.time())
    if fn == "new_match" then out = H.new_match(a)
    elseif fn == "act" then local u, act = b:match("^(.-)\x01(.*)$"); out = H.act(a, u, act)
    elseif fn == "timeout" then out = H.timeout(a)
    elseif fn == "view" then out = H.view(a, b)
    elseif fn == "decks" then
        local K = require("data.content")
        local t = {}
        for _, d in ipairs(K.decks) do t[d.id] = d.cards end
        out = J.encode(t)
    end
    io.write(out, "\n"); io.flush()
end
