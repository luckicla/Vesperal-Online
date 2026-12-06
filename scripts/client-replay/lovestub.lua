-- Stubs permisivos de LÖVE para texlua (Lua 5.3): todo lo gráfico es un no-op que devuelve objetos «cualquier cosa».
local ROOT = (os.getenv("GAME") or "../../../wt-o2-duelo/game"):gsub("/*$", "") .. "/"
package.path = ROOT .. "?.lua;" .. ROOT .. "?/init.lua;" .. package.path
local SAVE = "./save"
os.execute("rm -rf " .. SAVE .. " && mkdir -p " .. SAVE)

local Any
local function num(_, b) return 8 end
Any = setmetatable({}, {
    __index = function(t, k)
        if k == "getWidth" or k == "getHeight" or k == "getPixelWidth" or k == "getPixelHeight" then return function() return 32 end end
        if k == "getDimensions" then return function() return 32, 32 end end
        if k == "getWrap" then return function(self, s, w) return w or 100, {tostring(s)} end end
        if k == "getLineHeight" then return function() return 1 end end
        if k == "getAscent" or k == "getDescent" or k == "getBaseline" then return function() return 10 end end
        if k == "getPixel" then return function() return .5, .5, .5, 1 end end
        if k == "type" then return function() return "Any" end end
        return function() return Any end
    end,
    __call = function() return Any end,
    __add = num, __sub = num, __mul = num, __div = num, __mod = num, __unm = function() return 0 end,
    __lt = function() return false end, __le = function() return true end,
    __concat = function(a, b) return tostring(a == Any and "" or a) .. tostring(b == Any and "" or b) end,
    __len = function() return 0 end,
})
local fontObj = setmetatable({
    getWidth = function(self, s) return #tostring(s) * 7 end,
    getHeight = function() return 16 end,
    getWrap = function(self, s, w) return #tostring(s) * 7, {tostring(s)} end,
    getLineHeight = function() return 1 end,
}, {__index = Any})

local gfx = setmetatable({
    getDimensions = function() return 1280, 720 end,
    getWidth = function() return 1280 end, getHeight = function() return 720 end,
    newFont = function() return fontObj end,
    getFont = function() return fontObj end,
    newImage = function() return Any end,
    newCanvas = function() return Any end,
    newShader = function() return Any end,
    newMesh = function() return Any end,
    newImageData = function() return Any end,
    getCanvas = function() return nil end,
    getColor = function() return 1, 1, 1, 1 end,
    getLineWidth = function() return 1 end,
}, {__index = function(t, k) return function() return Any end end})

_G.CLOCK = 0
love = {
    _os = "Linux",
    graphics = gfx,
    filesystem = {
        read = function(p) local f = io.open(SAVE .. "/" .. p, "rb"); if not f then return nil end; local s = f:read("*a"); f:close(); return s end,
        write = function(p, s) local f = io.open(SAVE .. "/" .. p, "wb"); if not f then return false end; f:write(s); f:close(); return true end,
        getInfo = function(p)
            local f = io.open(SAVE .. "/" .. p, "rb"); if f then f:close(); return {type = "file"} end
            local g = io.open(ROOT .. p, "rb"); if g then g:close(); return {type = "file"} end
        end,
        remove = function(p) return os.remove(SAVE .. "/" .. p) end,
        createDirectory = function() end,
        getSaveDirectory = function() return SAVE end,
        getDirectoryItems = function() return {} end,
        newFileData = function() return Any end,
        lines = function() return function() return nil end end,
        load = function(p) return loadfile(ROOT .. p) end,
    },
    timer = {getTime = function() return CLOCK end, getDelta = function() return 1/60 end},
    system = {getOS = function() return "Linux" end},
    math = {newRandomGenerator = function() return Any end},
    window = setmetatable({getMode = function() return 1280, 720, {} end}, {__index = function() return function() return Any end end}),
    keyboard = setmetatable({}, {__index = function() return function() return false end end}),
    mouse = setmetatable({getPosition = function() return 640, 360 end, isDown = function() return false end}, {__index = function() return function() return false end end}),
    audio = setmetatable({}, {__index = function() return function() return Any end end}),
    sound = setmetatable({}, {__index = function() return function() return Any end end}),
    image = setmetatable({}, {__index = function() return function() return Any end end}),
    data = setmetatable({}, {__index = function() return function() return "" end end}),
    event = setmetatable({}, {__index = function() return function() end end}),
    thread = setmetatable({}, {__index = function() return function() return Any end end}),
    font = setmetatable({}, {__index = function() return function() return Any end end}),
    joystick = setmetatable({}, {__index = function() return function() return {} end end}),
    touch = setmetatable({}, {__index = function() return function() return {} end end}),
}
love.math.random = function(a, b) if a == nil then return math.random() elseif b == nil then return math.random(a) else return math.random(a, b) end end
love.math.noise = function() return .5 end
if not love.math.setRandomSeed then love.math.setRandomSeed = function() end end
_G.Any = Any
