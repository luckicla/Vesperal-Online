-- Prueba del adaptador headless con texlua/lua (5.3 o 5.4): juega duelos completos entre dos mazos del juego,
-- pasando el estado por JSON entre cada acción (como hace la Edge Function).
-- Uso: texlua scripts/test-headless.lua <carpeta game/ del juego> [partidas] [semilla]
local game = arg[1] or "/home/claude/vesperal/game"
local games = tonumber(arg[2] or "20")
local seed0 = tonumber(arg[3] or "1")
local here = (arg[0]:match("^(.*)/scripts/") or ".")
package.path = game .. "/?.lua;" .. here .. "/supabase/functions/_shared/lua/?.lua;" .. package.path

local J = require("json")
local H = require("headless")
local K = require("data.content")
local C = require("data.cards")

-- el codec de JSON conserva huecos, referencias compartidas y claves numéricas
do
    local shared = {x = 1}
    local t = {a = shared, b = shared, [2] = "dos", [5] = {1, 2, 3}, ["#raro"] = 1, ["$v"] = 2, vacio = {}, f = 1.5, s = 'q"\n\\é'}
    t.self = t
    local back = J.decode(J.encode(t))
    assert(back.a == back.b and back.a.x == 1, "ref compartida")
    assert(back.self == back, "ciclo")
    assert(back[2] == "dos" and back[5][3] == 3 and back[1] == nil, "claves numéricas")
    assert(back["#raro"] == 1 and back["$v"] == 2, "claves escapadas")
    assert(next(back.vacio) == nil and back.f == 1.5 and back.s == 'q"\n\\é', "valores")
    local sparse = J.decode(J.encode({lanes = {[2] = {id = "x"}, [4] = {id = "y"}}}))
    assert(sparse.lanes[2].id == "x" and sparse.lanes[4].id == "y" and sparse.lanes[1] == nil, "carriles con huecos")
end

local function spec(user, deck, poker, seat)
    return {user_id = user, seat = seat, deck = deck, poker = poker, mazo = K.deckById[deck].cards}
end

-- jugador sencillo: elige una carta jugable al azar, usa la baza y termina el turno
local function choose(view)
    local o = view.options
    local acts = {}
    if o.react then
        -- ventana de instantáneos: lanza uno o pasa
        for _, h in ipairs(o.hand) do
            if h.playable then
                local t = h.targets[math.random(#h.targets)]
                acts[#acts + 1] = {type = "play", index = h.index, uid = h.uid, target = (not t.none) and t or nil}
            end
        end
        if #acts == 0 or math.random() < .35 then return {type = "react_pass"} end
        return acts[math.random(#acts)]
    end
    if o.poker.canSwap and math.random() < .3 then acts[#acts + 1] = {type = "poker_swap", idx = {1, 3}} end
    for _, h in ipairs(o.hand) do
        if h.playable then
            local t = h.targets[math.random(#h.targets)]
            local target = (not t.none) and t or nil
            acts[#acts + 1] = {type = "play", index = h.index, uid = h.uid, target = target}
        end
    end
    if o.poker.canPlay and math.random() < .7 then acts[#acts + 1] = {type = "poker_play"} end
    if #acts == 0 or math.random() < .15 then return {type = "end_turn"} end
    return acts[math.random(#acts)]
end


-- Modelo mínimo del cliente: aplica las instantáneas `s` y los cambios privados en orden y debe acabar igual que la vista.
local function newModel() return {g = {}, p = {lanes = {}}, e = {lanes = {}}, priv = {p = {}, e = {}}} end
local function applyEvents(model, events)
    for _, ev in ipairs(events) do
        if ev.kind == "game_start" then
            for _, k in ipairs({"p", "e"}) do model[k] = {lanes = {}} end
            model.g = {}
        end
        if ev.kind == "priv" then
            model.priv[ev.for_side] = ev.data
        else
            local d = ev.s
            if d then
                for k, v in pairs(d.g or {}) do model.g[k] = v end
                for _, key in ipairs({"p", "e"}) do
                    local sd = d[key]
                    if sd then
                        for k, v in pairs(sd) do
                            if k == "lanes" then
                                for ln, u in pairs(v) do model[key].lanes[tonumber(ln)] = u or nil end
                            else model[key][k] = v end
                        end
                    end
                end
            end
        end
    end
end
local function checkModel(model, v, what)
    local you = v.you
    assert(model.g.round == v.round and model.g.active == v.active, what .. ": ronda/turno " .. tostring(model.g.round) .. "/" .. tostring(model.g.active) .. " vs " .. v.round .. "/" .. v.active)
    for _, key in ipairs({"p", "e"}) do
        local m, sv = model[key], v.sides[key]
        for _, k in ipairs({"hp", "max", "shield", "mana", "cap", "turns"}) do
            assert(m[k] == sv[k], what .. ": " .. key .. "." .. k .. " " .. tostring(m[k]) .. " vs " .. tostring(sv[k]))
        end
        assert(m.hand == sv.handCount and m.deck == sv.deckCount and m.disc == sv.discardCount, what .. ": contadores " .. key)
        assert(m.ph == sv.poker.handCount and m.pused == (sv.poker.used and true or false), what .. ": póker " .. key)
        for l = 1, 4 do
            local a, b = m.lanes[l], sv.lanes[tostring(l)]
            assert((a and a.uid or 0) == (b and b.uid or 0), what .. ": carril " .. key .. l)
            if a then assert(a.hp == b.hp and a.atk == b.atk and a.max == b.max, what .. ": unidad " .. key .. l) end
        end
        assert(#(m.arts or {}) == #sv.artifacts, what .. ": artefactos " .. key)
    end
    -- privado del jugador que mira: su mano debe ser la de su vista
    local pv = model.priv[you]
    assert(#pv.hand == #v.sides[you].hand, what .. ": mano privada " .. #pv.hand .. " vs " .. #v.sides[you].hand)
    for i, c in ipairs(pv.hand) do assert(c.uid == v.sides[you].hand[i].uid, what .. ": carta de la mano") end
    assert(#pv.phand == #v.sides[you].poker.hand, what .. ": mano de póker privada")
end

local decks = {"starter", "ember", "tide", "thorn", "eclipse"}
local pokers = {"clasica", "dorada", "bufon", "cristal", "hierro", "sangre", "arcanos"}
local stats = {games = 0, actions = 0, errors = 0, events = 0, series = 0, byTimeout = 0}
local U1, U2 = "user-1", "user-2"
local KNOWN = {}

for g = 1, games do
    math.randomseed(seed0 * 1000 + g)
    local d1, d2 = decks[math.random(#decks)], decks[math.random(#decks)]
    local bo = ({1, 3, 5})[(g % 3) + 1]
    local res = J.decode(H.new_match(J.encode({
        specs = {spec(U1, d1, pokers[math.random(#pokers)], 1), spec(U2, d2, pokers[math.random(#pokers)], 2)},
        rules = {best_of = bo}, seed = seed0 * 7919 + g})))
    assert(res.ok, "new_match: " .. tostring(res.error) .. " " .. tostring(res.message))
    local stateJson = J.encode(res.state)
    local finished, turn = res.finished, res.turn_user
    local n = 0
    -- cada jugador mantiene su modelo con los eventos que le llegan (públicos y los suyos)
    local models = {[U1] = newModel(), [U2] = newModel()}
    local function feed(events)
        for uid, m in pairs(models) do
            local mine = {}
            for _, ev in ipairs(events) do
                if ev.for_side == nil or res.state.players[ev.for_side].user_id == uid then mine[#mine + 1] = ev end
            end
            applyEvents(m, mine)
        end
    end
    feed(res.events)
    -- compensación del segundo jugador: una carta más en la mano inicial
    do
        local v1 = res.view.p
        local sec = v1.first == "p" and "e" or "p"
        assert(v1.sides[sec].handCount == v1.sides[v1.first].handCount + 1,
            "el segundo jugador debe tener una carta más: " .. v1.sides[sec].handCount .. " vs " .. v1.sides[v1.first].handCount)
        stats.secondBonus = (stats.secondBonus or 0) + 1
    end
    for uid, m in pairs(models) do
        local v = J.decode(H.view(stateJson, uid)).view
        checkModel(m, v, "inicio")
    end
    while not finished do
        n = n + 1
        assert(n < 6000, "duelo sin fin")
        local uid = turn
        local v = J.decode(H.view(stateJson, uid)).view
        assert(v.options, "el jugador activo debe tener opciones")
        if v.options.react then
            -- ventana de instantáneos: el que terminó el turno no puede actuar y el que responde solo lanza instantáneos
            local rival = uid == U1 and U2 or U1
            local r1 = J.decode(H.act(stateJson, rival, '{"type":"end_turn"}'))
            assert(not r1.ok and r1.error == "not_your_turn", "react: el rival no puede actuar: " .. tostring(r1.error))
            local r2 = J.decode(H.act(stateJson, uid, '{"type":"poker_play"}'))
            assert(not r2.ok and r2.error == "react_only", "react: solo instantáneos: " .. tostring(r2.error))
            for _, h in ipairs(v.options.hand) do
                if not h.playable then
                    local inst = v.sides[v.you].hand[h.index]
                    if not require("data.cards").byId[inst.id].instant then
                        local r3 = J.decode(H.act(stateJson, uid, J.encode({type = "play", index = h.index})))
                        assert(not r3.ok and r3.error == "react_instants_only", "react: carta no instantánea: " .. tostring(r3.error))
                        break
                    end
                end
            end
            -- si se agota el plazo, la ventana se cierra sin castigo para quien podía responder
            local r4 = J.decode(H.timeout(stateJson))
            assert(r4.ok and r4.state.timeouts[v.you] == 0 and not r4.state.react, "react: el plazo cierra la ventana")
            stats.reactChecks = (stats.reactChecks or 0) + 1
        end
        -- la vista nunca lleva la mano del rival
        local foe = v.sides[v.you == "p" and "e" or "p"]
        assert(foe.hand == nil and foe.poker.hand == nil, "se filtra la mano del rival")
        assert(foe.deck == nil and foe.discard == nil and foe.poker.deck == nil and foe.poker.nextMult == nil, "se filtra el mazo del rival")
        local action = choose(v)
        local out = J.decode(H.act(stateJson, uid, J.encode(action)))
        if not out.ok then
            stats.errors = stats.errors + 1
            KNOWN[out.error] = (KNOWN[out.error] or 0) + 1
            -- una acción ilegal no cambia nada: se sigue con otra más segura
            out = J.decode(H.act(stateJson, uid, J.encode({type = "end_turn"})))
            assert(out.ok, "end_turn falla: " .. tostring(out.error) .. " " .. tostring(out.message))
        end
        stats.actions = stats.actions + 1
        stats.events = stats.events + #out.events
        -- el cliente lee JSON normal: ningún evento ni vista puede llevar tablas compartidas ({"$id"}/{"$ref"})
        assert(not J.encode(out.events):find('"$ref"', 1, true), "evento con tabla compartida")
        assert(not J.encode(out.view):find('"$ref"', 1, true), "vista con tabla compartida")
        for _, ev in ipairs(out.events) do
            if ev.kind == "react_start" then stats.reacts = (stats.reacts or 0) + 1 end
            if ev.kind == "wait" then stats.waits = (stats.waits or 0) + 1 end
        end
        stateJson = J.encode(out.state)
        res.state = out.state
        feed(out.events)
        for uid, m in pairs(models) do
            local v = J.decode(H.view(stateJson, uid)).view
            if not out.finished or true then
                -- al terminar la serie el estado ya no tiene duelo vivo: se compara igualmente (el último duelo)
                checkModel(m, v, "acción " .. n)
            end
        end
        finished, turn = out.finished, out.turn_user
        if finished then
            assert(out.winner_user and out.loser_user and out.winner_user ~= out.loser_user, "ganador")
            stats.series = stats.series + 1
            if out.result.reason == "timeout" then stats.byTimeout = stats.byTimeout + 1 end
        end
    end
    stats.games = stats.games + 1
end

-- Juego optimista (cliente nuevo): la vista trae `uid` (último identificador de carta) y, por lado, `sim` (cartas y
-- hechizos jugados este turno, maná máximo extra; `rs` solo en el tuyo). Con eso, las reglas del juego aplicadas a lo que
-- ve el jugador predicen exactamente los eventos de sus jugadas que no roban ni tiran dados.
do
    local F = require("logic.fight")
    math.randomseed(7)
    local res = J.decode(H.new_match(J.encode({specs = {spec(U1, "starter", "clasica", 1), spec(U2, "ember", "clasica", 2)}, rules = {best_of = 1}})))
    local state = res.state
    local checked, same = 0, 0
    for _ = 1, 60 do
        local who = res.turn_user or state.players[state.f.active].user_id
        local v = J.decode(H.view(J.encode(state), who)).view
        assert(type(v.uid) == "number", "vista sin uid")
        local mine, foe = v.sides[v.you], v.sides[v.you == "p" and "e" or "p"]
        assert(type(mine.sim) == "table" and type(mine.sim.rs) == "table", "sim propio")
        assert(type(foe.sim) == "table" and foe.sim.rs == nil, "sim del rival sin rs")
        local act = {type = "end_turn"}
        if v.options and not v.react then
            for _, o in ipairs(v.options.hand) do
                if o.playable and o.targets[1] then
                    local t = o.targets[1]
                    act = {type = "play", index = o.index, uid = o.uid, target = (not t.none) and t or nil}
                    break
                end
            end
        elseif v.react then act = {type = "react_pass"} end
        if act.type == "play" then
            -- tablero como lo reconstruye el cliente (sin mazo ni mano del rival)
            local function side(sv, own)
                local s = {key = sv.key, hp = sv.hp, max = sv.max, shield = sv.shield, mana = sv.mana, cap = sv.cap, turns = sv.turns,
                    lanes = {}, artifacts = sv.artifacts or {}, rule = sv.rule or {}, mods = sv.mods, deck = own and sv.deck or {},
                    discard = own and sv.discard or {}, hand = own and sv.hand or {},
                    poker = {hand = own and sv.poker.hand or {}, deck = {}, discard = {}, used = sv.poker.used, swapsLeft = sv.poker.swapsLeft,
                             bonus = sv.poker.bonus, played = sv.poker.played, streak = sv.poker.streak},
                    playsThisTurn = sv.sim.plays, spellsThisTurn = sv.sim.spells, capBonus = sv.sim.capBonus, rs = sv.sim.rs or {}}
                if not own then for i = 1, sv.handCount do s.hand[i] = {uid = -i, id = "back"} end end
                for k, u in pairs(sv.lanes) do if type(u) == "table" then s.lanes[tonumber(k)] = u end end
                return s
            end
            local g = {uid = v.uid, round = v.round, active = v.active, first = v.first, enemyId = "pvp"}
            g[v.you] = side(mine, true)
            g[v.you == "p" and "e" or "p"] = side(foe, false)
            local pred, risky = {}, false
            local rnd = F.random
            F.random = function(a, b) risky = true; if a == nil then return .5 end; return b and a or 1 end
            F.setEnv({emit = function(k, d)
                if k == "draw" or k == "reshuffle" or k == "hand_swap" or k == "outcome" then risky = true end
                pred[#pred + 1] = k .. ":" .. tostring(d.lane) .. ":" .. tostring(d.n)
            end, wait = function() end})
            local okp = pcall(F.play, g, g[v.you], act.index, act.target)
            F.random = rnd
            local out = J.decode(H.act(J.encode(state), who, J.encode(act)))   -- (vuelve a poner el entorno del servidor)
            if okp and not risky and not g.outcome then
                local got = {}
                for _, ev in ipairs(out.events) do
                    if ev.kind ~= "wait" and ev.kind ~= "priv" and not (ev.for_side and ev.for_side ~= v.you) then
                        got[#got + 1] = ev.kind .. ":" .. tostring(ev.data.lane) .. ":" .. tostring(ev.data.n)
                    end
                end
                checked = checked + 1
                local ok = #got >= #pred
                for i = 1, #pred do if pred[i] ~= got[i] then ok = false end end
                if ok and out.view.uid == g.uid then same = same + 1
                else print("predicción distinta: " .. table.concat(pred, " ") .. " | " .. table.concat(got, " ")) end
            end
            if not out.ok then break end
            state, res = out.state, out
        else
            local out = J.decode(H.act(J.encode(state), who, J.encode(act)))
            if not out.ok then break end
            state, res = out.state, out
        end
        if res.finished then break end
    end
    print(string.format("juego optimista: %d jugadas predecibles, %d idénticas al servidor", checked, same))
    assert(checked > 0 and same == checked, "la predicción del cliente no coincide con el servidor")
end

-- tiempo agotado: 3 seguidos = derrota
do
    math.randomseed(99)
    local res = J.decode(H.new_match(J.encode({specs = {spec(U1, "starter", "clasica", 1), spec(U2, "ember", "clasica", 2)}, rules = {best_of = 1}})))
    local sj, last = J.encode(res.state), res
    for _ = 1, 10 do
        local o = J.decode(H.timeout(sj))
        assert(o.ok, "timeout")
        sj = J.encode(o.state)
        last = o
        if o.finished then break end
    end
    -- con 3 tiempos seguidos del mismo jugador pierde; si se alternan, la partida sigue, pero no más de 10 pasos
    print("timeouts: finished=" .. tostring(last.finished) .. " reason=" .. tostring(last.result and last.result.reason))
    -- rendirse
    local out = J.decode(H.act(J.encode(res.state), U2, J.encode({type = "surrender"})))
    assert(out.ok and out.finished and out.winner_user == U1, "rendición")
    -- acción de quien no es jugador / fuera de turno
    local bad = J.decode(H.act(J.encode(res.state), "intruso", J.encode({type = "end_turn"})))
    assert(not bad.ok and bad.error == "not_a_player")
    local wrong = res.turn_user == U1 and U2 or U1
    local bad2 = J.decode(H.act(J.encode(res.state), wrong, J.encode({type = "end_turn"})))
    assert(not bad2.ok and bad2.error == "not_your_turn", "turno ajeno: " .. tostring(bad2.error))
    local bad3 = J.decode(H.act(J.encode(res.state), res.turn_user, '{"type":"play","index":99}'))
    assert(not bad3.ok and bad3.error == "invalid_card")
    local bad4 = J.decode(H.act(J.encode(res.state), res.turn_user, '{"type":"nope"}'))
    assert(not bad4.ok)
end

-- acabados de las cartas (0049): el rival los ve en la vista; estilos y cartas desconocidos se descartan
do
    local sa = spec("a", "starter", "clasica", 1)
    sa.cos = {s4_6 = {foil = "eclipse", full = true}, s1_7 = {foil = "gold"}, nope = {foil = "gold"}, s1_1 = {foil = "hacker"}}
    local r = J.decode(H.new_match(J.encode({specs = {sa, spec("b", "ember", "clasica", 2)}, rules = {best_of = 1}, seed = 3})))
    assert(r.ok, "duelo con acabados")
    for _, k in ipairs({"p", "e"}) do
        local c = r.view[k].players.p.cos
        assert(c and c.s4_6.foil == "eclipse" and c.s4_6.full == true and c.s1_7.foil == "gold", "el rival ve los acabados")
        assert(c.nope == nil and c.s1_1 == nil, "carta o estilo desconocido descartado")
        assert(r.view[k].players.e.cos == nil, "sin acabados no hay cos")
    end
end

print(string.format("duelos de serie: %d · acciones: %d · eventos: %d · acciones rechazadas: %d · fin por tiempo: %d",
    stats.series, stats.actions, stats.events, stats.errors, stats.byTimeout))
print(string.format("ventanas de instantáneos: %d (comprobadas %d) · pausas guardadas: %d", stats.reacts or 0, stats.reactChecks or 0, stats.waits or 0))
assert((stats.reactChecks or 0) > 0, "no se probó ninguna ventana de instantáneos")
assert((stats.waits or 0) > 0, "no se guardan las pausas")
for k, v in pairs(KNOWN) do print("  rechazo " .. k .. " x" .. v) end
print("OK")
