-- Jugador automático de pruebas para el modo FFA (usado por test-ffa-client.lua): elige rival, usa la baza y juega cartas.
local FFA = require('logic.ffa')
local K = require('data.content')
local function pickFoe(S, a, mode)
    local best, bi
    for i = 1, S.n do
        if i ~= a and S.players[i].alive then
            local score
            if mode == "weak" then score = -S.sides[i].hp + math.random() * 3
            elseif mode == "rand" then score = math.random()
            else score = -S.sides[i].hp - 10 * (S.players[i].guard_left or 0) * 0 + math.random() end
            if not best or score > best then best, bi = score, i end
        end
    end
    return bi
end

local function botTurn(S, a, mode)
    local uid = S.players[a].user_id
    local foe = pickFoe(S, a, mode)
    local guard = 0
    while guard < 40 and not S.over and S.active == a do
        guard = guard + 1
        if not S.players[foe].alive then foe = pickFoe(S, a, mode) end
        local v = FFA.view(S, uid)
        local o = v.options
        local act
        if o then
            if o.poker.canSwap and math.random() < .3 then act = {type = "poker_swap", idx = {1, 3}} end
            if not act and o.poker.canPlay and not S.sides[a].poker.used and math.random() < .9 then
                act = {type = "poker_play", foe = foe}
            end
            if not act then
                local plays = {}
                for _, h in ipairs(o.hand) do
                    if h.playable then
                        local list = h.targets
                        if h.by_foe then for _, e in ipairs(h.by_foe) do if e.foe == foe then list = e.targets end end end
                        if #list > 0 then plays[#plays + 1] = {h = h, list = list} end
                    end
                end
                table.sort(plays, function(x, y) return x.h.cost > y.h.cost end)
                if #plays > 0 and math.random() < .95 then
                    local p = plays[1]
                    local t = p.list[math.random(#p.list)]
                    for _, tt in ipairs(p.list) do if tt.hero == "e" then t = tt end end
                    act = {type = "play", index = p.h.index, uid = p.h.uid, target = (not t.none) and t or nil, foe = foe}
                else act = {type = "end_turn", foe = foe} end
            end
        else act = {type = "end_turn", foe = foe} end
        act.foe = act.foe or foe
        local ok, err = FFA.act(S, uid, act)
        if not ok then
            -- acción ilegal: termina el turno
            local ok2, err2 = FFA.act(S, uid, {type = "end_turn", foe = foe})
            if not ok2 then error("end_turn falló: " .. tostring(err2)) end
        end
    end
    if S.active == a and not S.over then error("el turno no avanza") end
end


return {botTurn = botTurn, pickFoe = pickFoe}
