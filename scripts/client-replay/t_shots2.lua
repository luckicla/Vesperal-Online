dofile("./lovestub.lua")
dofile("./rec.lua")
local app = dofile("./appstub.lua")
REC.patch()
local ME = "me-1"
package.loaded["online.auth"] = {userId = function() return ME end, loggedIn = function() return true end,
    username = function() return "Aria" end, verifying = function() return false end, on = function() end}
package.loaded["online.net"] = {reachable = true, available = function() return true end}
package.loaded["online.sync"] = {state = "ok", pullSoon = function() end}
package.loaded["online.config"] = {ok = function() return true end}
local Q = {}
package.loaded["online.api"] = {
    available = function() return true end,
    queue_join = function(mode, rating, cb) cb(true, {status = "waiting", rating = 1240, window = 250, waited_s = 37}) end,
    queue_poll = function(cb) cb(true, {status = "waiting", rating = 1240, window = 250, waited_s = 39}) end,
    queue_leave = function(cb) if cb then cb(true, {status = "idle"}) end end,
    my_active_match = function(cb) cb(true, nil) end,
    avatar_download = function(p, cb) cb(false) end,
    heartbeat = function() end,
}
local Result = require("online.scenes.match_result")
local Queue = require("online.scenes.ranked_queue")

local function shot(name, fn)
    REC.reset(); app.hits = {}
    fn()
    REC.dump("./shot_" .. name .. ".log")
    os.execute("python3 ./render.py ./shot_" .. name .. ".log ./out-" .. name .. ".png")
    print("captura " .. name)
end
local function ctx(foeName, foeRating)
    return {room = {id = "r", mode = "ranked", rules = {}, bet = 0},
        players = {{user_id = ME, display_name = "Aria", username = "aria", rating = 1290, league = "Plata"},
                   {user_id = "foe", display_name = foeName, username = foeName, rating = foeRating or 1310, league = "Oro"}}}
end
local function scene(S, args, times, prefix)
    app.t = 0
    S.enter(app, args)
    local t = 0
    for _, target in ipairs(times) do
        while t < target do t = t + 1/30; app.t = t; app.dt = 1/30; CLOCK = t; S.update(app, 1/30); REC.reset(); app.hits = {}; S.draw(app) end
        shot(prefix .. "-" .. string.format("%d", target * 10), function() S.draw(app) end)
    end
end
local function res(win, rating, bet, payout)
    local r = {reason = "normal", winners = {win and ME or "foe"}, losers = {win and "foe" or ME}, mode = rating and "ranked" or "duel", bet = bet or 0}
    if rating then
        local w = win and {user_id = ME, before = rating[1], after = rating[2], league_before = rating[3], league_after = rating[4]}
            or {user_id = "foe", before = 1310, after = 1327, league_before = "Oro", league_after = "Oro"}
        local l = win and {user_id = "foe", before = 1310, after = 1293, league_before = "Oro", league_after = "Plata"}
            or {user_id = ME, before = rating[1], after = rating[2], league_before = rating[3], league_after = rating[4]}
        r.rating = {delta = math.abs(rating[2] - rating[1]), winner = w, loser = l}
    end
    if payout then r.payout = {pot = payout, payout = {[win and ME or "foe"] = payout}} end
    return r
end
local which = arg[1] or "all"
if which == "all" or which == "A" then
    scene(Result, {match_id = "m", mode = "ranked", you = "p", user_id = ME, context = ctx("Selene", 1310), result = res(true, {1290, 1307, "Plata", "Plata"}), wins = {me = 2, foe = 1}, best_of = 3}, {1.0, 2.4, 5.0}, "res-ranked-victoria")
    scene(Result, {match_id = "m", mode = "ranked", you = "p", user_id = ME, context = ctx("Selene", 1310), result = res(true, {1294, 1311, "Plata", "Oro"}), wins = {me = 2, foe = 0}, best_of = 3}, {5.0}, "res-ranked-sube")
    scene(Result, {match_id = "m", mode = "ranked", you = "p", user_id = ME, context = ctx("Selene", 1310), result = res(false, {1105, 1088, "Plata", "Bronce"}), wins = {me = 1, foe = 2}, best_of = 3}, {2.6, 5.0}, "res-ranked-derrota")
    scene(Result, {match_id = "m", mode = "duel", you = "p", user_id = ME, context = ctx("Lunático_99", 1200), result = res(true, nil, 100, 200), wins = {me = 1, foe = 0}, best_of = 1}, {5.0}, "res-duelo-apuesta")
    scene(Result, {match_id = "m", mode = "duel", you = "p", user_id = ME, context = ctx("Selene", 1310), result = res(false, nil, 100, 200), wins = {me = 0, foe = 2}, best_of = 3}, {5.0}, "res-duelo-pierde-apuesta")
    scene(Result, {match_id = "m", mode = "duel", you = "p", user_id = ME, context = ctx("Selene", 1310), result = res(true, nil, 0, nil), wins = {me = 3, foe = 1}, best_of = 5}, {5.0}, "res-duelo-amistoso")
end
if which == "all" or which == "Q" then
    scene(Queue, {mode = "ranked", back = "online_menu"}, {2.0}, "cola-ranked")
    scene(Queue, {mode = "duel", back = "online_menu"}, {1.0}, "cola-rapida")
    Queue._state().phase = "found"; Queue._state().foundAt = app.t; Queue._state().found = {match_id = "x"}
    shot("cola-encontrado", function() Queue.draw(app) end)
end
