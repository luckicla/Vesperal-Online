-- Genera SQL a partir de los datos del juego (luckicla/Vesperial): catálogo de cartas y objetos de la tienda.
--
-- Uso (con texlua, lua 5.3/5.4 o luajit):
--   lua scripts/gen-catalog.lua <carpeta game/ del juego> catalog   > bloque INSERT del catálogo (0005_tienda.sql)
--   lua scripts/gen-catalog.lua <carpeta game/ del juego> seed      > shop_items de ejemplo (seed.sql)
--   lua scripts/gen-catalog.lua <carpeta game/ del juego> migration > migración completa de actualización del catálogo
--
-- is_foil = cartas «destacadas» (C.isFeaturedFoil, las que busca el sobre prismático); foil puede salir en cualquiera.
-- only_suit (sobre de una sola Casa, p. ej. el de las sombras): buy_pack solo saca cartas de ese palo (0036).
-- No toca el juego: solo lo lee. Si el juego añade cartas, se genera una migración nueva con `migration`.
local game = arg[1]
local what = arg[2] or "catalog"
if not game then io.stderr:write("uso: gen-catalog.lua <game/> catalog|seed|migration\n") os.exit(1) end
package.path = game .. "/?.lua;" .. package.path

local C = require("data.cards")
local K = require("data.content")
local P = require("data.poker")

local function q(s) return "'" .. tostring(s):gsub("'", "''") .. "'" end
local function json(v)
    local t = type(v)
    if t == "number" then
        if v == math.floor(v) then return string.format("%d", v) end
        return string.format("%.4f", v):gsub("0+$", "")
    end
    if t == "boolean" then return tostring(v) end
    if t == "string" then
        return '"' .. v:gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\n", "\\n") .. '"'
    end
    if t == "table" then
        if #v > 0 or next(v) == nil then
            local out = {}
            for i, x in ipairs(v) do out[i] = json(x) end
            return "[" .. table.concat(out, ", ") .. "]"
        end
        local keys = {}
        for k in pairs(v) do keys[#keys + 1] = k end
        table.sort(keys)
        local out = {}
        for _, k in ipairs(keys) do out[#out + 1] = json(k) .. ": " .. json(v[k]) end
        return "{" .. table.concat(out, ", ") .. "}"
    end
    return "null"
end

local function catalog()
    local rows = {}
    for _, c in ipairs(C.list) do
        rows[#rows + 1] = string.format("  (%s, %s, %s, %d, %d, %s, %d, %s, %s, true, %s, %s)",
            q(c.id), q(c.name), q(c.type), c.suit, c.rarity, c.set and q(c.set) or "null", c.cost,
            (C.isFeaturedFoil or C.isFoil)[c.id] and "true" or "false", C.isFull[c.id] and "true" or "false",
            c.offlineOnly and "true" or "false", c.black and "true" or "false")
    end
    return "insert into public.card_catalog (id, name, type, suit, rarity, set_id, cost, is_foil, is_full, collectible, offline_only, black) values\n"
        .. table.concat(rows, ",\n")
        .. "\non conflict (id) do update set name = excluded.name, type = excluded.type, suit = excluded.suit,\n"
        .. "  rarity = excluded.rarity, set_id = excluded.set_id, cost = excluded.cost, is_foil = excluded.is_foil,\n"
        .. "  is_full = excluded.is_full, collectible = excluded.collectible, offline_only = excluded.offline_only, black = excluded.black;\n"
end

local function seed()
    local rows = {}
    -- sobres (K.packs): las probabilidades se guardan tal cual y buy_pack las aplica
    for _, p in ipairs(K.packs) do
        local d = {name = p.name, text = p.text, count = p.count, odds = p.odds, guarantee = p.guarantee,
                   special = p.special, foil = p.foil, full = p.full, set = p.set, suit = p.suit, all_foil = p.allFoil,
                   only_suit = p.onlySuit}
        if p.types then
            local list = {}
            for t in pairs(p.types) do list[#list + 1] = t end
            table.sort(list)
            d.types = list
        end
        rows[#rows + 1] = string.format("  (%s, 'pack', %d, %s::jsonb, %s)", q("pack:" .. p.id), p.price, q(json(d)), q(p.art))
    end
    -- barajas de la mesa de pago (K.decks con precio)
    for _, d in ipairs(K.decks) do
        if d.price > 0 then
            local data = {name = d.name, summary = d.summary, passive = d.passive, pokerNote = d.pokerNote, style = d.style,
                          hp = d.hp, suit = d.suit}
            rows[#rows + 1] = string.format("  (%s, 'deck', %d, %s::jsonb, %s)", q("deck:" .. d.id), d.price, q(json(data)), q(d.art))
        end
    end
    -- barajas de póker de pago (P.decks)
    for _, d in ipairs(P.decks) do
        if d.price > 0 then
            local data = {name = d.name, short = d.short, perk = d.perk, style = d.style, suit = d.suit}
            rows[#rows + 1] = string.format("  (%s, 'poker_deck', %d, %s::jsonb, null)", q("poker_deck:" .. d.id), d.price, q(json(data)))
        end
    end
    return "-- Objetos de la tienda con los precios del juego (generado con scripts/gen-catalog.lua).\n"
        .. "-- `do nothing`: si un administrador cambia un precio o desactiva un objeto, el seed no lo pisa.\n"
        .. "insert into public.shop_items (id, kind, price, data, art) values\n"
        .. table.concat(rows, ",\n")
        .. "\non conflict (id) do nothing;\n"
end

if what == "catalog" then io.write(catalog())
elseif what == "seed" then io.write(seed())
elseif what == "migration" then
    io.write("-- Actualización del catálogo de cartas (generada con scripts/gen-catalog.lua)\n" .. catalog())
else io.stderr:write("opción desconocida: " .. what .. "\n") os.exit(1) end
