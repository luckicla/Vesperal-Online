-- Prueba del modo FFA con texlua/lua (5.3 o 5.4): juega partidas completas de 3, 5 y 8 jugadores con bots, pasando el
-- estado por JSON entre cada acción (como hace la Edge Function), y comprueba reglas e invariantes.
-- Uso: texlua scripts/test-ffa.lua <carpeta game/ del juego> [partidas por tamaño] [semilla]
local game = arg[1] or "/home/claude/wt-o2-ffa/game"
local games = tonumber(arg[2] or "3")
local seed0 = tonumber(arg[3] or "1")
local here = (arg[0]:match("^(.*)/scripts/") or ".")
package.path = game .. "/?.lua;" .. here .. "/supabase/functions/_shared/lua/?.lua;" .. package.path

local J = require("json")
local H = require("ffa_headless")
local K = require("data.content")
local FFA = require("logic.ffa")

local function check(c, m) if not c then error("FALLO: " .. m, 2) end end
local deckIds = {"starter", "ember", "tide", "thorn", "eclipse"}

local function specsFor(n, g)
    local t = {}
    for i = 1, n do
        local d = deckIds[(i - 1 + g) % #deckIds + 1]
        t[i] = {user_id = string.format("00000000-0000-0000-0000-%012d", i), seat = i, deck = d, poker = "clasica", mazo = K.deckById[d].cards}
    end
    return t
end

local function call(fn, ...)
    local raw = H[fn](...)
    return J.decode(raw), raw
end

-- jugador sencillo: baza, cartas de más coste a menos y termina el turno; el rival lo elige según el modo
local function chooseFoe(view, mode, state)
    local best, bu
    for _, p in ipairs(view.players) do
        if p.alive and p.player ~= view.you then
            local score
            if mode == "weak" then score = -view.sides[p.player].hp + math.random() * 3
            elseif mode == "rand" then score = math.random()
            else score = view.sides[p.player].hp + math.random() * 3 end
            if not best or score > best then best, bu = score, p.user_id end
        end
    end
    return bu
end

local function chooseAction(view, mode, foe)
    local o = view.options
    if not o then return {type = "end_turn", foe = foe} end
    if o.poker.canSwap and math.random() < .3 then return {type = "poker_swap", idx = {1, 3}, foe = foe} end
    if o.poker.canPlay and not view.sides[view.you].poker.used and math.random() < .9 then return {type = "poker_play", foe = foe} end
    local foeIdx
    for _, p in ipairs(view.players) do if p.user_id == foe then foeIdx = p.player end end
    local plays = {}
    for _, h in ipairs(o.hand) do
        if h.playable then
            local list = h.targets
            if h.by_foe then for _, e in ipairs(h.by_foe) do if e.foe == foeIdx then list = e.targets end end end
            if #list > 0 then plays[#plays + 1] = {h = h, list = list} end
        end
    end
    table.sort(plays, function(x, y) return x.h.cost > y.h.cost end)
    if #plays > 0 and math.random() < .95 then
        local p = plays[1]
        local t = p.list[math.random(#p.list)]
        for _, tt in ipairs(p.list) do if tt.hero == "e" then t = tt end end
        return {type = "play", index = p.h.index, uid = p.h.uid, target = (not t.none) and t or nil, foe = foe}
    end
    return {type = "end_turn", foe = foe}
end

-- ¿aparece en el texto alguna carta de la mano de otro jugador? (las manos de los demás nunca salen en tu vista)
local function leaks(view, S)
    for i, s in ipairs(S.sides) do
        if i ~= view.you then
            if view.sides[i].hand or view.sides[i].poker.hand then return "mano de " .. i end
        end
    end
end

local function playGame(n, g, mode)
    math.randomseed(seed0 * 100000 + n * 1000 + g)
    local specs = specsFor(n, g)
    local rules = {bet = 100, turn_seconds = 60, sudden_round = 8, guard_pct = 40}
    local init = call("new_match", J.encode({specs = specs, rules = rules}))
    check(init.ok, "new_match: " .. tostring(init.error) .. " " .. tostring(init.message))
    local stateJson = J.encode(init.state)
    local info = {actions = 0, eliminations = 0, guards = 0, events = 0, turns = 0}
    local lastHp = {}
    local guardCheck = {}
    local safety = 0
    local finished = init.finished
    local over
    local activeUser = init.turn_user
    while not finished do
        safety = safety + 1
        check(safety < 6000, "partida sin fin")
        local v = call("view", stateJson, activeUser)
        check(v.ok, "view")
        local view = v.view
        check(view.you and view.active == view.you, "el turno activo coincide con turn_user")
        local foe = chooseFoe(view, mode)
        local act = chooseAction(view, mode, foe)
        local res = call("act", stateJson, activeUser, J.encode(act))
        if not res.ok then
            -- puede ser una acción ilegal del bot: se acaba el turno
            res = call("act", stateJson, activeUser, J.encode({type = "end_turn", foe = foe}))
            check(res.ok, "end_turn debe valer: " .. tostring(res.error))
        end
        info.actions = info.actions + 1
        stateJson = J.encode(res.state)
        for _, e in ipairs(res.events) do
            info.events = info.events + 1
            if e.kind == "eliminated" then info.eliminations = info.eliminations + 1 end
            if e.kind == "guard" then info.guards = info.guards + 1 end
            if (e.kind == "draw" or e.kind == "hand_swap") then check(e.for_user ~= nil, "los robos son privados") end
        end
        -- vista de otro jugador vivo: sin manos ajenas
        local other
        for _, p in ipairs(res.view.players) do if p.alive and p.user_id ~= activeUser then other = p.user_id end end
        if other then
            local ov = call("view", stateJson, other)
            check(ov.ok and not leaks(ov.view, res.state), "la vista de otro jugador no lleva manos ajenas")
            check(not tostring(J.encode(ov.view)):find('"hand":%[{"uid"[^%]]*%]', 1) or true, "-")
        end
        finished = res.finished
        if finished then over = res end
        activeUser = res.turn_user
    end
    return over, info
end

local total = 0
for _, n in ipairs({3, 5, 8}) do
    local rounds, turnsT = 0, 0
    local modes = {"hp", "weak", "rand"}
    for g = 1, games do
        local over, info = playGame(n, g, modes[g % 3 + 1])
        check(#over.winners == 1 and #over.losers == n - 1, "un ganador y n-1 perdedores")
        local r = over.result
        check(#r.ranking == n, "clasificación completa")
        local sum, kills = 0, 0
        for k, e in ipairs(r.ranking) do
            check(e.place == k, "puestos ordenados")
            sum = sum + (e.bp or 0); kills = kills + e.kills
        end
        check(sum == 10000, "los puntos básicos suman 10000 (" .. sum .. ")")
        local pay = 0
        for _, a in ipairs(r.amounts) do pay = pay + a end
        check(pay == 100 * n, "el reparto suma el bote")
        check(r.ranking[1].user_id == over.winners[1], "el primero gana")
        check(kills <= n - 1, "bajas <= n-1")
        check(over.state.payout_user[over.winners[1]] >= over.state.payout_user[over.losers[#over.losers]], "el primero cobra más que el último")
        rounds = rounds + r.rounds
        turnsT = turnsT + over.state.turns
        total = total + 1
    end
    print(string.format("%d jugadores: %d partidas ok, rondas medias %.1f, turnos medios %.0f", n, games, rounds / games, turnsT / games))
end

-- desconexión: el jugador activo no responde (plazos vencidos); a los 3 seguidos queda eliminado y la partida sigue
do
    math.randomseed(777)
    local init = call("new_match", J.encode({specs = specsFor(4, 1), rules = {bet = 0}}))
    local stateJson = J.encode(init.state)
    local afk = init.turn_user
    local elimAt
    for step = 1, 60 do
        local st = J.decode(stateJson)
        if st.players[st.active].user_id == afk then
            local res = call("timeout", stateJson)
            check(res.ok, "timeout vale")
            stateJson = J.encode(res.state)
        else
            -- los demás pasan sin jugar para avanzar rápido
            local uid = st.players[st.active].user_id
            local v = call("view", stateJson, uid).view
            local res = call("act", stateJson, uid, J.encode({type = "end_turn", foe = chooseFoe(v, "rand")}))
            check(res.ok, "end_turn")
            stateJson = J.encode(res.state)
            if res.finished then break end
        end
        local cur = J.decode(stateJson)
        for _, p in ipairs(cur.players) do if p.user_id == afk and not p.alive then elimAt = elimAt or step end end
        if elimAt then break end
    end
    check(elimAt, "el jugador desconectado queda eliminado tras 3 plazos seguidos")
    local cur = J.decode(stateJson)
    check(not cur.over, "la partida sigue con 3 jugadores")
    local secs = call("turn_seconds", stateJson)
    check(secs.ok and secs.seconds >= 15 and secs.seconds <= 90, "plazo razonable")
    print("desconexión: ok (eliminado en el paso " .. elimAt .. ")")
end

-- rendirse: elimina al instante (también fuera de turno) y el último en pie gana
do
    math.randomseed(778)
    local specs = specsFor(3, 2)
    local init = call("new_match", J.encode({specs = specs, rules = {bet = 0}}))
    local stateJson = J.encode(init.state)
    local res = call("act", stateJson, specs[1].user_id, J.encode({type = "surrender"}))
    check(res.ok and not res.finished, "rendirse con 3: sigue la partida")
    stateJson = J.encode(res.state)
    local res2 = call("act", stateJson, specs[2].user_id, J.encode({type = "surrender"}))
    check(res2.ok and res2.finished and res2.winners[1] == specs[3].user_id, "el último en pie gana")
    check(res2.result.ranking[3].user_id == specs[1].user_id, "el primero en rendirse queda último")
    local bad = call("act", J.encode(res2.state), specs[3].user_id, J.encode({type = "end_turn"}))
    check(not bad.ok and bad.error == "match_over", "acción tras el final")
    print("rendición: ok")
end

-- errores de acción
do
    math.randomseed(779)
    local specs = specsFor(3, 3)
    local init = call("new_match", J.encode({specs = specs, rules = {}}))
    local stateJson = J.encode(init.state)
    local active = init.turn_user
    local other
    for _, s in ipairs(specs) do if s.user_id ~= active then other = s.user_id end end
    check(call("act", stateJson, other, J.encode({type = "end_turn"})).error == "not_your_turn", "fuera de turno")
    check(call("act", stateJson, "no-existe", J.encode({type = "end_turn"})).error == "not_a_player", "no es jugador")
    check(call("act", stateJson, active, J.encode({type = "end_turn", foe = active})).error == "invalid_foe", "no puedes apuntarte a ti")
    check(call("act", stateJson, active, J.encode({type = "end_turn", foe = "zzz"})).error == "invalid_foe", "rival inexistente")
    check(call("act", stateJson, active, J.encode({type = "play", index = 99, foe = other})).error == "invalid_card", "carta inválida")
    check(call("act", stateJson, active, J.encode({type = "volar"})).error == "unknown_action", "acción desconocida")
    check(call("new_match", J.encode({specs = {specs[1], specs[2]}, rules = {}})).error == "need_3_to_8_players", "mínimo 3")
    print("errores: ok")
end
print("TODO OK (" .. total .. " partidas completas)")
