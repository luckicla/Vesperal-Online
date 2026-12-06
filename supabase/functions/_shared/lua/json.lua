-- JSON con soporte para el estado del duelo (Lua 5.3 / 5.4).
--
-- Un duelo guarda tablas de Lua cualquiera (carriles con huecos, referencias compartidas, claves numéricas). Para que
-- el estado pase por jsonb sin perder nada:
--   * una secuencia 1..n se guarda como array JSON; la tabla vacía, como []
--   * el resto, como objeto: las claves numéricas llevan «#» delante ("#2"), y las claves de texto que empiezan
--     por «#», «$» o «\» llevan «\» delante
--   * una tabla que aparece varias veces se guarda una vez como {"$id":n,"$v":...} y el resto como {"$ref":n}
--     (jsonb NO conserva el orden de las claves, por eso las referencias se resuelven al final)
--   * las claves de texto que empiezan por «_» no se guardan (cachés internas, como _res y _sig del póker)
local J = {}

local mtype = math.type
local floor = math.floor

local function escape(s)
    return '"' .. s:gsub('[%c"\\]', function(c)
        if c == '"' then return '\\"' elseif c == "\\" then return "\\\\"
        elseif c == "\n" then return "\\n" elseif c == "\r" then return "\\r" elseif c == "\t" then return "\\t" end
        return string.format("\\u%04x", c:byte())
    end) .. '"'
end

local function isArray(t)
    local n = #t
    if n == 0 then return next(t) == nil end
    local c = 0
    for k in pairs(t) do
        if mtype(k) ~= "integer" or k < 1 or k > n then return false end
        c = c + 1
    end
    return c == n
end

local function skipKey(k) return type(k) == "string" and k:sub(1, 1) == "_" end

local function number(v)
    if mtype(v) == "integer" then return string.format("%d", v) end
    if v ~= v or v == math.huge or v == -math.huge then return "null" end
    return string.format("%.14g", v)
end

-- Convierte un valor de Lua en JSON (cadena).
function J.encode(value)
    local refs = {}
    local function count(v)
        if type(v) ~= "table" then return end
        refs[v] = (refs[v] or 0) + 1
        if refs[v] > 1 then return end
        for k, x in pairs(v) do if not skipKey(k) then count(x) end end
    end
    count(value)
    local out, n = {}, 0
    local ids, nextId = {}, 0
    local function put(s) n = n + 1; out[n] = s end
    local enc
    local function plain(t)
        if isArray(t) then
            put("[")
            for i = 1, #t do
                if i > 1 then put(",") end
                enc(t[i])
            end
            put("]")
        else
            put("{")
            local first = true
            for k, x in pairs(t) do
                if not skipKey(k) then
                    local key
                    if type(k) == "string" then
                        local c = k:sub(1, 1)
                        key = (c == "#" or c == "$" or c == "\\") and ("\\" .. k) or k
                    elseif mtype(k) == "integer" then key = "#" .. k
                    else error("clave no soportada: " .. tostring(k)) end
                    if not first then put(",") end
                    first = false
                    put(escape(key)); put(":")
                    enc(x)
                end
            end
            put("}")
        end
    end
    enc = function(v)
        local tv = type(v)
        if tv == "nil" then put("null")
        elseif tv == "boolean" then put(v and "true" or "false")
        elseif tv == "number" then put(number(v))
        elseif tv == "string" then put(escape(v))
        elseif tv == "table" then
            if refs[v] > 1 then
                if ids[v] then
                    put('{"$ref":' .. ids[v] .. "}")
                    return
                end
                nextId = nextId + 1
                ids[v] = nextId
                put('{"$id":' .. nextId .. ',"$v":')
                plain(v)
                put("}")
            else
                plain(v)
            end
        else
            put("null")   -- funciones y similares no se guardan
        end
    end
    enc(value)
    return table.concat(out)
end

local function utf8char(cp)
    if cp < 0x80 then return string.char(cp)
    elseif cp < 0x800 then return string.char(0xC0 | (cp >> 6), 0x80 | (cp & 0x3F))
    elseif cp < 0x10000 then return string.char(0xE0 | (cp >> 12), 0x80 | ((cp >> 6) & 0x3F), 0x80 | (cp & 0x3F))
    end
    return string.char(0xF0 | (cp >> 18), 0x80 | ((cp >> 12) & 0x3F), 0x80 | ((cp >> 6) & 0x3F), 0x80 | (cp & 0x3F))
end

-- Convierte JSON en un valor de Lua (null = nil). Lanza un error si el JSON no es válido.
function J.decode(s)
    local pos = 1
    local pending = {}        -- referencias por resolver: {tabla, clave, id}
    local defs = {}           -- id -> tabla
    local REF = {}            -- marca de «referencia sin resolver»

    local function fail(msg) error("JSON no válido en " .. pos .. ": " .. msg, 0) end
    local function ws()
        pos = s:find("[^ \t\r\n]", pos) or (#s + 1)
    end
    local value

    local function str()
        local buf, n = {}, 0
        pos = pos + 1
        while true do
            local a, b = s:find('["\\]', pos)
            if not a then fail("cadena sin cerrar") end
            n = n + 1; buf[n] = s:sub(pos, a - 1)
            if s:sub(a, a) == '"' then pos = a + 1; break end
            local e = s:sub(a + 1, a + 1)
            local map = {['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t"}
            if map[e] then n = n + 1; buf[n] = map[e]; pos = a + 2
            elseif e == "u" then
                local cp = tonumber(s:sub(a + 2, a + 5), 16)
                if not cp then fail("\\u no válido") end
                pos = a + 6
                if cp >= 0xD800 and cp < 0xDC00 and s:sub(pos, pos + 1) == "\\u" then
                    local lo = tonumber(s:sub(pos + 2, pos + 5), 16)
                    if lo and lo >= 0xDC00 and lo < 0xE000 then
                        cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00)
                        pos = pos + 6
                    end
                end
                n = n + 1; buf[n] = utf8char(cp)
            else fail("escape no válido") end
        end
        return table.concat(buf)
    end

    local function setChild(parent, key, v)
        if type(v) == "table" and v[REF] then
            pending[#pending + 1] = {parent, key, v[REF]}
        else
            parent[key] = v
        end
    end

    value = function()
        ws()
        local c = s:sub(pos, pos)
        if c == "{" then
            pos = pos + 1
            local obj, raw = {}, {}
            ws()
            if s:sub(pos, pos) == "}" then pos = pos + 1; return obj end
            while true do
                ws()
                if s:sub(pos, pos) ~= '"' then fail("se esperaba una clave") end
                local k = str()
                ws()
                if s:sub(pos, pos) ~= ":" then fail("se esperaba ':'") end
                pos = pos + 1
                local v = value()
                raw[#raw + 1] = {k, v}
                ws()
                local d = s:sub(pos, pos)
                pos = pos + 1
                if d == "}" then break elseif d ~= "," then fail("se esperaba ',' o '}'") end
            end
            -- ¿marcas especiales?
            if #raw >= 1 and raw[1][1] == "$ref" and #raw == 1 then return {[REF] = raw[1][2]} end
            local id, inner
            for _, kv in ipairs(raw) do
                if kv[1] == "$id" then id = kv[2] elseif kv[1] == "$v" then inner = kv[2] end
            end
            if id and #raw == 2 then
                defs[id] = inner or {}
                return defs[id]
            end
            for _, kv in ipairs(raw) do
                local k = kv[1]
                local c1 = k:sub(1, 1)
                if c1 == "#" then k = math.tointeger(tonumber(k:sub(2))) or k
                elseif c1 == "\\" then k = k:sub(2) end
                setChild(obj, k, kv[2])
            end
            return obj
        elseif c == "[" then
            pos = pos + 1
            local arr, n = {}, 0
            ws()
            if s:sub(pos, pos) == "]" then pos = pos + 1; return arr end
            while true do
                local v = value()
                n = n + 1
                setChild(arr, n, v)
                ws()
                local d = s:sub(pos, pos)
                pos = pos + 1
                if d == "]" then break elseif d ~= "," then fail("se esperaba ',' o ']'") end
            end
            return arr
        elseif c == '"' then return str()
        elseif s:sub(pos, pos + 3) == "true" then pos = pos + 4; return true
        elseif s:sub(pos, pos + 4) == "false" then pos = pos + 5; return false
        elseif s:sub(pos, pos + 3) == "null" then pos = pos + 4; return nil
        else
            local num = s:match("^-?%d+%.?%d*[eE]?[+-]?%d*", pos)
            if not num or num == "" then fail("valor inesperado") end
            pos = pos + #num
            local v = tonumber(num)
            if not v then fail("número no válido") end
            if mtype(v) == "float" and v == floor(v) and not num:find("[%.eE]") then v = math.tointeger(v) or v end
            return v
        end
    end

    local result = value()
    ws()
    if pos <= #s then fail("texto sobrante") end
    for _, p in ipairs(pending) do p[1][p[2]] = defs[p[3]] end
    return result
end

return J
