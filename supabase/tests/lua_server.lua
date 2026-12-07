-- Servidor de pruebas: lee líneas «función<TAB>arg1<TAB>arg2» por la entrada estándar y responde con el JSON de H.<función>.
-- Lo usa supabase/tests/integration_match.py para probar el motor Lua junto con match_commit (sin Deno).
local game, root = arg[1], arg[2]
package.path = game .. "/?.lua;" .. root .. "/supabase/functions/_shared/lua/?.lua;" .. package.path
local H = require("headless")
for line in io.lines() do
    local fn, a, b = line:match("^([%w_]+)\t([^\t]*)\t?([^\t]*)$")
    local out
    if fn == "new_match" then H.seed(os.time()); out = H.new_match(a)
    elseif fn == "act" then out = H.act(a, b:match("^(.-)\x01"), b:match("\x01(.*)$"))
    elseif fn == "timeout" then out = H.timeout(a)
    elseif fn == "view" then out = H.view(a, b)
    elseif fn == "bot_act" then out = H.bot_act(a, b) end
    io.write(out, "\n"); io.flush()
end
