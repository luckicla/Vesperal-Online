-- Vesperal Online · adaptador sin pantalla del modo cooperativo.
--
-- Igual que headless.lua (duelo): todas las funciones públicas reciben y devuelven TEXTO JSON.
-- La lógica está en game/logic/coop.lua (la copia scripts/sync-lua.sh) y usa fight.lua, run.lua y data/*.lua
-- del juego sin tocarlos.
--
--   H.new_match(input)             input = {specs=[{user_id, seat, deck, poker, mazo, hp}], rules, seed}
--   H.act(state, user_id, action)  -> {ok, error?, state, events, view, turn_user, new_turn, finished, ...}
--   H.timeout(state)               -> igual (venció el plazo de la fase: cada fase tiene su resolución)
--   H.view(state, user_id)         -> {ok, view}
--
-- Los eventos son públicos (en el cooperativo se ven las mesas de los compañeros); cada uno lleva en data.tbl el
-- user_id de la mesa donde ocurre.
local J = require("json")

if rawget(_G, "love") == nil then
    love = {math = {random = function(...) return math.random(...) end},
            timer = {getTime = function() return os.time() end}}
end
local Coop = require("logic.coop")

local H = {}
H.VERSION = 1

function H.seed(a)
    math.randomseed(math.tointeger(a) or 12345)
    for _ = 1, 8 do math.random() end
end

local function pack(state, extra)
    local out = extra or {}
    out.state = state
    out.events = Coop.events()
    out.finished = state.over or false
    if state.over then
        local r = state.result or {}
        out.result = {winners = r.winners or {}, losers = r.losers or {}, reason = r.reason, victory = r.victory,
                      rewards = r.rewards, stats = r.stats}
    else
        out.turn_user = Coop.turnUser(state)
    end
    return out
end

function H.new_match(inputJson)
    local input = J.decode(inputJson)
    if input.seed then H.seed(input.seed) end
    local ok, state, err, reset = pcall(Coop.new, input)
    if not ok then return J.encode({ok = false, error = "init_failed", message = tostring(state)}) end
    if not state then return J.encode({ok = false, error = err or "init_failed"}) end
    local res = pack(state, {ok = true, new_turn = true})
    return J.encode(res)
end

function H.act(stateJson, userId, actionJson)
    local okd, state = pcall(J.decode, stateJson)
    if not okd or type(state) ~= "table" or not state.run then return J.encode({ok = false, error = "bad_state"}) end
    if not state.players[userId] then return J.encode({ok = false, error = "not_a_player"}) end
    local okj, action = pcall(J.decode, actionJson)
    if not okj or type(action) ~= "table" or type(action.type) ~= "string" then return J.encode({ok = false, error = "invalid_action"}) end
    local before = state.phaseN
    local ok, res, err, reset = pcall(Coop.act, state, userId, action)
    if not ok then return J.encode({ok = false, error = "internal", message = tostring(res)}) end
    if not res then return J.encode({ok = false, error = err}) end
    local out = pack(state, {ok = true})
    out.new_turn = (not state.over) and (reset or state.phaseN ~= before) or false
    out.view = Coop.view(state, userId)
    Coop.clean(state)       -- la vista deja cachés de póker en el estado: fuera
    return J.encode(out)
end

function H.timeout(stateJson)
    local okd, state = pcall(J.decode, stateJson)
    if not okd or type(state) ~= "table" or not state.run then return J.encode({ok = false, error = "bad_state"}) end
    if state.over then return J.encode({ok = false, error = "match_over"}) end
    local ok, res, err = pcall(Coop.timeout, state)
    if not ok then return J.encode({ok = false, error = "internal", message = tostring(res)}) end
    if not res then return J.encode({ok = false, error = err}) end
    local out = pack(state, {ok = true})
    out.new_turn = not state.over
    return J.encode(out)
end

function H.view(stateJson, userId)
    local ok, state = pcall(J.decode, stateJson)
    if not ok or type(state) ~= "table" or not state.run then return J.encode({ok = false, error = "bad_state"}) end
    if not state.players[userId] then return J.encode({ok = false, error = "not_a_player"}) end
    return J.encode({ok = true, view = Coop.view(state, userId)})
end

return H
