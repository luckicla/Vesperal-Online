#!/usr/bin/env bash
# Copia las reglas del juego (luckicla/Vesperial) para que la Edge Function `match` las ejecute con wasmoon.
#
# Uso: scripts/sync-lua.sh <carpeta de un checkout de luckicla/Vesperial>
#   (en el workflow: git clone --depth 1 https://github.com/luckicla/Vesperial.git "$RUNNER_TEMP/Vesperal")
#
# Hace dos cosas:
#   1. copia game/logic/*.lua y game/data/*.lua a supabase/functions/_shared/lua/game/{logic,data}/
#   2. genera supabase/functions/_shared/lua/bundle.ts con el texto de los módulos Lua que usa el servidor
#      (json.lua y headless.lua de esta carpeta + los del juego), para que el despliegue no dependa de archivos sueltos.
# Ambos resultados están en .gitignore: se regeneran en cada despliegue. No toca el juego (solo lo lee).
set -euo pipefail

SRC="${1:-}"
if [ -z "$SRC" ] || [ ! -f "$SRC/game/logic/fight.lua" ]; then
  echo "Uso: $0 <checkout de luckicla/Vesperial> (no encuentro game/logic/fight.lua en '${SRC}')" >&2
  exit 1
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LUA="$ROOT/supabase/functions/_shared/lua"

rm -rf "$LUA/game"
mkdir -p "$LUA/game/logic" "$LUA/game/data"
cp "$SRC"/game/logic/*.lua "$LUA/game/logic/"
cp "$SRC"/game/data/*.lua "$LUA/game/data/"

# Reglas de modos que aún no están en la rama principal del juego (cooperativo y FFA, rama online-fase2 de luckicla/Vesperial):
# se toma la copia guardada en _shared/lua/fallback/ SOLO si el checkout no trae el archivo. Cuando el juego publique esos
# archivos se usan los suyos y esta copia deja de leerse (se puede borrar entonces).
FALLBACK="$LUA/fallback/game"
if [ -d "$FALLBACK" ]; then
  for f in $(cd "$FALLBACK" && find . -name '*.lua' | sed 's|^\./||'); do
    if [ ! -f "$LUA/game/$f" ]; then
      cp "$FALLBACK/$f" "$LUA/game/$f"
      echo "Aviso: game/$f no está en el checkout del juego; uso la copia de _shared/lua/fallback/game/$f" >&2
    fi
  done
fi

COMMIT="desconocido"
if git -C "$SRC" rev-parse HEAD >/dev/null 2>&1; then COMMIT="$(git -C "$SRC" rev-parse HEAD)"; fi

# Módulos que carga el servidor (nombre de require -> archivo)
python3 - "$LUA" "$COMMIT" <<'PY'
import json, os, sys
lua, commit = sys.argv[1], sys.argv[2]
mods = {
    "json": "json.lua",
    "headless": "headless.lua",
    "logic.fight": "game/logic/fight.lua",
    "data.cards": "game/data/cards.lua",
    "data.poker": "game/data/poker.lua",
    "data.content": "game/data/content.lua",
    "data.sucesos": "game/data/sucesos.lua",
    # cooperativo: lógica del juego (logic/coop.lua usa run.lua y seed.lua) y su adaptador
    "logic.coop": "game/logic/coop.lua",
    "logic.run": "game/logic/run.lua",
    "logic.mazo": "game/logic/mazo.lua",        # R.new lo pide al crear la expedición (sin él: «no bundled module»)
    "logic.seed": "game/logic/seed.lua",
    "data.coop": "game/data/coop.lua",
    "coop_headless": "coop_headless.lua",
}
# estilos de foil (0049: los acabados de cada jugador viajan en la partida); un checkout del juego sin ellos sigue valiendo (sin foils)
if os.path.exists(os.path.join(lua, "game/data/foilstyles.lua")):
    mods["data.foilstyles"] = "game/data/foilstyles.lua"
# FFA (todos contra todos): reglas del juego y adaptador del servidor
mods.update({"logic.ffa": "game/logic/ffa.lua", "ffa_headless": "ffa_headless.lua"})
out = ["// GENERADO por scripts/sync-lua.sh. No editar ni subir al repositorio.",
       "export const LUA_SOURCE_COMMIT = %s;" % json.dumps(commit),
       "export const LUA_MODULES: Record<string, string> = {"]
for name, rel in mods.items():
    with open(os.path.join(lua, rel), encoding="utf-8") as f:
        out.append("  %s: %s," % (json.dumps(name), json.dumps(f.read())))
out.append("};")
with open(os.path.join(lua, "bundle.ts"), "w", encoding="utf-8") as f:
    f.write("\n".join(out) + "\n")
PY

echo "Lua sincronizado desde $SRC ($COMMIT)"
