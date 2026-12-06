-- Datos del modo cooperativo: escalado por número de jugadores y jefes reforzados.
-- Los jefes son las versiones «coop» de los guardianes de siempre (data/content.lua): más vida, más maná,
-- DOBLE LÍNEA (cada carril del jefe lleva delante una criatura y detrás un Refuerzo que la releva y la anima)
-- y varias fases que se activan al bajar la vida común (cambio de patrón, cartas nuevas, castigos).
local M = {}

-- La vida común del enemigo = vida de un duelo en solitario x jugadores x factor x peso del tipo.
-- El factor baja con el equipo porque entre vosotros os ayudáis (pasar carta, cartas en pareja).
M.teamFactor = {1.0, 0.80, 0.72, 0.66}
M.kindHp   = {duel = 1.0, elite = 1.10, boss = 1.10}
-- Maná extra por turno del enemigo en cada tipo de encuentro.
M.kindMana = {duel = 0, elite = 1, boss = 1}

-- Un Refuerzo detrás de una criatura del jefe la anima cada turno (+1/+1 hasta tres veces).
M.backBoost = {max = 3}

-- Efectos de una fase / de un jefe (todos opcionales):
--   rule={clave=n}      suma a las normas del enemigo (turnShield, pokerDamage, pokerBonus, unitBuff, unitHp, turnHeal)
--   mul={pokerMult=x}   multiplica (pokerMult)
--   mana=n              maná máximo extra del enemigo
--   poker="maldita"     cambia su baraja de póker (cambio de patrón)
--   inject={ids}        mete cartas en su mazo (salen enseguida)
--   open={front={[carril]=id}, back={[carril]=id}}   pone criaturas en los carriles libres y Refuerzos detrás
--   tokens={id, n}      fichas en carriles libres
--   punish=n            n de daño al héroe del jugador que más daño le ha hecho
--   stun=true           aturde las criaturas de todos los jugadores
--   bounce=true         devuelve a la mano las criaturas de todos los jugadores
--   shield=n            escudo para el enemigo en cada mesa
--   heal=n              cura la vida común
--   curse=n             mete n cartas Malditas en la baraja de póker de cada jugador
M.bosses = {
    farolera = {
        name = "La Farolera reforzada",
        hp = 1.10,
        rule = {},
        inject = {"s1_5"},
        open = {front = {[2] = "s1_2", [3] = "s1_1"}, back = {[2] = "s1_25"}},
        phases = {
            {at = 0.66, name = "La llama se aviva", text = "Sus bazas hacen más daño y la fila de atrás se rearma.",
             rule = {pokerDamage = 1}, mana = 1,
             open = {back = {[1] = "s1_25", [2] = "s1_25", [3] = "s1_25", [4] = "s1_25"}}},
            {at = 0.33, name = "Todos los faroles a la vez", text = "Castiga a quien más daño le hace y aturde las criaturas de todos.",
             punish = 4, stun = true, inject = {"s1_5"}},
        },
    },
    cartografo = {
        name = "El Cartógrafo reforzado",
        hp = 1.10,
        rule = {},
        inject = {"s2_5"},
        open = {front = {[1] = "s2_4"}, back = {[1] = "s2_25"}},
        phases = {
            {at = 0.66, name = "Marea alta", text = "Se cubre de escudo, gana maná y la marea trae más defensores.",
             rule = {turnShield = 1}, mana = 1, tokens = {"t_gota", 1},
             open = {back = {[1] = "s2_25", [2] = "s2_25", [3] = "s2_25", [4] = "s2_25"}}},
            {at = 0.33, name = "El mapa se pliega", text = "Devuelve vuestras criaturas a la mano, se blinda y castiga al que más daño hace.",
             bounce = true, shield = 4, punish = 4},
        },
    },
    reina = {
        name = "La Reina Velada reforzada",
        hp = 1.10,
        rule = {},
        inject = {"s4_5"},
        open = {front = {[1] = "s4_2", [3] = "s4_1"}, back = {[1] = "s4_27"}},
        phases = {
            {at = 0.66, name = "El velo cae", text = "Cambia a la baraja maldita y sus criaturas entran más fuertes.",
             poker = "maldita", rule = {unitBuff = 1},
             open = {back = {[1] = "s4_27", [2] = "s4_27", [3] = "s4_27", [4] = "s4_27"}}},
            {at = 0.33, name = "La última mesa", text = "Invoca sombras, más maná, mete Malditas en vuestro póker y castiga al más fuerte.",
             tokens = {"t_sombra", 2}, mana = 1, curse = 1, punish = 5},
        },
    },
}

-- Jefe genérico (guardianes de mods u otros sin entrada propia).
M.default = {
    name = nil, hp = 1.10, rule = {},
    open = {front = {[2] = "s1_2", [3] = "s2_2"}, back = {[2] = "s1_25", [3] = "s2_25"}},
    phases = {
        {at = 0.66, name = "Se rearma", text = "Gana maná y se cubre de escudo.", mana = 1, rule = {turnShield = 2}},
        {at = 0.33, name = "Última carta", text = "Castiga a quien más daño le hace.", punish = 4},
    },
}

function M.bossFor(id)
    return M.bosses[id] or M.default
end

return M
