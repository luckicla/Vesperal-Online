-- Modo cooperativo (2 a 4 jugadores): una expedición conjunta con las reglas de siempre.
--
-- Esto es lógica pura (sin pantalla): la ejecuta el servidor (supabase/functions/_shared/lua/coop_headless.lua)
-- con las MISMAS reglas del juego (logic/fight.lua, logic/run.lua, data/*.lua) y las pruebas locales.
--
-- DISEÑO
--  * Mapa: uno solo por acto (R.genMap). Entre lugares, TODOS votan a dónde ir (gana la mayoría; el empate se
--    sortea; quien no vota en el plazo se abstiene).
--  * Cada jugador conserva SU mazo, SU vida, SUS fichas y SUS reliquias durante toda la expedición.
--  * Combate: un enemigo común con UNA VIDA COMÚN. Cada jugador tiene su mesa (4 carriles) frente a una línea
--    del enemigo (4 carriles y, en los jefes, una segunda línea de Refuerzos detrás). Todos juegan su turno a la
--    vez; cuando todos terminan (o vence el plazo) atacan vuestras criaturas y luego el enemigo en cada mesa.
--    Cada mesa es un duelo de fight.lua; la vida del enemigo se comparte entre todas las mesas.
--  * Ayuda: pasar 1 carta por turno a un compañero; cartas en pareja (si dos jugadores juegan el mismo palo en
--    el mismo turno, los dos reciben un efecto de ese palo).
--  * Jefes: más vida, más maná, doble línea y fases (data/coop.lua).
--  * Caída: quien llega a 0 de vida queda fuera del combate; el enemigo se enfurece y sigue contra el resto.
--    Si el enemigo cae, los caídos se levantan con un tercio de vida. Si caen todos, la expedición acaba.
--  * Ausencias: tras dos plazos sin actuar un jugador pasa a piloto automático (sigue en la partida; al
--    volver a actuar lo recupera). Si todos se ausentan, la expedición se abandona.
--  * Botín: cada uno elige 1 de 3 cartas; las reliquias se eligen por turnos (empieza quien menos daño hizo).
local rawget_ = rawget
if rawget_(_G, "love") == nil then
    love = {math = {random = function(...) return math.random(...) end},
            timer = {getTime = function() return os.time() end}}
end
local C = require("data.cards")
local P = require("data.poker")
local K = require("data.content")
local D = require("data.coop")
local F = require("logic.fight")
local R = require("logic.run")

local Coop = {}
Coop.VERSION = 1
F.headless = true

-- Segundos de cada fase (el servidor los usa como plazo; en el combate manda rules.turn_seconds).
Coop.SECONDS = {map = 45, loot = 60, relic = 30, rest = 45, shop = 90, event = 60, fight = 90}
local MAX_EVENTS = 3500
local AWAY_AFTER = 2          -- plazos seguidos sin actuar para pasar a piloto automático

-- ---------------------------------------------------------------------------------------------
-- Utilidades
-- ---------------------------------------------------------------------------------------------
local function copy(v, depth)
    if type(v) ~= "table" then
        if type(v) == "function" or type(v) == "userdata" or type(v) == "thread" then return nil end
        return v
    end
    depth = depth or 0
    if depth > 9 then return nil end
    local o = {}
    for k, x in pairs(v) do
        if not (type(k) == "string" and k:sub(1, 1) == "_") then o[k] = copy(x, depth + 1) end
    end
    return o
end
Coop.copy = copy

local function isInt(n, lo, hi) return type(n) == "number" and n % 1 == 0 and n >= lo and n <= hi end
local function rnd(...) return math.random(...) end
local function shuffle(t)
    for i = #t, 2, -1 do
        local j = rnd(i)
        t[i], t[j] = t[j], t[i]
    end
    return t
end
local function pickOf(t) return t[rnd(#t)] end

-- «Todo lo conocido»: en el cooperativo las recompensas salen de todo el catálogo base (sin colecciones especiales).
local PROFILE
local function profile()
    if not PROFILE then
        PROFILE = {collection = {}}
        for _, c in ipairs(C.list) do
            if not c.set and not c.token then PROFILE.collection[c.id] = 1 end
        end
    end
    return PROFILE
end

-- ---------------------------------------------------------------------------------------------
-- Eventos (todos públicos: en el cooperativo se ve la mesa de los compañeros)
-- ---------------------------------------------------------------------------------------------
local events, curUid, turnReset

local function emit(kind, data, uid)
    if #events >= MAX_EVENTS then return end
    local ev = {kind = kind, data = copy(data) or {}}
    local t = uid or curUid
    if t then ev.data.tbl = t end       -- de qué mesa (jugador) es el evento
    events[#events + 1] = ev
end

local env = {
    emit = function(kind, d)
        -- la mano del enemigo no se enseña
        if (kind == "draw" or kind == "hand_swap") and type(d) == "table" and d.side == "e" and d.inst then
            d = copy(d); d.inst = nil; d.hidden = true
        end
        emit(kind, d)
    end,
    wait = function() end,
}

local function setup()
    events = {}
    curUid = nil
    turnReset = false
    F.setEnv(env)
    F.headless = true
end

-- ---------------------------------------------------------------------------------------------
-- Jugadores
-- ---------------------------------------------------------------------------------------------
local function newRun(spec, rules)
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
    return {deck = deckId, pokerDeck = pdeck.id, nextPid = #poker + 1, difficulty = rules.difficulty or "Normal",
            cards = cards, hp = hp, max = hp, fichas = 40, relics = {}, poker = poker, act = 1,
            stats = {duels = 0, elites = 0, bosses = 0, found = {}, floors = 0}, tutorial = false}
end

local function player(state, uid) return state.players[uid] end

local function isAlive(state, uid)
    local p = state.players[uid]
    return p and not (state.fight and state.fight.fallen[uid])
end

-- Jugadores que cuentan para esperar (no ausentes)
local function active(state)
    local out = {}
    for _, uid in ipairs(state.order) do
        local p = state.players[uid]
        if not p.away then out[#out + 1] = uid end
    end
    return out
end

local function teamView(state)
    local list = {}
    local fight = state.fight
    for _, uid in ipairs(state.order) do
        local p = state.players[uid]
        local run = p.run
        local hp, max = run.hp, run.max
        if fight and fight.slices[uid] then
            hp, max = fight.slices[uid].p.hp, fight.slices[uid].p.max
        end
        list[#list + 1] = {user_id = uid, seat = p.seat, hp = hp, max = max, fichas = run.fichas, relics = copy(run.relics),
                           cards = #run.cards, deck = run.deck, away = p.away or false, abandoned = p.abandoned or nil,
                           down = fight and fight.fallen[uid] or nil, ready = p.ready or false}
    end
    return list
end

local function setPhase(state, phase, seconds)
    state.phase = phase
    state.phaseN = (state.phaseN or 0) + 1
    state.phase_seconds = seconds or Coop.SECONDS[phase] or 60
    for _, uid in ipairs(state.order) do
        local p = state.players[uid]
        p.acted = false
        p.ready = false
    end
    turnReset = true
    emit("phase", {phase = phase, n = state.phaseN})
end

-- ---------------------------------------------------------------------------------------------
-- Colocar criaturas del enemigo (apertura y fases): réplica de makeUnit de fight.lua
-- ---------------------------------------------------------------------------------------------
local function newUid(f) f.uid = f.uid + 1; return f.uid end

local function placeUnit(f, side, lane, id, silent)
    if side.lanes[lane] then return nil end
    local a, h = C.stats(id, false)
    if not a then return nil end
    a = a + side.mods.unitAtk + (side.rule.unitBuff or 0)
    h = h + side.mods.unitHp + (side.rule.unitBuff or 0) + (side.rule.unitHp or 0)
    local kw = {}
    for k, v in pairs(C.byId[id].kw or {}) do kw[k] = v end
    local u = {uid = newUid(f), id = id, up = false, atk = a, hp = h, max = h, kw = kw, sick = false, stun = false,
               aegis = kw.aegis or false}
    side.lanes[lane] = u
    if not silent then emit("summon", {side = side.key, lane = lane, unit = u}) end
    return u
end

local function placeBackup(f, side, lane, id)
    local u = side.lanes[lane]
    if not u or u.backup then return false end
    u.backup = {id = id, up = false}
    emit("reinforce", {side = side.key, lane = lane, inst = {uid = newUid(f), id = id, up = false}})
    return true
end

local function openBoard(f, side, open)
    if not open then return end
    for lane = 1, F.LANES do
        local id = open.front and open.front[lane]
        if id and C.byId[id] then placeUnit(f, side, lane, id) end
    end
    for lane = 1, F.LANES do
        local id = open.back and open.back[lane]
        if id and C.byId[id] then placeBackup(f, side, lane, id) end
    end
end

local function injectCards(f, side, ids)
    for _, id in ipairs(ids or {}) do
        if C.byId[id] then
            side.deck[#side.deck + 1] = {uid = newUid(f), id = id, up = false}
        end
    end
end

-- ---------------------------------------------------------------------------------------------
-- Combate: sincronía de la vida común y llamadas a fight.lua mesa a mesa
-- ---------------------------------------------------------------------------------------------
local afterStep

-- Ejecuta fn(f) sobre la mesa de uid con la vida común cargada; recoge el daño hecho (credit) y comprueba fases.
local function onTable(state, uid, fn, credit)
    local fight = state.fight
    local f = fight.slices[uid]
    curUid = uid
    local pool = fight.pool
    f.e.hp, f.e.max = pool.hp, pool.max
    f.round = fight.round
    local a, b = fn(f)
    local delta = f.e.hp - pool.hp
    -- la vida es común: lo que cura el enemigo en una mesa cuenta 1/N (si no, curaría N veces por turno)
    if delta > 0 then delta = math.max(1, math.floor(delta / #state.order + .5)) end
    pool.hp = math.max(0, math.min(pool.max, pool.hp + delta))
    if credit and delta < 0 then fight.dmg[uid] = (fight.dmg[uid] or 0) - delta end
    curUid = nil
    return a, b
end

local function clearTable(f)
    for l = 1, F.LANES do f.e.lanes[l] = nil end
end

-- Aplica los efectos de una fase del jefe a todas las mesas
local function applyBossEffect(state, ph, silent)
    local fight = state.fight
    for _, uid in ipairs(state.order) do
        local f = fight.slices[uid]
        if f and not fight.fallen[uid] then
            curUid = uid
            local e = f.e
            for k, v in pairs(ph.rule or {}) do e.rule[k] = (e.rule[k] or 0) + v end
            for k, v in pairs(ph.mul or {}) do e.rule[k] = (e.rule[k] or 1) * v end
            if ph.mana then e.mods.startCap = (e.mods.startCap or 0) + ph.mana end
            if ph.poker and P.enemyDecks[ph.poker] then
                local old = e.poker
                local deck = P.enemyDecks[ph.poker].build()
                for i, c in ipairs(deck) do c.pid = nil end
                shuffle(deck)
                old.deck, old.discard = deck, {}
                e.pokerDeckId = ph.poker
            end
            injectCards(f, e, ph.inject)
            if ph.open then openBoard(f, e, ph.open) end
            if ph.tokens then F.summonTokens(f, e, ph.tokens[1], ph.tokens[2]) end
            if ph.shield then
                e.shield = e.shield + ph.shield
                emit("shield", {side = "e", n = ph.shield})
            end
            if ph.stun then
                for l = 1, F.LANES do
                    if f.p.lanes[l] then f.p.lanes[l].stun = true; emit("stun", {side = "p", lane = l}) end
                end
            end
            if ph.bounce then
                for l = 1, F.LANES do
                    local u = f.p.lanes[l]
                    if u then
                        f.p.lanes[l] = nil
                        emit("bounce", {side = "p", lane = l, unit = u})
                        local inst = {uid = u.uid, id = u.id, up = u.up}
                        if C.byId[u.id].token ~= true then
                            if #f.p.hand < F.HAND then f.p.hand[#f.p.hand + 1] = inst
                            else f.p.discard[#f.p.discard + 1] = inst end
                        end
                        if u.backup and C.byId[u.backup.id].token ~= true then
                            f.p.discard[#f.p.discard + 1] = {uid = newUid(f), id = u.backup.id, up = u.backup.up}
                        end
                    end
                end
            end
            if ph.curse then
                local pd = f.p.poker
                for _ = 1, ph.curse do
                    table.insert(pd.deck, rnd(1, #pd.deck + 1), {r = 0, s = 4, mod = "curse"})
                end
                emit("curse_add", {side = "p", n = ph.curse})
            end
            curUid = nil
        end
    end
    if ph.heal and ph.heal > 0 then
        fight.pool.hp = math.min(fight.pool.max, fight.pool.hp + ph.heal)
    end
    if ph.punish and ph.punish > 0 then
        -- n de daño al héroe del jugador que más daño ha hecho (los caídos no cuentan)
        local best, bu = -1, nil
        for _, uid in ipairs(state.order) do
            if not fight.fallen[uid] then
                local d = fight.dmg[uid] or 0
                if d > best then best, bu = d, uid end
            end
        end
        if bu then
            curUid = bu
            local f = fight.slices[bu]
            emit("bolt", {from = {hero = "e"}, to = {hero = "p"}, suit = 4, big = true})
            F.hitHero(f, f.p, ph.punish)
            emit("punish", {target = bu, n = ph.punish})
            curUid = nil
        end
    end
end

local function checkPhases(state)
    local fight = state.fight
    local def = fight.def
    if not def or not def.phases then return end
    while fight.phase < #def.phases do
        local ph = def.phases[fight.phase + 1]
        if fight.pool.hp > ph.at * fight.pool.max or fight.pool.hp <= 0 then break end
        fight.phase = fight.phase + 1
        emit("boss_phase", {n = fight.phase, of = #def.phases, name = ph.name, text = ph.text, at = ph.at})
        applyBossEffect(state, ph)
    end
end

local function levantar(state)
    -- los caídos se levantan con un tercio de vida al ganar
    local fight = state.fight
    for _, uid in ipairs(state.order) do
        if fight.fallen[uid] then
            local f = fight.slices[uid]
            f.p.hp = math.max(1, math.floor(f.p.max / 3))
        end
    end
end

local startLoot, afterNode, finishExpedition

local function fightWon(state)
    local fight = state.fight
    if fight.over then return end
    fight.over = true
    fight.outcome = "win"
    emit("fight_win", {kind = fight.kind})
    levantar(state)
    -- vuelta a la expedición de cada jugador (como R.fightOver)
    for _, uid in ipairs(state.order) do
        local p = state.players[uid]
        local f = fight.slices[uid]
        local run = p.run
        run.hp = math.max(1, f.p.hp)
        if f.brokenPoker then
            for i = #run.poker, 1, -1 do
                if run.poker[i].pid and f.brokenPoker[run.poker[i].pid] then table.remove(run.poker, i) end
            end
        end
        if f.phoenixUsed then run.phoenixUsed = true end
        if R.hasRelic(run, "caliz") then run.hp = math.min(run.max, run.hp + 6) end
        local key = fight.kind == "boss" and "bosses" or fight.kind == "elite" and "elites" or "duels"
        run.stats[key] = run.stats[key] + 1
    end
    local key = fight.kind == "boss" and "bosses" or fight.kind == "elite" and "elites" or "duels"
    state.stats[key] = state.stats[key] + 1
    local kind, dmg = fight.kind, fight.dmg
    state.fight = nil
    state.lastFight = {kind = kind, dmg = dmg}
    startLoot(state, kind)
end

local function fightLost(state)
    local fight = state.fight
    if fight.over then return end
    fight.over = true
    fight.outcome = "lose"
    emit("fight_lose", {kind = fight.kind})
    for _, uid in ipairs(state.order) do
        local f = fight.slices[uid]
        state.players[uid].run.hp = math.max(0, f.p.hp)
    end
    state.fight = nil
    finishExpedition(state, "wipe")
end

-- Tras cada paso: ¿ha caído alguien? ¿ha caído el enemigo? ¿cambia de fase?
afterStep = function(state)
    local fight = state.fight
    if not fight or fight.over then return end
    if fight.pool.hp <= 0 then fightWon(state); return end
    checkPhases(state)
    if fight.pool.hp <= 0 then fightWon(state); return end
    local anyAlive = false
    for _, uid in ipairs(state.order) do
        local f = fight.slices[uid]
        if not fight.fallen[uid] then
            if f.p.hp <= 0 or f.outcome == "lose" then
                fight.fallen[uid] = true
                f.outcome = "lose"
                emit("player_down", {user = uid}, uid)
                -- su línea del enemigo se retira y el enemigo se enfurece en el resto de mesas
                curUid = uid
                clearTable(f)
                curUid = nil
                for _, other in ipairs(state.order) do
                    local g = fight.slices[other]
                    if other ~= uid and not fight.fallen[other] then
                        g.e.rule.unitBuff = (g.e.rule.unitBuff or 0) + 1
                        for l = 1, F.LANES do
                            local u = g.e.lanes[l]
                            if u then u.atk, u.hp, u.max = u.atk + 1, u.hp + 1, u.max + 1 end
                        end
                    end
                end
                emit("enrage", {n = 1})
            else
                anyAlive = true
            end
        end
    end
    if not anyAlive then fightLost(state) end
end

-- ---------------------------------------------------------------------------------------------
-- Piloto automático (jugadores ausentes): réplica de F.ai para el lado del jugador
-- ---------------------------------------------------------------------------------------------
local function autoplay(f, side)
    local p = side.poker
    if #p.hand > 0 then
        local res = P.evaluate(p.hand)
        if res and res.order <= 2 and p.swapsLeft > 0 then
            local swap = P.suggestSwap(p.hand, nil)
            if #swap > 0 then F.pokerSwap(f, side, swap) end
        end
        F.pokerPlay(f, side)
    end
    if f.outcome then return end
    for _ = 1, 6 do
        local best, bi, bt
        for i, inst in ipairs(side.hand) do
            if F.costOf(f, side, inst) <= side.mana then
                for _, t in ipairs(F.targets(f, side, i)) do
                    local tt = (not t.none) and t or nil
                    local s = F.scorePlay(f, side, inst, t) or 0
                    if not best or s > best then best, bi, bt = s, i, tt end
                end
            end
        end
        if not bi or best < .8 then break end
        F.play(f, side, bi, bt)
        if f.outcome then return end
    end
end

-- ---------------------------------------------------------------------------------------------
-- Acciones del jugador en combate
-- ---------------------------------------------------------------------------------------------
local PAIR = {
    [1] = "Ascuas: 2 de daño al enemigo",
    [2] = "Marea: 3 de escudo para los dos",
    [3] = "Zarza: 2 de vida para los dos",
    [4] = "Eclipse: 1 de maná para los dos",
}

-- Dos jugadores juegan una carta del mismo palo en el mismo turno: efecto en pareja
local function pairBonus(state, uid, suit)
    local fight = state.fight
    local list = fight.pairs[suit] or {}
    fight.pairs[suit] = list
    for _, u in ipairs(list) do if u == uid then return end end
    local first = list[1]
    list[#list + 1] = uid
    if not first then return end
    if fight.fallen[first] then return end
    emit("pair", {suit = suit, a = first, b = uid, text = PAIR[suit]}, uid)
    for _, who in ipairs({first, uid}) do
        if not fight.fallen[who] then
            onTable(state, who, function(f)
                local me = f.p
                if suit == 2 then
                    me.shield = me.shield + 3
                    emit("shield", {side = "p", n = 3})
                elseif suit == 3 then
                    F.heal(f, me, 2)
                elseif suit == 4 then
                    me.mana = me.mana + 1
                    emit("mana", {side = "p", n = 1})
                end
            end)
        end
    end
    if suit == 1 then
        onTable(state, uid, function(f)
            emit("bolt", {from = {hand = "p"}, to = {hero = "e"}, suit = 1})
            F.hitHero(f, f.e, 2)
        end, true)
        fight.dmg[first] = (fight.dmg[first] or 0) + 1
    end
end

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

local function endPlayerTurn(state, uid)
    local fight = state.fight
    local f = fight.slices[uid]
    onTable(state, uid, function(f)
        local pp = f.p.poker
        if not pp.used and #pp.hand > 0 then
            f.e.poker.bonus = f.e.poker.bonus + 2
            pp.streak = 0
            emit("idle_baza", {side = "p", n = 2})
        end
        -- Frasco de Vesper: guarda hasta 3 de maná sin gastar
        if f.p.mods.manaCarry then
            f.p.rs = f.p.rs or {}
            f.p.rs.carry = math.min(3, math.max(0, f.p.mana))
        end
    end)
    fight.ended[uid] = true
    emit("turn_end", {user = uid}, uid)
end

local resolveRound

local function allEnded(state)
    local fight = state.fight
    for _, uid in ipairs(state.order) do
        if not fight.fallen[uid] and not fight.ended[uid] then return false end
    end
    return true
end

-- Los ausentes juegan solos (piloto automático)
local function autopilots(state)
    local fight = state.fight
    for _, uid in ipairs(state.order) do
        local p = state.players[uid]
        if p.away and not fight.fallen[uid] and not fight.ended[uid] then
            onTable(state, uid, function(f) autoplay(f, f.p) end, true)
            afterStep(state)
            if not state.fight then return end
            if not fight.fallen[uid] then endPlayerTurn(state, uid) end
        end
    end
end

local function startRound(state)
    local fight = state.fight
    fight.ended, fight.passed, fight.pairs = {}, {}, {}
    for _, uid in ipairs(state.order) do
        if not fight.fallen[uid] then
            onTable(state, uid, function(f) F.startTurn(f, f.p) end)
            state.players[uid].acted = false
        end
    end
    emit("round", {n = fight.round})
    afterStep(state)
    if not state.fight then return end
    turnReset = true
    autopilots(state)
end

local function bossRow(f)
    -- la fila de atrás anima a la de delante (+1/+1 por turno, hasta tres veces)
    local max = require("data.coop").backBoost.max
    for l = 1, F.LANES do
        local u = f.e.lanes[l]
        if u and u.backup and (u.boost or 0) < max then
            u.boost = (u.boost or 0) + 1
            u.atk, u.hp, u.max = u.atk + 1, u.hp + 1, u.max + 1
            emit("buff", {side = "e", lane = l, a = 1, h = 1})
        end
    end
end

resolveRound = function(state)
    local guard = 0
    while state.fight and guard < 12 do
        guard = guard + 1
        local fight = state.fight
        -- 1) atacan las criaturas de los jugadores
        for _, uid in ipairs(state.order) do
            if state.fight and not fight.fallen[uid] then
                onTable(state, uid, function(f) F.attackPhase(f, f.p) end, true)
                afterStep(state)
            end
        end
        if not state.fight then return end
        -- 2) el enemigo, en cada mesa
        for _, uid in ipairs(state.order) do
            if state.fight and not fight.fallen[uid] then
                onTable(state, uid, function(f)
                    F.startTurn(f, f.e)
                    if f.outcome then return end
                    if fight.def then bossRow(f) end
                    F.ai(f)
                    if f.outcome then return end
                    F.attackPhase(f, f.e)
                end)
                afterStep(state)
            end
        end
        if not state.fight then return end
        fight.round = fight.round + 1
        startRound(state)
        if not state.fight then return end
        if not allEnded(state) then return end   -- alguien tiene que jugar
    end
end

-- ---------------------------------------------------------------------------------------------
-- Empezar un combate
-- ---------------------------------------------------------------------------------------------
local function startFight(state, node)
    local N = #state.order
    local kind = node.type
    local fight = {kind = kind, base = node.enemy, round = 1, slices = {}, dmg = {}, ended = {}, passed = {}, pairs = {},
                   fallen = {}, phase = 0}
    local def
    if kind == "boss" then def = D.bossFor(node.enemy) end
    fight.def = def
    local ehp, enemyInfo
    for _, uid in ipairs(state.order) do
        local p = state.players[uid]
        local run = p.run
        run.act = state.run.act
        local f = R.startFight(run, node)
        run.fight, run.enemyData = nil, nil
        fight.slices[uid] = f
        ehp = f.e.max
        local en = K.enemyById[f.enemyId] or K.enemyById[node.enemy]
        enemyInfo = enemyInfo or {id = node.enemy, name = en.name, title = en.title, kind = kind, art = en.art, passive = en.passive,
                                  suit = en.suit}
    end
    if def and def.name then enemyInfo.name = def.name end
    local teamF = D.teamFactor[math.min(N, #D.teamFactor)]
    local mult = (def and def.hp) or D.kindHp[kind] or 1
    local max = math.max(1, math.floor(ehp * N * teamF * mult + .5))
    fight.pool = {hp = max, max = max}
    fight.enemy = enemyInfo
    state.fight = fight
    state.fightKindOf = kind
    -- refuerzo del enemigo (más maná, doble línea y apertura del jefe)
    local extraMana = D.kindMana[kind] or 0
    for _, uid in ipairs(state.order) do
        local f = fight.slices[uid]
        curUid = uid
        f.e.mods.startCap = (f.e.mods.startCap or 0) + extraMana
        if def then
            for k, v in pairs(def.rule or {}) do f.e.rule[k] = (f.e.rule[k] or 0) + v end
            injectCards(f, f.e, def.inject)
            shuffle(f.e.deck)
            openBoard(f, f.e, def.open)
        end
        curUid = nil
    end
    emit("fight_start", {kind = kind, enemy = enemyInfo, pool = copy(fight.pool), phases = def and #def.phases or 0,
                         mana = extraMana, double = def ~= nil})
    setPhase(state, "fight", state.rules.turn_seconds or Coop.SECONDS.fight)
    -- primer turno de todos
    for _, uid in ipairs(state.order) do
        onTable(state, uid, function(f) F.startTurn(f, f.p) end)
    end
    emit("round", {n = 1})
    afterStep(state)
    if state.fight then autopilots(state) end
    if state.fight and allEnded(state) then resolveRound(state) end
end

-- ---------------------------------------------------------------------------------------------
-- Mapa y votación
-- ---------------------------------------------------------------------------------------------
local function reachableRows(state)
    local out = {}
    for _, n in ipairs(R.reachable(state.run)) do out[#out + 1] = n.row end
    return out
end

local enterNode

local function resolveVotes(state, auto)
    local rows = reachableRows(state)
    local tally = {}
    for _, row in ipairs(rows) do tally[row] = 0 end
    local voters = 0
    for uid, row in pairs(state.votes) do
        if tally[row] then tally[row] = tally[row] + 1; voters = voters + 1 end
    end
    local best, tied = -1, {}
    for _, row in ipairs(rows) do
        if tally[row] > best then best, tied = tally[row], {row}
        elseif tally[row] == best then tied[#tied + 1] = row end
    end
    local winner = tied[1]
    local tie = #tied > 1
    if tie then winner = pickOf(tied) end
    local run = state.run
    emit("vote_result", {row = winner, col = (run.pos and run.pos.col or 0) + 1, tally = tally, tied = tied, tie = tie,
                         auto = (voters == 0), votes = copy(state.votes)})
    state.votes = {}
    local node = R.node(run, (run.pos and run.pos.col or 0) + 1, winner)
    enterNode(state, node)
end

local function checkVotes(state)
    if state.phase ~= "map" then return end
    local act = active(state)
    if #act == 0 then return end
    for _, uid in ipairs(act) do
        if not state.votes[uid] then return end
    end
    resolveVotes(state)
end

-- ---------------------------------------------------------------------------------------------
-- Sucesos (voto de equipo)
-- ---------------------------------------------------------------------------------------------
local function eventContext(state, p)
    local run = p.run
    return {run = run, hp = run.hp, max = run.max, fichas = run.fichas, act = state.run.act, boss = R.enemyAct(state.run), n = 1, v = 1,
            f = function() return false end, won = false}
end

local function nodeText(node, ctx)
    if not node then return nil end
    local s = node.say
    if type(s) == "function" then
        local ok, r = pcall(s, ctx)
        s = ok and r or nil
    end
    return s
end

local function reqOk(run, opt)
    if opt.fichas and run.fichas < opt.fichas then return false, "fichas" end
    if opt.cards and #run.cards < opt.cards then return false, "cards" end
    if opt.hp and run.hp < opt.hp then return false, "hp" end
    if opt.noRelic and R.hasRelic(run, opt.noRelic) then return false, "relic" end
    if opt.upg and #R.upgradeable(run) == 0 then return false, "upgrade" end
    return true
end

local function startEvent(state, node)
    local ev = K.eventById[node.event]
    local opts = {}
    if ev then
        local menu = ev.nodes.menu
        for _, o in ipairs(menu and menu.opts or {}) do
            if not o.ifFlag then
                opts[#opts + 1] = {index = #opts + 1, label = o.label, go = o.go, fx = o.fx, after = o.after, hint = o.hint,
                                   fichas = o.fichas, cards = o.cards, hp = o.hp, noRelic = o.noRelic, upg = o.upg,
                                   deckTitle = o.deckTitle}
            end
        end
    end
    if #opts == 0 then opts[1] = {index = 1, label = "Seguir camino", go = "bye"} end
    local who = ev and ev.nodes.menu and ev.nodes.menu.who
    local first = state.players[state.order[1]]
    state.event = {id = node.event, title = ev and ev.title or "Misterio", kicker = ev and ev.kicker, art = ev and ev.art, who = who,
                   say = ev and nodeText(ev.nodes.menu, eventContext(state, first)) or "", opts = opts, votes = {}, stage = "vote",
                   results = {}, subs = {}}
    setPhase(state, "event")
    emit("event_start", {id = node.event, title = state.event.title})
end

local function eventSub(state, uid)
    local ev = state.event
    return ev and ev.subs[uid]
end

local function eventAdvance(state)
    -- ¿han terminado todos los sub-pasos (elegir carta)?
    local ev = state.event
    for _, uid in ipairs(state.order) do
        if ev.subs[uid] and not ev.subs[uid].done and not state.players[uid].away then return end
    end
    -- fin: cada uno vuelve al mapa
    state.event = nil
    afterNode(state)
end

local function resolveEvent(state)
    local ev = state.event
    local rows = {}
    for i = 1, #ev.opts do rows[i] = 0 end
    local voters = 0
    for _, i in pairs(ev.votes) do if rows[i] then rows[i] = rows[i] + 1; voters = voters + 1 end end
    local best, tied = -1, {}
    for i = 1, #ev.opts do
        if rows[i] > best then best, tied = rows[i], {i}
        elseif rows[i] == best then tied[#tied + 1] = i end
    end
    local win = pickOf(tied)
    local opt = ev.opts[win]
    ev.chosen, ev.stage = win, "result"
    emit("event_result", {index = win, tally = rows, tie = #tied > 1, votes = copy(ev.votes)})
    local def = K.eventById[ev.id]
    -- texto del desenlace (nodo al que lleva la opción)
    local goNode = def and def.nodes[opt.go]
    ev.outcome = nodeText(goNode, eventContext(state, state.players[state.order[1]]))
    -- cada jugador aplica el efecto a su propia expedición
    for _, uid in ipairs(state.order) do
        local p = state.players[uid]
        local run = p.run
        run.act = state.run.act
        local fx = opt.fx or "leave"
        local okReq, why = reqOk(run, opt)
        local res = {}
        if not okReq then
            res.text = "No cumples lo necesario (" .. why .. ")."
            res.failed = true
            ev.subs[uid] = {done = true}
        else
            local text, sub, cardId, kind = R.resolveEvent(run, profile(), fx)
            res.text = text
            res.card = cardId
            if sub == "pick" then
                ev.subs[uid] = {mode = "pick", choices = R.cardChoices(run, profile(), kind or "elite"), after = opt.after}
            elseif sub == "remove" or sub == "dup" then
                ev.subs[uid] = {mode = sub, after = opt.after}
            else
                ev.subs[uid] = {done = true}
            end
        end
        ev.results[uid] = res
    end
    turnReset = true
    state.phase_seconds = Coop.SECONDS.event
    local pending = false
    for _, uid in ipairs(state.order) do
        if not ev.subs[uid].done then pending = true end
    end
    if not pending then
        -- se deja ver el resultado y se continúa en la siguiente acción de cualquiera o al vencer el plazo
        ev.stage = "result"
        for _, uid in ipairs(state.order) do ev.subs[uid].done = true end
        ev.allDone = true
    end
end

-- ---------------------------------------------------------------------------------------------
-- Botín
-- ---------------------------------------------------------------------------------------------
startLoot = function(state, kind, treasure)
    local N = #state.order
    local loot = {kind = kind, treasure = treasure or false, relicOrder = {}, turn = 1, taken = {}, cardChoices = {}, cardDone = {}}
    local picks = 0
    if kind == "boss" then picks = N elseif kind == "elite" or treasure then picks = math.ceil(N / 2) end
    -- fichas para todos (cada uno con su Moneda de dos caras, etc.)
    local base = treasure and (20 + rnd(0, 10)) or kind == "boss" and 80 or kind == "elite" and 45 or 18 + rnd(0, 8)
    loot.fichas = {}
    for _, uid in ipairs(state.order) do
        local run = state.players[uid].run
        run.act = state.run.act
        loot.fichas[uid] = R.gainFichas(run, base)
        if not treasure then
            loot.cardChoices[uid] = R.cardChoices(run, profile(), kind)
        else
            loot.cardDone[uid] = true
        end
    end
    -- reliquias: un solo conjunto para el equipo
    if picks > 0 then
        local ref = state.players[state.order[1]].run
        loot.pool = R.relicChoices(ref, picks + 2, treasure and "treasure" or kind)
        loot.picks = math.min(picks, #loot.pool)
        -- orden de elección: primero quien menos daño hizo (en un cofre, al azar)
        local order = {}
        for _, uid in ipairs(state.order) do order[#order + 1] = uid end
        if treasure then shuffle(order)
        else
            local dmg = (state.lastFight and state.lastFight.dmg) or {}
            table.sort(order, function(a, b)
                local da, db = dmg[a] or 0, dmg[b] or 0
                if da ~= db then return da < db end
                return state.players[a].seat < state.players[b].seat
            end)
        end
        for i = 1, loot.picks do loot.relicOrder[i] = order[i] end
    else
        loot.pool, loot.picks = {}, 0
    end
    state.loot = loot
    setPhase(state, "loot")
    emit("loot", {kind = kind, picks = loot.picks, order = copy(loot.relicOrder), fichas = copy(loot.fichas)})
end

local function lootDone(state)
    local loot = state.loot
    for _, uid in ipairs(state.order) do
        if not loot.cardDone[uid] and not state.players[uid].away then return false end
    end
    return loot.turn > loot.picks
end

local function lootFinish(state)
    state.loot = nil
    afterNode(state)
end

-- ---------------------------------------------------------------------------------------------
-- Fin de nodo / de acto / de la expedición
-- ---------------------------------------------------------------------------------------------
local function setMap(state)
    state.votes = {}
    state.shared = nil
    setPhase(state, "map")
end

afterNode = function(state)
    local run = state.run
    local node = run.pos and R.node(run, run.pos.col, run.pos.row)
    for _, uid in ipairs(state.order) do
        state.players[uid].shop, state.players[uid].rest = nil, nil
    end
    if node and node.type == "boss" then
        if run.act >= state.rules.acts then
            finishExpedition(state, "victory")
            return
        end
        run.act = run.act + 1
        for _, uid in ipairs(state.order) do
            local pr = state.players[uid].run
            pr.act = run.act
            pr.hp = pr.max
        end
        R.genMap(run)
        emit("act_start", {act = run.act, acts = state.rules.acts})
    end
    setMap(state)
end

-- Oro que gana cada jugador al terminar
local function goldFor(state, victory)
    local N = #state.order
    local s = state.stats
    local g = s.duels * 10 + s.elites * 25 + s.bosses * 60
    if victory then g = g + 120 + 60 * (state.rules.acts - 1) end
    g = g * (1 + .15 * (N - 1))
    if state.rules.difficulty == "Experto" then g = g * 1.3 end
    if not victory then g = g * .4 end
    return math.min(1200, math.floor(g + .5))
end

finishExpedition = function(state, reason)
    state.over = true
    state.phase = "end"
    state.phaseN = (state.phaseN or 0) + 1
    local victory = reason == "victory"
    local winners, losers, rewards = {}, {}, {}
    local gold = reason == "abandoned" and 0 or goldFor(state, victory)
    for _, uid in ipairs(state.order) do
        local p = state.players[uid]
        if victory and not p.abandoned then winners[#winners + 1] = uid else losers[#losers + 1] = uid end
        rewards[uid] = {gold = (p.abandoned and 0 or gold), cards = nil}
    end
    state.result = {reason = reason, victory = victory, winners = winners, losers = losers, rewards = rewards,
                    stats = copy(state.stats), acts = state.run.act}
    emit("expedition_end", {reason = reason, victory = victory, rewards = copy(rewards), stats = copy(state.stats)})
    if reason == "abandoned" then state.result.winners, state.result.losers = {}, {} end
end

-- ---------------------------------------------------------------------------------------------
-- Entrar en un lugar del mapa
-- ---------------------------------------------------------------------------------------------
enterNode = function(state, node)
    local run = state.run
    run.pos = {col = node.col, row = node.row}
    run.visited[node.col] = node.row
    state.stats.floors = state.stats.floors + 1
    emit("node_enter", {col = node.col, row = node.row, type = node.type, enemy = node.enemy})
    if node.type == "duel" or node.type == "elite" or node.type == "boss" then
        startFight(state, node)
    elseif node.type == "shop" then
        for _, uid in ipairs(state.order) do
            local p = state.players[uid]
            p.run.act = run.act
            p.shop = {stock = R.shopStock(p.run, profile()), healed = false, removed = false, done = false}
        end
        setPhase(state, "shop")
    elseif node.type == "rest" then
        for _, uid in ipairs(state.order) do
            local p = state.players[uid]
            p.run.act = run.act
            local opts = {"rest"}
            for _, id in ipairs(R.restRoll(p.run)) do opts[#opts + 1] = id end
            p.rest = {opts = opts, done = false}
        end
        setPhase(state, "rest")
    elseif node.type == "event" then
        startEvent(state, node)
    elseif node.type == "treasure" then
        startLoot(state, "treasure", true)
    else
        setMap(state)
    end
end

-- ---------------------------------------------------------------------------------------------
-- Vista de un jugador
-- ---------------------------------------------------------------------------------------------
local function sideView(f, key, mine, viewer)
    local s = f[key]
    local p = s.poker
    local v = {
        key = key, hp = s.hp, max = s.max, shield = s.shield, mana = s.mana, cap = s.cap, turns = s.turns,
        lanes = copy(s.lanes), artifacts = copy(s.artifacts), rule = copy(s.rule), atk = {},
        handCount = #s.hand, deckCount = #s.deck, discardCount = #s.discard,
        poker = {used = p.used, swapsLeft = p.swapsLeft, bonus = p.bonus, played = p.played, streak = p.streak or 0,
                 handCount = #p.hand, deckCount = #p.deck, discardCount = #p.discard},
    }
    for lane, u in pairs(s.lanes) do v.atk[lane] = F.attackOf(f, s, lane) end
    if key == "p" then
        -- información abierta entre compañeros: se ve la mano y la baza de los demás
        v.hand = copy(s.hand)
        v.poker.hand = copy(p.hand)
        v.poker.canRevert = mine and p.canRevert and true or false
        if mine and #p.hand > 0 then v.poker.result = copy(F.pokerResult(f, s)) end
    end
    return v
end

local function playerOptions(state, uid)
    local fight = state.fight
    local f = fight.slices[uid]
    local pl = state.players[uid]
    if fight.fallen[uid] or fight.ended[uid] then return nil end
    local s = f.p
    local opts = {hand = {}, poker = {}, pass = {}}
    f.e.hp, f.e.max = fight.pool.hp, fight.pool.max
    for i, inst in ipairs(s.hand) do
        local cost = F.costOf(f, s, inst)
        local targets = (cost <= s.mana) and F.targets(f, s, i) or {}
        opts.hand[#opts.hand + 1] = {index = i, uid = inst.uid, cost = cost, playable = #targets > 0, targets = copy(targets)}
    end
    local p = s.poker
    opts.poker = {canPlay = (not p.used) and #p.hand > 0, canSwap = (not p.used) and p.swapsLeft > 0 and #p.hand > 0,
                  canRevert = (not p.used) and (p.canRevert and p.prevHand) and true or false}
    if not fight.passed[uid] then
        for _, other in ipairs(state.order) do
            if other ~= uid and not fight.fallen[other] and #fight.slices[other].p.hand < F.HAND then
                opts.pass[#opts.pass + 1] = other
            end
        end
    end
    return opts
end

local function fightView(state, uid)
    local fight = state.fight
    local tables = {}
    for _, u in ipairs(state.order) do
        local f = fight.slices[u]
        f.e.hp, f.e.max = fight.pool.hp, fight.pool.max
        tables[u] = {
            user_id = u, down = fight.fallen[u] or false, ended = fight.ended[u] or false, away = state.players[u].away or false,
            dmg = fight.dmg[u] or 0,
            p = sideView(f, "p", u == uid, uid),
            e = sideView(f, "e", false, uid),
        }
    end
    local phases = {}
    if fight.def then
        for i, ph in ipairs(fight.def.phases) do
            phases[i] = {at = ph.at, name = ph.name, text = ph.text, done = i <= fight.phase}
        end
    end
    return {kind = fight.kind, round = fight.round, enemy = copy(fight.enemy), pool = copy(fight.pool), phase = fight.phase,
            phases = phases, double = fight.def ~= nil, tables = tables, passed = copy(fight.passed), pairs = copy(fight.pairs),
            options = playerOptions(state, uid)}
end

local function mapView(state)
    local run = state.run
    return {act = run.act, acts = state.rules.acts, cols = R.cols(run), map = copy(run.map), pos = copy(run.pos), visited = copy(run.visited),
            reachable = reachableRows(state), votes = copy(state.votes), actName = K.acts[R.enemyAct(run)] or K.acts[run.act]}
end

function Coop.view(state, uid)
    local pl = state.players[uid]
    if not pl then return nil, "not_a_player" end
    local out = {
        v = Coop.VERSION, mode = "coop", you = uid, over = state.over or false, phase = state.phase, phase_n = state.phaseN,
        phase_seconds = state.phase_seconds, rules = copy(state.rules), order = copy(state.order),
        team = teamView(state), stats = copy(state.stats), result = copy(state.result),
        me = {away = pl.away or false, fichas = pl.run.fichas, hp = pl.run.hp, max = pl.run.max, relics = copy(pl.run.relics),
              cards = #pl.run.cards, poker = #pl.run.poker, deck = copy(pl.run.cards), pokerDeck = copy(pl.run.poker)},
        map = mapView(state),
    }
    local ph = state.phase
    if ph == "fight" and state.fight then
        out.fight = fightView(state, uid)
    elseif ph == "loot" and state.loot then
        local l = state.loot
        out.loot = {kind = l.kind, treasure = l.treasure, fichas = copy(l.fichas), pool = copy(l.pool), picks = l.picks,
                    order = copy(l.relicOrder), turn = l.turn, taken = copy(l.taken), cards = copy(l.cardChoices[uid]),
                    cardDone = copy(l.cardDone), stage = (l.turn <= l.picks) and "relic" or "cards"}
    elseif ph == "rest" and pl.rest then
        out.rest = {opts = copy(pl.rest.opts), done = pl.rest.done, text = pl.rest.text, gift = copy(pl.rest.gift), dream = copy(pl.rest.dream),
                    ready = {}}
        for _, u in ipairs(state.order) do out.rest.ready[u] = state.players[u].rest and state.players[u].rest.done or false end
    elseif ph == "shop" and pl.shop then
        out.shop = {stock = copy(pl.shop.stock), healed = pl.shop.healed, removed = pl.shop.removed, done = pl.shop.done, ready = {}}
        for _, u in ipairs(state.order) do out.shop.ready[u] = state.players[u].shop and state.players[u].shop.done or false end
    elseif ph == "event" and state.event then
        local ev = state.event
        out.event = {id = ev.id, title = ev.title, kicker = ev.kicker, art = ev.art, who = ev.who, say = ev.say, opts = copy(ev.opts),
                     votes = copy(ev.votes), stage = ev.stage, chosen = ev.chosen, outcome = ev.outcome,
                     result = copy(ev.results[uid]), sub = copy(ev.subs[uid]), allDone = ev.allDone or false}
    end
    return out
end

-- ---------------------------------------------------------------------------------------------
-- Acciones
-- ---------------------------------------------------------------------------------------------
local function inFight(state) return state.phase == "fight" and state.fight end

local function actFight(state, uid, a)
    local fight = state.fight
    if fight.fallen[uid] then return false, "you_are_down" end
    if fight.ended[uid] then return false, "turn_ended" end
    local f = fight.slices[uid]
    local side = f.p
    local t = a.type
    if t == "play" then
        if not isInt(a.index, 1, #side.hand) then return false, "invalid_card" end
        local inst = side.hand[a.index]
        if a.uid ~= nil and a.uid ~= inst.uid then return false, "stale_action" end
        local suit = C.byId[inst.id].suit
        local ok, why = onTable(state, uid, function(ff) return F.play(ff, ff.p, a.index, cleanTarget(a.target)) end, true)
        if not ok then return false, "illegal:" .. tostring(why) end
        if suit then pairBonus(state, uid, suit) end
        afterStep(state)
        return true
    elseif t == "poker_swap" then
        local idx, seen = {}, {}
        if type(a.idx) ~= "table" then return false, "invalid_action" end
        for _, i in ipairs(a.idx) do
            if not isInt(i, 1, #side.poker.hand) or seen[i] then return false, "invalid_action" end
            seen[i] = true
            idx[#idx + 1] = i
        end
        local ok, why = onTable(state, uid, function(ff) return F.pokerSwap(ff, ff.p, idx) end)
        if not ok then return false, "illegal:" .. tostring(why) end
        return true
    elseif t == "poker_play" then
        local ok, why = onTable(state, uid, function(ff) return F.pokerPlay(ff, ff.p) end, true)
        if not ok then return false, "illegal:" .. tostring(why) end
        afterStep(state)
        return true
    elseif t == "poker_revert" then
        local ok, why = onTable(state, uid, function(ff) return F.pokerRevert(ff, ff.p) end)
        if not ok then return false, "illegal:" .. tostring(why) end
        return true
    elseif t == "pass" then
        -- pasar una carta de tu mano a un compañero (1 por turno)
        local to = a.to
        if fight.passed[uid] then return false, "already_passed" end
        if type(to) ~= "string" or to == uid or not state.players[to] or fight.fallen[to] then return false, "invalid_target" end
        if not isInt(a.index, 1, #side.hand) then return false, "invalid_card" end
        local g = fight.slices[to]
        if #g.p.hand >= F.HAND then return false, "hand_full" end
        local inst = table.remove(side.hand, a.index)
        local given = {uid = newUid(g), id = inst.id, up = inst.up, from = uid}
        g.p.hand[#g.p.hand + 1] = given
        fight.passed[uid] = to
        emit("pass", {from = uid, to = to, inst = copy(given)}, uid)
        return true
    elseif t == "end_turn" then
        endPlayerTurn(state, uid)
        if allEnded(state) then resolveRound(state) end
        return true
    elseif t == "autoplay" and state.rules.debug_autoplay == true then
        -- solo pruebas (las normas de una sala nunca llevan esta clave): juega el turno como el piloto automático
        onTable(state, uid, function(ff) autoplay(ff, ff.p) end, true)
        afterStep(state)
        if not state.fight then return true end
        if not fight.fallen[uid] then endPlayerTurn(state, uid) end
        if state.fight and allEnded(state) then resolveRound(state) end
        return true
    end
    return false, "unknown_action"
end

local function actVote(state, uid, a)
    if state.phase ~= "map" then return false, "wrong_phase" end
    local ok = false
    for _, row in ipairs(reachableRows(state)) do if row == a.row then ok = true end end
    if not ok then return false, "invalid_node" end
    state.votes[uid] = a.row
    emit("vote", {user = uid, row = a.row}, uid)
    checkVotes(state)
    return true
end

local function actLoot(state, uid, a)
    if state.phase ~= "loot" or not state.loot then return false, "wrong_phase" end
    local loot = state.loot
    local run = state.players[uid].run
    if a.type == "loot_card" then
        if loot.cardDone[uid] then return false, "already_done" end
        local idx = a.index
        if idx == 0 then
            loot.cardDone[uid] = true
        else
            local choices = loot.cardChoices[uid]
            if not isInt(idx, 1, #(choices or {})) then return false, "invalid_choice" end
            R.addCard(run, profile(), choices[idx])
            loot.cardDone[uid] = true
            emit("loot_card", {user = uid, id = choices[idx].id}, uid)
        end
    elseif a.type == "loot_relic" then
        if loot.turn > loot.picks then return false, "no_relics" end
        if loot.relicOrder[loot.turn] ~= uid then return false, "not_your_turn" end
        local id = a.id
        if id ~= nil then
            local found = false
            for _, r in ipairs(loot.pool) do if r == id then found = true end end
            if not found then return false, "invalid_choice" end
            for _, taken in pairs(loot.taken) do if taken == id then return false, "already_taken" end end
            if R.hasRelic(run, id) then return false, "already_owned" end
            R.addRelic(run, id)
            loot.taken[uid] = id
            emit("loot_relic", {user = uid, id = id}, uid)
        else
            emit("loot_relic", {user = uid, skip = true}, uid)
        end
        loot.turn = loot.turn + 1
        turnReset = true
        state.phase_seconds = Coop.SECONDS.relic
    else
        return false, "unknown_action"
    end
    if lootDone(state) then lootFinish(state) end
    return true
end

local function restDone(state)
    for _, uid in ipairs(state.order) do
        local p = state.players[uid]
        if p.rest and not p.rest.done and not p.away then return false end
    end
    return true
end

local function actRest(state, uid, a)
    if state.phase ~= "rest" then return false, "wrong_phase" end
    local p = state.players[uid]
    local rest = p.rest
    if not rest then return false, "wrong_phase" end
    local run = p.run
    if a.type == "rest_pick" then
        -- elegir una de las tres cartas de «Soñar»
        if not rest.dream or rest.done then return false, "invalid_action" end
        if not isInt(a.index, 1, #rest.dream) then return false, "invalid_choice" end
        local c = rest.dream[a.index]
        R.addCard(run, profile(), c)
        rest.text = "Una carta nueva sale de tus sueños: " .. C.byId[c.id].name .. "."
        rest.gift = {cards = {c}}
        rest.dream, rest.done, p.ready = nil, true, true
    else
        if rest.done then return false, "already_done" end
        local id = a.option
        local allowed = false
        for _, o in ipairs(rest.opts) do if o == id then allowed = true end end
        if not allowed then return false, "invalid_option" end
        if id ~= "rest" and not R.restOk(run, id) then return false, "not_available" end
        if id == "templar" then
            if not isInt(a.card, 1, #run.cards) or run.cards[a.card].up or not C.canUpgrade(run.cards[a.card].id) then return false, "invalid_card" end
            local card = run.cards[a.card]
            card.up = true
            rest.text = C.byId[card.id].name .. " ahora es " .. C.byId[card.id].name .. "+."
            rest.gift = {cards = {{id = card.id, up = true}}}
        elseif id == "meditar" then
            if not isInt(a.card, 1, #run.cards) then return false, "invalid_card" end
            local name = C.byId[run.cards[a.card].id].name
            R.removeCard(run, a.card)
            rest.text = "Dejas ir " .. name .. ". Tu mazo queda más ligero."
        elseif id == "sonar" then
            rest.dream = R.cardChoices(run, profile(), "elite")
            return true
        else
            run.act = state.run.act
            local text, gift = R.restDo(run, profile(), id)
            rest.text, rest.gift = text, gift
        end
        rest.done = true
        p.ready = true
    end
    emit("rest_done", {user = uid, option = a.option}, uid)
    if restDone(state) then afterNode(state) end
    return true
end

local function shopDone(state)
    for _, uid in ipairs(state.order) do
        local p = state.players[uid]
        if p.shop and not p.shop.done and not p.away then return false end
    end
    return true
end

local function actShop(state, uid, a)
    if state.phase ~= "shop" then return false, "wrong_phase" end
    local p = state.players[uid]
    local st = p.shop
    if not st then return false, "wrong_phase" end
    local run = p.run
    if st.done then return false, "already_done" end
    local t = a.type
    if t == "shop_done" then
        st.done = true
        p.ready = true
        emit("shop_done", {user = uid}, uid)
    elseif t == "buy" then
        local kind, i = a.kind, a.index
        if kind == "card" or kind == "relic" or kind == "poker" then
            local list = st.stock[kind == "card" and "cards" or kind == "relic" and "relics" or "poker"]
            if not isInt(i, 1, #(list or {})) then return false, "invalid_choice" end
            local it = list[i]
            if it.sold then return false, "sold" end
            if run.fichas < it.price then return false, "insufficient_fichas" end
            if kind == "relic" and R.hasRelic(run, it.id) then return false, "already_owned" end
            run.fichas = run.fichas - it.price
            it.sold = true
            if kind == "card" then R.addCard(run, profile(), it)
            elseif kind == "relic" then R.addRelic(run, it.id)
            else R.addPoker(run, it) end
            emit("shop_buy", {user = uid, kind = kind, id = it.id or it.mod}, uid)
        elseif kind == "heal" then
            local cost = R.hasRelic(run, "balanza") and 28 or 35
            if st.healed or run.hp >= run.max then return false, "not_available" end
            if run.fichas < cost then return false, "insufficient_fichas" end
            run.fichas = run.fichas - cost
            st.healed = true
            run.hp = math.min(run.max, run.hp + 15)
            emit("shop_buy", {user = uid, kind = "heal"}, uid)
        elseif kind == "remove" then
            if st.removed then return false, "not_available" end
            if not isInt(a.card, 1, #run.cards) or #run.cards <= 10 then return false, "invalid_card" end
            if run.fichas < st.stock.removePrice then return false, "insufficient_fichas" end
            run.fichas = run.fichas - st.stock.removePrice
            st.removed = true
            run.removals = (run.removals or 0) + 1
            R.removeCard(run, a.card)
            emit("shop_buy", {user = uid, kind = "remove"}, uid)
        else
            return false, "invalid_action"
        end
    else
        return false, "unknown_action"
    end
    if shopDone(state) then afterNode(state) end
    return true
end

local function actEvent(state, uid, a)
    if state.phase ~= "event" or not state.event then return false, "wrong_phase" end
    local ev = state.event
    if a.type == "event_vote" then
        if ev.stage ~= "vote" then return false, "wrong_phase" end
        if not isInt(a.index, 1, #ev.opts) then return false, "invalid_choice" end
        ev.votes[uid] = a.index
        emit("event_vote", {user = uid, index = a.index}, uid)
        local all = true
        for _, u in ipairs(state.order) do
            if not state.players[u].away and not ev.votes[u] then all = false end
        end
        if all then resolveEvent(state) end
        return true
    elseif a.type == "event_sub" then
        if ev.stage ~= "result" then return false, "wrong_phase" end
        local sub = ev.subs[uid]
        if not sub or sub.done then return false, "already_done" end
        local run = state.players[uid].run
        if sub.mode == "pick" then
            if not isInt(a.index, 1, #sub.choices) then return false, "invalid_choice" end
            R.addCard(run, profile(), sub.choices[a.index])
            ev.results[uid].text = (ev.results[uid].text or "") .. " Te quedas con " .. C.byId[sub.choices[a.index].id].name .. "."
            sub.done = true
        else
            if not isInt(a.index, 1, #run.cards) then return false, "invalid_choice" end
            local text, _, cardId = R.resolveEvent(run, profile(), sub.after or "offer_card", a.index)
            ev.results[uid].text = text
            ev.results[uid].card = cardId
            sub.done = true
        end
        local all = true
        for _, u in ipairs(state.order) do
            local s = ev.subs[u]
            if s and not s.done and not state.players[u].away then all = false end
        end
        if all then
            ev.allDone = true
        end
        return true
    elseif a.type == "event_continue" then
        if ev.stage ~= "result" then return false, "wrong_phase" end
        local sub = ev.subs[uid]
        if sub and not sub.done then return false, "pick_first" end
        state.players[uid].ready = true
        local all = true
        for _, u in ipairs(state.order) do
            local s = ev.subs[u]
            if not state.players[u].away and not state.players[u].ready then all = false end
            if s and not s.done and not state.players[u].away then all = false end
        end
        if all then eventAdvance(state) end
        return true
    end
    return false, "unknown_action"
end

local function actAbandon(state, uid)
    local p = state.players[uid]
    p.away, p.abandoned = true, true
    emit("player_left", {user = uid}, uid)
    -- si queda alguien, la expedición sigue sin él; si no, se abandona
    local left = false
    for _, u in ipairs(state.order) do if not state.players[u].abandoned then left = true end end
    if not left then finishExpedition(state, "abandoned"); return true end
    return true
end

-- Tras cualquier cambio: ¿se puede avanzar porque los ausentes ya no se esperan?
local function settle(state)
    for _ = 1, 8 do
        if state.over then return end
        local ph = state.phase
        if ph == "map" then
            local before = state.phaseN
            checkVotes(state)
            if state.phaseN == before then return end
        elseif ph == "fight" and state.fight then
            if state.fight and allEnded(state) then resolveRound(state) else return end
        elseif ph == "loot" and state.loot then
            if lootDone(state) then lootFinish(state) else return end
        elseif ph == "rest" then
            if restDone(state) then afterNode(state) else return end
        elseif ph == "shop" then
            if shopDone(state) then afterNode(state) else return end
        elseif ph == "event" and state.event then
            local ev = state.event
            if ev.stage == "vote" then
                local all, any = true, false
                for _, u in ipairs(state.order) do
                    if not state.players[u].away then
                        any = true
                        if not ev.votes[u] then all = false end
                    end
                end
                if any and all then resolveEvent(state) else return end
            else return end
        else
            return
        end
    end
end

local function clean(state)
    local fight = state.fight
    if fight then
        for _, f in pairs(fight.slices) do
            for _, s in ipairs({f.p, f.e}) do
                s.poker._sig, s.poker._res = nil, nil
            end
        end
    end
end

Coop.clean = clean

-- Resultado de una llamada: ok, error, turnReset
local function finish(state, ok, err)
    if ok then
        settle(state)
        clean(state)
    end
    return ok, err, turnReset
end

function Coop.act(state, uid, action)
    setup()
    local p = state.players[uid]
    if not p then return false, "not_a_player", false end
    if state.over then return false, "match_over", false end
    local t = action.type
    if t == "abandon" then
        local ok = actAbandon(state, uid)
        return finish(state, ok)
    end
    if p.abandoned then return false, "you_left", false end
    -- volver tras una ausencia (cualquier acción vale; «resume» solo vuelve)
    if p.away then
        p.away = false
        emit("back", {user = uid}, uid)
    end
    if t == "resume" then p.timeouts = 0; return finish(state, true) end
    p.timeouts = 0
    local wasActed = p.acted
    p.acted = true       -- antes de ejecutar: si la acción cambia de fase, setPhase lo vuelve a poner a falso
    local ok, err
    local ph = state.phase
    if ph == "fight" and inFight(state) then
        if t == "vote" or t:sub(1, 5) == "loot_" or t:sub(1, 5) == "rest_" or t:sub(1, 5) == "shop_" or t:sub(1, 6) == "event_" or t == "buy" then
            return false, "wrong_phase", false
        end
        ok, err = actFight(state, uid, action)
    elseif t == "vote" then ok, err = actVote(state, uid, action)
    elseif t == "loot_card" or t == "loot_relic" then ok, err = actLoot(state, uid, action)
    elseif t == "rest_do" or t == "rest_pick" then
        if t == "rest_do" then action = {type = "rest_do", option = action.option, card = action.card} end
        ok, err = actRest(state, uid, action)
    elseif t == "buy" or t == "shop_done" then ok, err = actShop(state, uid, action)
    elseif t == "event_vote" or t == "event_sub" or t == "event_continue" then ok, err = actEvent(state, uid, action)
    else ok, err = false, "wrong_phase" end
    if not ok then p.acted = wasActed end
    return finish(state, ok, err)
end

-- El plazo de la fase venció.
function Coop.timeout(state)
    setup()
    if state.over then return false, "match_over", false end
    -- quién no ha actuado en esta fase suma un plazo perdido
    local anyone = false
    for _, uid in ipairs(state.order) do
        local p = state.players[uid]
        if not p.away then
            local acted = p.acted
            if state.phase == "fight" and state.fight then
                acted = p.acted or state.fight.ended[uid] or state.fight.fallen[uid]
                if state.fight.fallen[uid] then p.timeouts = 0; acted = true end
            end
            if state.phase == "loot" or state.phase == "rest" or state.phase == "shop" or state.phase == "map" or state.phase == "event" then
                acted = p.acted or p.ready
            end
            if acted then anyone = true
            else
                p.timeouts = (p.timeouts or 0) + 1
                emit("timeout", {user = uid, count = p.timeouts}, uid)
                if p.timeouts >= AWAY_AFTER then
                    p.away = true
                    emit("away", {user = uid}, uid)
                end
            end
        end
    end
    local allAway = true
    for _, uid in ipairs(state.order) do if not state.players[uid].away then allAway = false end end
    if allAway and not anyone then
        -- nadie juega: se abandona la expedición (se devuelven las apuestas)
        finishExpedition(state, "abandoned")
        return finish(state, true)
    end
    local ph = state.phase
    if ph == "map" then
        resolveVotes(state, true)
    elseif ph == "fight" and state.fight then
        local fight = state.fight
        for _, uid in ipairs(state.order) do
            if not fight.fallen[uid] and not fight.ended[uid] then endPlayerTurn(state, uid) end
        end
        resolveRound(state)
    elseif ph == "loot" and state.loot then
        local loot = state.loot
        for _, uid in ipairs(state.order) do
            if not loot.cardDone[uid] then loot.cardDone[uid] = true end
        end
        while loot.turn <= loot.picks do
            local who = loot.relicOrder[loot.turn]
            local run = state.players[who].run
            local give
            for _, r in ipairs(loot.pool) do
                local taken = false
                for _, t in pairs(loot.taken) do if t == r then taken = true end end
                if not taken and not R.hasRelic(run, r) then give = r; break end
            end
            if give then R.addRelic(run, give); loot.taken[who] = give; emit("loot_relic", {user = who, id = give, auto = true}, who) end
            loot.turn = loot.turn + 1
        end
        lootFinish(state)
    elseif ph == "rest" then
        for _, uid in ipairs(state.order) do
            local p = state.players[uid]
            if p.rest and not p.rest.done then
                local run = p.run
                run.act = state.run.act
                local text, gift = R.restDo(run, profile(), "rest")
                p.rest.text, p.rest.gift, p.rest.done = text, gift, true
            end
        end
        afterNode(state)
    elseif ph == "shop" then
        afterNode(state)
    elseif ph == "event" and state.event then
        local ev = state.event
        if ev.stage == "vote" then
            resolveEvent(state)
        else
            -- los que no han elegido carta la pierden
            eventAdvance(state)
            if state.event then state.event = nil; afterNode(state) end
        end
    end
    return finish(state, true)
end

-- ---------------------------------------------------------------------------------------------
-- Crear la expedición
-- ---------------------------------------------------------------------------------------------
-- input = {specs = [{user_id, seat, deck, poker, mazo, hp}], rules = {acts, difficulty, turn_seconds, ...}}
function Coop.new(input)
    setup()
    local specs = input.specs or {}
    local N = #specs
    if N < 1 or N > 4 then return nil, "bad_player_count" end
    local rules = copy(input.rules or {})
    rules.acts = isInt(rules.acts, 1, 3) and rules.acts or 1
    rules.difficulty = (rules.difficulty == "Aprendiz" or rules.difficulty == "Experto") and rules.difficulty or "Normal"
    rules.turn_seconds = tonumber(rules.turn_seconds) or Coop.SECONDS.fight
    local state = {v = Coop.VERSION, mode = "coop", rules = rules, order = {}, players = {}, over = false,
                   stats = {duels = 0, elites = 0, bosses = 0, floors = 0}, votes = {}, phaseN = 0}
    for i, spec in ipairs(specs) do
        local uid = spec.user_id
        state.order[#state.order + 1] = uid
        state.players[uid] = {seat = spec.seat or i, run = newRun(spec, rules), away = false, timeouts = 0, acted = false}
    end
    -- el mapa y las semillas salen del azar del servidor
    local run = {act = 1, difficulty = rules.difficulty, cols = 6, tutorial = false, stats = {duels = 0, elites = 0, bosses = 0, found = {}, floors = 0}}
    run.actOrder = shuffle({1, 2, 3})
    R.genMap(run)
    state.run = run
    emit("expedition_start", {acts = rules.acts, act = 1, players = copy(state.order), difficulty = rules.difficulty})
    setMap(state)
    clean(state)
    return state, nil, turnReset
end

function Coop.events() return events end
function Coop.turnSeconds(state) return state.phase_seconds or 60 end

-- Quién «tiene el turno» (para matches.turn_user): el primero que aún tiene algo que hacer
function Coop.turnUser(state)
    if state.over then return nil end
    for _, uid in ipairs(state.order) do
        local p = state.players[uid]
        if not p.away and not p.acted and not p.ready then return uid end
    end
    for _, uid in ipairs(state.order) do if not state.players[uid].away then return uid end end
    return state.order[1]
end

return Coop
