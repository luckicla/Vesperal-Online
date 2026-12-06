dofile("./lovestub.lua")
math.randomseed(7)
local app = dofile("./appstub.lua")
local K = require("data.content")
local R = require("logic.run")
local F = require("logic.fight")
local Combat = require("scenes.combat")
local run = R.new(app.data, "starter", "Normal", "clasica", nil, "seed1", false)
local enemy = K.enemies and K.enemies[1] or nil
local eid
for id, e in pairs(K.enemyById) do if (e.act or 1) == 1 and e.kind == "duel" then eid = id break end end
local node = {enemy = eid, type = "duel", col = 1, row = 1}
R.startFight(run, node)
app.data.run = run
Combat.enter(app)
local f = run.fight
local frames, turns = 0, 0
local MAXF = 20000
while frames < MAXF and not f.outcome do
    frames = frames + 1
    app.t = app.t + 1/60
    Combat.update(app, 1/60)
    Combat.draw(app)
    if not Combat._busy() and f.active == "p" and not f.outcome then
        -- juega todo lo posible y termina el turno
        local played = false
        for hi = #f.p.hand, 1, -1 do
            local tg = F.targets(f, f.p, hi)
            if #tg > 0 and F.costOf(f, f.p, f.p.hand[hi]) <= f.p.mana then
                local t = tg[1]
                local ok = Combat._play(hi, (not t.none) and t or nil)
                if ok then played = true; break end
            end
        end
        if not played then
            if not f.p.poker.used and #f.p.poker.hand > 0 then
                Combat._run(function() F.pokerPlay(f, f.p) end)
            else
                Combat._run(function() F.endTurn(f) end); turns = turns + 1
            end
        end
    end
end
print(string.format("offline: frames=%d turnos=%d outcome=%s saves=%s", frames, turns, tostring(f.outcome), tostring(app.saves)))
assert(f.outcome, "el duelo offline no terminó")
print("OFFLINE OK")
