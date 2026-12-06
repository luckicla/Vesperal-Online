-- Prueba de la partida online: reproduce partidas grabadas del servidor real (headless.lua) en la escena match_duel.
dofile("./lovestub.lua")
dofile("./rec.lua")
local app = dofile("./appstub.lua")
REC.patch()
local Json = require("online.json")

local ARGS = arg
local ME_SIDE = ARGS[1] or "p"           -- lado del servidor que juega este cliente
local ONLY = 0

local START = tonumber(os.getenv("START") or "0")
local FRESHV = os.getenv("FRESH") == "1"
local rec = Json.decode(io.open("./rec.json"):read("*a"))

-- módulos falsos de la capa online
local ME
package.loaded["online.auth"] = {userId = function() return ME end, loggedIn = function() return true end,
    username = function() return "yo" end, verifying = function() return false end, on = function() end}
package.loaded["online.net"] = {reachable = true, available = function() return true end}
package.loaded["online.sync"] = {state = "ok", pullSoon = function() end}
package.loaded["online.config"] = {ok = function() return true end}

local clock = 1.7e9
local pending = {}
local function later(fn, delay) pending[#pending + 1] = {t = clock + (delay or .08), fn = fn} end
local function iso(t) return os.date("!%Y-%m-%dT%H:%M:%S", math.floor(t)) .. string.format(".%03d+00:00", math.floor((t % 1) * 1000)) end

-- servidor falso a partir de una partida grabada
local Srv = {}
Srv.__index = Srv
function Srv.new(m, me)
    local s = setmetatable({m = m, me = me, uid = m.ids[me], foeUid = m.ids[me == "p" and "e" or "p"], revealed = 0, seq = 0, evs = {}, log = {}}, Srv)
    s:push(m.initial.events)
    return s
end
function Srv:push(events)
    for _, ev in ipairs(events) do
        self.seq = self.seq + 1
        local fu = ev.for_side and self.m.ids[ev.for_side] or nil
        local wire = {seq = self.seq, kind = ev.kind, data = ev.data, s = ev.s}
        self.evs[#self.evs + 1] = {for_user = fu, wire = wire}
    end
end
function Srv:cur() return self.revealed == 0 and self.m.initial or self.m.steps[self.revealed] end
function Srv:nextStep() return self.m.steps[self.revealed + 1] end
function Srv:reveal()
    local st = self.m.steps[self.revealed + 1]
    self.revealed = self.revealed + 1
    self:push(st.events)
    return st
end
function Srv:meta()
    local c = self:cur()
    local fin = c.finished and true or false
    local m = {id = "m1", room_id = "r1", mode = "ranked", version = 1 + self.revealed, finished = fin,
        turn_user = (not fin) and c.turn_user or nil, deadline = (not fin) and iso(clock + 60) or nil, server_time = iso(clock)}
    if fin then
        local win, los = c.winner_user, c.loser_user
        m.result = {reason = c.result and c.result.reason or "normal", winners = {win}, losers = {los}, mode = "ranked", bet = 50,
            payout = {pot = 100, payout = {[win] = 100}},
            rating = {delta = 17, winner = {user_id = win, before = 1090, after = 1107, league_before = "Bronce", league_after = "Plata"},
                loser = {user_id = los, before = 1090, after = 1073, league_before = "Bronce", league_after = "Bronce"}}}
    end
    return m
end
function Srv:viewNow() return self.revealed == 0 and self.m.initial.view[self.me] or self.m.steps[self.revealed].view[self.uid] end
function Srv:eventsSince(since)
    local out = {}
    for _, e in ipairs(self.evs) do
        if e.wire.seq > since and (e.for_user == nil or e.for_user == self.uid) then out[#out + 1] = e.wire end
    end
    return out
end
function Srv:context()
    local function pl(uid, name, r) return {user_id = uid, display_name = name, username = name, rating = r, league = "Bronce", wins = 0, losses = 0} end
    return {room = {id = "r1", mode = "ranked", rules = {turn_seconds = 60}, bet = 50},
        players = {pl(self.uid, "Yo", 1090), pl(self.foeUid, "Luna", 1090)}}
end
function Srv:poll(since)
    -- el rival actúa de vez en cuando (un paso por sondeo)
    local nx = self:nextStep()
    if nx and nx.actor ~= self.me and since ~= -1 then self:reveal() end
    local out = {ok = true, match = self:meta(), view = self:viewNow()}
    if since == -1 then out.events, out.last_seq, out.context = {}, self.seq, self:context()
    else
        out.events = self:eventsSince(since)
        out.last_seq = #out.events > 0 and out.events[#out.events].seq or since
        if since <= 0 then out.context = self:context() end
    end
    return out
end
function Srv:act(version, action, since)
    local nx = self:nextStep()
    if not nx or nx.actor ~= self.me then
        local o = self:poll(since)
        o.ok, o.error = false, "not_your_turn"
        return o
    end
    if nx.action.type ~= action.type then error("acción distinta a la grabada: " .. action.type .. " vs " .. nx.action.type) end
    if version ~= 1 + self.revealed then
        local o = self:poll(since); o.ok, o.error = false, "version_mismatch"; return o
    end
    self:reveal()
    local from = math.min(since or 0, self.seq)
    return {ok = true, match = self:meta(), events = self:eventsSince(from), last_seq = self.seq, view = self:viewNow()}
end

local srv
package.loaded["online.api"] = {
    available = function() return true end,
    edge = function(name, args, cb)
        later(function()
            local body
            if args.op == "poll" then body = srv:poll(args.since or 0) else body = srv:act(args.version, args.action, args.since) end
            -- JSON de ida y vuelta (como en la red)
            body = Json.decode(Json.encode(body))
            if body.ok == false then cb(false, body, {status = 409, code = body.error}) else cb(true, body) end
        end)
    end,
    my_active_match = function(cb) later(function() cb(true, {match_id = "m1", room_id = "r1", mode = "ranked"}) end) end,
    match_result = function(id, cb) later(function() cb(true, {match_id = id, finished = true, result = srv:meta().result}) end) end,
    get_profile = function(uid, cb) later(function() cb(true, {id = uid, presence = {where = "match"}}) end) end,
    heartbeat = function() end,
}

local Combat = require("scenes.combat")
local F = require("logic.fight")
local S = require("online.scenes.match_duel")
local Result = require("online.scenes.match_result")

-- comparación con la vista del servidor (antes de reconciliar)
local function flip(k) if ME_SIDE == "e" then return k == "p" and "e" or "p" end return k end
local checks, mismatches = 0, {}
local function compare(st, v)
    if not DBG then DBG = true; print("   dbg you=", tostring(st.you), "mc.you=", tostring(st.mc.you), "view.you=", tostring(v.you), "f.active=", S._fight.active, "v.active=", v.active) end
    local f = S._fight
    local function bad(msg) mismatches[#mismatches + 1] = msg; if #mismatches <= 5 then print("   DESAJUSTE: " .. msg .. " [v=" .. tostring(S._state().mc.version) .. " seq=" .. tostring(S._state().mc.since) .. " rev=" .. tostring(srv.revealed) .. "]") end end
    if f.round ~= v.round then bad("ronda " .. tostring(f.round) .. " vs " .. tostring(v.round)) end
    if f.active ~= flip(v.active) then bad("turno " .. tostring(f.active) .. " vs " .. tostring(flip(v.active))) end
    for _, k in ipairs({"p", "e"}) do
        local a, b = f[k], v.sides[flip(k)]
        for _, fld in ipairs({"hp", "max", "shield", "mana", "cap", "turns"}) do
            if a[fld] ~= b[fld] then bad(k .. "." .. fld .. " " .. tostring(a[fld]) .. " vs " .. tostring(b[fld])) end
        end
        if a.deckN ~= b.deckCount or a.discN ~= b.discardCount then bad(k .. " contadores de mazo") end
        for l = 1, 4 do
            local ua, ub = a.lanes[l], b.lanes[tostring(l)]
            if (ua and ua.uid or 0) ~= ((type(ub) == "table") and ub.uid or 0) then bad(k .. " carril " .. l)
            elseif ua and (ua.hp ~= ub.hp or ua.atk ~= ub.atk) then bad(k .. " unidad " .. l) end
        end
        if #a.artifacts ~= #(b.artifacts or {}) then bad(k .. " artefactos") end
        if a.poker.used ~= (b.poker.used and true or false) then bad(k .. " baza usada") end
        if (a.poker.swapsLeft or 0) ~= (b.poker.swapsLeft or 0) then bad(k .. " cambios") end
    end
    -- mano propia y de póker
    local hand, bh = f.p.hand, v.sides[flip("p")].hand
    if #hand ~= #bh then bad("mano " .. #hand .. " vs " .. #bh)
    else for i, c in ipairs(hand) do if c.uid ~= bh[i].uid then bad("carta " .. i) end end end
    if #f.p.poker.hand ~= #v.sides[flip("p")].poker.hand then bad("mano de póker") end
    if #f.e.hand ~= v.sides[flip("e")].handCount then bad("mano rival " .. #f.e.hand .. " vs " .. v.sides[flip("e")].handCount) end
    local sr = v.series
    if sr and st.series then
        if st.series.wins.p ~= sr.wins[flip("p")] or st.series.wins.e ~= sr.wins[flip("e")] then bad("marcador") end
    end
    checks = checks + 1
end

local realUpdate = Combat.update
Combat.update = function(a, dt)
    realUpdate(a, dt)
    if true then return end
    local st = S._state()
    if st and st.pendingView and st.cv.co == nil and #st.queue == 0 and not st.acting and st.ready then
        compare(st, st.pendingView)
    end
end

local function click(id)
    for i = #app.hits, 1, -1 do
        local h = app.hits[i]
        if h.id == id and h.fn then h.fn(); return true end
    end
    return false
end
local function shot(name, drawfn)
    REC.reset()
    app.hits = {}
    drawfn()
    REC.dump("./shot_" .. name .. ".log")
    os.execute("python3 ./render.py ./shot_" .. name .. ".log ./out-" .. name .. ".png")
    print("captura " .. name)
end
local m = rec.matches[tonumber(os.getenv("MATCH") or "2")]
ME = m.ids[ME_SIDE]
srv = Srv.new(m, ME_SIDE)
app.t = 0
S.enter(app, {match_id = "m1", room_id = "r1", mode = "ranked", fresh = true, back = "online_menu"})
local st = S._state()
local done = {}
local dt = 1 / 30
local frames = 0
local function want(name, cond) if not done[name] and cond() then done[name] = true; return true end return false end
while frames < 30000 and not (done.end_ and done.pause and done.surr and done.react and done.turn and done.start and done.mine and done.foe) do
    frames = frames + 1
    clock = clock + dt; CLOCK = clock; app.t = app.t + dt; app.dt = dt
    for i = #pending, 1, -1 do local p = pending[i]; if p.t <= clock then table.remove(pending, i); p.fn() end end
    app.hits = {}
    S.update(app, dt)
    if not st.ready and frames == 2 then shot("duelo-cargando", function() S.draw(app) end) end
    local ov = st.overlay
    if ov and ov.kind == "start" and want("start", function() return app.t - ov.t0 > .8 end) then
        shot("duelo-inicio", function() S.draw(app) end)
    end
    if ov and ov.kind == "end" and want("end_", function() return app.t - ov.t0 > .9 end) then
        shot("duelo-fin-duelo", function() S.draw(app) end)
    end
    local mc = st.mc
    if st.react and st.react.side == "p" and want("react", function() return st.cv.co == nil and #st.queue == 0 end) then
        shot("duelo-reaccion", function() S.draw(app) end)
    end
    if mc and mc.meta and mc:myTurn() and st.cv.co == nil and #st.queue == 0 and not st.pendingView and st.ready and not st.overlay
        and S._fight.round >= 3 and #S._fight.p.hand >= 4 and st.mc.remaining and (mc:remaining() or 99) < 59 then
        if want("turn", function() return true end) then
            shot("duelo-turno", function() S.draw(app) end)
            S._driver.pause()
            shot("duelo-pausa", function() S.draw(app); app.hits = {}; app.modal.draw() end)
            app.hits = {}; app.modal.draw(); click("mdp_surr")
            shot("duelo-rendirse", function() S.draw(app); app.hits = {}; app.modal.draw() end)
            app.modal = nil
            done.pause, done.surr = true, true
        end
    end
    if mc and mc.meta and mc:myTurn() and not st.react and st.cv.co == nil and #st.queue == 0 and not st.pendingView and st.ready and not st.overlay
        and S._fight.round >= 4 and #S._fight.p.hand >= 4 and want("mine", function() return true end) then
        shot("duelo-mi-turno", function() S.draw(app) end)
    end
    if mc and mc.meta and S._fight.active == "e" and not st.react and st.cv.co == nil and #st.queue == 0 and not st.pendingView and st.ready and not st.overlay
        and S._fight.round >= 4 and want("foe", function() return true end) then
        shot("duelo-turno-rival", function() S.draw(app) end)
    end
    if app.modal then app.hits = {}; app.modal.draw() end
    -- jugador automático
    local nx = srv:nextStep()
    if mc and mc.meta and not mc.finished and nx and nx.actor == ME_SIDE and mc:myTurn() and #st.queue == 0
        and st.cv.co == nil and not st.acting and not st.pendingView and st.ready and not app.modal then
        local a = nx.action
        local D = S._driver
        if a.type == "play" then
            local tg = a.target
            if tg and ME_SIDE == "e" then tg = {hero = tg.hero and (tg.hero == "p" and "e" or "p") or nil, side = tg.side and (tg.side == "p" and "e" or "p") or nil, lane = tg.lane, handUid = tg.handUid, none = tg.none} end
            D.play(a.index, tg)
        elseif a.type == "poker_swap" then D.swap(a.idx)
        elseif a.type == "poker_play" then D.pokerPlay()
        elseif a.type == "poker_revert" then D.revert()
        elseif a.type == "end_turn" then D.endTurn()
        elseif a.type == "react_pass" then D.pass()
        end
    end
    if app.went then break end
end
print("frames", frames, "capturas", done.start, done.turn, done.react, done.end_)
