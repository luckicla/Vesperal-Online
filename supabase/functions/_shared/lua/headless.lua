-- Vesperal Online · adaptador sin pantalla del combate.
--
-- Ejecuta en el servidor (wasmoon, Lua 5.4; también vale Lua 5.3) las MISMAS reglas del juego (game/logic/fight.lua y
-- game/data/*.lua, copiados por scripts/sync-lua.sh) para un duelo entre dos jugadores humanos:
--   * sustituye love.* por lo mínimo (el azar sale de math.random, sembrado por el servidor);
--   * E.emit acumula los eventos (para que el cliente los anime) y E.wait no espera;
--   * pone el turno de cada jugador (F.endTurn del juego es «jugador contra IA»).
--
-- Todas las funciones públicas reciben y devuelven TEXTO JSON (el estado entero es un único valor JSON):
--   H.new_match(input)            -> {state, events, ...}            input = {specs=[{user_id, seat, deck, poker, mazo, hp}], rules, seed}
--   H.act(state, user_id, action) -> {ok, error?, state, events, view, ...}
--   H.timeout(state)              -> igual que act (el jugador activo pierde el turno; a las 3 seguidas, pierde)
--   H.view(state, user_id)        -> vista del estado para ese jugador (sin la mano del rival)
--
-- Los lados son "p" (el jugador que empezó el primer duelo de la serie) y "e". Los jugadores no cambian de lado en
-- una serie al mejor de 3 o 5; solo se alterna quién empieza cada duelo.
local J = require("json")
local C = require("data.cards")
local P = require("data.poker")
local K = require("data.content")
local F = require("logic.fight")

-- love.* mínimo (fight.lua solo mira love.math.random; sin love usa math.random)
if rawget(_G, "love") == nil then
    love = {math = {random = function(...) return math.random(...) end},
            timer = {getTime = function() return os.time() end}}
end
F.headless = true

local H = {}
H.VERSION = 1

local MAX_EVENTS = 2000      -- tope por acción (por si una cadena de efectos se disparase)

-- ---------------------------------------------------------------------------------------------
-- Utilidades
-- ---------------------------------------------------------------------------------------------
local function copy(v, depth)
    if type(v) ~= "table" then
        if type(v) == "function" or type(v) == "userdata" or type(v) == "thread" then return nil end
        return v
    end
    depth = depth or 0
    if depth > 8 then return nil end
    local o = {}
    for k, x in pairs(v) do
        if not (type(k) == "string" and k:sub(1, 1) == "_") then o[k] = copy(x, depth + 1) end
    end
    return o
end

local function other(key) return key == "p" and "e" or "p" end

-- ---------------------------------------------------------------------------------------------
-- Eventos
-- ---------------------------------------------------------------------------------------------
local events

-- Qué eventos llevan información privada y cómo se ocultan al rival (el resto es público)
local function emitEvent(kind, data)
    if #events >= MAX_EVENTS then return end
    data = copy(data) or {}
    if (kind == "draw" or kind == "hand_swap") and data.side and data.inst then
        local hidden = copy(data)
        hidden.inst = nil
        hidden.hidden = true
        events[#events + 1] = {for_side = data.side, kind = kind, data = data}
        events[#events + 1] = {for_side = other(data.side), kind = kind, data = hidden}
    else
        events[#events + 1] = {kind = kind, data = data}
    end
end

local env = {
    emit = function(kind, data) emitEvent(kind, data) end,
    wait = function() end,
}
F.setEnv(env)

-- ---------------------------------------------------------------------------------------------
-- Crear el duelo
-- ---------------------------------------------------------------------------------------------
local PVP_ENEMY = {id = "pvp", act = 1, kind = "duel", name = "pvp", hp = 1, deck = {}, rule = {}}

-- Lado de un jugador: se construye con F.new (mazo, póker, ventaja de la baraja de la mesa) y se toma su lado "p".
local function buildSide(spec)
    local deckId = K.deckById[spec.deck] and spec.deck or "starter"
    local hero = K.deckById[deckId]
    local cards = {}
    for _, id in ipairs(spec.mazo or {}) do
        if C.byId[id] and not C.byId[id].token then cards[#cards + 1] = {id = id, up = false} end
    end
    if #cards == 0 then error("mazo vacío") end
    local pdeck = P.deckById[spec.poker or "clasica"] or P.deckById.clasica
    local poker = pdeck.build()
    if hero.suit then
        for _, r in ipairs({8, 10, 12, 14}) do poker[#poker + 1] = {r = r, s = hero.suit} end
    end
    for i, c in ipairs(poker) do c.pid = i end
    local hp = spec.hp or hero.hp
    local run = {deck = deckId, pokerDeck = pdeck.id, cards = cards, hp = hp, max = hp, relics = {}, poker = poker, mode = "pvp"}
    local f = F.new(run, PVP_ENEMY, "Normal", nil)
    return f.p
end

-- Duelo nuevo entre los lados "p" y "e". first = quién empieza.
local function newFight(specs, first)
    local fp = buildSide(specs.p)
    local fe = buildSide(specs.e)
    -- F.new deja un solo lado jugable por duelo: se monta un duelo con los dos
    local f = {uid = 0, round = 1, active = first, enemyId = "pvp", outcome = nil, first = first}
    fp.key = "p"
    fe.key = "e"
    -- los identificadores de carta no deben coincidir entre los dos lados
    local maxp = 0
    local function scan(side)
        for _, list in ipairs({side.deck, side.hand, side.discard}) do
            for _, inst in ipairs(list) do if inst.uid and inst.uid > maxp then maxp = inst.uid end end
        end
    end
    scan(fp)
    local shift = maxp + 100
    for _, list in ipairs({fe.deck, fe.hand, fe.discard}) do
        for _, inst in ipairs(list) do if inst.uid then inst.uid = inst.uid + shift end end
    end
    f.uid = shift * 2 + 1000
    f.p, f.e = fp, fe
    f.difficulty = "Normal"
    return f
end

local function startFight(state, first)
    local f = newFight(state.specs, first)
    state.f = f
    F.startTurn(f, f[first])
end

-- ---------------------------------------------------------------------------------------------
-- Vista para un jugador (sin la mano ni el mazo del rival)
-- ---------------------------------------------------------------------------------------------
local function sideOf(state, user_id)
    if state.players.p.user_id == user_id then return "p" end
    if state.players.e.user_id == user_id then return "e" end
    return nil
end

local function sideView(f, key, viewer)
    local s = f[key]
    local mine = key == viewer
    local p = s.poker
    local v = {
        key = key, hp = s.hp, max = s.max, shield = s.shield, mana = s.mana, cap = s.cap, turns = s.turns,
        lanes = copy(s.lanes), artifacts = copy(s.artifacts), rule = copy(s.rule), mods = copy(s.mods),
        handCount = #s.hand, deckCount = #s.deck, discardCount = #s.discard,
        poker = {used = p.used, swapsLeft = p.swapsLeft, bonus = p.bonus, played = p.played, streak = p.streak or 0,
                 handCount = #p.hand, deckCount = #p.deck, discardCount = #p.discard,
                 canRevert = mine and p.canRevert and true or false},
    }
    if mine then
        v.hand = copy(s.hand)
        v.poker.hand = copy(p.hand)
        if #p.hand > 0 then v.poker.result = copy(F.pokerResult(f, s)) end
    end
    return v
end

local function view(state, user_id)
    local f = state.f
    local you = sideOf(state, user_id)
    local out = {
        v = H.VERSION, mode = state.mode, you = you, over = state.over or false,
        players = {p = {user_id = state.players.p.user_id}, e = {user_id = state.players.e.user_id}},
        series = copy(state.series), round = f.round, active = f.active, first = f.first, outcome = f.outcome,
        timeouts = copy(state.timeouts),
        winner_user = state.winner_user, result = copy(state.result),
        sides = {p = sideView(f, "p", you), e = sideView(f, "e", you)},
    }
    -- qué puede hacer ahora el jugador activo (el cliente no tiene que repetir las reglas)
    if you and not state.over and not f.outcome and f.active == you then
        local s = f[you]
        local options = {hand = {}, poker = {}}
        for i, inst in ipairs(s.hand) do
            local cost = F.costOf(f, s, inst)
            local targets = (cost <= s.mana) and F.targets(f, s, i) or {}
            options.hand[#options.hand + 1] = {index = i, uid = inst.uid, cost = cost, playable = #targets > 0,
                                               targets = copy(targets)}
        end
        local p = s.poker
        options.poker = {
            canPlay = (not p.used) and #p.hand > 0,
            canSwap = (not p.used) and p.swapsLeft > 0 and #p.hand > 0,
            canRevert = (not p.used) and (p.canRevert and p.prevHand) and true or false,
        }
        out.options = options
    end
    return out
end

-- ---------------------------------------------------------------------------------------------
-- Fin de duelo y de serie
-- ---------------------------------------------------------------------------------------------
local function userOf(state, key) return state.players[key].user_id end

-- Cierra el duelo en curso con ganador `winner` (lado). Devuelve true si toda la serie ha terminado.
local function finishGame(state, winner, reason)
    local s = state.series
    s.wins[winner] = s.wins[winner] + 1
    emitEvent("game_end", {winner = winner, reason = reason, wins = copy(s.wins), game = s.game})
    local need = (s.best_of + 1) // 2
    if s.wins[winner] >= need then
        state.over = true
        state.winner_user = userOf(state, winner)
        state.loser_user = userOf(state, other(winner))
        state.result = {winner = winner, reason = reason, wins = copy(s.wins), games = s.game}
        emitEvent("match_end", {winner = winner, reason = reason, wins = copy(s.wins)})
        return true
    end
    -- siguiente duelo de la serie: empieza el otro
    s.game = s.game + 1
    local first = other(state.f.first)
    startFight(state, first)
    emitEvent("game_start", {game = s.game, first = first})
    return false
end

-- Si el duelo ya tiene resultado (por una carta, un ataque o la fatiga), lo cierra.
local function checkOutcome(state, reason)
    local f = state.f
    if state.over or not f.outcome then return end
    finishGame(state, f.outcome == "win" and "p" or "e", reason or "normal")
end

-- ---------------------------------------------------------------------------------------------
-- Turnos de dos jugadores
-- ---------------------------------------------------------------------------------------------
-- Equivale a F.endTurn pero para cualquiera de los dos lados: sus criaturas atacan y empieza el otro.
local function endTurn(f, key)
    local side, foe = f[key], f[other(key)]
    local pp = side.poker
    if not pp.used and #pp.hand > 0 then
        -- baza sin usar: el rival gana potencia para la suya
        foe.poker.bonus = foe.poker.bonus + 2
        pp.streak = 0
        emitEvent("idle_baza", {side = key, n = 2})
    end
    F.attackPhase(f, side)
    if f.outcome then return end
    if key ~= f.first then f.round = f.round + 1 end
    F.startTurn(f, foe)
end

-- ---------------------------------------------------------------------------------------------
-- Acciones
-- ---------------------------------------------------------------------------------------------
local function isInt(n, lo, hi) return type(n) == "number" and n % 1 == 0 and n >= lo and n <= hi end

local function cleanTarget(t)
    if type(t) ~= "table" then return nil end
    local o = {}
    if t.none == true then o.none = true end
    if t.hero == "p" or t.hero == "e" then o.hero = t.hero end
    if t.side == "p" or t.side == "e" then o.side = t.side end
    if isInt(t.lane, 1, F.LANES) then o.lane = t.lane end
    if type(t.handUid) == "number" then o.handUid = t.handUid end
    if next(o) == nil then return nil end
    return o
end

-- Aplica una acción del lado `key`. Devuelve true o false, "código_de_error".
local function applyAction(state, key, a)
    local f = state.f
    local side = f[key]
    local t = a.type
    if t == "surrender" then
        finishGame(state, other(key), "surrender")
        return true
    end
    if f.active ~= key then return false, "not_your_turn" end
    if f.outcome then return false, "game_over" end
    if t == "play" then
        if not isInt(a.index, 1, #side.hand) then return false, "invalid_card" end
        local inst = side.hand[a.index]
        if a.uid ~= nil and a.uid ~= inst.uid then return false, "stale_action" end
        local ok, why = F.play(f, side, a.index, cleanTarget(a.target))
        if not ok then return false, "illegal:" .. tostring(why) end
        checkOutcome(state)
        return true
    elseif t == "poker_swap" then
        local idx, seen = {}, {}
        if type(a.idx) ~= "table" then return false, "invalid_action" end
        for _, i in ipairs(a.idx) do
            if not isInt(i, 1, #side.poker.hand) or seen[i] then return false, "invalid_action" end
            seen[i] = true
            idx[#idx + 1] = i
        end
        local ok, why = F.pokerSwap(f, side, idx)
        if not ok then return false, "illegal:" .. tostring(why) end
        return true
    elseif t == "poker_play" then
        local ok, why = F.pokerPlay(f, side)
        if not ok then return false, "illegal:" .. tostring(why) end
        checkOutcome(state)
        return true
    elseif t == "poker_revert" then
        local ok, why = F.pokerRevert(f, side)
        if not ok then return false, "illegal:" .. tostring(why) end
        return true
    elseif t == "end_turn" then
        endTurn(f, key)
        checkOutcome(state)
        return true
    end
    return false, "unknown_action"
end

local function pack(state, extra)
    local out = extra or {}
    out.state = state
    out.events = events
    out.finished = state.over or false
    if state.over then
        out.winner_user = state.winner_user
        out.loser_user = state.loser_user
        out.result = copy(state.result)
    else
        out.turn_side = state.f.active
        out.turn_user = userOf(state, state.f.active)
    end
    out.game = state.series.game
    return out
end

-- ---------------------------------------------------------------------------------------------
-- API pública (texto JSON)
-- ---------------------------------------------------------------------------------------------
function H.seed(a)
    math.randomseed(math.tointeger(a) or 12345)
    -- el primer números de math.random en algunas implementaciones se parecen mucho entre semillas cercanas
    for _ = 1, 8 do math.random() end
end

function H.new_match(inputJson)
    local input = J.decode(inputJson)
    if input.seed then H.seed(input.seed) end
    events = {}
    local specs = input.specs or {}
    if #specs ~= 2 then return J.encode({ok = false, error = "need_two_players"}) end
    -- el lado "p" es el primero de los dos; quién empieza el primer duelo es al azar
    local state = {
        v = H.VERSION, mode = "duel", rules = input.rules or {},
        players = {p = {user_id = specs[1].user_id, seat = specs[1].seat}, e = {user_id = specs[2].user_id, seat = specs[2].seat}},
        specs = {p = specs[1], e = specs[2]},
        series = {best_of = (input.rules and input.rules.best_of) or 1, wins = {p = 0, e = 0}, game = 1},
        timeouts = {p = 0, e = 0},
        over = false,
    }
    if state.series.best_of ~= 1 and state.series.best_of ~= 3 and state.series.best_of ~= 5 then state.series.best_of = 1 end
    local first = (math.random(2) == 1) and "p" or "e"
    local ok, err = pcall(function()
        emitEvent("match_start", {first = first, best_of = state.series.best_of})
        startFight(state, first)
        emitEvent("game_start", {game = 1, first = first})
    end)
    if not ok then return J.encode({ok = false, error = "init_failed", message = tostring(err)}) end
    local res = pack(state, {ok = true, new_turn = true})
    res.view = {p = view(state, state.players.p.user_id), e = view(state, state.players.e.user_id)}
    return J.encode(res)
end

-- act(state, user_id, action): aplica la acción del jugador y devuelve el estado nuevo.
function H.act(stateJson, userId, actionJson)
    events = {}
    local okd, state = pcall(J.decode, stateJson)
    if not okd or type(state) ~= "table" or not state.f then return J.encode({ok = false, error = "bad_state"}) end
    local key = sideOf(state, userId)
    if not key then return J.encode({ok = false, error = "not_a_player"}) end
    if state.over then return J.encode({ok = false, error = "match_over"}) end
    local okj, action = pcall(J.decode, actionJson)
    if not okj or type(action) ~= "table" or type(action.type) ~= "string" then return J.encode({ok = false, error = "invalid_action"}) end
    local before_active, before_game = state.f.active, state.series.game
    local ok, res, err = pcall(applyAction, state, key, action)
    if not ok then return J.encode({ok = false, error = "internal", message = tostring(res)}) end
    if not res then return J.encode({ok = false, error = err}) end
    state.timeouts[key] = 0
    local out = pack(state, {ok = true})
    out.new_turn = (not state.over) and (state.f.active ~= before_active or state.series.game ~= before_game) or false
    out.view = view(state, userId)
    return J.encode(out)
end

-- timeout(state): el plazo del turno acabó. El jugador activo pierde el turno; tras 3 seguidos pierde el duelo.
function H.timeout(stateJson)
    events = {}
    local okd, state = pcall(J.decode, stateJson)
    if not okd or type(state) ~= "table" or not state.f then return J.encode({ok = false, error = "bad_state"}) end
    if state.over then return J.encode({ok = false, error = "match_over"}) end
    local f = state.f
    local key = f.active
    local before_game = state.series.game
    state.timeouts[key] = (state.timeouts[key] or 0) + 1
    emitEvent("timeout", {side = key, count = state.timeouts[key]})
    local ok, err = pcall(function()
        if state.timeouts[key] >= 3 then
            finishGame(state, other(key), "timeout")
        else
            endTurn(f, key)
            checkOutcome(state)
        end
    end)
    if not ok then return J.encode({ok = false, error = "internal", message = tostring(err)}) end
    local out = pack(state, {ok = true})
    out.new_turn = not state.over
    out.view = {p = view(state, state.players.p.user_id), e = view(state, state.players.e.user_id)}
    return J.encode(out)
end

function H.view(stateJson, userId)
    local ok, state = pcall(J.decode, stateJson)
    if not ok or type(state) ~= "table" or not state.f then return J.encode({ok = false, error = "bad_state"}) end
    if not sideOf(state, userId) then return J.encode({ok = false, error = "not_a_player"}) end
    return J.encode({ok = true, view = view(state, userId)})
end

return H
