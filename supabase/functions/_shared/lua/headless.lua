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
--
-- Eventos para animar (el cliente los reproduce en orden con los mismos efectos del combate local):
--   * cada evento lleva `s`: lo que cambió en el tablero PÚBLICO desde el evento anterior (vida, escudo, maná, carriles,
--     artefactos, contadores de cartas, ronda y turno). Así el cliente ve el estado justo cuando el motor emitió el evento
--     (igual que en el juego normal, donde la pantalla dibuja el estado vivo mientras corre la corrutina);
--   * `wait` son las pausas del motor (E.wait) con el estado en ese momento: el cliente las respeta para el ritmo;
--   * `priv` son cambios de lo privado (mano y mano de póker) y solo los recibe su dueño;
--   * `react_start` / `react_end`: ventana para lanzar instantáneos en el turno del rival (ver endTurn).
-- Compensación del segundo jugador: empieza con 5 cartas en la mano en vez de 4 (la carta extra sale del mazo, en
-- silencio); el primero ataca antes y juega su baza antes, y la ventaja de tempo se paga con una carta.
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

local MAX_EVENTS = 6000      -- tope por acción (por si una cadena de efectos se disparase; cuentan también pausas y cambios privados)
local REACT_SECONDS = 12    -- plazo de la ventana de instantáneos del turno rival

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
local cur          -- partida en curso (para tomar instantáneas del tablero al emitir)
local last         -- última instantánea pública emitida (nil = vacía: la próxima lleva todo)
local lastPriv     -- lo privado ya enviado a cada lado (texto JSON)

-- Instantánea pública de un lado: todo lo que los dos jugadores ven del tablero (sin manos ni mazos).
local function pubSide(s)
    local p = s.poker
    return {hp = s.hp, max = s.max, shield = s.shield, mana = s.mana, cap = s.cap, turns = s.turns,
            hand = #s.hand, deck = #s.deck, disc = #s.discard,
            ph = #p.hand, pdeck = #p.deck, pdisc = #p.discard, pused = p.used and true or false, swaps = p.swapsLeft or 0,
            pbonus = p.bonus or 0, pplayed = p.played or 0, streak = p.streak or 0}
end

local function emptySnap() return {g = {}, p = {lanes = {}}, e = {lanes = {}}} end

-- Lo que cambió en el tablero público desde la última instantánea (nil si nada). Se apunta lo nuevo como «último».
local function snapDiff(f)
    if not f then return nil end
    if not last then last = emptySnap() end
    local d = {}
    for _, k in ipairs({"round", "active"}) do
        if last.g[k] ~= f[k] then
            d.g = d.g or {}
            d.g[k] = f[k]
            last.g[k] = f[k]
        end
    end
    for _, key in ipairs({"p", "e"}) do
        local side, L, sd = f[key], last[key], nil
        for k, v in pairs(pubSide(side)) do
            if L[k] ~= v then sd = sd or {}; sd[k] = v; L[k] = v end
        end
        for l = 1, F.LANES do
            local u = side.lanes[l]
            local cu = u and copy(u) or nil
            local enc = cu and J.encode(cu) or ""
            if L.lanes[l] ~= enc then
                sd = sd or {}
                sd.lanes = sd.lanes or {}
                sd.lanes[tostring(l)] = cu or false
                L.lanes[l] = enc
            end
        end
        local arts = copy(side.artifacts) or {}
        local aenc = J.encode(arts)
        if L.arts ~= aenc then
            sd = sd or {}
            sd.arts = arts
            L.arts = aenc
        end
        if sd then d[key] = sd end
    end
    if next(d) == nil then return nil end
    return d
end

-- Lo privado de un lado (mano, mano de póker y si puede volver atrás): solo lo recibe su dueño.
local function privOf(f, key)
    local s = f[key]
    local p = s.poker
    return {hand = copy(s.hand) or {}, phand = copy(p.hand) or {}, revert = (p.canRevert and p.prevHand) and true or false,
            nmult = p.nextMult}
end

local function flushPriv(f)
    if not f then return end
    for _, key in ipairs({"p", "e"}) do
        local pv = privOf(f, key)
        local enc = J.encode(pv)
        if lastPriv[key] ~= enc then
            lastPriv[key] = enc
            events[#events + 1] = {for_side = key, kind = "priv", data = pv}
        end
    end
end

-- Parte de cero: las instantáneas siguientes se calculan contra el estado que el cliente ya tiene (el de ahora).
local function prime(state)
    last, lastPriv = nil, {}
    cur = state
    -- el motor Lua se comparte con otros modos (coop_headless.lua cambia el entorno de eventos de fight.lua):
    -- cada llamada vuelve a poner el del duelo
    if H._env then F.setEnv(H._env) end
    if state and state.f then
        snapDiff(state.f)
        for _, key in ipairs({"p", "e"}) do lastPriv[key] = J.encode(privOf(state.f, key)) end
    end
end

-- Qué eventos llevan información privada y cómo se ocultan al rival (el resto es público)
local function emitEvent(kind, data)
    if #events >= MAX_EVENTS then return end
    data = copy(data) or {}
    local f = cur and cur.f
    -- la baza que se juega la ven los dos: se añaden sus cartas (el rival no las conocía)
    if kind == "poker_play" and f and data.side and f[data.side] then data.cards = copy(f[data.side].poker.hand) end
    flushPriv(f)
    local s = snapDiff(f)
    if (kind == "draw" or kind == "hand_swap") and data.side and data.inst then
        local hidden = copy(data)
        hidden.inst = nil
        hidden.hidden = true
        events[#events + 1] = {for_side = data.side, kind = kind, data = data, s = s}
        -- (copia propia: una tabla compartida se codificaría como {"$ref":n}, que el cliente no entiende)
        events[#events + 1] = {for_side = other(data.side), kind = kind, data = hidden, s = copy(s)}
    else
        events[#events + 1] = {kind = kind, data = data, s = s}
    end
end

local env = {
    emit = function(kind, data) emitEvent(kind, data) end,
    -- las pausas del motor se guardan: el cliente las respeta para que cada golpe se vea
    wait = function(t)
        if type(t) ~= "number" or t <= 0 or #events >= MAX_EVENTS then return end
        local f = cur and cur.f
        flushPriv(f)
        events[#events + 1] = {kind = "wait", data = {t = t}, s = snapDiff(f)}
    end,
}
F.setEnv(env)
H._env = env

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
    -- compensación del segundo jugador: una carta más en la mano inicial (en silencio)
    F.draw(f, f[other(first)], true)
    return f
end

-- Duelo nuevo de la serie: se crea, se avisa (game_start lleva ya todo el tablero) y empieza el turno del primero.
local function startFight(state, first)
    local f = newFight(state.specs, first)
    state.f = f
    prime(nil)
    cur = state
    emitEvent("game_start", {game = state.series.game, first = first, bonus = "card", second = other(first)})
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

-- Carriles como objeto con claves de texto "1".."4" (false = vacío): el JSON del cliente no lleva huecos ni claves numéricas.
local function lanesMap(s)
    local o = {}
    for l = 1, F.LANES do o[tostring(l)] = s.lanes[l] and copy(s.lanes[l]) or false end
    return o
end

-- Cartas por robar o usadas, en orden de identificador (el orden del mazo es secreto).
local function sortedCards(list)
    local o = copy(list) or {}
    table.sort(o, function(a, b)
        if a.id ~= b.id then return tostring(a.id) < tostring(b.id) end
        return (a.uid or 0) < (b.uid or 0)
    end)
    return o
end

local function sideView(f, key, viewer)
    local s = f[key]
    local mine = key == viewer
    local p = s.poker
    local v = {
        key = key, hp = s.hp, max = s.max, shield = s.shield, mana = s.mana, cap = s.cap, turns = s.turns,
        lanes = lanesMap(s), artifacts = copy(s.artifacts), rule = copy(s.rule), mods = copy(s.mods),
        handCount = #s.hand, deckCount = #s.deck, discardCount = #s.discard,
        poker = {used = p.used, swapsLeft = p.swapsLeft, bonus = p.bonus, played = p.played, streak = p.streak or 0,
                 handCount = #p.hand, deckCount = #p.deck, discardCount = #p.discard,
                 canRevert = mine and p.canRevert and true or false},
    }
    if mine then
        v.hand = copy(s.hand)
        v.deck = sortedCards(s.deck)
        v.discard = copy(s.discard)
        v.poker.hand = copy(p.hand)
        v.poker.nextMult = p.nextMult
        if #p.hand > 0 then v.poker.result = copy(F.pokerResult(f, s)) end
    end
    return v
end

-- ¿De quién se espera una acción? (el activo, o quien puede responder con un instantáneo)
local function awaited(state)
    if state.react then return state.react.side end
    return state.f.active
end

local function view(state, user_id)
    local f = state.f
    local you = sideOf(state, user_id)
    local out = {
        v = H.VERSION, mode = state.mode, you = you, over = state.over or false,
        players = {p = {user_id = state.players.p.user_id, deck = state.specs.p.deck, poker = state.specs.p.poker},
                   e = {user_id = state.players.e.user_id, deck = state.specs.e.deck, poker = state.specs.e.poker}},
        series = copy(state.series), round = f.round, active = f.active, first = f.first, outcome = f.outcome,
        turn = awaited(state), react = state.react and {side = state.react.side, ender = state.react.ender} or nil,
        timeouts = copy(state.timeouts),
        winner_user = state.winner_user, result = copy(state.result),
        sides = {p = sideView(f, "p", you), e = sideView(f, "e", you)},
    }
    -- qué puede hacer ahora el jugador al que le toca (el cliente no tiene que repetir las reglas)
    if you and not state.over and not f.outcome and awaited(state) == you then
        local s = f[you]
        local reacting = state.react ~= nil
        local options = {hand = {}, poker = {}, react = reacting or nil}
        for i, inst in ipairs(s.hand) do
            local cost = F.costOf(f, s, inst)
            local targets = (cost <= s.mana and (not reacting or F.isInstant(inst))) and F.targets(f, s, i) or {}
            options.hand[#options.hand + 1] = {index = i, uid = inst.uid, cost = cost, playable = #targets > 0,
                                               targets = copy(targets)}
        end
        local p = s.poker
        if reacting then
            options.poker = {canPlay = false, canSwap = false, canRevert = false}
        else
            options.poker = {
                canPlay = (not p.used) and #p.hand > 0,
                canSwap = (not p.used) and p.swapsLeft > 0 and #p.hand > 0,
                canRevert = (not p.used) and (p.canRevert and p.prevHand) and true or false,
            }
        end
        out.options = options
    end
    return out
end

-- ---------------------------------------------------------------------------------------------
-- Fin de duelo y de serie
-- ---------------------------------------------------------------------------------------------
local function userOf(state, key) return state.players[key].user_id end

-- Cierra el duelo en curso con ganador `winner` (lado). Devuelve true si toda la serie ha terminado.
-- forfeit = true: el rival se rinde de toda la serie (no solo del duelo en curso).
local function finishGame(state, winner, reason, forfeit)
    local s = state.series
    state.react = nil
    s.wins[winner] = s.wins[winner] + 1
    emitEvent("game_end", {winner = winner, reason = reason, wins = copy(s.wins), game = s.game})
    local need = (s.best_of + 1) // 2
    if forfeit or s.wins[winner] >= need then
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
-- Segunda mitad del fin de turno: atacan las criaturas de `key` y empieza el turno del otro.
local function finishEndTurn(f, key)
    local side, foe = f[key], f[other(key)]
    F.attackPhase(f, side)
    if f.outcome then return end
    if key ~= f.first then f.round = f.round + 1 end
    F.startTurn(f, foe)
end

-- Equivale a F.endTurn pero para cualquiera de los dos lados. Como en el juego normal, antes de que ataquen las
-- criaturas del que termina, el rival puede responder con un instantáneo (ventana de REACT_SECONDS) si tiene alguno
-- que pueda lanzar ahora: state.react = {side = quien responde, ender = quien terminó}.
local function endTurn(state, key)
    local f = state.f
    local side, foe = f[key], f[other(key)]
    local pp = side.poker
    if not pp.used and #pp.hand > 0 then
        -- baza sin usar: el rival gana potencia para la suya
        foe.poker.bonus = foe.poker.bonus + 2
        pp.streak = 0
        emitEvent("idle_baza", {side = key, n = 2})
    end
    if not f.outcome and F.hasInstant(f, foe) then
        state.react = {side = other(key), ender = key}
        emitEvent("react_start", {side = other(key), seconds = REACT_SECONDS})
        return
    end
    finishEndTurn(f, key)
end

-- Cierra la ventana de instantáneos y sigue con el ataque del que terminó el turno.
local function endReact(state)
    local r = state.react
    if not r then return end
    state.react = nil
    emitEvent("react_end", {side = r.side})
    finishEndTurn(state.f, r.ender)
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
        finishGame(state, other(key), "surrender", true)    -- rendirse concede toda la serie
        return true
    end
    -- ventana de instantáneos del turno rival: solo responde quien puede, con un instantáneo o pasando
    if state.react then
        if state.react.side ~= key then return false, "not_your_turn" end
        if f.outcome then return false, "game_over" end
        if t == "react_pass" then
            endReact(state)
            checkOutcome(state)
            return true
        elseif t == "play" then
            if not isInt(a.index, 1, #side.hand) then return false, "invalid_card" end
            local inst = side.hand[a.index]
            if a.uid ~= nil and a.uid ~= inst.uid then return false, "stale_action" end
            if not F.isInstant(inst) then return false, "react_instants_only" end
            local ok, why = F.play(f, side, a.index, cleanTarget(a.target))
            if not ok then return false, "illegal:" .. tostring(why) end
            checkOutcome(state)
            -- si ya no le queda ningún instantáneo, la ventana se cierra sola
            if state.react and not f.outcome and not F.hasInstant(f, side) then
                endReact(state)
                checkOutcome(state)
            end
            return true
        end
        return false, "react_only"
    end
    if t == "react_pass" then return false, "not_reacting" end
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
        endTurn(state, key)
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
        out.turn_side = awaited(state)
        out.turn_user = userOf(state, awaited(state))
        out.react = state.react and true or false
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
    prime(nil)
    cur = state
    local ok, err = pcall(function()
        emitEvent("match_start", {first = first, best_of = state.series.best_of,
                                  ranked = (input.rules and input.rules.ranked) or nil})
        startFight(state, first)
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
    prime(state)
    local before_turn, before_game = awaited(state), state.series.game
    local ok, res, err = pcall(applyAction, state, key, action)
    if not ok then return J.encode({ok = false, error = "internal", message = tostring(res)}) end
    if not res then return J.encode({ok = false, error = err}) end
    state.timeouts[key] = 0
    local out = pack(state, {ok = true})
    out.new_turn = (not state.over) and (awaited(state) ~= before_turn or state.series.game ~= before_game) or false
    out.view = view(state, userId)
    return J.encode(out)
end

-- timeout(state): el plazo del turno acabó. El jugador activo pierde el turno; tras 3 seguidos pierde el duelo.
-- Si lo que vence es la ventana de instantáneos del rival, simplemente se cierra (sin penalización).
function H.timeout(stateJson)
    events = {}
    local okd, state = pcall(J.decode, stateJson)
    if not okd or type(state) ~= "table" or not state.f then return J.encode({ok = false, error = "bad_state"}) end
    if state.over then return J.encode({ok = false, error = "match_over"}) end
    prime(state)
    local f = state.f
    local key = f.active
    local ok, err = pcall(function()
        if state.react then
            endReact(state)
            checkOutcome(state)
            return
        end
        state.timeouts[key] = (state.timeouts[key] or 0) + 1
        emitEvent("timeout", {side = key, count = state.timeouts[key]})
        if state.timeouts[key] >= 3 then
            finishGame(state, other(key), "timeout")
        else
            endTurn(state, key)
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
