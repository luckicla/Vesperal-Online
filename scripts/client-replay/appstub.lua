-- app falso para las pruebas (lo mínimo de main.lua)
local Save = require("save")
local T = require("ui.theme")
local app = {data = Save.load(), t = 0, dt = 1/60, mx = 640, my = 360, hits = {}, scenes = {}, sceneName = "x"}
app.data.options = app.data.options or {}
local o = app.data.options
o.motion = o.motion ~= false; o.speed = o.speed or "Normal"; o.effects = o.effects or 100; o.master = 100
function app:play(...) self.sounds = (self.sounds or 0) + 1 end
function app:notify(text) self.notice = text end
function app:save() self.saves = (self.saves or 0) + 1 end
function app:go(name, args) self.went = {name, args} end
T.load()
return app
