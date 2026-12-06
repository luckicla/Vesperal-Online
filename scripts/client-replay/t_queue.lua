dofile("./lovestub.lua")
local app = dofile("./appstub.lua")
package.loaded["online.auth"] = {userId = function() return "me" end, loggedIn = function() return true end, username = function() return "yo" end, verifying = function() return false end, on = function() end}
package.loaded["online.net"] = {reachable = true, available = function() return true end}
package.loaded["online.sync"] = {state = "ok", pullSoon = function() end}
package.loaded["online.config"] = {ok = function() return true end}
local calls, polls = {}, 0
local MODE = "wait"
package.loaded["online.api"] = {
    available = function() return true end,
    queue_join = function(mode, rating, cb) calls[#calls + 1] = "join:" .. mode
        if MODE == "instant" then cb(true, {status = "matched", match_id = "M1", room_id = "R1", mode = mode}) else cb(true, {status = "waiting", rating = 1100, window = 100, waited_s = 0}) end end,
    queue_poll = function(cb) polls = polls + 1; calls[#calls + 1] = "poll"
        if polls >= 3 then cb(true, {status = "matched", match_id = "M2", room_id = "R2", mode = "ranked"}) else cb(true, {status = "waiting", rating = 1100, window = 100 + polls * 25, waited_s = polls * 2}) end end,
    queue_leave = function(cb) calls[#calls + 1] = "leave"; if cb then cb(true, {status = "idle"}) end end,
    my_active_match = function(cb) cb(true, nil) end,
    heartbeat = function() end,
}
local Q = require("online.scenes.ranked_queue")
local function run(secs) for i = 1, secs * 30 do app.t = app.t + 1/30; app.dt = 1/30; app.hits = {}; Q.update(app, 1/30); Q.draw(app) end end
-- 1) espera y encuentra rival
app.t = 0; Q.enter(app, {mode = "ranked", back = "online_menu"}); run(8)
assert(app.went and app.went[1] == "match_duel" and app.went[2].match_id == "M2" and app.went[2].fresh == true, "debe abrir la partida M2")
-- 2) cancelar
app.went = nil; calls = {}; polls = 0
Q.enter(app, {mode = "ranked", back = "online_menu"}); run(1)
local clicked
for i = #app.hits, 1, -1 do if app.hits[i].id == "rq_cancel" then app.hits[i].fn(); clicked = true end end
assert(clicked, "botón cancelar"); assert(app.went and app.went[1] == "online_menu", "cancelar vuelve")
assert(table.concat(calls, ",") == "join:ranked,leave", "llamadas: " .. table.concat(calls, ","))
-- 3) emparejado al instante
app.went = nil; MODE = "instant"; calls = {}
Q.enter(app, {mode = "duel", back = "online_menu"}); run(3)
assert(app.went and app.went[1] == "match_duel" and app.went[2].match_id == "M1", "instantáneo")
print("QUEUE OK")
