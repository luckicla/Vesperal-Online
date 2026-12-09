#!/bin/bash
# Prueba de la migración 0049 (los acabados de tus cartas los ve el rival): _cos_of(user) y _member_spec(...)->'cos'.
# Uso: PGHOST=... PGUSER=postgres supabase/tests/foil_visible_sql.sh
set -u
cd "$(dirname "$0")/../.."
DB=${DB:-vtest_foilvis}
export PGOPTIONS='--client-min-messages=warning'
psql -qX -c "drop database if exists $DB" postgres >/dev/null 2>&1
psql -qX -c "create database $DB" postgres || exit 1
q() { psql -qX -At -d $DB -v ON_ERROR_STOP=1 "$@"; }
q -f supabase/tests/mock_supabase.sql >/dev/null 2>&1
for f in supabase/migrations/*.sql; do q -f "$f" >/dev/null || { echo "FALLO migración $f"; exit 1; }; done
q -f supabase/seed.sql >/dev/null || { echo "FALLO seed"; exit 1; }
PASS=0; FAIL=0
A=11111111-1111-1111-1111-111111111111
B=22222222-2222-2222-2222-222222222222
q -c "insert into auth.users(id, raw_user_meta_data) values ('$A','{\"username\":\"alice\"}'),('$B','{\"username\":\"bob\"}')" >/dev/null
srv() { q -c "$*" 2>&1 | grep -v -E "^(BEGIN|SET|COMMIT)$" | sed "s/^ERROR:  //" | head -1; }
ok()  { if [ "$2" == "$3" ] || [[ "$3" == *"$2"* ]]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FALLO: $1 -> esperaba [$2] y salió [$3]"; fi; }

# A tiene dos cartas del mazo con foil (una con tres copias de estilos distintos) y una con full art; B no tiene nada
CARD1=$(srv "select card_id from collections where user_id = '$A' order by card_id limit 1")
CARD2=$(srv "select card_id from collections where user_id = '$A' order by card_id offset 1 limit 1")
CARD3=$(srv "select card_id from collections where user_id = '$A' order by card_id offset 2 limit 1")
q -c "update collections set foils = 3 where user_id = '$A' and card_id = '$CARD1'; update collections set foils = 1, fullarts = 1 where user_id = '$A' and card_id = '$CARD2'; update collections set fullarts = 1 where user_id = '$A' and card_id = '$CARD3'" >/dev/null
# los estilos los sortea el servidor: se fijan para la prueba (CARD1: foil, glass, gold -> el más raro es glass)
q -c "delete from foil_copies where user_id = '$A'; insert into foil_copies(user_id, card_id, style) values ('$A','$CARD1','foil'),('$A','$CARD1','glass'),('$A','$CARD1','gold'),('$A','$CARD2','holo')" >/dev/null

ok "estilo más raro de la carta"   "glass" "$(srv "select _cos_of('$A')->'$CARD1'->>'foil'")"
ok "sin full art en CARD1"         "null"  "$(srv "select coalesce(jsonb_typeof(_cos_of('$A')->'$CARD1'->'full'), 'null')")"
ok "foil + full art"               "holo|true" "$(srv "select (_cos_of('$A')->'$CARD2'->>'foil') || '|' || (_cos_of('$A')->'$CARD2'->>'full')")"
ok "solo full art"                 "true|null" "$(srv "select (_cos_of('$A')->'$CARD3'->>'full') || '|' || coalesce(jsonb_typeof(_cos_of('$A')->'$CARD3'->'foil'), 'null')")"
ok "solo cartas con acabados"      "3" "$(srv "select count(*) from jsonb_object_keys(_cos_of('$A'))")"
ok "B sin acabados: vacío"         "{}" "$(srv "select _cos_of('$B')")"
ok "todos los estilos son de la lista" "0" "$(srv "select count(*) from jsonb_each(_cos_of('$A')) e where e.value ? 'foil' and not exists (select 1 from foil_styles s where s.id = e.value->>'foil')")"
ok "la spec de A lleva cos"        "glass" "$(srv "select _member_spec('$A', '{}'::jsonb)->'cos'->'$CARD1'->>'foil'")"
ok "la spec de B no lleva cos"     "f" "$(srv "select (_member_spec('$B', '{}'::jsonb)) ? 'cos'")"
ok "la spec sigue con su mazo"     "17" "$(srv "select jsonb_array_length(_member_spec('$A', '{}'::jsonb)->'mazo')")"
ok "el cliente no puede llamarla"  "permission denied" "$(psql -qX -At -d $DB 2>&1 <<SQL | grep -m1 'ERROR' | sed 's/^ERROR:  //'
set role authenticated; select _cos_of('$A');
SQL
)"
echo "foil visible: $PASS ok, $FAIL fallos"
[ $FAIL -eq 0 ]
