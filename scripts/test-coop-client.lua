local GAMEDIR = (arg and arg[1]) or os.getenv("VESPERAL_GAME") or "../game"
package.path = GAMEDIR .. "/?.lua;" .. package.path
unpack = unpack or table.unpack
local clock = 0
love = {timer = {getTime = function() return clock end}}
package.loaded["online.api"] = {}
local C = dofile(GAMEDIR .. "/online/coop_client.lua")
local function check(c, m) if not c then error("FALLA: " .. m, 2) end end
-- normalize
local v = C.normalize({["1"] = {a = 1}, ["3"] = {b = 2}, x = {["2"] = "y"}, u1 = 5})
check(v[1] and v[1].a == 1 and v[3] and v[3].b == 2 and v["1"] == nil and v.x[2] == "y" and v.u1 == 5, "claves numéricas")
-- ISO
check(math.abs(C.parseIso("2026-12-06T20:44:35.500Z") - (1796589875 + .5)) < .001, "iso 2026")
check(C.parseIso("1970-01-02T00:00:00Z") == 86400, "iso epoch")
check(C.parseIso("2000-03-01T00:00:00Z") == 951868800, "iso 2000")
-- cliente
local Api = {}
local script = {}
function Api.match_poll(id, since, cb) script.polls = (script.polls or 0) + 1; script.since = since; cb(true, script.pollRes()) end
function Api.match_act(id, ver, action, cb) script.acts = (script.acts or 0) + 1; script.actVer = ver; script.actRes(cb, action) end
local c = C.new("m1", {api = Api})
local version = 3
script.pollRes = function()
    return {ok = true, match = {version = version, finished = false, turn_user = "u1", deadline = "2026-12-06T20:45:00Z", server_time = "2026-12-06T20:44:30Z"},
        events = {{seq = 4, kind = "vote", data = {user = "u1", row = 2}}, {seq = 5, kind = "round", data = {n = 2}}}, last_seq = 5,
        view = {phase = "fight", fight = {tables = {u1 = {p = {lanes = {["2"] = {id = "x"}}}}}}}}
end
c:update(.1)
check(c.status == "ok" and c.version == 3 and c.seq == 5, "poll adoptado")
check(c.view.fight.tables.u1.p.lanes[2].id == "x", "vista normalizada")
check(math.abs(c:remaining() - 30) < .01, "plazo 30 s")
clock = 12
check(math.abs(c:remaining() - 18) < .01, "plazo avanza")
local evs = c:drain()
check(#evs == 2 and #c:drain() == 0, "eventos una sola vez")
-- eventos repetidos no se duplican
script.pollRes = function() return {ok = true, match = {version = 3}, events = {{seq = 5, kind = "round", data = {}}}, last_seq = 5, view = c.view} end
clock = 20; c:update(.1)
check(#c:drain() == 0, "sin duplicados")
check(script.since == 5, "since = último seq")
-- act correcto
script.actRes = function(cb, a) version = 4; cb(true, {ok = true, match = {version = 4}, events = {{seq = 6, kind = "pass", data = {}}}, last_seq = 6, view = {phase = "fight"}}) end
local got
c:act({type = "end_turn"}, function(ok) got = ok end)
check(got == true and c.version == 4 and script.actVer == 3, "act con versión anterior y adopta la nueva")
check(#c:drain() == 1, "evento de act")
-- act con versión vieja: 409 con vista
script.actRes = function(cb, a) cb(false, {error = "version_mismatch", match = {version = 9}, events = {{seq = 7, kind = "round", data = {}}}, last_seq = 7, view = {phase = "loot"}}, {code = "http_409"}) end
local err, stale
c:act({type = "x"}, function(ok, e, s) got = ok; err = e; stale = s end)
check(got == false and err == "version_mismatch" and stale == true and c.version == 9 and c.view.phase == "loot", "409 adopta la vista nueva")
check(c.status == "ok", "tras 409 con vista seguimos conectados")
-- red caída
script.pollRes = nil
Api.match_poll = function(id, since, cb) cb(false, nil, {code = "network"}) end
for i = 1, 3 do clock = clock + 10; c:update(.1) end
check(c.status == "reconnecting", "estado reconectando")
for i = 1, 6 do clock = clock + 10; c:update(.1) end
check(c.status == "stale", "estado sin conexión")
-- vuelve la red
Api.match_poll = function(id, since, cb) cb(true, {ok = true, match = {version = 12, finished = true}, events = {}, last_seq = 7, view = {phase = "end", over = true}}) end
clock = clock + 10; c:update(.1)
check(c.status == "ok" and c.finished and c.view.phase == "end", "reconexión")
local r; c:act({type = "x"}, function(ok, e) r = e end)
check(r == "match_finished", "no se actúa tras terminar")
print("coop_client OK")
