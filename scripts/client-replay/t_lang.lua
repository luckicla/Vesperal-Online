dofile("./lovestub.lua")
local L = require("idioma")
require("online.match_ui")
L.set("en")
for _, s in ipairs({"Rango de búsqueda: ±250 puntos", "Has apostado 100 y recibes el bote", "Tu próxima baza gana +2 de potencia",
    "189 para subir", "Duelo 2/3", "Ronda 4", "1240 puntos", "Mejor de 3", "Clasificatoria", "Bronce", "Plata", "Oro", "Arcano", "Eclipse",
    "Sin conexión. Reintentando...", "El rival parece desconectado", "En una clasificatoria", "En un duelo", "Preparando el duelo",
    "Tú, al ir segundo, empiezas con una carta extra", "Perderás toda la serie, no solo este duelo.", "Bronce · 1090", "Luna", "Tu respuesta"}) do
    print(s, "=>", L.tr(s))
end
