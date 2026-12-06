-- Graba partidas completas del motor del servidor (headless.lua) para reproducirlas en el cliente.
local game = os.getenv("GAME") or "../../../wt-o2-duelo/game"
local srv = os.getenv("SRV") or "../.."
package.path = game .. "/?.lua;" .. srv .. "/supabase/functions/_shared/lua/?.lua;" .. package.path
local J = require("json")
local H = require("headless")
local K = require("data.content")

local function spec(user, deck, poker, seat)
    return {user_id = user, seat = seat, deck = deck, poker = poker, mazo = K.deckById[deck].cards}
end
local function choose(view, surrenderAt, n)
    local o = view.options
    if surrenderAt and n >= surrenderAt then return {type = "surrender"} end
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
    if o.poker.canSwap and math.random() < .3 then acts[#acts + 1] = {type = "poker_swap", idx = {1, 3}} end
    if o.poker.canRevert and math.random() < .3 then acts[#acts + 1] = {type = "poker_revert"} end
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

local decks = {"starter", "ember", "tide", "thorn", "eclipse"}
local pokers = {"clasica", "dorada", "bufon", "cristal", "hierro", "sangre", "arcanos"}
local out = {matches = {}}
local plan = {{bo = 1}, {bo = 3}, {bo = 3, surrender = 14}, {bo = 5}, {bo = 1}, {bo = 3}}
for gi, pl in ipairs(plan) do
    math.randomseed(500 + gi)
    local A, Bu = "ua-" .. gi, "ub-" .. gi
    local d1, d2 = decks[math.random(#decks)], decks[math.random(#decks)]
    local res = J.decode(H.new_match(J.encode({
        specs = {spec(A, d1, pokers[math.random(#pokers)], 1), spec(Bu, d2, pokers[math.random(#pokers)], 2)},
        rules = {best_of = pl.bo}, seed = 900 + gi})))
    assert(res.ok, "new_match")
    local m = {ids = {p = A, e = Bu}, best_of = pl.bo, initial = {events = res.events, view = res.view, turn_user = res.turn_user}, steps = {}}
    local stateJson, finished, turn = J.encode(res.state), res.finished, res.turn_user
    local n = 0
    while not finished do
        n = n + 1
        assert(n < 4000, "sin fin")
        local v = J.decode(H.view(stateJson, turn)).view
        local action = choose(v, pl.surrender, n)
        local o = J.decode(H.act(stateJson, turn, J.encode(action)))
        if not o.ok then action = {type = "end_turn"}; o = J.decode(H.act(stateJson, turn, J.encode(action))) end
        assert(o.ok, "act")
        stateJson = J.encode(o.state)
        local step = {actor = v.you, action = action, events = o.events, finished = o.finished, turn_user = o.turn_user,
            result = o.result, winner_user = o.winner_user, loser_user = o.loser_user, view = {}}
        for _, uid in ipairs({A, Bu}) do step.view[uid] = J.decode(H.view(stateJson, uid)).view end
        m.steps[#m.steps + 1] = step
        finished, turn = o.finished, o.turn_user
    end
    out.matches[#out.matches + 1] = m
    io.write(string.format("partida %d: bo%d pasos=%d\n", gi, pl.bo, #m.steps))
end
local f = io.open("./rec.json", "w")
f:write(J.encode(out)); f:close()
print("grabado")
