-- Prueba del modo cooperativo con texlua/lua 5.3 o 5.4: juega expediciones completas de 2, 3 y 4 jugadores
-- pasando el estado por JSON entre cada acción (como hace la Edge Function).
-- Uso: texlua scripts/test-coop.lua <carpeta game/ del juego> [expediciones por tamaño] [semilla] [actos]
local game = arg[1] or "/home/claude/wt-o2-coop/game"
local runs = tonumber(arg[2] or "3")
local seed0 = tonumber(arg[3] or "1")
local acts = tonumber(arg[4] or "1")
local smart = arg[5] == "smart"      -- jugadores con el piloto automático del servidor (prueba de expediciones largas)
local here = (arg[0]:match("^(.*)/scripts/") or ".")
package.path = game .. "/?.lua;" .. here .. "/supabase/functions/_shared/lua/?.lua;" .. package.path

local J = require("json")
local H = require("coop_headless")
local K = require("data.content")
local D = require("data.coop")
-- opcional: un trozo de Lua para ajustar los datos del cooperativo (D) en pruebas de equilibrio
if arg[6] then assert(load(arg[6], "ajuste", "t", {D = D, K = K, pairs = pairs, ipairs = ipairs}))() end

local stats = {runs = 0, victories = 0, defeats = 0, abandoned = 0, actions = 0, errors = 0, events = 0, fights = 0,
               downs = 0, phases = 0, passes = 0, pairs = 0, timeouts = 0, maxState = 0, maxView = 0, aways = 0}
local errorsByCode = {}
local phaseSeen, kindSeen = {}, {}

local decks = {"starter", "ember", "tide", "thorn", "eclipse"}
local pokers = {"clasica", "dorada", "bufon", "cristal", "hierro", "sangre", "arcanos"}

local function spec(i, user)
    local d = decks[(i % #decks) + 1]
    return {user_id = user, seat = i, deck = d, poker = pokers[(i % #pokers) + 1], mazo = K.deckById[d].cards}
end

local function count(ev)
    stats.events = stats.events + #ev
    for _, e in ipairs(ev) do
        kindSeen[e.kind] = (kindSeen[e.kind] or 0) + 1
        if e.kind == "player_down" then stats.downs = stats.downs + 1 end
        if e.kind == "pass" then stats.passes = stats.passes + 1 end
        if e.kind == "pair" then stats.pairs = stats.pairs + 1 end
        if e.kind == "fight_start" then stats.fights = stats.fights + 1 end
        if e.kind == "fight_win" or e.kind == "fight_lose" then
            local k = e.kind .. ":" .. tostring(e.data.kind)
            stats.byFight = stats.byFight or {}
            stats.byFight[k] = (stats.byFight[k] or 0) + 1
        end
        if e.kind == "boss_phase" then stats.bossPhases = (stats.bossPhases or 0) + 1 end
        if e.kind == "away" then stats.aways = stats.aways + 1 end
    end
end

local function call(fn, ...)
    local out = J.decode(fn(...))
    return out
end

-- Elige una acción para el jugador según su vista
local function choose(view, uid)
    local ph = view.phase
    if ph == "map" then
        local rows = view.map.reachable
        if view.map.votes[uid] and math.random() < .8 then return nil end
        return {type = "vote", row = rows[math.random(#rows)]}
    elseif ph == "fight" then
        local fv = view.fight
        local o = fv.options
        if not o then return nil end
        if smart then return {type = "autoplay"} end
        local acts = {}
        if o.poker.canSwap and math.random() < .3 then acts[#acts + 1] = {type = "poker_swap", idx = {1, 3}} end
        for _, h in ipairs(o.hand) do
            if h.playable then
                local t = h.targets[math.random(#h.targets)]
                acts[#acts + 1] = {type = "play", index = h.index, uid = h.uid, target = (not t.none) and t or nil}
            end
        end
        if o.poker.canPlay and math.random() < .7 then acts[#acts + 1] = {type = "poker_play"} end
        if #o.pass > 0 and #o.hand > 0 and math.random() < .15 then
            acts[#acts + 1] = {type = "pass", index = math.random(#o.hand), to = o.pass[math.random(#o.pass)]}
        end
        if #acts == 0 or math.random() < .12 then return {type = "end_turn"} end
        return acts[math.random(#acts)]
    elseif ph == "loot" then
        local l = view.loot
        if not l.cardDone[uid] then
            return {type = "loot_card", index = math.random(0, #(l.cards or {}))}
        end
        if l.turn <= l.picks and l.order[l.turn] == uid then
            local pick
            for _, r in ipairs(l.pool) do
                local taken = false
                for _, t in pairs(l.taken) do if t == r then taken = true end end
                if not taken then pick = r; break end
            end
            return {type = "loot_relic", id = pick}
        end
        return nil
    elseif ph == "rest" then
        local r = view.rest
        if not r or r.done then return nil end
        if r.dream then return {type = "rest_pick", index = math.random(#r.dream)} end
        local opt = r.opts[math.random(#r.opts)]
        return {type = "rest_do", option = opt, card = math.random(5)}
    elseif ph == "shop" then
        local s = view.shop
        if not s or s.done then return nil end
        if math.random() < .35 then
            local k = math.random(3)
            if k == 1 then return {type = "buy", kind = "card", index = math.random(#s.stock.cards)} end
            if k == 2 then return {type = "buy", kind = "relic", index = math.random(#s.stock.relics)} end
            return {type = "buy", kind = "poker", index = math.random(#s.stock.poker)}
        end
        if math.random() < .15 then return {type = "buy", kind = "heal"} end
        if math.random() < .1 then return {type = "buy", kind = "remove", card = math.random(12)} end
        return {type = "shop_done"}
    elseif ph == "event" then
        local e = view.event
        if e.stage == "vote" then
            if e.votes[uid] then return nil end
            return {type = "event_vote", index = math.random(#e.opts)}
        end
        if e.sub and not e.sub.done then return {type = "event_sub", index = math.random(5)} end
        return {type = "event_continue"}
    end
    return nil
end

local function run(n, g)
    math.randomseed(seed0 * 1000 + n * 17 + g)
    local users, specs = {}, {}
    for i = 1, n do users[i] = "user-" .. i; specs[i] = spec(i + g, users[i]) end
    local res = call(H.new_match, J.encode({specs = specs, rules = {acts = acts, difficulty = "Normal", turn_seconds = 60, debug_autoplay = smart or nil}, seed = seed0 * 31 + g}))
    assert(res.ok, "new_match: " .. tostring(res.error) .. " " .. tostring(res.message))
    local stateJson = J.encode(res.state)
    count(res.events)
    local finished = res.finished
    local steps, idle = 0, 0
    local result
    local away = {}
    -- el último jugador se «desconecta» en algunas expediciones (para probar la ausencia)
    local dropper = (g % 3 == 0) and users[n] or nil
    while not finished do
        steps = steps + 1
        assert(steps < 30000, "expedición sin fin")
        local progressed = false
        for _, uid in ipairs(users) do
            if finished then break end
            local who = (uid == dropper and steps > 40) and nil or uid
            if who then
                local v = call(H.view, stateJson, uid).view
                assert(v and v.phase, "vista vacía")
                stats.maxView = math.max(stats.maxView, #J.encode(v))
                phaseSeen[v.phase] = (phaseSeen[v.phase] or 0) + 1
                -- la vista nunca lleva la mano del enemigo
                if v.fight then
                    for _, t in pairs(v.fight.tables) do
                        assert(t.e.hand == nil, "se filtra la mano del enemigo")
                    end
                end
                local action = choose(v, uid)
                if action then
                    local out = call(H.act, stateJson, uid, J.encode(action))
                    stats.actions = stats.actions + 1
                    if out.ok then
                        progressed = true
                        stateJson = J.encode(out.state)
                        stats.maxState = math.max(stats.maxState, #stateJson)
                        count(out.events)
                        finished = out.finished
                        result = out.result or result
                        assert(out.view, "act sin vista")
                    else
                        stats.errors = stats.errors + 1
                        errorsByCode[out.error] = (errorsByCode[out.error] or 0) + 1
                        if out.error == "internal" then error("error interno: " .. tostring(out.message)) end
                    end
                end
            end
        end
        if not progressed then
            idle = idle + 1
            -- nadie puede avanzar: vence el plazo
            if idle > 0 then
                local out = call(H.timeout, stateJson)
                assert(out.ok, "timeout: " .. tostring(out.error) .. " " .. tostring(out.message))
                stats.timeouts = stats.timeouts + 1
                stateJson = J.encode(out.state)
                count(out.events)
                finished = out.finished
                result = out.result or result
                idle = 0
            end
        end
    end
    assert(result, "sin resultado")
    stats.runs = stats.runs + 1
    if result.reason == "victory" then stats.victories = stats.victories + 1
    elseif result.reason == "wipe" then stats.defeats = stats.defeats + 1
    else stats.abandoned = stats.abandoned + 1 end
    -- reparto de oro: una entrada por jugador
    for _, u in ipairs(users) do assert(result.rewards[u] and result.rewards[u].gold >= 0, "sin recompensa") end
    return result.reason, steps
end

for _, n in ipairs({2, 3, 4}) do
    for g = 1, runs do
        local reason, steps = run(n, g)
        print(string.format("coop %d jugadores #%d: %s en %d pasos", n, g, reason, steps))
    end
end
local keys = {}
for k in pairs(errorsByCode) do keys[#keys + 1] = k end
table.sort(keys)
local parts = {}
for _, k in ipairs(keys) do parts[#parts + 1] = k .. "=" .. errorsByCode[k] end
print(string.format("expediciones: %d (victorias %d, derrotas %d, abandonos %d) · acciones: %d · rechazadas: %d [%s] · eventos: %d",
    stats.runs, stats.victories, stats.defeats, stats.abandoned, stats.actions, stats.errors, table.concat(parts, " "), stats.events))
print(string.format("combates: %d · caidas: %d · pases: %d · parejas: %d · plazos: %d · ausencias: %d · estado max: %d B · vista max: %d B",
    stats.fights, stats.downs, stats.passes, stats.pairs, stats.timeouts, stats.aways, stats.maxState, stats.maxView))
do
    local bf = {}
    for k, v in pairs(stats.byFight or {}) do bf[#bf + 1] = k .. "=" .. v end
    table.sort(bf)
    print("combates: " .. table.concat(bf, " ") .. " · fases de jefe: " .. tostring(stats.bossPhases or 0))
end
local ph = {}
for k, v in pairs(phaseSeen) do ph[#ph + 1] = k .. "=" .. v end
table.sort(ph)
print("fases vistas: " .. table.concat(ph, " "))
print("OK")
