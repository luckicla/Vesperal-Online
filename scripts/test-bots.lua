-- Prueba del bot de la cola (migración 0027) con el motor real: H.botSpec elige baraja según el nivel y H.bot_act juega
-- turnos completos pasando el estado por JSON entre cada acción (como la Edge Function `match`).
--   * contra un jugador que juega al azar (el de test-headless.lua) el bot de nivel 3 debe ganar 2 de cada 3 (con 10 o más partidas);
--   * bot contra bot termina siempre; ninguna acción del bot es rechazada sin alternativa; turnos acotados;
--   * el bot responde (o pasa) en la ventana de instantáneos y nunca actúa fuera de su turno.
-- Uso: texlua scripts/test-bots.lua <carpeta game/ del juego> [partidas] [semilla]   (también lua5.3 / lua5.4)
local game = arg[1] or "/home/claude/vesperal/game"
local games = tonumber(arg[2] or "12")
local seed0 = tonumber(arg[3] or "7")
local here = (arg[0]:match("^(.*)/scripts/") or ".")
package.path = game .. "/?.lua;" .. here .. "/supabase/functions/_shared/lua/?.lua;" .. package.path

local J = require("json")
local H = require("headless")
local K = require("data.content")

local HUMAN, BOT = "humano", "bot-0027"

local function humanSpec(deck)
    return {user_id = HUMAN, seat = 1, team = 1, deck = deck, poker = "clasica", mazo = K.deckById[deck].cards}
end
local function botSpec(level, uid, seat)
    return {user_id = uid or BOT, seat = seat or 2, team = seat or 2, bot = true, level = level, deck = "auto", poker = "auto", mazo = {}}
end

-- jugador al azar (como en test-headless.lua)
local function randomChoice(view)
    local o = view.options
    local acts = {}
    if o.react then
        for _, h in ipairs(o.hand) do
            if h.playable then
                local t = h.targets[math.random(#h.targets)]
                acts[#acts + 1] = {type = "play", index = h.index, uid = h.uid, target = (not t.none) and t or nil}
            end
        end
        if #acts == 0 or math.random() < .35 then return {type = "react_pass"} end
        return acts[math.random(#acts)]
    end
    for _, h in ipairs(o.hand) do
        if h.playable then
            local t = h.targets[math.random(#h.targets)]
            acts[#acts + 1] = {type = "play", index = h.index, uid = h.uid, target = (not t.none) and t or nil}
        end
    end
    if o.poker.canPlay and math.random() < .7 then acts[#acts + 1] = {type = "poker_play"} end
    if #acts == 0 or math.random() < .15 then return {type = "end_turn"} end
    return acts[math.random(#acts)]
end

local stats = {botWins = 0, humanWins = 0, actions = 0, maxTurnActs = 0, reacts = 0, reactPlays = 0, kinds = {}}

-- Juega una partida. players = {p = "bot"|"random", e = ...} por user_id.
local function play(specs, isBot, seed)
    H.seed(seed)
    local r = J.decode(H.new_match(J.encode({specs = specs, rules = {turn_seconds = 60}, seed = seed})))
    assert(r.ok, "new_match: " .. tostring(r.error) .. " " .. tostring(r.message))
    local state = J.decode(J.encode(r.state))
    -- la spec del bot quedó resuelta (baraja de verdad y sin "auto")
    for _, k in ipairs({"p", "e"}) do
        local sp = state.specs[k]
        if sp.bot then
            assert(K.deckById[sp.deck], "baraja del bot resuelta: " .. tostring(sp.deck))
            assert(sp.poker ~= "auto", "póker del bot resuelto")
            if sp.level == 1 then assert(sp.deck == "starter", "nivel 1 usa Mesa lunar") end
            assert(#state.f[k].deck + #state.f[k].hand > 0, "el bot tiene cartas")
        end
    end
    local turnActs, lastTurn = 0, nil
    for step = 1, 3000 do
        if state.over then break end
        local uid = r.turn_user
        assert(uid, "sin turno")
        local out
        if isBot[uid] then
            -- el bot no actúa fuera de su turno
            local other = uid == specs[1].user_id and specs[2].user_id or specs[1].user_id
            if not isBot[other] then
                local bad = J.decode(H.bot_act(J.encode(state), other))
                assert(not bad.ok and bad.error == "not_your_turn", "bot fuera de turno: " .. tostring(bad.error))
            end
            local wasReact = state.react ~= nil
            out = J.decode(H.bot_act(J.encode(state), uid))
            assert(out.ok, "bot_act: " .. tostring(out.error) .. " " .. tostring(out.message))
            assert(type(out.bot_action) == "table" and out.bot_action.type, "bot_action")
            stats.kinds[out.bot_action.type] = (stats.kinds[out.bot_action.type] or 0) + 1
            if wasReact then
                stats.reacts = stats.reacts + 1
                if out.bot_action.type == "play" then stats.reactPlays = stats.reactPlays + 1 end
            end
            stats.actions = stats.actions + 1
            local tk = uid .. ":" .. tostring(state.series.game) .. ":" .. tostring(state.f.round) .. ":" .. tostring(wasReact)
            if tk ~= lastTurn then lastTurn, turnActs = tk, 0 end
            turnActs = turnActs + 1
            if turnActs > stats.maxTurnActs then stats.maxTurnActs = turnActs end
            assert(turnActs <= 14, "el bot no termina su turno")
        else
            local v = J.decode(H.view(J.encode(state), uid)).view
            out = J.decode(H.act(J.encode(state), uid, J.encode(randomChoice(v))))
            if not out.ok then out = J.decode(H.act(J.encode(state), uid, J.encode({type = state.react and "react_pass" or "end_turn"}))) end
            assert(out.ok, "act humano: " .. tostring(out.error))
        end
        -- el estado (con la memoria del bot) sobrevive a jsonb
        state = J.decode(J.encode(out.state))
        r = out
    end
    assert(state.over, "la partida no terminó")
    return state.winner_user
end

local t0 = os.clock()
for g = 1, games do
    local lvl = (g % 3) + 1
    local deck = ({"starter", "ember", "tide", "thorn"})[(g % 4) + 1]
    local w = play({humanSpec(deck), botSpec(3)}, {[BOT] = true}, seed0 + g)
    if w == BOT then stats.botWins = stats.botWins + 1 else stats.humanWins = stats.humanWins + 1 end
    -- bot contra bot (niveles distintos)
    local w2 = play({botSpec(lvl, "bot-a", 1), botSpec(4 - lvl, "bot-b", 2)}, {["bot-a"] = true, ["bot-b"] = true}, seed0 + 100 + g)
    assert(w2 == "bot-a" or w2 == "bot-b", "bot contra bot sin ganador")
end

-- H.botSpec respeta lo que ya viene fijado y acota el nivel
local s = H.botSpec({bot = true, level = 9, deck = "tide", poker = "clasica"})
assert(s.level == 3 and s.deck == "tide" and s.poker == "clasica" and type(s.mazo) == "table", "botSpec fijo")
local s1 = H.botSpec({bot = true, level = 0, deck = "auto", poker = "auto"})
assert(s1.level == 1 and s1.deck == "starter" and s1.poker == "clasica", "botSpec nivel 1")

local kinds = {}
for k, n in pairs(stats.kinds) do kinds[#kinds + 1] = k .. "=" .. n end
table.sort(kinds)
print(string.format("bot (nivel 3) contra jugador al azar: %d-%d en %d partidas; acciones del bot %d (%s); máx. por turno %d; ventanas de instantáneos %d (%d con carta); %.1f s",
    stats.botWins, stats.humanWins, games, stats.actions, table.concat(kinds, " "), stats.maxTurnActs, stats.reacts, stats.reactPlays, os.clock() - t0))
-- (con pocas partidas, como en CI, solo se comprueba que todo funciona; el porcentaje se mira desde 10)
if games >= 10 then
    assert(stats.botWins * 3 >= games * 2, "el bot de nivel 3 debería ganar al menos 2 de cada 3 a un jugador al azar")
end
assert((stats.kinds.play or 0) > 0 and (stats.kinds.poker_play or 0) > 0 and (stats.kinds.end_turn or 0) > 0, "el bot juega cartas, bazas y termina turnos")
print("BOTS OK")
