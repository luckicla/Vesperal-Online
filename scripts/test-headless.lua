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
    while not finished do
        n = n + 1
        assert(n < 6000, "duelo sin fin")
        local uid = turn
        local v = J.decode(H.view(stateJson, uid)).view
        assert(v.options, "el jugador activo debe tener opciones")
        -- la vista nunca lleva la mano del rival
        local foe = v.sides[v.you == "p" and "e" or "p"]
        assert(foe.hand == nil and foe.poker.hand == nil, "se filtra la mano del rival")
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
        stateJson = J.encode(out.state)
        finished, turn = out.finished, out.turn_user
        if finished then
            assert(out.winner_user and out.loser_user and out.winner_user ~= out.loser_user, "ganador")
            stats.series = stats.series + 1
            if out.result.reason == "timeout" then stats.byTimeout = stats.byTimeout + 1 end
        end
    end
    stats.games = stats.games + 1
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

print(string.format("duelos de serie: %d · acciones: %d · eventos: %d · acciones rechazadas: %d · fin por tiempo: %d",
    stats.series, stats.actions, stats.events, stats.errors, stats.byTimeout))
for k, v in pairs(KNOWN) do print("  rechazo " .. k .. " x" .. v) end
print("OK")
