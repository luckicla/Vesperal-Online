#!/bin/bash
# Renderiza un escenario ya generado (gen.lua) con la escena real y un LÖVE falso que graba lo dibujado.
# uso: all.sh escenario fondo [frames] [mx] [my] [es|en]      (fondo: map, combat, shop, rest, event, reward, summary)
# VESPERAL_GAME = carpeta game/ ; COOP_PREVIEW = carpeta de trabajo ; salida: $COOP_PREVIEW/<escenario>.png
# Escenarios de gen.lua: map map_hold fight fight_mid boss boss_p2 loot loot_boss rest rest_done shop event event_result
# finish finish_lost   (texlua gen.lua <escenario> <jugadores> <semilla> <quién> <eventos>)
D="$(cd "$(dirname "$0")" && pwd)"
W="${COOP_PREVIEW:-/tmp/o2-coop-r}"
export COOP_PREVIEW="$W" VESPERAL_GAME="${VESPERAL_GAME:-$D/../../../game}"
cd "$D" && texlua run.lua "$1" "$W/out_$1.json" ${3:-60} ${4:--1} ${5:--1} ${6:-es} 2>&1 | tail -3 \
  && python3 render.py "$W/out_$1.json" "$W/$1.png" 1 "$2" | tail -1
