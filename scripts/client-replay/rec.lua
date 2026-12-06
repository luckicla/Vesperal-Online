-- Grabador de dibujo: sustituye love.graphics por un registro de órdenes (rectángulos, texto, imágenes) que
-- render.py pinta con PIL usando las fuentes e imágenes reales del juego. Así la réplica sale del código real.
local W = dofile("./widths.lua")
local ROOT = (os.getenv("GAME") or "../../../wt-o2-duelo/game"):gsub("/*$", "") .. "/"
local R = {log = {}, M = {1, 0, 0, 1, 0, 0}, stack = {}, color = {1, 1, 1, 1}, font = nil, blend = "alpha", canvas = nil, lw = 1}
_G.REC = R

local function xf(x, y) local m = R.M; return m[1] * x + m[3] * y + m[5], m[2] * x + m[4] * y + m[6] end
local function mul(m, n)  -- m * n
    return {m[1]*n[1] + m[3]*n[2], m[2]*n[1] + m[4]*n[2], m[1]*n[3] + m[3]*n[4], m[2]*n[3] + m[4]*n[4],
            m[1]*n[5] + m[3]*n[6] + m[5], m[2]*n[5] + m[4]*n[6] + m[6]}
end
local function emit(t)
    if R.canvas then return end
    t.c = {R.color[1], R.color[2], R.color[3], R.color[4]}
    t.bm = R.blend
    R.log[#R.log + 1] = t
end

-- PNG: dimensiones de la cabecera
local function pngSize(path)
    local f = io.open(ROOT .. path, "rb"); if not f then return nil end
    local h = f:read(24); f:close()
    if not h or #h < 24 or h:sub(2, 4) ~= "PNG" then return nil end
    local function u32(s) return s:byte(1) * 16777216 + s:byte(2) * 65536 + s:byte(3) * 256 + s:byte(4) end
    return u32(h:sub(17, 20)), u32(h:sub(21, 24))
end

local Any = _G.Any
local function obj(t) return setmetatable(t, {__index = function(_, k) return function() return Any end end}) end

local function newFont(path, px)
    if type(path) == "number" then px, path = path, "fonts/texto.ttf" end
    local fd = W[path] or W["fonts/texto.ttf"]
    local f = {path = path, px = px or 12}
    function f:getWidth(s)
        local w = 0
        for _, cp in utf8.codes(tostring(s), true) do w = w + (fd.adv[cp] or fd.adv[63] or 500) end
        return w * self.px / 1000
    end
    function f:getHeight() return (fd.asc + fd.desc) * self.px / 1000 end
    function f:getLineHeight() return 1 end
    function f:getWrap(s, limit)
        s = tostring(s)
        local lines, maxw = {}, 0
        for para in (s .. "\n"):gmatch("(.-)\n") do
            local cur = ""
            for word in para:gmatch("%S+") do
                local try = cur == "" and word or (cur .. " " .. word)
                if self:getWidth(try) <= limit or cur == "" then cur = try else lines[#lines + 1] = cur; cur = word end
            end
            lines[#lines + 1] = cur
        end
        for _, l in ipairs(lines) do maxw = math.max(maxw, self:getWidth(l)) end
        return maxw, lines
    end
    function f:setFilter() end
    return f
end

local g = love.graphics
local known = {}
local function image(path, w, h)
    local im = obj({path = path, w = w, h = h})
    function im:getDimensions() return self.w, self.h end
    function im:getWidth() return self.w end
    function im:getHeight() return self.h end
    function im:setFilter() end
    function im:setMipmapFilter() end
    return im
end

g.newFont = function(path, px) return newFont(path, px) end
g.getFont = function() return R.font end
g.setFont = function(f) R.font = f end
g.newImage = function(src)
    if type(src) == "table" and src.gen then return image("#gen" .. src.w .. "x" .. src.h, src.w, src.h) end
    local w, h = pngSize(src)
    return image(src, w or 32, h or 32)
end
love.image.newImageData = function(w, h)
    if type(w) == "string" then local pw, ph = pngSize(w); local d = obj({gen = false, w = pw or 32, h = ph or 32, path = w})
        d.getDimensions = function(self) return self.w, self.h end
        d.getWidth = function(self) return self.w end
        d.getHeight = function(self) return self.h end
        d.getPixel = function() return .5, .5, .5, 1 end
        d.mapPixel = function() end; d.setPixel = function() end
        return d end
    local d = obj({gen = true, w = w, h = h})
    d.getDimensions = function(self) return self.w, self.h end
    d.getWidth = function(self) return self.w end
    d.getHeight = function(self) return self.h end
    d.getPixel = function() return .5, .5, .5, 1 end
    d.mapPixel = function() end; d.setPixel = function() end
    return d
end
g.newQuad = function(x, y, w, h, sw, sh) return {quad = true, x = x, y = y, w = w, h = h, sw = sw, sh = sh} end
g.newCanvas = function() return obj({canvas = true}) end
g.setCanvas = function(c) if c and os.getenv("DBGC") and not R.dbgd then R.dbgd = true; print(debug.traceback("setCanvas", 2)) end R.canvas = c end
g.getCanvas = function() return R.canvas end
g.newMesh = function(verts, mode)
    local m = obj({mesh = true, verts = verts, tex = false})
    function m:setTexture(t) self.tex = t end
    local r = 0
    for i = 2, #verts do r = math.max(r, math.sqrt(verts[i][1] ^ 2 + verts[i][2] ^ 2)) end
    m.r = r
    return m
end
g.push = function(all)
    local m = {R.M[1], R.M[2], R.M[3], R.M[4], R.M[5], R.M[6]}
    if all == "all" then m.state = {canvas = R.canvas, color = R.color, blend = R.blend, scissor = R.scissor} end
    R.stack[#R.stack + 1] = m
end
g.pop = function()
    local m = table.remove(R.stack)
    if m then
        R.M = {m[1], m[2], m[3], m[4], m[5], m[6]}
        if m.state then R.canvas, R.color, R.blend = m.state.canvas, m.state.color, m.state.blend end
    end
end
g.origin = function() R.M = {1, 0, 0, 1, 0, 0} end
g.translate = function(x, y) R.M = mul(R.M, {1, 0, 0, 1, x, y}) end
g.scale = function(sx, sy) R.M = mul(R.M, {sx, 0, 0, sy or sx, 0, 0}) end
g.rotate = function(r) local c, s = math.cos(r), math.sin(r); R.M = mul(R.M, {c, s, -s, c, 0, 0}) end
g.setColor = function(r, gg, b, a)
    if type(r) == "table" then r, gg, b, a = r[1], r[2], r[3], r[4] end
    R.color = {r, gg, b, a or 1}
end
g.getColor = function() return R.color[1], R.color[2], R.color[3], R.color[4] end
g.setBlendMode = function(m) R.blend = m end
g.getBlendMode = function() return R.blend end
g.setLineWidth = function(w) R.lw = w end
g.getLineWidth = function() return R.lw end
g.setScissor = function(x, y, w, h)
    if x then local x1, y1 = xf(x, y); local x2, y2 = xf(x + w, y + h); R.scissor = {x1, y1, x2, y2} else R.scissor = nil end
    if not R.canvas then R.log[#R.log + 1] = {op = "scissor", r = R.scissor} end
end
g.rectangle = function(mode, x, y, w, h)
    local x1, y1 = xf(x, y); local x2, y2 = xf(x + w, y + h)
    emit({op = "rect", mode = mode, x1 = x1, y1 = y1, x2 = x2, y2 = y2, lw = R.lw})
end
g.circle = function(mode, x, y, r)
    local cx, cy = xf(x, y)
    emit({op = "circle", mode = mode, cx = cx, cy = cy, r = r * R.M[1], lw = R.lw})
end
g.polygon = function(mode, ...)
    local pts = {...}
    if type(pts[1]) == "table" then pts = pts[1] end
    local out = {}
    for i = 1, #pts - 1, 2 do local px, py = xf(pts[i], pts[i + 1]); out[#out + 1] = px; out[#out + 1] = py end
    emit({op = "poly", mode = mode, pts = out, lw = R.lw})
end
g.line = function(...)
    local pts = {...}
    if type(pts[1]) == "table" then pts = pts[1] end
    local out = {}
    for i = 1, #pts - 1, 2 do local px, py = xf(pts[i], pts[i + 1]); out[#out + 1] = px; out[#out + 1] = py end
    emit({op = "line", pts = out, lw = R.lw})
end
g.print = function(s, x, y)
    local f = R.font
    if type(s) == "table" then return end
    local px, py = xf(x or 0, y or 0)
    emit({op = "text", s = tostring(s), x = px, y = py, font = f and f.path or "fonts/texto.ttf", px = (f and f.px or 12) * math.abs(R.M[1])})
end
g.printf = function(s, x, y, limit, align)
    local f = R.font
    local _, lines = f:getWrap(s, limit or 1e9)
    local lh = f:getHeight()
    for i, line in ipairs(lines) do
        local lx = x
        local lw = f:getWidth(line)
        if align == "center" then lx = x + ((limit or 0) - lw) / 2 elseif align == "right" then lx = x + (limit or 0) - lw end
        g.print(line, lx, y + (i - 1) * lh)
    end
end
g.draw = function(d, a, b, c, dd, e, f2, g2, h2)
    if R.canvas then return end
    local quad, x, y, r, sx, sy, ox, oy
    if type(a) == "table" and a.quad then quad = a; x, y, r, sx, sy, ox, oy = b, c, dd, e, f2, g2, h2
    else x, y, r, sx, sy, ox, oy = a, b, c, dd, e, f2, g2 end
    x, y, r, sx, sy, ox, oy = x or 0, y or 0, r or 0, sx or 1, sy or sx or 1, ox or 0, oy or 0
    if type(d) ~= "table" then return end
    if d.mesh == true then
        local cx, cy = xf(x, y)
        emit({op = "mesh", tex = d.tex and d.tex.path, cx = cx, cy = cy, r = d.r * math.abs(R.M[1])})
        return
    end
    local w, h = d.w, d.h
    if d.canvas == true then w, h = 100, 100 end
    if type(w) ~= 'number' then return end
    local qx, qy = 0, 0
    if quad then qx, qy, w, h = quad.x, quad.y, quad.w, quad.h end
    if not w then return end
    -- esquinas transformadas (con el origen ox, oy y la rotación local)
    local c1, s1 = math.cos(r), math.sin(r)
    local function loc(px, py)
        local lx, ly = (px - ox) * sx, (py - oy) * sy
        local rx, ry = lx * c1 - ly * s1, lx * s1 + ly * c1
        return xf(x + rx, y + ry)
    end
    local p0x, p0y = loc(0, 0); local p1x, p1y = loc(w, 0); local p2x, p2y = loc(w, h); local p3x, p3y = loc(0, h)
    emit({op = (d.canvas == true) and "canvas" or "img", path = (type(d.path) == "string") and d.path or nil, quad = quad and {qx, qy, w, h} or nil, w = d.w, h = d.h,
        pts = {p0x, p0y, p1x, p1y, p2x, p2y, p3x, p3y}})
end
g.getDimensions = function() return 1280, 720 end
g.getDPIScale = function() return 1 end
g.stencil = function(fn) end
g.setStencilTest = function() end
g.clear = function() end
g.setShader = function() end
g.setDepthMode = function() end
g.reset = function() R.M = {1, 0, 0, 1, 0, 0} end

-- volcado
function R.dump(path)
    local function num(v) return string.format("%.2f", v) end
    local function ser(v)
        local tv = type(v)
        if tv == "number" then return num(v)
        elseif tv == "string" then return string.format("%q", v):gsub("\\\n", "\\n")
        elseif tv == "boolean" then return tostring(v)
        elseif tv == "table" then
            local parts = {}
            if #v > 0 then for _, x in ipairs(v) do parts[#parts + 1] = ser(x) end return "[" .. table.concat(parts, ",") .. "]" end
            for k, x in pairs(v) do parts[#parts + 1] = string.format("%q", tostring(k)) .. ":" .. ser(x) end
            return "{" .. table.concat(parts, ",") .. "}"
        end
        return "null"
    end
    local f = io.open(path, "w")
    for _, e in ipairs(R.log) do f:write(ser(e), "\n") end
    f:close()
    R.log = {}
end
function R.reset() R.log = {}; R.M = {1, 0, 0, 1, 0, 0}; R.stack = {}; R.blend = "alpha"; R.canvas = nil end

-- imágenes reales (no versiones «pixeladas» generadas) para la réplica
function R.patch()
    local T = require("ui.theme"); local V = require("ui.cardview")
    T.pixelImage = function(path, res) return T.image(path) end
    V.pixelated = function(path, res) return T.image(path) end
end
