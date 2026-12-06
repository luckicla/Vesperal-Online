#!/bin/bash
# Pruebas SQL + motor Lua del modo FFA en un Postgres normal (sin Supabase): base `vtest_ffa` con mock + migraciones + seed,
# recorrido de salas FFA (normas, apuestas, mínimo de jugadores) y partidas completas con reparto del bote.
# Uso: PGHOST=... PGPORT=... PGUSER=postgres supabase/tests/run_ffa_tests.sh <game/>
set -u
cd "$(dirname "$0")/../.."
GAME=${1:?uso: run_ffa_tests.sh <carpeta game/ del juego>}
DB=${DB:-vtest_ffa}
export PGOPTIONS='--client-min-messages=warning'
psql -qX -c "drop database if exists $DB" postgres >/dev/null 2>&1
psql -qX -c "create database $DB" postgres || exit 1
q() { psql -qX -At -d $DB -v ON_ERROR_STOP=1 "$@"; }
q -f supabase/tests/mock_supabase.sql >/dev/null 2>&1
for f in supabase/migrations/*.sql; do q -f "$f" >/dev/null || { echo "FALLO migración $f"; exit 1; }; done
q -f supabase/seed.sql >/dev/null || { echo "FALLO seed"; exit 1; }
python3 supabase/tests/integration_ffa.py "$GAME" "$DB"
