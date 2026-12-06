-- Vesperal Online · adaptador sin pantalla del modo «todos contra todos» (FFA).
--
-- Ejecuta en el servidor (wasmoon, Lua 5.4; también vale Lua 5.3) las reglas de game/logic/ffa.lua, que a su vez
-- ejecuta game/logic/fight.lua tal cual. Va en su propio motor de Lua (ffa_lua.ts), separado del de los duelos, porque
-- los dos cambian el entorno global de fight.lua.
--
-- Todas las funciones públicas reciben y devuelven TEXTO JSON (el estado entero es un único valor JSON):
--   H.new_match(input)            -> {ok, state, events, turn_user, new_turn, ...}   input = {specs=[{user_id, seat, deck, poker, mazo, hp}], rules}
--   H.act(state, user_id, action) -> {ok, error?, state, events, view, finished, winners, losers, ...}
--   H.timeout(state)              -> igual que act (el jugador activo pasa; a las 3 seguidas queda eliminado)
--   H.view(state, user_id)        -> vista del estado para ese jugador (sin manos ni mazos de los demás)
--
-- Los jugadores se numeran 1..n (orden de asiento). Acciones (action.foe = id de usuario del rival, opcional):
--   {type="play", index, uid?, target?, foe?}  {type="poker_swap", idx, foe?}  {type="poker_play", foe?}
--   {type="poker_revert", foe?}  {type="focus", foe}  {type="end_turn", foe?}  {type="surrender"}
local J = require("json")
if rawget(_G, "love") == nil then
    love = {math = {random = function(...) return math.random(...) end},
            timer = {getTime = function() return os.time() end}}
end
local FFA = require("logic.ffa")

local H = {}
H.VERSION = 1

function H.seed(a)
    math.randomseed(math.tointeger(a) or 12345)
    for _ = 1, 8 do math.random() end
end

-- eventos con el id de usuario al que van dirigidos (nil = todos)
local function eventsOut(S, evs)
    local out = {}
    for _, e in ipairs(evs or {}) do
        out[#out + 1] = {for_user = e.to and S.players[e.to] and S.players[e.to].user_id or nil, kind = e.kind, data = e.data}
    end
    return out
end

local function pack(S, evs, extra)
    local out = extra or {}
    out.state = S
    out.events = eventsOut(S, evs)
    out.finished = S.over or false
    if S.over then
        out.winners, out.losers = {}, {}
        for k, r in ipairs(S.ranking) do
            if k == 1 then out.winners[1] = r.user_id else out.losers[#out.losers + 1] = r.user_id end
        end
        out.result = FFA.copy(S.result)
        out.reason = S.result.reason
    else
        out.turn_user = S.players[S.active].user_id
    end
    return out
end

local function decodeState(stateJson)
    local ok, S = pcall(J.decode, stateJson)
    if not ok or type(S) ~= "table" or not S.sides or not S.players then return nil end
    return S
end

function H.new_match(inputJson)
    local ok, input = pcall(J.decode, inputJson)
    if not ok or type(input) ~= "table" then return J.encode({ok = false, error = "bad_input"}) end
    if input.seed then H.seed(input.seed) end
    local specs = input.specs or {}
    if #specs < 3 or #specs > 8 then return J.encode({ok = false, error = "need_3_to_8_players"}) end
    table.sort(specs, function(a, b) return (a.seat or 0) < (b.seat or 0) end)
    local okn, S, evs = pcall(FFA.new, specs, input.rules or {})
    if not okn then return J.encode({ok = false, error = "init_failed", message = tostring(S)}) end
    local res = pack(S, evs, {ok = true, new_turn = true})
    return J.encode(res)
end

function H.act(stateJson, userId, actionJson)
    local S = decodeState(stateJson)
    if not S then return J.encode({ok = false, error = "bad_state"}) end
    local okj, action = pcall(J.decode, actionJson)
    if not okj or type(action) ~= "table" or type(action.type) ~= "string" then return J.encode({ok = false, error = "invalid_action"}) end
    local ok, err, evs, newTurn, msg = FFA.act(S, userId, action)
    if not ok then return J.encode({ok = false, error = err or "invalid_action", message = msg}) end
    local out = pack(S, evs, {ok = true, new_turn = newTurn and true or false})
    out.view = FFA.copy(FFA.view(S, userId))     -- árbol limpio: sin tablas compartidas (el JSON las marcaría con $ref)
    return J.encode(out)
end

function H.timeout(stateJson)
    local S = decodeState(stateJson)
    if not S then return J.encode({ok = false, error = "bad_state"}) end
    if S.over then return J.encode({ok = false, error = "match_over"}) end
    local ok, err, evs, newTurn, msg = FFA.timeout(S)
    if not ok then return J.encode({ok = false, error = err or "internal", message = msg}) end
    return J.encode(pack(S, evs, {ok = true, new_turn = true}))
end

function H.view(stateJson, userId)
    local S = decodeState(stateJson)
    if not S then return J.encode({ok = false, error = "bad_state"}) end
    return J.encode({ok = true, view = FFA.copy(FFA.view(S, userId))})
end

-- segundos del turno actual (lo usa el servidor para calcular el plazo)
function H.turn_seconds(stateJson)
    local S = decodeState(stateJson)
    if not S then return J.encode({ok = false, error = "bad_state"}) end
    return J.encode({ok = true, seconds = FFA.turnSeconds(S)})
end

return H
