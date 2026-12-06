-- Todos contra todos (FFA) de Vesperal Online: 3 a 8 jugadores, cada uno con su mesa de 4 carriles.
--
-- Reglas (todas salen de aquí; el servidor y las pruebas usan este mismo archivo, sin pantalla):
--   * Turnos en orden (un orden al azar que no cambia). Es el duelo de siempre -maná, cartas, póker, criaturas que
--     atacan al final del turno- pero cada turno eliges A QUIÉN apuntas: tus hechizos, tu baza de póker y el ataque
--     de tus criaturas van contra ese rival (el carril N de tu mesa se enfrenta al carril N de la suya). Puedes
--     repartir: cada acción lleva su propio rival (`foe`). Con `target = "ring"` el rival es siempre el siguiente
--     jugador vivo y no se elige.
--   * Eliminación: a 0 de vida sales de la partida (tu mesa desaparece). La clasificación es el orden inverso de
--     eliminación (el último en pie es 1.º). Quien te elimina cobra un botín (cura y roba cartas) y cuenta una baja.
--   * Guardia (contra «todos a por el mismo»): entre dos turnos tuyos, los rivales no pueden quitarte más de
--     `guard_pct` % de tu vida máxima con golpes a tu héroe; lo que pasa de ahí se disipa (la vida se recupera sola
--     en el cálculo, nunca se reparte a otro). Las criaturas sí se pueden matar sin tope, y la guardia no frena un
--     golpe que ya te mataría porque te quedas sin vida antes del tope.
--   * Muerte súbita: pasada la ronda `sudden_round` (por defecto 8 con 3-4 jugadores, 7 con 5-6 y 6 con 7-8), al empezar la ronda todos
--     pierden a la vez 2 x (ronda - sudden_round) de vida (sin escudo). Nadie puede alargar la partida para siempre.
--   * Orden de turno compensado: los puestos tardíos roban más cartas iniciales (+1 cada 2 puestos) y tienen algo más de
--     vida (M.HP_COMP); la ronda 1 es de calentamiento: nadie puede dañar a un héroe (entran todos en igualdad).
--   * Desconexión: cada plazo de turno vencido pasa el turno (tus criaturas atacan al rival de siempre); tres
--     seguidos y quedas eliminado. Rendirse elimina al instante.
--   * Bote de apuestas: 20 % por bajas y 80 % por puesto (ver M.LADDER). Se guarda en `state.payout_bp`
--     (puntos básicos, suman 10000) para que el servidor lo reparta en SQL.
--
-- Estado y eventos son tablas de Lua puras (el adaptador del servidor las pasa por JSON). Los lados de los jugadores
-- se numeran 1..n (orden de asiento). Dentro de cada acción se monta un «marco» de duelo normal (lado "p" = quien
-- actúa, "e" = su rival) para ejecutar logic/fight.lua tal cual, y los eventos se traducen a números de jugador.
local C = require("data.cards")
local P = require("data.poker")
local K = require("data.content")
local F = require("logic.fight")

local M = {}
M.VERSION = 1
M.MIN_PLAYERS, M.MAX_PLAYERS = 2, 8          -- el servidor exige 3-8; con 2 también funciona (pruebas)
M.BIG = 1000000

M.DEFAULTS = {guard_pct = 40, bounty = true, target = "free"}   -- sudden_round: M.autoSudden(n)
-- Vida de la mesa según jugadores (con más rivales cada uno recibe menos golpes seguidos, pero la partida dura más)
M.HP_SCALE = {[2] = 1, [3] = .9, [4] = .8, [5] = .72, [6] = .66, [7] = .62, [8] = .58}
-- Reparto del 80 % «por puesto» (puntos básicos sobre 10000; suman 10000 y se escalan a 0.8)
M.LADDER = {
    [2] = {10000, 0},
    [3] = {7000, 3000, 0},
    [4] = {6000, 3000, 1000, 0},
    [5] = {5500, 2750, 1750, 0, 0},
    [6] = {5000, 2500, 1500, 1000, 0, 0},
    [7] = {4800, 2400, 1600, 1200, 0, 0, 0},
    [8] = {4500, 2500, 1700, 1300, 0, 0, 0, 0},
}
M.WARMUP_ROUNDS = 1          -- rondas en las que los héroes no reciben daño (todos entran a la mesa en igualdad)
M.KILL_POOL_PCT = 20          -- % del bote que se reparte según las bajas
M.BOUNTY_HEAL_PCT = 20        -- % de vida máxima que cura el botín
M.BOUNTY_DRAW = 2             -- cartas que roba el botín
M.MAX_TURNS = 900             -- tope de seguridad (turnos de todos); si se alcanza, gana quien tenga más vida

-- ---------------------------------------------------------------------------------------------
-- Utilidades
-- ---------------------------------------------------------------------------------------------
local unpack = table.unpack or unpack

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
M.copy = copy

local function isInt(n, lo, hi) return type(n) == "number" and n % 1 == 0 and n >= lo and n <= hi end
local function clampInt(v, lo, hi, def)
    if type(v) ~= "number" or v ~= v then return def end
    v = math.floor(v + .5)
    return math.max(lo, math.min(hi, v))
end

-- Ronda desde la que empieza la muerte súbita si las normas no la fijan: antes con más jugadores (hay más turnos por ronda)
function M.autoSudden(n)
    return n <= 4 and 8 or (n <= 6 and 7 or 6)
end

function M.normRules(rules, n)
    rules = type(rules) == "table" and rules or {}
    local d = M.DEFAULTS
    local r = {
        sudden_round = clampInt(rules.sudden_round, 4, 30, M.autoSudden(n or 4)),
        guard_pct = clampInt(rules.guard_pct, 20, 100, d.guard_pct),
        bounty = rules.bounty ~= false,
        target = rules.target == "ring" and "ring" or "free",
        bet = clampInt(rules.bet, 0, 100000, 0),
        turn_seconds = clampInt(rules.turn_seconds, 15, 300, 90),
        hp = type(rules.hp) == "number" and clampInt(rules.hp, 10, 200, 40) or nil,
    }
    return r
end

-- ---------------------------------------------------------------------------------------------
-- Eventos
-- ---------------------------------------------------------------------------------------------
-- Cada evento: {kind, data, to = índice de jugador | nil (todos)}. Los lados "p"/"e" del marco se traducen a jugadores.
local EV = {}
local CUR = {p = nil, e = nil}
local MAX_EVENTS = 3000

local function tr(v)
    if v == "p" then return CUR.p elseif v == "e" then return CUR.e end
    return v
end

local function translate(data)
    local out = copy(data) or {}
    if out.side ~= nil then out.side = tr(out.side) end
    if out.hero ~= nil then out.hero = tr(out.hero) end
    if out.hand ~= nil then out.hand = tr(out.hand) end
    if out.poker ~= nil and type(out.poker) ~= "table" then out.poker = tr(out.poker) end
    for _, k in ipairs({"to", "from", "target"}) do
        local r = out[k]
        if type(r) == "table" then
            if r.side ~= nil then r.side = tr(r.side) end
            if r.hero ~= nil then r.hero = tr(r.hero) end
            if r.hand ~= nil then r.hand = tr(r.hand) end
            if r.poker ~= nil then r.poker = tr(r.poker) end
        end
    end
    return out
end

local function emit(kind, data, to)
    if #EV >= MAX_EVENTS then return end
    EV[#EV + 1] = {kind = kind, data = data or {}, to = to}
end

-- Eventos del motor del duelo (fight.lua): privados los robos (solo ve la carta su dueño)
local ENV = {
    emit = function(kind, data)
        local d = translate(data)
        if (kind == "draw" or kind == "hand_swap") and d.side and d.inst then
            emit(kind, d, d.side)
        elseif kind == "relic" then
            return
        else
            emit(kind, d)
        end
    end,
    wait = function() end,
}

local function begin()
    EV = {}
    CUR = {p = nil, e = nil}
    F.setEnv(ENV)
end

local function finishCall()
    F.setEnv(nil)
    local out = EV
    EV = {}
    return out
end

-- ---------------------------------------------------------------------------------------------
-- Construcción
-- ---------------------------------------------------------------------------------------------
local PVP_ENEMY = {id = "ffa", act = 1, kind = "duel", name = "ffa", hp = 1, deck = {}, rule = {}}

local function buildSide(spec, hp, extraCards)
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
    hp = hp or hero.hp
    local run = {deck = deckId, pokerDeck = pdeck.id, cards = cards, hp = hp, max = hp, relics = {}, poker = poker, mode = "pvp"}
    local f = F.new(run, PVP_ENEMY, "Normal", nil)
    local side = f.p
    for _ = 1, extraCards or 0 do F.draw(f, side, true) end
    return side
end

local function shuffled(n)
    local t = {}
    for i = 1, n do t[i] = i end
    for i = n, 2, -1 do
        local j = F.random(i)
        t[i], t[j] = t[j], t[i]
    end
    return t
end

local function aliveCount(S)
    local c = 0
    for i = 1, S.n do if S.players[i].alive then c = c + 1 end end
    return c
end
M.aliveCount = aliveCount

local function indexOfUser(S, user_id)
    for i = 1, S.n do if S.players[i].user_id == user_id then return i end end
    return nil
end
M.indexOfUser = indexOfUser

-- siguiente jugador vivo después de `a` (en el orden de turnos); nil si no hay otro
local function ringNext(S, a)
    local pos
    for k, i in ipairs(S.order) do if i == a then pos = k end end
    if not pos then return nil end
    local n = #S.order
    for d = 1, n - 1 do
        local i = S.order[((pos - 1 + d) % n) + 1]
        if S.players[i].alive and i ~= a then return i end
    end
    return nil
end

-- rival por defecto de `a`: el último que eligió si sigue vivo; si no, el siguiente en el orden
local function defaultFoe(S, a)
    if S.rules.target == "ring" then return ringNext(S, a) end
    local f = S.players[a].focus
    if f and f ~= a and S.players[f] and S.players[f].alive then return f end
    return ringNext(S, a)
end
M.defaultFoe = defaultFoe

-- Cartas iniciales de más según el puesto en el orden de turnos (compensa que los últimos juegan con más información
-- y los primeros reciben menos golpes antes de poner mesa)
M.COMP_EVERY = 2
function M.extraCards(pos, n)
    if M.COMP_EVERY <= 0 then return 0 end
    return math.floor((pos - 1) / M.COMP_EVERY)
end
-- Maná de más en su primer turno (se suma como el «maná guardado» del juego): +1 por puesto tardío, hasta MANA_COMP_MAX
M.MANA_COMP_MAX = 0
-- Vida de más por puesto tardío (sin norma `hp`), medida con simulaciones: el primero en jugar tiene ventaja de ritmo
M.HP_COMP = {[3] = 1}
function M.extraMana(pos, n)
    return math.min(M.MANA_COMP_MAX, math.max(0, pos - 1))
end

-- Estado inicial. specs = [{user_id, seat, deck, poker, mazo, hp?}] (en orden de asiento). Devuelve S, eventos.
function M.new(specs, rules)
    begin()
    local n = #specs
    if n < M.MIN_PLAYERS or n > M.MAX_PLAYERS then finishCall(); error("need_players") end
    local S = {
        v = M.VERSION, mode = "ffa", rules = M.normRules(rules, n), n = n,
        players = {}, sides = {}, order = shuffled(n), pos = 1, round = 1, uid = 0, over = false,
        elim = {}, turns = 0, active = nil,
    }
    local posOf = {}
    for k, i in ipairs(S.order) do posOf[i] = k end
    local scale = M.HP_SCALE[n] or .75
    for i, spec in ipairs(specs) do
        S.players[i] = {user_id = spec.user_id, seat = spec.seat or i, alive = true, kills = 0, timeouts = 0, lost = 0,
                        place = nil, focus = nil}
        local hero = K.deckById[K.deckById[spec.deck] and spec.deck or "starter"]
        local hp
        if S.rules.hp then hp = S.rules.hp
        elseif spec.hp then hp = spec.hp
        else hp = math.max(10, math.floor((hero.hp or 40) * scale + .5)) end
        local extra = M.extraCards(posOf[i], n)
        local side = buildSide(spec, hp, extra)
        local hc = math.floor((M.HP_COMP[n] or 0) * (posOf[i] - 1) + .5)
        if hc > 0 and not S.rules.hp then side.hp, side.max = side.hp + hc, side.max + hc end
        local em = M.extraMana(posOf[i], n)
        if em > 0 then side.rs = side.rs or {}; side.rs.carry = em end
        -- los identificadores de carta no deben coincidir entre jugadores
        local shift = i * 1000
        for _, list in ipairs({side.deck, side.hand, side.discard}) do
            for _, inst in ipairs(list) do if inst.uid then inst.uid = inst.uid + shift end end
        end
        S.sides[i] = side
    end
    S.uid = (n + 2) * 1000
    emit("match_start", {n = n, order = copy(S.order), rules = copy(S.rules)})
    S.pos = 0
    M._advance(S)
    return S, finishCall()
end

-- ---------------------------------------------------------------------------------------------
-- Guardia
-- ---------------------------------------------------------------------------------------------
local function guardCap(S, i)
    local mx = S.sides[i].max
    return math.max(8, math.ceil(mx * S.rules.guard_pct / 100))
end
local function guardLeft(S, i)
    -- con solo dos en pie ya no hay nadie contra quien protegerse: es un duelo
    if aliveCount(S) <= 2 then return M.BIG end
    -- ronda de calentamiento: nadie puede dañar a un héroe antes de que todos hayan jugado un turno
    if S.round <= M.WARMUP_ROUNDS then return 0 end
    return math.max(0, guardCap(S, i) - (S.players[i].lost or 0))
end
M.guardCap, M.guardLeft = guardCap, guardLeft

-- ---------------------------------------------------------------------------------------------
-- Eliminación y final
-- ---------------------------------------------------------------------------------------------
local finishGame

local function bountyFor(S, a, b)
    -- botín al que elimina: cura y roba cartas (marco con el eliminado como rival, que ya no importa)
    local sa = S.sides[a]
    if not S.rules.bounty or S.players[a].alive == false then return end
    local healN = math.max(1, math.floor(sa.max * M.BOUNTY_HEAL_PCT / 100 + .5))
    local drawn = 0
    local f = {uid = S.uid, round = 1, active = "p", enemyId = "ffa", difficulty = "Normal", first = "p", p = sa, e = S.sides[b]}
    sa.key, S.sides[b].key = "p", "e"
    CUR = {p = a, e = b}
    local before = sa.hp
    F.heal(f, sa, healN)
    for _ = 1, M.BOUNTY_DRAW do if F.draw(f, sa) then drawn = drawn + 1 end end
    S.uid = f.uid
    sa.key, S.sides[b].key = nil, nil
    emit("bounty", {player = a, victim = b, heal = sa.hp - before, draw = drawn})
end

local function eliminate(S, b, killer, reason)
    local pl = S.players[b]
    if not pl.alive then return end
    pl.alive = false
    pl.place = aliveCount(S) + 1          -- puesto: los que seguían vivos (incluido él) ... se calcula tras marcar
    S.elim[#S.elim + 1] = b
    local sd = S.sides[b]
    sd.hp = math.min(sd.hp, 0)
    sd.shield, sd.mana = 0, 0
    sd.lanes, sd.artifacts, sd.hand, sd.deck, sd.discard = {}, {}, {}, {}, {}
    sd.poker.hand, sd.poker.deck, sd.poker.discard = {}, {}, {}
    emit("eliminated", {player = b, by = killer, reason = reason, place = pl.place})
    if killer and killer ~= b and S.players[killer].alive then
        S.players[killer].kills = S.players[killer].kills + 1
        bountyFor(S, killer, b)
    end
    if aliveCount(S) <= 1 then finishGame(S, reason) end
end
M._eliminate = eliminate

-- Reparto del bote (puntos básicos). ranking = [{player, place, kills}] ordenado por puesto.
function M.payoutBp(n, ranking)
    local ladder = M.LADDER[n] or M.LADDER[8]
    local totalKills = 0
    for _, r in ipairs(ranking) do totalKills = totalKills + r.kills end
    local killPool = totalKills > 0 and M.KILL_POOL_PCT * 100 or 0
    local placePool = 10000 - killPool
    local bp, sum = {}, 0
    for k, r in ipairs(ranking) do
        local v = math.floor(placePool * (ladder[k] or 0) / 10000)
        if totalKills > 0 then v = v + math.floor(killPool * r.kills / totalKills) end
        bp[k] = v
        sum = sum + v
    end
    bp[1] = bp[1] + (10000 - sum)          -- el resto, al primero
    return bp
end

-- Lo que cobra cada puesto de un bote (el resto al primero), igual que el SQL (escrow_settle).
function M.amounts(pot, bp)
    local out, sum = {}, 0
    for k, v in ipairs(bp) do
        out[k] = math.floor(pot * v / 10000)
        sum = sum + out[k]
    end
    if out[1] then out[1] = out[1] + (pot - sum) end
    return out
end

finishGame = function(S, reason)
    if S.over then return end
    S.over = true
    -- el último en pie es 1.º; el resto, por orden inverso de eliminación
    local winner
    for i = 1, S.n do if S.players[i].alive then winner = i end end
    if not winner then
        -- (no debería pasar) gana el último eliminado
        winner = S.elim[#S.elim]
    end
    local ranking = {}
    S.players[winner].place = 1
    ranking[1] = {player = winner, place = 1, kills = S.players[winner].kills}
    for k = #S.elim, 1, -1 do
        local i = S.elim[k]
        if i ~= winner then
            local place = #ranking + 1
            S.players[i].place = place
            ranking[place] = {player = i, place = place, kills = S.players[i].kills}
        end
    end
    local bp = M.payoutBp(S.n, ranking)
    S.ranking, S.payout_bp, S.payout_user = {}, {}, {}
    for k, r in ipairs(ranking) do
        local pl = S.players[r.player]
        r.user_id = pl.user_id
        r.bp = bp[k]
        r.hp = math.max(0, S.sides[r.player].hp)
        S.ranking[k] = r
        S.payout_user[pl.user_id] = bp[k]
    end
    S.payout_bp = bp
    S.result = {reason = reason or "normal", rounds = S.round, winner = winner, pot = (S.rules.bet or 0) * S.n,
                ranking = copy(S.ranking)}
    S.result.amounts = M.amounts(S.result.pot, bp)
    for k, r in ipairs(S.result.ranking) do r.gold = S.result.amounts[k] end
    emit("game_end", copy(S.result))
end

-- ---------------------------------------------------------------------------------------------
-- Marco de duelo (jugador a contra rival b)
-- ---------------------------------------------------------------------------------------------
-- fn(f, sa, sb) ejecuta reglas del duelo. La vida de b pasa por la guardia: si el tope le impide morir en esta acción se
-- le pone una vida enorme de mentira y al terminar se aplica solo lo permitido.
local function frame(S, a, b, fn, opts)
    opts = opts or {}
    local sa, sb = S.sides[a], S.sides[b]
    local f = {uid = S.uid, round = 1, active = "p", enemyId = "ffa", difficulty = "Normal", first = "p", p = sa, e = sb}
    local fromEv = #EV + 1
    local h, mx = sb.hp, sb.max
    local allow = guardLeft(S, b)
    if opts.nonlethal then allow = math.min(allow, math.max(0, h - 1)) end
    local virt = (not opts.self) and allow < h
    sa.key, sb.key = "p", "e"
    CUR = {p = a, e = b}
    if virt then sb.hp, sb.max = M.BIG, M.BIG end
    local ok, r1, r2 = pcall(fn, f, sa, sb)
    -- restaurar
    S.uid = f.uid
    local lost = 0
    if virt then
        local net = sb.hp - M.BIG
        sb.max = mx
        if net >= 0 then
            sb.hp = math.min(mx, h + net)
        else
            local loss = -net
            lost = math.min(loss, allow)
            sb.hp = h - lost
            -- recorta los golpes que ya no caben y avisa de lo disipado
            local left = lost
            for i = fromEv, #EV do
                local e = EV[i]
                if e.kind == "hero_damage" and e.data.side == b then
                    local n = e.data.n or 0
                    local k = math.min(n, left)
                    left = left - k
                    e.data.n = k
                    e.data.cut = (e.data.cut or 0) + (n - k)
                end
            end
            if loss > lost then emit("guard", {player = b, n = loss - lost}) end
        end
    else
        if not opts.self then lost = math.max(0, h - math.max(sb.hp, 0)) end
    end
    if b ~= a and not opts.self then S.players[b].lost = (S.players[b].lost or 0) + lost end
    sa.key, sb.key = nil, nil
    if not ok then error(r1, 0) end
    -- eliminaciones
    if not opts.self and S.players[b].alive and sb.hp <= 0 and b ~= a then eliminate(S, b, a, "ko") end
    -- quien actúa también puede caer (p. ej. «Al morir: 2 de daño al rival» de una criatura del rival que acaba de matar)
    if S.players[a].alive and sa.hp <= 0 then eliminate(S, a, (not opts.self) and b or nil, opts.selfReason or "self") end
    return r1, r2
end

-- ---------------------------------------------------------------------------------------------
-- Turnos
-- ---------------------------------------------------------------------------------------------
local startTurnFor

-- Muerte súbita: al empezar cada ronda pasada `sudden_round`, TODOS los vivos pierden 2 x (ronda - sudden_round) de vida a la
-- vez (así no favorece a quien juega más tarde). Caen primero los que se quedan con menos vida; si todos cayeran, gana el
-- que más vida tenía.
function M._suddenTick(S)
    if S.round <= S.rules.sudden_round then return end
    local dmg = (S.round - S.rules.sudden_round) * 2
    emit("sudden", {n = dmg, round = S.round})
    local list = {}
    for i = 1, S.n do
        if S.players[i].alive then
            local sd = S.sides[i]
            sd.shield = 0
            sd.hp = sd.hp - dmg
            emit("hero_damage", {side = i, n = dmg, soak = 0, sudden = true})
            list[#list + 1] = i
        end
    end
    table.sort(list, function(x, y)
        local hx, hy = S.sides[x].hp, S.sides[y].hp
        if hx ~= hy then return hx < hy end
        return x < y
    end)
    for _, i in ipairs(list) do
        if S.over then break end
        if S.players[i].alive and S.sides[i].hp <= 0 then
            local others = 0
            for _, j in ipairs(list) do if j ~= i and S.players[j].alive then others = others + 1 end end
            if others == 0 then S.sides[i].hp = 1; break end      -- el último en pie sobrevive
            eliminate(S, i, nil, "sudden")
        end
    end
end

-- Pasa al siguiente jugador vivo y empieza su turno (puede repetirse si alguien cae al empezar).
function M._advance(S)
    local guard = 0
    while not S.over do
        guard = guard + 1
        if guard > S.n * 3 + 3 then break end
        local n = #S.order
        local pos = S.pos
        for _ = 1, n do
            pos = pos + 1
            if pos > n then
                pos = 1
                if S.pos ~= 0 then
                    S.round = S.round + 1
                    emit("round", {round = S.round, sudden = S.round > S.rules.sudden_round})
                    M._suddenTick(S)
                    if S.over then return end
                end
            end
            if S.players[S.order[pos]].alive then break end
        end
        S.pos = pos
        S.turns = S.turns + 1
        if S.turns > M.MAX_TURNS then
            -- tope de seguridad: eliminan a todos menos el que tiene más vida
            local best, bi = -1, nil
            for i = 1, S.n do
                if S.players[i].alive and S.sides[i].hp > best then best, bi = S.sides[i].hp, i end
            end
            for i = 1, S.n do
                if S.players[i].alive and i ~= bi then eliminate(S, i, nil, "limit") end
            end
            break
        end
        if startTurnFor(S, S.order[pos]) then break end
    end
end

-- Empieza el turno de `a`. Devuelve false si cae eliminado nada más empezar (marea) y hay que pasar al siguiente.
startTurnFor = function(S, a)
    S.active = a
    S.players[a].lost = 0
    local foe = defaultFoe(S, a)
    if not foe then return true end
    emit("turn_info", {player = a, round = S.round, foe = foe, guard = guardCap(S, a)})
    -- los efectos de inicio de turno (artefactos, criaturas) nunca eliminan al rival
    frame(S, a, foe, function(f, sa) F.startTurn(f, sa) end, {nonlethal = true})
    if not S.players[a].alive or S.over then return S.over or false end
    return true
end

local function endTurnFor(S, a, foe)
    frame(S, a, foe, function(f, sa, sb)
        local pp = sa.poker
        if not pp.used and #pp.hand > 0 then
            sb.poker.bonus = sb.poker.bonus + 2
            pp.streak = 0
            emit("idle_baza", {side = a, n = 2})
        end
        F.attackPhase(f, sa)
    end)
    S.players[a].focus = foe
    if not S.over then M._advance(S) end
end

-- ---------------------------------------------------------------------------------------------
-- Acciones
-- ---------------------------------------------------------------------------------------------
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

-- El rival de una acción: `foe` puede ser el id de usuario, el número de jugador o nil (el de siempre).
local function resolveFoe(S, a, foe)
    if S.rules.target == "ring" then
        local r = ringNext(S, a)
        if not r then return nil, "no_foe" end
        return r
    end
    local idx
    if foe == nil then idx = defaultFoe(S, a)
    elseif type(foe) == "number" then idx = foe
    elseif type(foe) == "string" then idx = indexOfUser(S, foe) end
    if not idx or idx == a or not S.players[idx] or not S.players[idx].alive then return nil, "invalid_foe" end
    return idx
end

local function applyAction(S, a, act)
    local sa = S.sides[a]
    local t = act.type
    local foe, err = resolveFoe(S, a, act.foe)
    if not foe then return false, err end
    if S.players[a].focus ~= foe then
        S.players[a].focus = foe
        emit("aim", {player = a, foe = foe})
    end
    if t == "focus" then return true end
    if t == "play" then
        if not isInt(act.index, 1, #sa.hand) then return false, "invalid_card" end
        local inst = sa.hand[act.index]
        if act.uid ~= nil and act.uid ~= inst.uid then return false, "stale_action" end
        local target = cleanTarget(act.target)
        local ok, why = frame(S, a, foe, function(f, s) return F.play(f, s, act.index, target) end)
        if not ok then return false, "illegal:" .. tostring(why) end
        return true
    elseif t == "poker_swap" then
        local idx, seen = {}, {}
        if type(act.idx) ~= "table" then return false, "invalid_action" end
        for _, i in ipairs(act.idx) do
            if not isInt(i, 1, #sa.poker.hand) or seen[i] then return false, "invalid_action" end
            seen[i] = true
            idx[#idx + 1] = i
        end
        local ok, why = frame(S, a, foe, function(f, s) return F.pokerSwap(f, s, idx) end)
        if not ok then return false, "illegal:" .. tostring(why) end
        return true
    elseif t == "poker_play" then
        local ok, why = frame(S, a, foe, function(f, s) return F.pokerPlay(f, s) end)
        if not ok then return false, "illegal:" .. tostring(why) end
        return true
    elseif t == "poker_revert" then
        local ok, why = frame(S, a, foe, function(f, s) return F.pokerRevert(f, s) end)
        if not ok then return false, "illegal:" .. tostring(why) end
        return true
    elseif t == "end_turn" then
        endTurnFor(S, a, foe)
        return true
    end
    return false, "unknown_action"
end

-- Aplica la acción del usuario. Devuelve ok, error, eventos, nuevoTurno.
function M.act(S, user_id, action)
    begin()
    local a = indexOfUser(S, user_id)
    if not a then return false, "not_a_player", finishCall() end
    if S.over then return false, "match_over", finishCall() end
    if type(action) ~= "table" or type(action.type) ~= "string" then return false, "invalid_action", finishCall() end
    local pl = S.players[a]
    if not pl.alive then return false, "eliminated", finishCall() end
    local before = S.active
    local ok, err
    if action.type == "surrender" then
        eliminate(S, a, nil, "surrender")
        if not S.over and before == a then M._advance(S) end
        ok = true
    else
        if S.active ~= a then return false, "not_your_turn", finishCall() end
        local pok, r1, r2 = pcall(applyAction, S, a, action)
        if not pok then finishCall(); return false, "internal", {}, false, tostring(r1) end
        ok, err = r1, r2
        if ok then pl.timeouts = 0 end
        -- si el jugador activo cae durante su propia acción, el turno pasa al siguiente
        if not S.over and not pl.alive and S.active == a then M._advance(S) end
    end
    local evs = finishCall()
    if not ok then return false, err, evs end
    return true, nil, evs, (S.active ~= before) or S.over
end

-- El plazo del turno venció: el jugador activo pasa (y a los 3 seguidos queda eliminado).
function M.timeout(S)
    begin()
    if S.over then return false, "match_over", finishCall() end
    local a = S.active
    local pl = S.players[a]
    pl.timeouts = (pl.timeouts or 0) + 1
    emit("timeout", {player = a, count = pl.timeouts})
    local ok, err = pcall(function()
        if pl.timeouts >= 3 then
            eliminate(S, a, nil, "timeout")
            if not S.over then M._advance(S) end
        else
            local foe = defaultFoe(S, a)
            endTurnFor(S, a, foe)
        end
    end)
    local evs = finishCall()
    if not ok then return false, "internal", evs, false, tostring(err) end
    return true, nil, evs, true
end

-- Segundos de este turno: el de las normas, acotado según jugadores; el que no responde juega con menos tiempo.
function M.turnSeconds(S)
    local base = S.rules.turn_seconds or 90
    local cap = S.n <= 4 and 90 or (S.n <= 6 and 60 or 45)
    local secs = math.min(base, cap)
    local a = S.active
    if a and S.players[a] and (S.players[a].timeouts or 0) >= 1 then secs = math.min(secs, 20) end
    return secs
end

-- ---------------------------------------------------------------------------------------------
-- Vista para un jugador (sin manos ni mazos de los demás; estructura plana para el cliente)
-- ---------------------------------------------------------------------------------------------
local function unitView(u, lane)
    local o = copy(u)
    o.lane = lane
    return o
end

local function lanesList(s)
    local out = {}
    for l = 1, F.LANES do
        if s.lanes[l] then out[#out + 1] = unitView(s.lanes[l], l) end
    end
    return out
end

local function sideView(S, i, viewer)
    local s = S.sides[i]
    local mine = i == viewer
    local p = s.poker
    local v = {
        player = i, hp = math.max(0, s.hp), max = s.max, shield = s.shield, mana = s.mana, cap = s.cap, turns = s.turns,
        lanes = lanesList(s), artifacts = copy(s.artifacts), rule = copy(s.rule),
        handCount = #s.hand, deckCount = #s.deck, discardCount = #s.discard,
        poker = {used = p.used and true or false, swapsLeft = p.swapsLeft, bonus = p.bonus, played = p.played,
                 streak = p.streak or 0, handCount = #p.hand, deckCount = #p.deck, discardCount = #p.discard,
                 canRevert = mine and p.canRevert and true or false},
    }
    if mine then
        v.hand = copy(s.hand)
        v.poker.hand = copy(p.hand)
        if #p.hand > 0 then
            local ok, res = pcall(F.pokerResult, {}, s)
            if ok then v.poker.result = copy(res) end
        end
    end
    return v
end

-- Objetivos válidos de cada carta de mano contra cada rival vivo (solo para quien tiene el turno)
local function optionsFor(S, a)
    local sa = S.sides[a]
    local foes = {}
    for i = 1, S.n do if i ~= a and S.players[i].alive then foes[#foes + 1] = i end end
    local focus = defaultFoe(S, a)
    local out = {hand = {}, foes = foes, focus = focus}
    local function sig(list)
        local parts = {}
        for _, t in ipairs(list) do
            parts[#parts + 1] = (t.none and "n" or "") .. (t.hero or "") .. (t.side or "") .. (t.lane or "") .. (t.handUid or "")
        end
        return table.concat(parts, "|")
    end
    for hi, inst in ipairs(sa.hand) do
        local perFoe, sigs, differ, anyOk = {}, {}, false, false
        local cost
        for _, b in ipairs(foes) do
            local sb = S.sides[b]
            sa.key, sb.key = "p", "e"
            local f = {uid = S.uid, round = 1, active = "p", p = sa, e = sb}
            cost = F.costOf(f, sa, inst)
            local list = {}
            if cost <= sa.mana then list = F.targets(f, sa, hi) end
            sa.key, sb.key = nil, nil
            perFoe[b] = copy(list)
            sigs[b] = sig(list)
            if #list > 0 then anyOk = true end
            if sigs[b] ~= sigs[foes[1]] then differ = true end
        end
        local entry = {index = hi, uid = inst.uid, cost = cost or C.cost(inst.id, inst.up), playable = anyOk}
        if focus and perFoe[focus] then entry.targets = copy(perFoe[focus]) else entry.targets = {} end
        if differ then
            entry.by_foe = {}
            for _, b in ipairs(foes) do entry.by_foe[#entry.by_foe + 1] = {foe = b, targets = copy(perFoe[b])} end
        end
        out.hand[#out.hand + 1] = entry
    end
    local p = sa.poker
    out.poker = {
        canPlay = (not p.used) and #p.hand > 0,
        canSwap = (not p.used) and p.swapsLeft > 0 and #p.hand > 0,
        canRevert = (not p.used) and (p.canRevert and p.prevHand) and true or false,
    }
    return out
end

function M.view(S, user_id)
    local you = indexOfUser(S, user_id)
    local out = {
        v = M.VERSION, mode = "ffa", you = you, n = S.n, over = S.over or false, round = S.round,
        active = S.active, order = copy(S.order), turns = S.turns,
        rules = {sudden_round = S.rules.sudden_round, guard_pct = S.rules.guard_pct, bounty = S.rules.bounty,
                 target = S.rules.target, bet = S.rules.bet, turn_seconds = S.rules.turn_seconds},
        players = {}, sides = {},
        sudden = {from = S.rules.sudden_round + 1, on = S.round > S.rules.sudden_round,
                  dmg = math.max(2, (S.round - S.rules.sudden_round) * 2)},
        elim = copy(S.elim),
    }
    for i = 1, S.n do
        local pl = S.players[i]
        out.players[i] = {
            player = i, user_id = pl.user_id, seat = pl.seat, alive = pl.alive, place = pl.place, kills = pl.kills,
            timeouts = pl.timeouts or 0, focus = pl.focus,
            guard_cap = guardCap(S, i), guard_left = pl.alive and guardLeft(S, i) or 0,
        }
        out.sides[i] = sideView(S, i, you)
    end
    if S.over then
        out.result = copy(S.result)
    elseif you and S.players[you].alive and S.active == you then
        out.options = optionsFor(S, you)
    end
    return out
end

return M
