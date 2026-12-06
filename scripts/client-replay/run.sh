#!/bin/bash
# Pruebas del cliente de partida online con `love` simulado (texlua, sin LÖVE):
#   1. graba partidas completas del motor REAL del servidor (headless.lua),
#   2. las reproduce en la escena match_duel (los dos lados, reconexión y reproducción rápida) comprobando que el tablero
#      que construye el cliente con los eventos coincide con la vista del servidor,
#   3. prueba el combate sin conexión (el juego normal sigue igual), la cola y las traducciones.
# Uso: GAME=<carpeta game/ del juego> scripts/client-replay/run.sh      (hace falta texlua o lua 5.3)
cd "$(dirname "$0")" || exit 1
export GAME=${GAME:-../../../wt-o2-duelo/game}
set -e
texlua record.lua >/dev/null
texlua t_offline.lua | tail -1
texlua t_queue.lua | tail -1
for side in p e; do texlua t_online.lua $side | grep -v "dbg" | tail -3; done
START=40 texlua t_online.lua p 2 | tail -1          # reconexión a mitad de partida
START=120 FRESH=1 texlua t_online.lua e 4 | tail -1 # reproducción rápida de una partida larga
echo "Réplicas visuales (opcional): python3 genwidths.py && texlua t_shots2.lua all && MATCH=4 texlua t_shots.lua p"
