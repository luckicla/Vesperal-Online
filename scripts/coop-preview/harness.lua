-- Arnés: ejecuta la escena real con un LÖVE falso que GRABA lo que se dibuja (rectángulos, imágenes, texto) para
-- renderizarlo después con PIL. Uso: texlua harness.lua <escenario> <salida.json>
unpack = unpack or table.unpack
math.atan2 = math.atan2 or function(y, x) return math.atan(y, x) end
loadstring = loadstring or load
-- Carpetas (se pueden cambiar con variables de entorno): VESPERAL_GAME = carpeta game/ del juego,
-- COOP_PREVIEW = carpeta de trabajo (escenarios scn_*.json y salidas out_*.json), por defecto /tmp/o2-coop-r.
local GAME = (os.getenv("VESPERAL_GAME") or "../../../game"):gsub("/*$", "") .. "/"
local TOOL = (os.getenv("COOP_PREVIEW") or "/tmp/o2-coop-r"):gsub("/*$", "") .. "/"
local HERE = (arg and arg[0] or ""):match("^(.*)/[^/]*$") or "."
HERE = HERE .. "/"
package.path = GAME .. "?.lua;" .. HERE .. "?.lua;" .. package.path
local FW = dofile(HERE .. "fontw.lua")

local function readfile(p) local f = io.open(p, "rb"); if not f then return nil end local s = f:read("*a"); f:close(); return s end
local function exists(p) local f = io.open(p, "rb"); if f then f:close(); return true end return false end

-- Estado gráfico grabado
local cmds = {}
local M = {1, 0, 0, 0, 1, 0}      -- a b tx / c d ty
local stack = {}
local color = {1, 1, 1, 1}
local scissor = nil
local blend = "alpha"
local curFont = nil
local lineW = 1
local function tf(x, y) return M[1] * x + M[2] * y + M[3], M[4] * x + M[5] * y + M[6] end
local skipping = false
local function rec(c) if skipping then return end c.col = {color[1], color[2], color[3], color[4]}; c.sc = scissor; c.bl = blend; c.lw = lineW; c.m = {unpack(M)}; cmds[#cmds + 1] = c end

local function pngSize(path)
    local f = io.open(path, "rb"); if not f then return nil end
    local h = f:read(24); f:close()
    if not h or #h < 24 or h:sub(2, 4) ~= "PNG" then return 64, 64 end
    local function u32(s) local a, b, c, d = s:byte(1, 4); return ((a * 256 + b) * 256 + c) * 256 + d end
    return u32(h:sub(17, 20)), u32(h:sub(21, 24))
end

local function mkImage(path, w, h, kind)
    local o = {path = path, w = w, h = h, kind = kind}
    function o:getDimensions() return self.w, self.h end
    function o:getWidth() return self.w end
    function o:getHeight() return self.h end
    function o:setFilter() end
    function o:setMipmapFilter() end
    function o:getPixel() return .5, .5, .5, 1 end
    function o:setPixel() end
    function o:mapPixel() end
    return o
end

local love = {}
_G.love = love
love._os = "Linux"
local fs = {}
love.filesystem = fs
function fs.getInfo(p) local f = io.open(GAME .. p, "rb"); if f then f:close(); return {type = "file"} end; return nil end
function fs.read(p) return readfile(GAME .. p) end
fs.write = function() return true end
fs.createDirectory = function() end
fs.getDirectoryItems = function() return {} end
love.timer = {getTime = function() return _G.NOW or 0 end, getFPS = function() return 60 end}
love.mouse = {isDown = function() return false end, getPosition = function() return 0, 0 end}
love.keyboard = {isDown = function() return false end}
love.math = {random = function(a, b) if a then return math.random(a, b or a) end return math.random() end}
love.system = {getOS = function() return "Linux" end}
love.window = {setTitle = function() end}
love.audio = setmetatable({}, {__index = function() return function() end end})
love.sound = love.audio
love.event = {quit = function() end}
love.image = {newImageData = function(a, b)
    if type(a) == "number" then return mkImage(nil, a, b, "generated") end
    return mkImage(a, pngSize(GAME .. a))
end}

local g = {}
love.graphics = g
function g.setColor(r, gg, b, a)
    if type(r) == "table" then r, gg, b, a = r[1], r[2], r[3], r[4] end
    color = {r, gg, b, a or 1}
end
function g.getColor() return color[1], color[2], color[3], color[4] end
function g.push() stack[#stack + 1] = {unpack(M)} end
function g.pop() M = table.remove(stack) or {1, 0, 0, 0, 1, 0}; skipping = false end
function g.origin() M = {1, 0, 0, 0, 1, 0} end
function g.translate(x, y) M[3] = M[3] + M[1] * x + M[2] * y; M[6] = M[6] + M[4] * x + M[5] * y end
function g.scale(sx, sy)
    sy = sy or sx
    M[1], M[4] = M[1] * sx, M[4] * sx
    M[2], M[5] = M[2] * sy, M[5] * sy
end
function g.rotate(a)
    local c, s = math.cos(a), math.sin(a)
    local a1, b1, a2, b2 = M[1], M[2], M[4], M[5]
    M[1], M[2] = a1 * c + b1 * s, -a1 * s + b1 * c
    M[4], M[5] = a2 * c + b2 * s, -a2 * s + b2 * c
end
function g.shear(kx, ky)
    kx, ky = kx or 0, ky or 0
    local a1, b1, a2, b2 = M[1], M[2], M[4], M[5]
    M[1], M[2] = a1 + b1 * ky, b1 + a1 * kx
    M[4], M[5] = a2 + b2 * ky, b2 + a2 * kx
end
function g.setScissor(x, y, w, h) if x then scissor = {x, y, w, h} else scissor = nil end end
function g.getScissor() if scissor then return unpack(scissor) end end
function g.setBlendMode(m) blend = m end
function g.getBlendMode() return blend, "alphamultiply" end
function g.setLineWidth(w) lineW = w end
function g.setFont(f) curFont = f end
function g.getDimensions() return 1280, 720 end
function g.getDPIScale() return 1 end
function g.rectangle(mode, x, y, w, h) rec({k = "rect", mode = mode, x = x, y = y, w = w, h = h}) end
function g.polygon(mode, ...)
    local pts = ...; if type(pts) ~= "table" then pts = {...} end
    rec({k = "poly", mode = mode, pts = {unpack(pts)}})
end
function g.circle(mode, x, y, r) rec({k = "circle", mode = mode, x = x, y = y, r = r}) end
function g.line(...)
    local pts = ...; if type(pts) ~= "table" then pts = {...} end
    rec({k = "line", pts = {unpack(pts)}})
end
function g.points() end
function g.ellipse() end
function g.arc() end
function g.draw(img, a, b, c, d, e, f, gg, h)
    local quad, x, y, r, sx, sy, ox, oy
    if type(a) == "table" then quad, x, y, r, sx, sy, ox, oy = a, b, c, d, e, f, gg, h
    else x, y, r, sx, sy, ox, oy = a, b, c, d, e, f, gg end
    if type(img) ~= "table" or (type(img.path) ~= "string" and type(img.kind) ~= "string") then return end
    rec({k = "img", path = img.path, kind = img.kind, w = img.w, h = img.h, quad = quad and {quad.x, quad.y, quad.w, quad.h} or nil,
        x = x, y = y, r = r or 0, sx = sx or 1, sy = sy or sx or 1, ox = ox or 0, oy = oy or 0})
end
function g.print(text, x, y)
    rec({k = "text", s = tostring(text), x = x or 0, y = y or 0, font = curFont and curFont.path, size = curFont and curFont.size})
end
function g.printf() end
function g.clear() end
function g.setCanvas(c) skipping = (c ~= nil) end
function g.getCanvas() return nil end
function g.setShader() end
function g.getShader() return nil end
function g.setStencilTest() end
function g.stencil(fn) pcall(fn) end
function g.setDefaultFilter() end
function g.setBackgroundColor() end
function g.newImage(a, opt)
    if type(a) == "string" then
        if not exists(GAME .. a) then error("no existe: " .. a) end
        return mkImage(a, pngSize(GAME .. a))
    end
    return mkImage(a and a.path, a and a.w or 64, a and a.h or 64, a and a.kind)
end
function g.newQuad(x, y, w, h, iw, ih) return {x = x, y = y, w = w, h = h} end
function g.newMesh() return setmetatable({}, {__index = function() return function() end end}) end
function g.newCanvas() return setmetatable({getWidth = function() return 640 end, getHeight = function() return 360 end}, {__index = function() return function() end end}) end
function g.newShader() return setmetatable({}, {__index = function() return function() end end}) end
local fontCache = {}
function g.newFont(a, b)
    local path, size
    if type(a) == "number" then path, size = "fonts/texto.ttf", a else path, size = a, b or 12 end
    local key = tostring(path) .. size
    if fontCache[key] then return fontCache[key] end
    local tab = FW[path] or FW["fonts/texto.ttf"]
    local f = {path = path, size = size}
    local function cw(ch) return (tab.w[ch] or .5) * size end
    function f:getHeight() return tab.h * size end
    function f:getLineHeight() return 1 end
    function f:setFilter() end
    function f:getWidth(s)
        local w = 0
        for _, cp in utf8.codes(tostring(s)) do w = w + cw(utf8.char(cp)) end
        return w
    end
    function f:getWrap(s, width)
        s = tostring(s)
        local lines = {}
        local maxw = 0
        for par in (s .. "\n"):gmatch("(.-)\n") do
            local cur = ""
            for word in par:gmatch("%S+") do
                local try = cur == "" and word or (cur .. " " .. word)
                if cur ~= "" and f:getWidth(try) > (width or 1e9) then
                    lines[#lines + 1] = cur; cur = word
                else cur = try end
            end
            lines[#lines + 1] = cur
        end
        for _, l in ipairs(lines) do maxw = math.max(maxw, f:getWidth(l)) end
        return maxw, lines
    end
    fontCache[key] = f
    return f
end
g.newImageData = love.image.newImageData
function g.getFont() return g.newFont(12) end

return {love = love, cmds = cmds, reset = function() cmds = {}; M = {1,0,0,0,1,0}; stack = {}; scissor = nil; blend = "alpha"; color = {1,1,1,1} end,
    getCmds = function() return cmds end, setCmds = function(c) cmds = c end}
