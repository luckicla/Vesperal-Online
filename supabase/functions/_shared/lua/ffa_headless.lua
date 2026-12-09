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
local K = require("data.content")
local P = require("data.poker")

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

-- Bots de relleno de la partida rápida (0048): spec {bot = true, level, deck = "auto", poker = "auto", mazo = {}}. Se completa
-- con una baraja según el nivel (1: Mesa lunar; 2: las cuatro básicas; 3: también Velo del eclipse), como headless.lua.
local BOT_DECKS = {{"starter"}, {"starter", "ember", "tide", "thorn"}, {"starter", "ember", "tide", "thorn", "eclipse"}}
local function botSpec(sp)
    local lvl = math.tointeger(tonumber(sp.level) or 2) or 2
    if lvl < 1 then lvl = 1 elseif lvl > 3 then lvl = 3 end
    sp.level = lvl
    if not K.deckById[sp.deck] then
        local pool = {}
        for _, id in ipairs(BOT_DECKS[lvl]) do if K.deckById[id] and K.deckById[id].cards then pool[#pool + 1] = id end end
        sp.deck = pool[math.random(math.max(1, #pool))] or "starter"
    end
    if not P.deckById[sp.poker] then sp.poker = "clasica" end
    if type(sp.mazo) ~= "table" or #sp.mazo == 0 then
        sp.mazo = {}
        for _, id in ipairs(K.deckById[sp.deck].cards or {}) do sp.mazo[#sp.mazo + 1] = id end
    end
    return sp
end
H.botSpec = botSpec

function H.new_match(inputJson)
    local ok, input = pcall(J.decode, inputJson)
    if not ok or type(input) ~= "table" then return J.encode({ok = false, error = "bad_input"}) end
    if input.seed then H.seed(input.seed) end
    local specs = input.specs or {}
    if #specs < 3 or #specs > 8 then return J.encode({ok = false, error = "need_3_to_8_players"}) end
    table.sort(specs, function(a, b) return (a.seat or 0) < (b.seat or 0) end)
    for _, sp in ipairs(specs) do
        if type(sp) == "table" and sp.bot then botSpec(sp) end
    end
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

-- Una acción del bot `userId` (partida rápida, 0048). Misma estrategia que el jugador de pruebas scripts/ffa-bots.lua: rival
-- débil o al azar, baza de póker casi siempre, la carta más cara jugable al enemigo y fin de turno. Como mucho BOT_MAX_ACTIONS
-- por turno (la memoria viaja en S.botmem). Responde igual que act, más `bot_action`.
local BOT_MAX_ACTIONS = 14
local function botPickFoe(S, a)
    local best, bi
    for i = 1, S.n do
        if i ~= a and S.players[i].alive then
            local score = -S.sides[i].hp + math.random() * 3
            if not best or score > best then best, bi = score, i end
        end
    end
    return bi
end

local function botChoose(S, a)
    local uid = S.players[a].user_id
    local foe = botPickFoe(S, a)
    if not foe then return {type = "end_turn"} end
    local foeId = foe          -- (número de jugador: la vista lo usa en by_foe)
    local key = tostring(S.round or 0) .. ":" .. tostring(a)
    local mem = S.botmem
    if type(mem) ~= "table" or mem.k ~= key then mem = {k = key, n = 0, swaps = 0}; S.botmem = mem end
    mem.n = mem.n + 1
    if mem.n > BOT_MAX_ACTIONS then return {type = "end_turn", foe = foeId} end
    local v = FFA.view(S, uid)
    local o = v and v.options
    if not o then return {type = "end_turn", foe = foeId} end
    if o.poker and o.poker.canSwap and mem.swaps < 1 and math.random() < .3 then
        mem.swaps = mem.swaps + 1
        return {type = "poker_swap", idx = {1, 3}, foe = foeId}
    end
    if o.poker and o.poker.canPlay and not S.sides[a].poker.used and math.random() < .9 then
        return {type = "poker_play", foe = foeId}
    end
    local plays = {}
    for _, h in ipairs(o.hand or {}) do
        if h.playable then
            local list = h.targets or {}
            for _, e in ipairs(h.by_foe or {}) do if e.foe == foeId then list = e.targets or {} end end
            if #list > 0 then plays[#plays + 1] = {h = h, list = list} end
        end
    end
    table.sort(plays, function(x, y) return (x.h.cost or 0) > (y.h.cost or 0) end)
    if #plays > 0 and math.random() < .95 then
        local p = plays[1]
        local t = p.list[math.random(#p.list)]
        for _, tt in ipairs(p.list) do if tt.hero == "e" then t = tt end end
        return {type = "play", index = p.h.index, uid = p.h.uid, target = (not t.none) and t or nil, foe = foeId}
    end
    return {type = "end_turn", foe = foeId}
end

function H.bot_act(stateJson, userId)
    local S = decodeState(stateJson)
    if not S then return J.encode({ok = false, error = "bad_state"}) end
    if S.over then return J.encode({ok = false, error = "match_over"}) end
    local a
    for i, p in ipairs(S.players) do if p.user_id == userId then a = i end end
    if not a then return J.encode({ok = false, error = "not_a_player"}) end
    if S.active ~= a then return J.encode({ok = false, error = "not_your_turn"}) end
    local okc, action = pcall(botChoose, S, a)
    if not okc or type(action) ~= "table" then action = {type = "end_turn"} end
    local base = J.encode(S)
    local out = J.decode(H.act(base, userId, J.encode(action)))
    if not out.ok then
        action = {type = "end_turn", foe = action.foe}
        out = J.decode(H.act(base, userId, J.encode(action)))
    end
    out.bot_action = action
    return J.encode(out)
end

-- segundos del turno actual (lo usa el servidor para calcular el plazo)
function H.turn_seconds(stateJson)
    local S = decodeState(stateJson)
    if not S then return J.encode({ok = false, error = "bad_state"}) end
    return J.encode({ok = true, seconds = FFA.turnSeconds(S)})
end

return H
