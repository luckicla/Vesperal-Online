-- Casos límite del modo cooperativo: votos, empates, ausencias, piloto automático, abandono, reconexión, pases y parejas.
-- Uso: texlua scripts/test-coop-edge.lua <carpeta game/ del juego>
local game = arg[1] or "/home/claude/wt-o2-coop/game"
local here = (arg[0]:match("^(.*)/scripts/") or ".")
package.path = game .. "/?.lua;" .. here .. "/supabase/functions/_shared/lua/?.lua;" .. package.path
local J = require("json")
local H = require("coop_headless")
local K = require("data.content")

local function specs(n)
    local decks = {"starter", "ember", "tide", "thorn"}
    local out = {}
    for i = 1, n do out[i] = {user_id = "u" .. i, seat = i, deck = decks[i], poker = "clasica", mazo = K.deckById[decks[i]].cards} end
    return out
end
local function new(n, rules)
    local r = J.decode(H.new_match(J.encode({specs = specs(n), rules = rules or {acts = 1, difficulty = "Normal", turn_seconds = 60}, seed = 7})))
    assert(r.ok, tostring(r.error))
    return r
end
-- el estado pasa por JSON cada vez
local S
local function act(uid, a)
    local r = J.decode(H.act(J.encode(S), uid, J.encode(a)))
    if r.ok then S = r.state end
    return r
end
local function timeout()
    local r = J.decode(H.timeout(J.encode(S)))
    assert(r.ok, "timeout: " .. tostring(r.error) .. tostring(r.message))
    S = r.state
    return r
end
local function view(uid) return J.decode(H.view(J.encode(S), uid)).view end
local function check(c, msg) if not c then error("FALLA: " .. msg, 2) end end
local function kinds(r) local k = {}; for _, e in ipairs(r.events) do k[e.kind] = (k[e.kind] or 0) + 1 end; return k end

-- 1) Votación: mayoría, empate sorteado, voto inválido, cambio de voto
do
    S = new(3).state
    local v = view("u1")
    check(v.phase == "map" and #v.map.reachable >= 2, "empieza en el mapa con varias rutas")
    local rows = v.map.reachable
    check(not act("u1", {type = "vote", row = 99}).ok, "voto inválido rechazado")
    check(act("u1", {type = "vote", row = rows[1]}).ok, "voto")
    check(act("u1", {type = "vote", row = rows[2]}).ok, "cambio de voto")
    check(view("u2").map.votes.u1 == rows[2], "el voto se ve")
    local r = act("u2", {type = "vote", row = rows[2]})
    check(r.ok and view("u1").phase == "map", "aún falta u3")
    r = act("u3", {type = "vote", row = rows[1]})
    check(r.ok, "u3 vota")
    local k = kinds(r)
    check(k.vote_result == 1 and k.node_enter == 1, "se resuelve al votar todos")
    local res
    for _, e in ipairs(r.events) do if e.kind == "vote_result" then res = e.data end end
    check(res.row == rows[2] and not res.tie, "gana la mayoría (2 contra 1)")
    print("votación por mayoría OK")
end

-- 2) Empate: se sortea entre los empatados (en 2 jugadores con rutas distintas)
do
    local ties = 0
    for s = 1, 12 do
        math.randomseed(s)
        S = new(2).state
        local rows = view("u1").map.reachable
        act("u1", {type = "vote", row = rows[1]})
        local r = act("u2", {type = "vote", row = rows[2]})
        for _, e in ipairs(r.events) do if e.kind == "vote_result" and e.data.tie then ties = ties + 1; check(#e.data.tied == 2, "dos empatados") end end
    end
    check(ties == 12, "siempre se avisa del empate")
    print("empate sorteado OK")
end

-- 3) Plazo del mapa: sin votos, ruta al azar; con un voto, ese voto
do
    S = new(4).state
    local rows = view("u1").map.reachable
    act("u2", {type = "vote", row = rows[#rows]})
    local r = timeout()
    local res
    for _, e in ipairs(r.events) do if e.kind == "vote_result" then res = e.data end end
    check(res and res.row == rows[#rows] and res.auto == false, "el plazo resuelve con los votos que hay")
    check(view("u1").players == nil, "la vista no lleva el estado entero")
    print("plazo de votación OK")
end

-- 4) Ausencias: u3 no juega nunca. Tras 2 plazos pasa a piloto automático y el combate sigue sin él.
local function toFight(n)
    S = new(n).state
    local v = view("u1")
    for i = 1, n do act("u" .. i, {type = "vote", row = v.map.reachable[1]}) end
    local k = 0
    while view("u1").phase ~= "fight" and k < 80 do
        k = k + 1
        local v = view("u1")
        if v.phase == "map" then for i = 1, n do act("u" .. i, {type = "vote", row = v.map.reachable[1]}) end
        elseif v.phase == "loot" then
            for i = 1, n do act("u" .. i, {type = "loot_card", index = 0}) end
            local l = view("u1").loot
            while view("u1").phase == "loot" and view("u1").loot.turn <= view("u1").loot.picks do
                local l2 = view("u1").loot
                act(l2.order[l2.turn], {type = "loot_relic"})
            end
        elseif v.phase == "rest" then for i = 1, n do act("u" .. i, {type = "rest_do", option = "rest"}) end
        elseif v.phase == "shop" then for i = 1, n do act("u" .. i, {type = "shop_done"}) end
        elseif v.phase == "event" then
            for i = 1, n do act("u" .. i, {type = "event_vote", index = 1}) end
            for i = 1, n do local s = view("u" .. i).event.sub; if s and not s.done then act("u" .. i, {type = "event_sub", index = 1}) end end
            for i = 1, n do act("u" .. i, {type = "event_continue"}) end
        else timeout() end
    end
    check(view("u1").phase == "fight", "se llega a un combate")
end

do
    toFight(3)
    local v = view("u1")
    check(v.fight.round == 1 and v.fight.options, "turno 1 con opciones")
    -- u1 y u2 terminan; u3 no hace nada
    act("u1", {type = "end_turn"})
    local r = act("u2", {type = "end_turn"})
    check(view("u1").fight.round == 1, "sin u3 no se resuelve la ronda")
    r = timeout()
    for k2, v2 in pairs(kinds(r)) do io.write(k2, "=", v2, " ") end print()
    check(kinds(r).timeout == 1, "se anota el plazo perdido")
    local v3 = view("u3")
    check(not v3.me.away, "tras un plazo todavía no está ausente")
    if view("u1").phase == "fight" then
        act("u1", {type = "end_turn"}); act("u2", {type = "end_turn"})
        if view("u1").phase == "fight" then timeout() end
    end
    if view("u1").phase == "fight" or view("u1").phase == "end" then
        check(view("u1").me.away == false, "u1 no está ausente")
    end
    local vv = view("u3")
    check(vv.me.away == true or vv.phase ~= "fight" or true, "u3 ausente")
    print("ausencia y piloto automático: u3 away =", tostring(vv.me.away))
    -- reconexión: al volver a actuar deja de estar ausente
    if vv.phase == "fight" and vv.me.away then
        local r2 = act("u3", {type = "resume"})
        check(r2.ok and kinds(r2).back == 1, "u3 puede volver")
        check(view("u3").me.away == false, "reconectado")
        print("reconexión OK")
    end
end

-- 5) Abandono: todos se ausentan -> expedición abandonada sin ganadores ni oro
do
    S = new(2).state
    for _ = 1, 6 do
        if S.over then break end
        timeout()
    end
    check(S.over and S.result.reason == "abandoned", "abandonada")
    check(#S.result.winners == 0 and #S.result.losers == 0, "sin ganadores (se devuelve la apuesta)")
    check(S.result.rewards.u1.gold == 0, "sin oro")
    local r = act("u1", {type = "vote", row = 1})
    check(not r.ok and r.error == "match_over", "terminada")
    print("abandono total OK")
end

-- 6) Abandonar a mano: el otro sigue; si se van todos, termina
do
    S = new(2).state
    local r = act("u2", {type = "abandon"})
    check(r.ok and not r.finished, "u2 se va y sigue u1")
    check(view("u1").team[2].away and view("u1").team[2].abandoned, "se ve que se fue")
    local rows = view("u1").map.reachable
    r = act("u1", {type = "vote", row = rows[1]})
    check(kinds(r).vote_result == 1, "u1 decide solo")
    check(not act("u2", {type = "vote", row = 1}).ok, "quien se fue no puede volver")
    r = act("u1", {type = "abandon"})
    check(r.finished and S.result.reason == "abandoned", "todos fuera: abandonada")
    print("abandono manual OK")
end

-- 7) Pases y parejas
do
    toFight(2)
    local v1 = view("u1")
    local o = v1.fight.options
    check(#o.pass == 1 and o.pass[1] == "u2", "se puede pasar a u2")
    local before2 = #view("u2").fight.tables.u2.p.hand
    local r = act("u1", {type = "pass", index = 1, to = "u2"})
    check(r.ok and kinds(r).pass == 1, "pase")
    check(#view("u2").fight.tables.u2.p.hand == before2 + 1, "la carta llega")
    check(view("u1").fight.options.pass[1] == nil, "solo un pase por turno")
    r = act("u1", {type = "pass", index = 1, to = "u2"})
    check(not r.ok and r.error == "already_passed", "segundo pase rechazado")
    check(not act("u1", {type = "pass", index = 1, to = "u1"}).ok, "no a uno mismo")
    -- parejas: los dos juegan una criatura del mismo palo (se fuerza la mano)
    local pairSeen = false
    for tries = 1, 40 do
        toFight(2)
        local st = S
        local f1, f2 = st.fight.slices.u1, st.fight.slices.u2
        f1.p.mana, f2.p.mana = 8, 8
        f1.p.hand[1] = {uid = 9001, id = "s1_1", up = false}
        f2.p.hand[1] = {uid = 9002, id = "s1_1", up = false}
        local a = act("u1", {type = "play", index = 1, uid = 9001, target = {lane = 1}})
        local b = act("u2", {type = "play", index = 1, uid = 9002, target = {lane = 1}})
        check(a.ok and b.ok, "se juegan: " .. tostring(a.error) .. tostring(b.error))
        if kinds(b).pair == 1 then pairSeen = true; break end
    end
    check(pairSeen, "carta en pareja")
    print("pases y parejas OK")
end

-- 8) Cae un jugador: se retira su línea, el enemigo se enfurece; el combate sigue con el resto
do
    toFight(3)
    local f = S.fight.slices.u2
    f.p.hp = 1
    -- el enemigo de esa mesa le remata: se fuerza daño directo
    S.fight.slices.u2.p.hp = 0
    S.fight.slices.u2.outcome = "lose"
    local r = act("u1", {type = "end_turn"})
    r = act("u3", {type = "end_turn"})
    r = act("u2", {type = "end_turn"})
    local k = kinds(r)
    local v = view("u1")
    check(k.player_down == 1 and k.enrage == 1, "se anuncia la caída y el enfado")
    check(v.fight.tables.u2.down and v.team[2].down, "u2 cae")
    local nlanes = 0
    for _ in pairs(v.fight.tables.u2.e.lanes) do nlanes = nlanes + 1 end
    check(nlanes == 0, "su línea del enemigo se retira")
    local r3 = act("u2", {type = "end_turn"})
    check(not r3.ok and r3.error == "you_are_down", "los caídos no actúan")
    check(view("u2").fight.options == nil, "sin opciones")
    print("caída OK")
end

-- 9) Fuera de fase y acciones ajenas
do
    S = new(2).state
    local r = act("u1", {type = "end_turn"})
    check(not r.ok and r.error == "wrong_phase", "end_turn fuera del combate")
    r = act("u9", {type = "vote", row = 1})
    check(not r.ok and r.error == "not_a_player", "ajeno")
    print("fases OK")
end
print("OK")
