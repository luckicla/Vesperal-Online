-- Comprueba que los motores del servidor funcionan SOLO con los módulos de bundle.ts (como en la Edge Function, donde
-- no hay disco ni package.path): crea y juega un poco una partida de duelo, cooperativo y FFA con un `require` que solo
-- conoce el bundle. Detecta módulos que faltan en la lista de scripts/sync-lua.sh (p. ej. un require perezoso).
-- Uso: scripts/sync-lua.sh <juego> && texlua scripts/test-bundle.lua      (o lua5.4)
local here = (arg[0]:match("^(.*)/scripts/") or ".")
local path = here .. "/supabase/functions/_shared/lua/bundle.ts"
local fh = assert(io.open(path, "r"), "falta bundle.ts: ejecuta antes scripts/sync-lua.sh")
local text = fh:read("a"); fh:close()
package.path = here .. "/supabase/functions/_shared/lua/?.lua;" .. package.path
local J = require("json")
package.loaded.json = nil
local MODS = {}
for line in text:gmatch("[^\n]+") do
    local name, src = line:match('^  "([%w_.]+)": (".*"),$')
    if name then MODS[name] = J.decode(src) end
end
local n = 0; for _ in pairs(MODS) do n = n + 1 end
assert(n >= 10, "no se han leído los módulos del bundle (" .. n .. ")")
-- solo el bundle: fuera rutas y buscadores de archivos
package.path, package.cpath = "", ""
for k in pairs(package.loaded) do if k ~= "_G" and not k:find("^[a-z]+$") or k == "json" then package.loaded[k] = nil end end
package.searchers = {package.searchers[1], function(name)
    local src = MODS[name]
    if not src then return "\n\tno bundled module '" .. name .. "'" end
    local fn, err = load(src, "@" .. name, "t")
    if not fn then error(err) end
    return fn, name
end}
local JB = require("json")
local deckCards = require("data.content").deckById
local function spec(i, deck) return {user_id = "u" .. i, seat = i, deck = deck, poker = "clasica", mazo = deckCards[deck].cards} end

-- duelo
local H = require("headless")
H.seed(5)
local r = JB.decode(H.new_match(JB.encode({specs = {spec(1, "starter"), spec(2, "ember")}, rules = {best_of = 1}})))
assert(r.ok, "duelo: " .. tostring(r.error) .. " " .. tostring(r.message))
local s = r.state
for _ = 1, 6 do
    local u = r.turn_user
    local a = r.react and {type = "react_pass"} or {type = "end_turn"}
    r = JB.decode(H.act(JB.encode(s), u, JB.encode(a)))
    assert(r.ok, "duelo act: " .. tostring(r.error))
    s = r.state
end
print("duelo con el bundle: OK")

-- cooperativo
local CH = require("coop_headless")
CH.seed(7)
r = JB.decode(CH.new_match(JB.encode({specs = {spec(1, "starter"), spec(2, "tide")}, rules = {acts = 1, difficulty = "Normal", turn_seconds = 60}})))
assert(r.ok, "coop: " .. tostring(r.error) .. " " .. tostring(r.message))
s = r.state
local v = JB.decode(CH.view(JB.encode(s), "u1")).view
assert(v.phase == "map" and #v.map.reachable > 0, "coop: fase de mapa")
for _, u in ipairs({"u1", "u2"}) do
    r = JB.decode(CH.act(JB.encode(s), u, JB.encode({type = "vote", row = v.map.reachable[1]})))
    assert(r.ok, "coop vote: " .. tostring(r.error) .. " " .. tostring(r.message))
    s = r.state
end
for _ = 1, 3 do
    for _, u in ipairs({"u1", "u2"}) do
        r = JB.decode(CH.act(JB.encode(s), u, JB.encode({type = "end_turn"})))
        if r.ok then s = r.state end
    end
end
r = JB.decode(CH.timeout(JB.encode(s)))
assert(r.ok, "coop timeout: " .. tostring(r.error) .. " " .. tostring(r.message))
print("cooperativo con el bundle: OK (fase " .. tostring(JB.decode(CH.view(JB.encode(r.state), "u1")).view.phase) .. ")")

-- el motor se comparte: tras el cooperativo, el duelo debe seguir emitiendo SUS eventos (no los del cooperativo)
r = JB.decode(H.new_match(JB.encode({specs = {spec(1, "starter"), spec(2, "ember")}, rules = {best_of = 1}})))
assert(r.ok and #r.events > 0, "duelo tras el cooperativo: sin eventos (entorno de fight.lua cambiado)")
local fromFight = false
for _ = 1, 4 do
    r = JB.decode(H.act(JB.encode(r.state), r.turn_user, JB.encode(r.react and {type = "react_pass"} or {type = "end_turn"})))
    assert(r.ok, "duelo tras el cooperativo: " .. tostring(r.error))
    for _, ev in ipairs(r.events) do if ev.kind == "turn" or ev.kind == "draw" then fromFight = true end end
end
assert(fromFight, "duelo tras el cooperativo: faltan los eventos de fight.lua (turn/draw): el entorno quedó en el del cooperativo")
print("duelo después del cooperativo (mismo motor): OK")

-- todos contra todos
local FH = require("ffa_headless")
FH.seed(9)
r = JB.decode(FH.new_match(JB.encode({specs = {spec(1, "starter"), spec(2, "ember"), spec(3, "thorn")}, rules = {guard_pct = 40, bounty = true, target = "free"}})))
assert(r.ok, "ffa: " .. tostring(r.error) .. " " .. tostring(r.message))
s = r.state
for _ = 1, 5 do
    r = JB.decode(FH.act(JB.encode(s), r.turn_user, JB.encode({type = "end_turn"})))
    assert(r.ok, "ffa act: " .. tostring(r.error) .. " " .. tostring(r.message))
    s = r.state
end
print("todos contra todos con el bundle: OK")

-- bot de la cola (0027) con el bundle: baraja elegida por el motor y turnos jugados con H.bot_act
H.seed(11)
r = JB.decode(H.new_match(JB.encode({specs = {spec(1, "starter"), {user_id = "bot", seat = 2, team = 2, bot = true, level = 3,
    deck = "auto", poker = "auto", mazo = {}}}, rules = {best_of = 1, turn_seconds = 60}})))
assert(r.ok, "duelo con bot: " .. tostring(r.error) .. " " .. tostring(r.message))
local botActs = 0
for _ = 1, 300 do
    if r.finished then break end
    if r.turn_user == "bot" then
        r = JB.decode(H.bot_act(JB.encode(r.state), "bot"))
        assert(r.ok and r.bot_action, "bot_act: " .. tostring(r.error) .. " " .. tostring(r.message))
        botActs = botActs + 1
    else
        r = JB.decode(H.act(JB.encode(r.state), r.turn_user, JB.encode(r.react and {type = "react_pass"} or {type = "end_turn"})))
        assert(r.ok, "duelo con bot (jugador): " .. tostring(r.error))
    end
end
assert(botActs > 3, "el bot no jugó")
print("duelo contra el bot con el bundle: OK (" .. botActs .. " acciones del bot" .. (r.finished and ", terminado" or "") .. ")")
