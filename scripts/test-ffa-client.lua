-- Prueba del adaptador del cliente (game/online/ffa_client.lua) con api.lua y net.lua REALES contra un servidor falso que
-- usa el motor FFA de verdad (game/logic/ffa.lua): JSON de ida y vuelta, consultas, acciones, 409 y deduplicación de eventos.
--   texlua scripts/test-ffa-client.lua <ruta/a/game>
local GAME = (arg[1] or "../wt-o2-ffa/game"):gsub("/$", "") .. "/"
unpack = unpack or table.unpack
math.atan2 = math.atan2 or function(y, x) return math.atan(y, x) end
loadstring = loadstring or load
package.path = GAME .. "?.lua;" .. GAME .. "?/init.lua;" .. package.path

local clock = 0
love = {
    _os = "Linux",
    filesystem = {read = function() return nil end, write = function() return true end, getInfo = function() return nil end,
        createDirectory = function() end, getDirectoryItems = function() return {} end},
    timer = {getTime = function() return clock end},
    system = {getOS = function() return "Linux" end},
    math = {random = function(a, b) if a then return math.random(a, b or a) end return math.random() end},
    window = {setTitle = function() end},
    keyboard = {},
}
local fails = 0
local function check(c, m) if not c then fails = fails + 1; print("FALLO: " .. m) else print("ok  " .. m) end end

local FFA = require("logic.ffa")
local K = require("data.content")
local Bots = dofile((arg[0]:match("^(.*)/[^/]*$") or ".") .. "/ffa-bots.lua")
local Json = require("online.json")

-- Servidor falso -------------------------------------------------------------------------------------------------------------
local decks = {"starter", "ember", "tide", "thorn"}
local specs = {}
for i = 1, 4 do
    local d = decks[i]
    specs[i] = {user_id = "u" .. i, seat = i, deck = d, poker = "clasica", mazo = K.deckById[d].cards}
end
math.randomseed(11)
local S, evs0 = FFA.new(specs, {bet = 25, turn_seconds = 60})
local log, seq, version = {}, 0, 1
local function push(list)
    for _, e in ipairs(list or {}) do seq = seq + 1; log[#log + 1] = {seq = seq, kind = e.kind, data = e.data, to = e.to} end
end
push(evs0)
local function iso(t) return os.date("!%Y-%m-%dT%H:%M:%SZ", math.floor(t)) end
local BASE = 1800000000
local function payload(since, userIdx)
    local evl = {}
    for _, e in ipairs(log) do
        if e.seq > since and (e.to == nil or e.to == userIdx) then evl[#evl + 1] = {seq = e.seq, kind = e.kind, data = FFA.copy(e.data)} end
    end
    return {ok = true, match = {id = "m1", room_id = "r1", mode = "ffa", version = version, finished = S.over,
        turn_user = S.players[S.active].user_id, deadline = iso(BASE + 42), server_time = iso(BASE)},
        events = evl, last_seq = seq, view = FFA.copy(FFA.view(S, "u1"))}
end
local SENT = {}
local function server(wire, done)
    SENT[#SENT + 1] = wire
    local auth = wire.headers and wire.headers.Authorization
    if wire.url:find("/functions/v1/match", 1, true) then
        local body = Json.decode(wire.body)
        if body.op == "poll" then
            return done({status = 200, body = Json.encode(payload(body.since or 0, 1))})
        elseif body.op == "act" then
            if body.version ~= version then
                local p = payload(0, 1); p.ok = false; p.error = "version_mismatch"
                return done({status = 409, body = Json.encode(p)})
            end
            local ok, err, e = FFA.act(S, "u1", body.action)
            push(e)
            if not ok then
                local p = payload(0, 1); p.ok = false; p.error = err
                return done({status = 400, body = Json.encode(p)})
            end
            version = version + 1
            return done({status = 200, body = Json.encode(payload(0, 1))})
        end
    end
    done({status = 404, body = '{"error":"no route"}'})
end

-- Capa online real (sin sesión de verdad: se da un token de pruebas a api.lua)
package.loaded["online.config"] = {ok = function() return true end, url = function() return "https://x.supabase.co" end,
    ANON_KEY = "publishable-test", anonKey = function() return "publishable-test" end}
local Net = require("online.net")
Net.transport = server
Net.init()
package.loaded["online.auth"] = {loggedIn = function() return true end, userId = function() return "u1" end,
    fresh = function(cb) cb("test-token") end, forceRefresh = function(cb) cb("test-token") end, on = function() end}
local Api = require("online.api")
local Client = require("online.ffa_client")

local function pump(n, dt) for _ = 1, n or 5 do clock = clock + (dt or .1); Net.update(dt or .1) end end

-- Tiempos ------------------------------------------------------------------------------------------------------------------
check(Client.parseTime("2027-01-15T08:00:00Z") == 1800000000, "parseTime: 2027-01-15T08:00:00Z")
check(math.abs(Client.parseTime("2027-01-15T08:00:42.500Z") - 1800000042.5) < 1e-6, "parseTime con fracción")
check(Client.parseTime("2027-01-15T10:00:00+02:00") == 1800000000, "parseTime con desfase")
check(Client.parseTime("basura") == nil and Client.parseTime(nil) == nil, "parseTime inválido")

-- Primera consulta: historial descartado, vista normalizada ------------------------------------------------------------------
local c = Client.new("00000000-0000-4000-8000-000000000001")
check(c.view == nil, "sin vista al empezar")
local evBefore = seq
c:update(1.2)
pump(5)
check(c.view ~= nil and c.view.you == 1 and c.view.n == 4, "la vista llega: you=1, n=4")
check(c.since == evBefore and #c:takeEvents() == 0, "el historial anterior se descarta (since=" .. c.since .. ")")
local lanesOk = true
for _, s in ipairs(c.view.sides) do
    if type(s.lanes) ~= "table" or s.laneList == nil then lanesOk = false end
    for l, u in pairs(s.lanes) do if type(l) ~= "number" or u.lane ~= l then lanesOk = false end end
end
check(lanesOk, "carriles normalizados a tabla por carril")
check(c.version == 1 and c.match and c.match.mode == "ffa", "versión y datos de la partida")
local rem = c:remaining()
check(rem and math.abs(rem - 42) < .01, "plazo restante 42 s (" .. tostring(rem) .. ")")
c:update(5)
check(c:remaining() < 38, "el plazo baja con el reloj del cliente")
check(c.error == nil and c.fails == 0, "sin errores de red")

-- Un solo envío a la vez y sin consulta simultánea ---------------------------------------------------------------------------
local before = #SENT
c.inflight = true
c:update(10)
check(#SENT == before, "no lanza otra consulta mientras hay una en curso")
c.inflight = false

-- Llegar al turno de u1 con bots y consultar ---------------------------------------------------------------------------------
local function toMyTurn()
    local guard = 0
    while S.active ~= 1 and not S.over and guard < 200 do
        guard = guard + 1
        local a = S.active
        local orig = FFA.act
        FFA.act = function(SS, u, act) local ok, err, e = orig(SS, u, act); push(e); return ok, err, e end
        local ok, e2 = pcall(Bots.botTurn, S, a, "free")
        FFA.act = orig
        if not ok then error(e2) end
    end
    version = version + 1
end
toMyTurn()
c.timer = 5; c:update(0.01); pump(5)
check(c.view.active == 1 and c.view.options ~= nil, "es mi turno y la vista trae opciones")
check(c.version == version, "versión del cliente = versión del servidor")

-- Acción válida: terminar turno ---------------------------------------------------------------------------------------------
local gotOk, gotCode
c:send({type = "end_turn", foe = c.view.options.focus}, function(ok, code) gotOk, gotCode = ok, code end)
pump(5)
check(gotOk == true, "end_turn aceptado")
check(c.view.active ~= 1 and c.version == version, "el turno pasó y la versión subió")
local evs2 = c:takeEvents()
check(#evs2 > 0, "la respuesta de la acción trae eventos")

-- Acción fuera de turno -> error mapeable ---------------------------------------------------------------------------------------
gotOk, gotCode = nil, nil
c:send({type = "end_turn"}, function(ok, code) gotOk, gotCode = ok, code end)
pump(5)
check(gotOk == false and gotCode == "not_your_turn", "fuera de turno: not_your_turn (" .. tostring(gotCode) .. ")")
check(not c.acting, "el cliente queda libre tras el error")

-- 409: versión vieja -> vista nueva aplicada sola, sin eventos repetidos -------------------------------------------------------------
toMyTurn()
local oldVersion = c.version
local rev = c.rev
gotOk, gotCode = nil, nil
c:send({type = "end_turn", foe = 2}, function(ok, code) gotOk, gotCode = ok, code end)
pump(5)
-- el cliente reintenta solo tras version_mismatch (como relevos, cooperativo y el cliente común): la acción entra
check(gotOk == true, "versión vieja: se resincroniza y la acción se reintenta sola (" .. tostring(gotCode) .. ")")
check(c.rev > rev and c.version == version and c.view.active ~= 1, "tras el 409 se aplica la vista nueva y el turno pasa")
local seen = {}
local again = c:takeEvents()
local dups = 0
for _, e in ipairs(again) do if seen[e.seq] then dups = dups + 1 end; seen[e.seq] = true end
check(dups == 0, "el 409 no duplica eventos (resincroniza desde 0 y se filtra por seq)")
toMyTurn()
c.timer = 5; c:update(.01); pump(5)
c:send({type = "end_turn", foe = c.view.options.focus}, function(ok, code) gotOk, gotCode = ok, code end)
pump(5)
check(gotOk == true, "tras resincronizar, la acción se acepta")

-- Jugar una carta con objetivo y un rival elegido -------------------------------------------------------------------------------
toMyTurn()
c.timer = 5; c:update(.01); pump(5)
local evs = c:takeEvents()
check(#evs > 0, "llegan eventos nuevos (" .. #evs .. ")")
local seqs, dup = {}, false
for _, e in ipairs(evs) do if seqs[e.seq] then dup = true end; seqs[e.seq] = true end
check(not dup, "eventos sin repetir")
local priv = true
for _, e in ipairs(evs) do if (e.kind == "draw" or e.kind == "hand_swap") and e.data and e.data.side and e.data.side ~= 1 then priv = false end end
check(priv, "los robos de otros jugadores no llegan")
local o = c.view.options
local played = false
for _, e in ipairs(o.hand) do
    if e.playable and not played then
        local list = e.targets
        if e.by_foe then for _, b in ipairs(e.by_foe) do if b.foe == o.focus then list = b.targets end end end
        if #list > 0 then
            local t = list[1]
            c:send({type = "play", index = e.index, uid = e.uid, foe = o.focus, target = (not t.none) and t or nil}, function(ok, code) gotOk, gotCode = ok, code end)
            pump(5)
            played = true
            check(gotOk == true, "jugar carta " .. e.index .. " contra el rival " .. o.focus .. " (" .. tostring(gotCode) .. ")")
        end
    end
end
check(played, "había alguna carta jugable")

-- Sin conexión: el cliente sigue vivo y reintenta con espera -------------------------------------------------------------------
Net.transport = function(wire, done) done({status = 0, err = "network"}) end
c.timer = 10; c:update(.01); pump(40)
check(c.error ~= nil and c.fails >= 1, "fallo de red anotado (" .. tostring(c.error) .. ")")
local f1 = c.fails
c.timer = 0.2; c:update(.01); pump(10)
check(c.fails == f1, "tras un fallo espera más antes de reintentar")
Net.transport = server
c.timer = 30; c:update(.01); pump(40)
check(c.error == nil and c.fails == 0, "se recupera al volver la red")

-- Seguridad: el token solo va en la cabecera Authorization, nunca en la URL ni en el cuerpo ----------------------------------
local leaked = false
for _, w in ipairs(SENT) do
    if tostring(w.url):find("test-token", 1, true) or tostring(w.body):find("test-token", 1, true) then leaked = true end
end
check(not leaked, "el token no aparece en URL ni cuerpo")

print(fails == 0 and "TODO OK" or (fails .. " FALLOS"))
os.exit(fails == 0 and 0 or 1)
