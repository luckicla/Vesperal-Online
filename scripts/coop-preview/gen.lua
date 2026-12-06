-- Genera vistas reales del servidor (motor Lua headless) para las réplicas. Uso: texlua gen.lua <escenario>
-- Escribe $COOP_PREVIEW/scn_<escenario>.json (por defecto /tmp/o2-coop-r) con {view, events, members}
local WORK = (os.getenv("COOP_PREVIEW") or "/tmp/o2-coop-r"):gsub("/*$", "")
local GAME = (os.getenv("VESPERAL_GAME") or "../../../game"):gsub("/*$", "")
local HERE = ((arg and arg[0] or ""):match("^(.*)/[^/]*$") or ".")
local game = GAME
package.path = game .. "/?.lua;" .. HERE .. "/../../supabase/functions/_shared/lua/?.lua;" .. package.path
local J = require("json")
local H = require("coop_headless")
local K = require("data.content")
local name = arg[1] or "map"
local N = tonumber(arg[2] or "3")
math.randomseed(tonumber(arg[3] or "11"))

local function specs(n)
    local decks = {"starter", "ember", "tide", "thorn"}
    local out = {}
    for i = 1, n do out[i] = {user_id = "u" .. i, seat = i, deck = decks[i], poker = "clasica", mazo = K.deckById[decks[i]].cards} end
    return out
end
local S
local evlog = {}
local seq = 0
local function new(n, rules)
    local r = J.decode(H.new_match(J.encode({specs = specs(n), rules = rules or {acts = 1, difficulty = "Normal", turn_seconds = 60, debug_autoplay = true}, seed = 7})))
    assert(r.ok, tostring(r.error))
    S = r.state
end
local function act(uid, a)
    local r = J.decode(H.act(J.encode(S), uid, J.encode(a)))
    if r.ok then
        S = r.state
        for _, e in ipairs(r.events or {}) do seq = seq + 1; evlog[#evlog + 1] = {seq = seq, kind = e.kind, data = e.data} end
    end
    return r
end
local function view(uid) return J.decode(H.view(J.encode(S), uid)).view end
local function mut(fn) fn(S) end

local function voteAll(row)
    for i = 1, N do act("u" .. i, {type = "vote", row = row or view("u1").map.reachable[1]}) end
end
local function playTurn(uid, keep)
    local v = view(uid)
    if v.phase ~= "fight" or not v.fight or not v.fight.options then return end
    for _ = 1, 4 do
        v = view(uid)
        if v.phase ~= "fight" or not v.fight or not v.fight.options then return end
        local done = true
        for _, o in ipairs(v.fight.options.hand) do
            if o.playable and #o.targets > 0 then
                local t = o.targets[1]
                local r = act(uid, {type = "play", index = o.index, uid = o.uid, target = t})
                if r.ok then done = false; break end
            end
        end
        if done then break end
    end
    v = view(uid)
    if v.fight and v.fight.options and v.fight.options.poker.canPlay then act(uid, {type = "poker_play"}) end
    if not keep then act(uid, {type = "end_turn"}) end
end
local function roundAll(except)
    for i = 1, N do local u = "u" .. i; if u ~= except then playTurn(u) end end
end
local function out(v, extra)
    local members = {}
    local names = {"Lucía_88", "Marcos", "Iria", "Nico"}
    for i = 1, N do members[i] = {user_id = "u" .. i, username = names[i]:lower(), display_name = names[i]} end
    local f = io.open(WORK .. "/scn_" .. name .. ".json", "w")
    f:write(J.encode({view = v, events = extra or {}, members = members}))
    f:close()
    print(name, v.phase, #J.encode(v) .. " bytes")
end
local function setNode(col, row, ty, extra)
    mut(function(st)
        local n = st.run.map[col][row]
        n.type = ty
        for k, v in pairs(extra or {}) do n[k] = v end
    end)
end
local function toBoss()
    mut(function(st)
        local cols = st.run.cols or 6
        local boss
        for r, n in pairs(st.run.map[cols]) do boss = n end
        for c = 1, cols - 1 do
            for r, n in pairs(st.run.map[c]) do
                if c == cols - 1 then n.next = {boss.row} end
            end
        end
        local row
        for r, n in pairs(st.run.map[cols - 1]) do row = r; break end
        st.run.pos = {col = cols - 1, row = row}
        st.run.visited = st.run.visited or {}
        st.run.visited[cols - 1] = row
    end)
end

local sc = {}
function sc.map() new(N); act("u2", {type = "vote", row = view("u1").map.reachable[1]}) end
function sc.map_hold()
    new(N)
    local rows = view("u1").map.reachable
    act("u1", {type = "vote", row = rows[1]}); act("u2", {type = "vote", row = rows[2] or rows[1]})
    local r = act("u3", {type = "vote", row = rows[1]})
    -- el último evento «vote_result» llega con la vista nueva
end
function sc.fight() new(N); voteAll(); roundAll(); end
function sc.fight_mid()
    new(N); voteAll(); roundAll()
    playTurn("u1", true)
    act("u2", {type = "pass", index = 1, to = "u3"})
end
function sc.boss()
    new(N); toBoss(); voteAll(); roundAll(); roundAll()
end
function sc.boss_p2()
    new(N); toBoss(); voteAll()
    mut(function(st) st.fight.pool.hp = math.floor(st.fight.pool.max * .55) end)
    roundAll(); roundAll()
end
function sc.loot()
    new(N); voteAll()
    mut(function(st) st.fight.pool.hp = 2 end)
    for _ = 1, 6 do
        if view("u1").phase ~= "fight" then break end
        roundAll()
    end
end
function sc.loot_boss()
    new(N); toBoss(); voteAll()
    mut(function(st) st.fight.pool.hp = 2 end)
    for _ = 1, 6 do
        if view("u1").phase ~= "fight" then break end
        roundAll()
    end
end
function sc.rest() new(N); setNode(1, view("u1").map.reachable[1], "rest"); voteAll() end
function sc.rest_done()
    sc.rest()
    local r = act("u1", {type = "rest_do", option = "rest"})
    if not r.ok then print("rest fail", r.error, r.message) end
end
function sc.shop() new(N); setNode(1, view("u1").map.reachable[1], "shop"); voteAll()
    mut(function(st) for _, p in pairs(st.players) do p.run.fichas = 140 end end)
end
function sc.event()
    new(N)
    local id
    for _, e in ipairs(K.events) do if e.nodes and e.nodes.menu and #(e.nodes.menu.opts or {}) >= 3 then id = e.id; break end end
    setNode(1, view("u1").map.reachable[1], "event", {event = id})
    voteAll()
    act("u1", {type = "event_vote", index = 1}); act("u2", {type = "event_vote", index = 2})
end
function sc.event_result()
    new(N)
    local id
    for _, e in ipairs(K.events) do if e.nodes and e.nodes.menu and #(e.nodes.menu.opts or {}) >= 3 then id = e.id; break end end
    setNode(1, view("u1").map.reachable[1], "event", {event = id})
    voteAll()
    for i = 1, N do act("u" .. i, {type = "event_vote", index = 1}) end
end
function sc.finish()
    new(N); voteAll()
    mut(function(st)
        st.over = true; st.phase = "end"
        local rew = {}
        for i = 1, N do rew["u" .. i] = {gold = 340 + 20 * i} end
        st.result = {reason = "victory", victory = true, winners = st.order, losers = {}, rewards = rew, stats = {duels = 6, elites = 2, bosses = 1, floors = 10}, acts = 1}
    end)
end
function sc.finish_lost()
    new(N); voteAll()
    mut(function(st)
        st.over = true; st.phase = "end"
        local rew = {}
        for i = 1, N do rew["u" .. i] = {gold = 80 + 5 * i} end
        st.result = {reason = "wipe", victory = false, winners = {}, losers = st.order, rewards = rew, stats = {duels = 3, elites = 1, bosses = 0, floors = 5}, acts = 1}
    end)
end

assert(sc[name], "escenario desconocido")
sc[name]()
local who = arg[4] or "u1"
local v = view(who)
-- solo los eventos más recientes (los de la última acción)
local recent = {}
for i = math.max(1, #evlog - (tonumber(arg[5] or "0"))), #evlog do recent[#recent + 1] = evlog[i] end
out(v, tonumber(arg[5] or "0") > 0 and recent or {})
