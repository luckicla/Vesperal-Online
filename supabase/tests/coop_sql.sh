#!/bin/bash
# Prueba SQL del modo cooperativo (migración 0011): activación, sala coop 2-4, apuesta, cierre de la partida y pago del
# oro del motor con topes por partida y por día. Usa la base `vtest_coop` (no pisa la de run_sql_tests.sh).
# Uso: PGHOST=... PGPORT=... PGUSER=postgres supabase/tests/coop_sql.sh
set -u
cd "$(dirname "$0")/../.."
DB=${DB:-vtest_coop}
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
C=33333333-3333-3333-3333-333333333333
D=44444444-4444-4444-4444-444444444444
E=55555555-5555-5555-5555-555555555555
q -c "insert into auth.users(id, raw_user_meta_data) values ('$A','{\"username\":\"alice\"}'),('$B','{\"username\":\"bob\"}'),('$C','{\"username\":\"carol_x\"}'),('$D','{\"username\":\"dave\"}'),('$E','{\"username\":\"erin\"}')"
as() {
  local uid=$1; shift
  local out
  out=$(psql -qX -At -d $DB -v ON_ERROR_STOP=1 2>&1 <<SQL
begin; set local role authenticated;
select set_config('request.jwt.claim.sub','$uid',true) as _x \gset
$*
commit;
SQL
)
  if echo "$out" | grep -q '^ERROR:'; then echo "$out" | grep -m1 '^ERROR:' | sed 's/^ERROR:  //'; return; fi
  echo "$out" | grep -v -E '^(BEGIN|SET|COMMIT|ROLLBACK)$' | tail -1
}
srv() { q -c "$*" 2>&1 | grep -v -E "^(BEGIN|SET|COMMIT)$" | sed "s/^ERROR:  //" | head -1; }
ok() { if [ "$2" == "$3" ] || [[ "$3" == *"$2"* ]]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FALLO: $1 -> esperaba [$2] y salió [$3]"; fi; }

ok "coop activado"       "t" "$(srv "select (value ? 'coop') from server_config where key = 'modes_enabled'")"
ok "otros modos siguen"  "t" "$(srv "select (value ? 'duel') and (value ? 'tournament') from server_config where key = 'modes_enabled'")"
ok "migración idempot."  "t" "$(q -f supabase/migrations/0011_coop.sql >/dev/null && srv "select jsonb_array_length(value) = (select count(distinct x) from server_config s, jsonb_array_elements_text(s.value) x where s.key = 'modes_enabled') from server_config where key = 'modes_enabled'")"
ok "topes coop"          "1200" "$(srv "select value->>'gold_per_match' from server_config where key = 'coop_caps'")"

q -c "update wallets set gold = 1000" >/dev/null
# sala cooperativa con 3 jugadores y apuesta 100
ROOM=$(as $A "select room_create('coop', '{\"acts\": 2, \"difficulty\": \"Experto\", \"turn_seconds\": 90}', 100)->'room'->>'id';")
ok "room_create coop"    "36" "${#ROOM}"
ok "reglas coop"         "2" "$(as $A "select room_state('$ROOM')->'room'->'rules'->>'acts';")"
CODE=$(srv "select code from rooms where id = '$ROOM'")
as $B "select room_join('$CODE');" >/dev/null; as $C "select room_join('$CODE');" >/dev/null
as $B "select room_set_ready('$ROOM', true);" >/dev/null; as $C "select room_set_ready('$ROOM', true);" >/dev/null
ok "start coop"          "playing" "$(as $A "select room_start('$ROOM')->'room'->>'status';")"
ok "escrow 300"          "300" "$(srv "select sum(amount) from escrow where room_id = '$ROOM'")"
MATCH=$(srv "select id from matches where room_id = '$ROOM'")
ok "specs de 3"          "3" "$(srv "select jsonb_array_length(state->'specs') from matches where id = '$MATCH'")"
ok "reglas en state"     "Experto" "$(srv "select state->'rules'->>'difficulty' from matches where id = '$MATCH'")"
# la expedición termina con victoria: oro del motor (A 500, B 5000 -> tope 1200, C 0, y uno ajeno a la sala)
STATE="{\"result\": {\"rewards\": {\"$A\": {\"gold\": 500}, \"$B\": {\"gold\": 5000}, \"$C\": {\"gold\": 0}, \"$E\": {\"gold\": 700}, \"no-es-uuid\": {\"gold\": 5}}}}"
R=$(srv "select match_commit('$MATCH', 0, '$STATE'::jsonb, null, null, '[]', '{\"winners\": [\"$A\",\"$B\",\"$C\"], \"losers\": [], \"reason\": \"victory\"}')")
# la apuesta (300) se reparte entre 3 ganadores = 100 cada uno; 1000 - 100 + 100 = 1000, más el oro de la expedición
ok "oro A"               "1500" "$(srv "select gold from wallets where user_id = '$A'")"
ok "oro B con tope"      "2200" "$(srv "select gold from wallets where user_id = '$B'")"
ok "oro C sin premio"    "1000" "$(srv "select gold from wallets where user_id = '$C'")"
ok "ajeno no cobra"      "1000" "$(srv "select gold from wallets where user_id = '$E'")"
ok "libro coop_reward"   "2" "$(srv "select count(*) from gold_ledger where reason = 'coop_reward'")"
ok "victorias"           "1" "$(srv "select wins from stats_online where user_id = '$A'")"
# no se paga dos veces
ok "ya terminada"        "match_finished" "$(srv "select match_commit('$MATCH', 1, '$STATE'::jsonb, null, null, '[]', '{\"winners\": [], \"losers\": [], \"reason\": \"victory\"}')")"
ok "oro A sigue"         "1500" "$(srv "select gold from wallets where user_id = '$A'")"

# tope diario: B ya cobró 1200 hoy; otra partida con 2000 solo paga 1800 más (3000 al día)
ROOM2=$(as $B "select room_create('coop', '{}', 0)->'room'->>'id';")
CODE2=$(srv "select code from rooms where id = '$ROOM2'")
as $D "select room_join('$CODE2');" >/dev/null
as $D "select room_set_ready('$ROOM2', true);" >/dev/null
as $B "select room_start('$ROOM2');" >/dev/null
M2=$(srv "select id from matches where room_id = '$ROOM2'")
srv "select match_commit('$M2', 0, '{\"result\": {\"rewards\": {\"$B\": {\"gold\": 1200}}}}'::jsonb, null, null, '[]', '{\"winners\": [\"$B\",\"$D\"], \"losers\": [], \"reason\": \"victory\"}')" >/dev/null
ok "segunda partida"     "2400" "$(srv "select coalesce(sum(delta),0) from gold_ledger where user_id = '$B' and reason = 'coop_reward'")"
ROOM3=$(as $B "select room_create('coop', '{}', 0)->'room'->>'id';")
CODE3=$(srv "select code from rooms where id = '$ROOM3'")
as $D "select room_join('$CODE3');" >/dev/null; as $D "select room_set_ready('$ROOM3', true);" >/dev/null
as $B "select room_start('$ROOM3');" >/dev/null
M3=$(srv "select id from matches where room_id = '$ROOM3'")
srv "select match_commit('$M3', 0, '{\"result\": {\"rewards\": {\"$B\": {\"gold\": 1200}}}}'::jsonb, null, null, '[]', '{\"winners\": [\"$B\"], \"losers\": [], \"reason\": \"victory\"}')" >/dev/null
ok "tope diario"         "3000" "$(srv "select coalesce(sum(delta),0) from gold_ledger where user_id = '$B' and reason = 'coop_reward'")"
# abandono: sin oro, apuesta devuelta
ROOM4=$(as $A "select room_create('coop', '{}', 50)->'room'->>'id';")
CODE4=$(srv "select code from rooms where id = '$ROOM4'")
as $C "select room_join('$CODE4');" >/dev/null; as $C "select room_set_ready('$ROOM4', true);" >/dev/null
G0=$(srv "select gold from wallets where user_id = '$A'")
as $A "select room_start('$ROOM4');" >/dev/null
M4=$(srv "select id from matches where room_id = '$ROOM4'")
srv "select match_commit('$M4', 0, '{\"result\": {\"rewards\": {\"$A\": {\"gold\": 0}, \"$C\": {\"gold\": 0}}}}'::jsonb, null, null, '[]', '{\"winners\": [], \"losers\": [], \"reason\": \"abandoned\"}')" >/dev/null
ok "abandono devuelve"   "$G0" "$(srv "select gold from wallets where user_id = '$A'")"
# límites de jugadores: 1 solo no arranca; 5 no caben
ROOM5=$(as $D "select room_create('coop')->'room'->>'id';")
ok "coop con 1 jugador"  "not_enough_players" "$(as $D "select room_start('$ROOM5');")"
CODE5=$(srv "select code from rooms where id = '$ROOM5'")
as $E "select room_join('$CODE5');" >/dev/null
ok "max_players coop"    "4" "$(srv "select max_players from rooms where id = '$ROOM5'")"
echo "Pruebas SQL coop: $PASS bien, $FAIL mal"
[ $FAIL -eq 0 ]
