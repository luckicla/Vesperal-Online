-- Ejecuta la escena coop_game con una vista real y vuelca lo dibujado. Uso: texlua run.lua <escenario> <salida.json> [frames] [mx] [my] [lang]
local WORK = (os.getenv("COOP_PREVIEW") or "/tmp/o2-coop-r"):gsub("/*$", "")
local GAME = (os.getenv("VESPERAL_GAME") or "../../../game"):gsub("/*$", "")
local HERE = ((arg and arg[0] or ""):match("^(.*)/[^/]*$") or ".")
local H = dofile(HERE .. "/harness.lua")
local scn, out = arg[1] or "map", arg[2] or (WORK .. "/out.json")
local frames_n = tonumber(arg[3] or "40")
local MX, MY = tonumber(arg[4] or "-1"), tonumber(arg[5] or "-1")
local lang = arg[6] or "es"
local function readfile(p) local f = assert(io.open(p, "rb")); local s = f:read("*a"); f:close(); return s end
local Json = require("online.json")
local Client = dofile(GAME .. "/online/coop_client.lua")
local data = Json.decode(readfile(WORK .. "/scn_" .. scn .. ".json"))
Client.normalize(data)
local UID = "u1"
package.loaded["online.config"] = {ok = function() return true end, url = function() return "https://x.supabase.co" end}
package.loaded["online.net"] = {reachable = true, available = function() return true end}
package.loaded["online.auth"] = {loggedIn = function() return true end, userId = function() return UID end, username = function() return "lucia_88" end,
    on = function() end, verifying = function() return false end, email = function() return "l@x.es" end, setProfile = function() end}
package.loaded["online.sync"] = {state = "ok", pending = function() return 0 end, pullSoon = function() end}
local Api = {available = function() return true end}
function Api.room_state(id, cb) end
function Api.avatar_download(p, cb) end
package.loaded["online.api"] = Api
package.loaded["online.presence"] = {registerScene = function() end}
_G.NOW = 100
local T = require("ui.theme")
T.load()
local Lang = require("idioma")
Lang.set(lang)
local X = require("ui.fx")
local acts = {}
local app = {t = 100, dt = 1 / 60, mx = MX, my = MY, hits = {}, modal = nil, sceneName = "coop_game", notices = {},
    data = {oro = 1234, options = {motion = true, particles = true, effects = 100, master = 100}, collection = {}, decks = {starter = true}, pokerDecks = {clasica = true}}}
function app:notify(t) self.notice = t end
function app:play() end
function app:save() end
function app:go(name, args) self.wentTo = name end
function app:confirmBuy(what, cost, fn) self.confirm = {what, cost, fn} end
_G.VESPERAL = app
local fc = {view = data.view, status = "ok", events = data.events or {}, version = 1}
function fc:remaining() return 37.5 end
function fc:busy() return false end
function fc:act(a, cb) acts[#acts + 1] = a; if cb then cb(true) end return true end
function fc:drain() local e = self.events; self.events = {}; return e end
function fc:update() end
function fc:stop() end
local S = require("online.scenes.coop_game")
S.enter(app, {client = fc, members = data.members, back = "online_menu"})
local function step(dt)
    app.t = app.t + dt; _G.NOW = _G.NOW + dt; app.dt = dt
    app.hits = {}
    S.update(app, dt)
    H.reset()
    S.draw(app)
    if app.modal and app.modal.draw then app.modal.draw() end
    T.drawTooltip(app)
end
local function click(x, y)
    app.mx, app.my = x, y
    for i = #app.hits, 1, -1 do
        local h = app.hits[i]
        if T.inside(h.x, h.y, h.w, h.h, x, y) then h.fn(); return true end
    end
    return false
end
for _ = 1, frames_n do step(1 / 30) end
if arg[7] then
    for cmd in arg[7]:gmatch("[^;]+") do
        local k, v = cmd:match("^(%a+):(.*)$")
        if k == "f" then for _ = 1, tonumber(v) do step(1 / 30) end
        elseif k == "m" then local x, y = v:match("([%d%.%-]+),([%d%.%-]+)"); app.mx, app.my = tonumber(x), tonumber(y)
        elseif k == "c" then local x, y = v:match("([%d%.%-]+),([%d%.%-]+)"); local ok = click(tonumber(x), tonumber(y)); print("click", x, y, ok and "hit" or "miss"); step(1 / 30)
        elseif k == "id" then local done = false
            for _, h in ipairs(app.hits) do if h.id == v then h.fn(); done = true; break end end
            print("id", v, done and "hit" or "miss"); step(1 / 30)
        elseif k == "cf" then if app.confirm then print("confirm", app.confirm[1], app.confirm[2]); app.confirm[3](); app.confirm = nil else print("no confirm") end
        elseif k == "key" then if S.keypressed then S.keypressed(app, v) end
        end
    end
end
local hits = {}
for _, h in ipairs(app.hits) do hits[#hits + 1] = {h.x, h.y, h.w, h.h, h.id} end
local function enc(v)
    local t = type(v)
    if t == "nil" then return "null" elseif t == "boolean" then return tostring(v)
    elseif t == "number" then return string.format("%.4f", v)
    elseif t == "string" then return '"' .. v:gsub('[%c"\\]', function(c) return string.format("\\u%04x", c:byte()) end) .. '"'
    elseif t == "table" then
        if #v > 0 or next(v) == nil then local p = {}; for i = 1, #v do p[i] = enc(v[i]) end; return "[" .. table.concat(p, ",") .. "]" end
        local p = {}; for k, x in pairs(v) do p[#p + 1] = enc(tostring(k)) .. ":" .. enc(x) end; return "{" .. table.concat(p, ",") .. "}"
    end
    return "null"
end
local f = io.open(out, "w")
f:write(enc({cmds = H.getCmds(), hits = hits, notice = app.notice, went = app.wentTo, acts = acts}))
f:close()
for i, a in ipairs(acts) do local p = {}; for kk, vv in pairs(a) do p[#p + 1] = kk .. "=" .. (type(vv) == "table" and "{..}" or tostring(vv)) end; table.sort(p); print("  acción", i, table.concat(p, " ")) end
print(scn, #H.getCmds() .. " comandos", #hits .. " zonas", app.notice or "", #acts .. " acciones")
