-- Prueba de los bots de relleno de la partida rápida de grupo (migración 0048) con el motor real:
--   * FFA: 1 persona + 3 bots (spec {bot = true, level, deck = "auto"}); H.bot_act juega una acción por llamada pasando el estado
--     por JSON; la persona solo pasa turno; la partida termina y ninguna acción del bot es rechazada sin salida.
--   * Coop: 1 persona + 3 bots: los bots entran en piloto automático (away) y no se les espera: con solo votar la persona el
--     mapa se resuelve.
-- Uso: texlua scripts/test-grupo-bots.lua <carpeta game/ del juego> [partidas] [semilla]
local game = arg[1] or "/home/claude/luckicla/vesperal/game"
local games = tonumber(arg[2] or "4")
local seed0 = tonumber(arg[3] or "5")
local here = (arg[0]:match("^(.*)/scripts/") or ".")
package.path = game .. "/?.lua;" .. here .. "/supabase/functions/_shared/lua/?.lua;" .. package.path
local J = require("json")
local FH = require("ffa_headless")
local CH = require("coop_headless")
local K = require("data.content")
local function check(c, m) if not c then error("FALLO: " .. m, 2) end end

local HUMAN = "00000000-0000-0000-0000-00000000aaaa"
local function bots(first, n)
    local t = {}
    for i = 1, n do
        t[#t + 1] = {user_id = string.format("b0000000-0000-4000-8000-00000000b0%02x", 0x75 + i), seat = first + i - 1, team = first + i - 1,
                     bot = true, level = (i % 3) + 1, deck = "auto", poker = "auto", mazo = {}}
    end
    return t
end

-- FFA
local ffaWins = 0
for g = 1, games do
    FH.seed(seed0 + g)
    local specs = {{user_id = HUMAN, seat = 1, team = 1, deck = "starter", poker = "clasica", mazo = K.deckById.starter.cards}}
    for _, b in ipairs(bots(2, 3)) do specs[#specs + 1] = b end
    local out = J.decode(FH.new_match(J.encode({specs = specs, rules = {}})))
    check(out.ok, "FFA new_match: " .. tostring(out.error) .. " " .. tostring(out.message))
    local state, steps, botActs = out.state, 0, 0
    while not out.finished do
        steps = steps + 1
        check(steps < 4000, "FFA no termina")
        local who = out.turn_user
        if who == HUMAN then
            out = J.decode(FH.act(J.encode(state), HUMAN, J.encode({type = "end_turn"})))
        else
            out = J.decode(FH.bot_act(J.encode(state), who))
            botActs = botActs + 1
            check(out.ok, "FFA bot_act rechazado: " .. tostring(out.error))
        end
        check(out.ok, "FFA acción: " .. tostring(out.error))
        state = out.state
    end
    check(botActs > 0, "FFA: los bots no actuaron")
    check(#out.winners == 1, "FFA: un ganador")
    if out.winners[1] == HUMAN then ffaWins = ffaWins + 1 end
    -- un bot fuera de turno no puede actuar
    local again = J.decode(FH.bot_act(J.encode(state), HUMAN))
    check(not again.ok, "bot_act tras el final")
end
print(string.format("FFA con bots: %d partidas terminadas (la persona que solo pasa gana %d)", games, ffaWins))

-- Coop
for g = 1, games do
    CH.seed(seed0 + g)
    local specs = {{user_id = HUMAN, seat = 1, team = 1, deck = "starter", poker = "clasica", mazo = K.deckById.starter.cards}}
    for _, b in ipairs(bots(2, 3)) do specs[#specs + 1] = b end
    local out = J.decode(CH.new_match(J.encode({specs = specs, rules = {difficulty = "Normal", acts = 1}})))
    check(out.ok, "coop new_match: " .. tostring(out.error) .. " " .. tostring(out.message))
    local st = out.state
    local nb = 0
    for uid, p in pairs(st.players) do
        if uid ~= HUMAN then
            nb = nb + 1
            check(p.away == true and p.bot == true, "coop: el bot debe estar en piloto automático")
            check(#p.run.cards > 0, "coop: el bot tiene mazo")
        end
    end
    check(nb == 3, "coop: 3 bots")
    check(st.phase == "map", "coop: empieza en el mapa")
    -- la persona vota y el mapa se resuelve sin esperar a los bots
    local view = J.decode(CH.view(J.encode(st), HUMAN)).view
    local row = 1
    for _, n in ipairs(view.map and view.map.options or {}) do row = n.row or n.r or row; break end
    local r = J.decode(CH.act(J.encode(st), HUMAN, J.encode({type = "vote", row = row})))
    check(r.ok, "coop: voto " .. tostring(r.error))
    check(r.state.phase ~= "map", "coop: el voto de la persona resuelve el mapa (fase " .. tostring(r.state.phase) .. ")")
end
print(string.format("Coop con bots: %d partidas iniciadas; bots en piloto automático y el mapa se resuelve con el voto de la persona", games))
print("OK")
