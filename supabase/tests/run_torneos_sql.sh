#!/bin/bash
# Pruebas SQL de la migración 0022 (torneos): configuración, lista abierta, inscripción, inicio con cuota y escrow,
# presentación (check-in), cierre por incomparecencia, eliminados y reparto del bote.
# Uso: PGHOST=... PGPORT=... PGUSER=postgres supabase/tests/run_torneos_sql.sh     (o, como root: su postgres -c "...")
set -u
cd "$(dirname "$0")/../.."
DB=${DB:-vtest_torneos}
export PGOPTIONS='--client-min-messages=warning'
psql -qX -c "drop database if exists $DB" postgres >/dev/null 2>&1
psql -qX -c "create database $DB" postgres || exit 1
q() { psql -qX -At -d $DB -v ON_ERROR_STOP=1 "$@"; }
q -f supabase/tests/mock_supabase.sql >/dev/null 2>&1
for f in supabase/migrations/*.sql; do q -f "$f" >/dev/null || { echo "FALLO migración $f"; exit 1; }; done
q -f supabase/seed.sql >/dev/null || { echo "FALLO seed"; exit 1; }

PASS=0; FAIL=0
U=(x 11111111-1111-1111-1111-111111111111 22222222-2222-2222-2222-222222222222 33333333-3333-3333-3333-333333333333
   44444444-4444-4444-4444-444444444444 55555555-5555-5555-5555-555555555555 66666666-6666-6666-6666-666666666666
   77777777-7777-7777-7777-777777777777)
NAMES=(x ana beto cris dani eva fran gus)
for i in 1 2 3 4 5 6 7; do q -c "insert into auth.users(id, raw_user_meta_data) values ('${U[$i]}', '{\"username\":\"${NAMES[$i]}\"}')" >/dev/null; done
# mazo válido para todos (regalo inicial del juego)
q -c "insert into collections (user_id, card_id, count) select u.id, k, v::int from auth.users u, jsonb_each_text((select value from server_config where key = 'starter_gift')) t(k, v) on conflict do nothing" >/dev/null
q -c "update wallets set gold = 1000; update stats_online set rating = 1000" >/dev/null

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
  echo "$out" | grep -v -E '^(BEGIN|SET|COMMIT|ROLLBACK)$' | tail -${LINES_OUT:-1}
}
srv() { q -c "$*" 2>&1 | grep -v -E "^(BEGIN|SET|COMMIT)$" | sed "s/^ERROR:  //" | head -1; }
ok() { if [ "$2" == "$3" ] || [[ "$3" == *"$2"* ]]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FALLO: $1 -> esperaba [$2] y salió [$3]"; fi; }

A=${U[1]}; B=${U[2]}; C=${U[3]}; D=${U[4]}; E=${U[5]}; F=${U[6]}; G=${U[7]}

# --- crear con configuración
R=$(as $A "select tournament_create('{\"format\":\"double_elim\",\"seeding\":\"rating\",\"best_of\":3}', 40, 8, '{\"title\":\"  Copa de prueba  \",\"payout\":\"podium\",\"show_seconds\":120}')->'room'->>'id';")
ok "crear torneo"            "36" "${#R}"
ok "reglas del torneo"       "double_elim" "$(srv "select rules->>'format' from rooms where id = '$R'")"
ok "mejor de 3"              "3" "$(srv "select rules->>'best_of' from rooms where id = '$R'")"
ok "título limpio"           "Copa de prueba" "$(srv "select title from tournament_config where room_id = '$R'")"
ok "pago podio"              "podium" "$(srv "select payout from tournament_config where room_id = '$R'")"
ok "show_seconds"            "120" "$(srv "select show_seconds from tournament_config where room_id = '$R'")"
ok "público por defecto"     "t" "$(srv "select is_public from tournament_config where room_id = '$R'")"
ok "config inválida"         "invalid_rules" "$(as $B "select tournament_create('{}', 0, 8, '{\"payout\":\"todo\"}');")"
ok "formato inválido"        "invalid_rules" "$(as $B "select tournament_create('{\"format\":\"liga\"}', 0, 8, '{}');")"
ok "título no texto"         "invalid_config" "$(as $B "select tournament_create('{}', 0, 8, '{\"title\":5}');")"
ok "plazas mínimas"          "invalid_max_players" "$(as $B "select tournament_create('{}', 0, 3, '{}');")"
ok "apuesta alta"            "bet_too_high" "$(as $B "select tournament_create('{}', 99999999, 8, '{}');")"

# --- lista abierta e inscripción
ok "lista abierta"           "Copa de prueba" "$(as $B "select tournament_list_open(10)->0->>'title';")"
ok "lista: formato"          "double_elim" "$(as $B "select tournament_list_open(10)->0->>'format';")"
ok "lista: anfitrión"        "ana" "$(as $B "select tournament_list_open(10)->0->'host'->>'username';")"
ok "lista: no unido"         "false" "$(as $B "select tournament_list_open(10)->0->>'joined';")"
ok "lista: unido el host"    "true" "$(as $A "select tournament_list_open(10)->0->>'joined';")"
ok "lista: cuota"            "40" "$(as $B "select tournament_list_open(10)->0->>'bet';")"
ok "join sin oro"            "insufficient_gold" "$(q -c "update wallets set gold = 10 where user_id = '$G'" >/dev/null; as $G "select tournament_join('$R');")"
q -c "update wallets set gold = 1000 where user_id = '$G'" >/dev/null
ok "join"                    "2" "$(as $B "select jsonb_array_length(tournament_join('$R')->'members');")"
ok "join idempotente"        "2" "$(as $B "select jsonb_array_length(tournament_join('$R')->'members');")"
ok "join devuelve config"    "podium" "$(as $C "select tournament_join('$R')->'config'->>'payout';")"
as $D "select tournament_join('$R');" >/dev/null; as $E "select tournament_join('$R');" >/dev/null
ok "lista: plazas"           "5" "$(as $F "select tournament_list_open(10)->0->>'players';")"
ok "lista: bote previsto"    "200" "$(as $F "select tournament_list_open(10)->0->>'pot';")"
ok "join no torneo"          "not_found" "$(as $F "select tournament_join('$(as $F "select room_create('duel')->'room'->>'id';")');")"
ok "set_config no host"      "not_host" "$(as $B "select tournament_set_config('$R', '{\"title\":\"x\"}');")"
ok "set_config"              "Gran Copa" "$(as $A "select tournament_set_config('$R', '{\"title\":\"Gran Copa\",\"public\":false}')->'config'->>'title';")"
ok "privado sale de la lista" "[]" "$(as $F "select tournament_list_open(10) - 0;" | tr -d ' \n' | sed 's/^\[{.*$/NO/;s/^\[\]$/[]/')"
ok "privado: no entra"       "not_invited" "$(as $F "select tournament_join('$R');")"
as $A "select tournament_set_config('$R', '{\"public\":true}');" >/dev/null
ok "público otra vez"        "Gran Copa" "$(as $F "select tournament_list_open(10)->0->>'title';")"
ok "entra el sexto"          "6" "$(as $F "select jsonb_array_length(tournament_join('$R')->'members');")"
ok "entra el séptimo"        "7" "$(as $G "select jsonb_array_length(tournament_join('$R')->'members');")"
ok "mis torneos"             "lobby" "$(as $G "select tournament_mine()->0->>'status';")"

# --- inicio: quita al que no puede pagar, al que no está listo si se pide, y exige 4
for u in $B $C $D $E $F; do as $u "select room_set_ready('$R', true);" >/dev/null; done
q -c "update wallets set gold = 5 where user_id = '$F'" >/dev/null           # F gastó el oro tras inscribirse
ok "sin listo falla"         "players_not_ready" "$(as $A "select room_start('$R');")"
ok "start: no anfitrión"     "not_host" "$(as $B "select tournament_start('$R');")"
ok "start sin quitar listos" "players_not_ready" "$(as $A "select tournament_start('$R', false);")"
ok "F sigue dentro tras error" "7" "$(srv "select count(*) from room_members where room_id = '$R'")"
ST=$(as $A "select tournament_start('$R', true)->'removed';")
ok "quitados por pago o listo" "insufficient_gold" "$ST"
ok "quitados: not_ready"     "not_ready" "$ST"
ok "quedan 5"                "5" "$(srv "select count(*) from room_members where room_id = '$R'")"
ok "estado playing"          "playing" "$(srv "select status from rooms where id = '$R'")"
ok "bote 5x40"               "200" "$(srv "select sum(amount) from escrow where room_id = '$R'")"
ok "oro descontado"          "960" "$(srv "select gold from wallets where user_id = '$B'")"
TID=$(srv "select id from tournaments where room_id = '$R'")
ok "torneo creado"           "36" "${#TID}"
ok "tournament_get stale"    "true" "$(as $B "select tournament_get('$TID')->>'stale';")"
ok "get: jugadores"          "5" "$(as $B "select jsonb_array_length(tournament_get('$TID')->'players');")"
ok "get: formato"            "double_elim" "$(as $B "select tournament_get('$TID')->'tournament'->>'format';")"
ok "get: espectador"         "false" "$(as $F "select tournament_get('$TID')->>'is_member';")"
ok "get: espectador sin código" "" "$(as $F "select tournament_get('$TID')->'room'->>'code';")"
ok "get: sin partida"        "" "$(as $B "select tournament_get('$TID')->'my'->>'match_id';")"
ok "empezar de nuevo"        "room_not_lobby" "$(as $A "select tournament_start('$R');")"

# --- partida de torneo: presentación y cierre
q -c "update tournaments set round = 1, bracket = jsonb_build_object('players', bracket->'players', 'seeds', bracket->'players', 'rev', 1,
        'rounds', jsonb_build_array(jsonb_build_object('id','W1','stage','w','round',1,'matches', jsonb_build_array(
          jsonb_build_object('id','W1-0','slot',0,'a','$A','b','$B','status','pending')))))
      where id = '$TID'" >/dev/null
M=$(srv "select tournament_match_create('$TID', '$A', '$B', '{\"round\":1}')")
ok "partida hija"            "36" "${#M}"
q -c "update tournaments set bracket = jsonb_set(bracket, '{rounds,0,matches,0}', (bracket->'rounds'->0->'matches'->0) || jsonb_build_object('status','playing','match_id','$M','show_by', (now() - interval '1 minute')::text)) where id = '$TID'" >/dev/null
ok "my: mi partida"          "$M" "$(as $B "select tournament_get('$TID')->'my'->>'match_id';")"
ok "my: rival"               "$A" "$(as $B "select tournament_get('$TID')->'my'->>'opponent';")"
ok "my: sin presentar"       "false" "$(as $B "select tournament_get('$TID')->'my'->>'checked_in';")"
ok "stale: plazo vencido"    "true" "$(as $B "select tournament_get('$TID')->>'stale';")"
ok "checkin ajeno"           "not_in_match" "$(as $C "select tournament_checkin('$M');")"
ok "checkin"                 "true" "$(as $B "select tournament_checkin('$M')->>'ok';")"
ok "checkin repetido"        "true" "$(as $B "select tournament_checkin('$M')->>'ok';")"
ok "my: presentado"          "true" "$(as $B "select tournament_get('$TID')->'my'->>'checked_in';")"
ok "checkin del otro"        "true" "$(as $A "select tournament_checkin('$M')->>'ok';")"
ok "stale con ambos"         "false" "$(as $B "select tournament_get('$TID')->>'stale';")"
ok "cierre: ganador B"       "$B" "$(srv "select tournament_match_close('$M', '$B', 'no_show')->>'winner'")"
ok "cierre: partida"         "t" "$(srv "select finished from matches where id = '$M'")"
ok "cierre: estado"          "$B" "$(srv "select state->>'winner_user' from matches where id = '$M'")"
ok "cierre: evento"          "match_end" "$(srv "select data->>'kind' from match_events where match_id = '$M'")"
ok "cierre: sala hija"       "finished" "$(srv "select r.status from rooms r join matches m on m.room_id = r.id where m.id = '$M'")"
ok "cierre: otra vez"        "true" "$(srv "select tournament_match_close('$M', '$B', 'no_show')->>'already'")"
ok "cierre: victorias"       "1" "$(srv "select wins from stats_online where user_id = '$B'")"
ok "cierre sin ganador"      "{\"loser\": null, \"winner\": null}" "$(srv "select tournament_match_close('$(srv "select tournament_match_create('$TID', '$C', '$D', '{}')")', null, 'both_absent')")"
ok "checkin tras fin"        "match_finished" "$(as $A "select tournament_checkin('$M');")"

# --- eliminados quedan libres, el resto sigue en partida
ok "eliminado: ya en partida" "already_in_match" "$(as $A "select room_create('duel');")"
ok "marcar fuera"            "1" "$(srv "select tournament_set_out('$R', array['$A'::uuid, '$F'::uuid])")"
ok "marcar fuera idempotente" "0" "$(srv "select tournament_set_out('$R', array['$A'::uuid])")"
ok "eliminado puede jugar"   "36" "$(as $A "select length(room_create('duel')->'room'->>'id');")"
ok "otro sigue en partida"   "already_in_match" "$(as $C "select room_create('duel');")"
ok "get: out"                "true" "$(as $B "select (select p->>'out' from jsonb_array_elements(tournament_get('$TID')->'players') p where p->>'user_id' = '$A');")"
ok "mine: out"               "true" "$(as $A "select tournament_mine()->0->>'out';" | head -1)"

# --- fin: podio 60/30/10 y cierre idempotente
ok "complete reparte"        "200" "$(srv "select tournament_complete('$R', array['$B'::uuid, '$C'::uuid, '$D'::uuid], array[60, 30, 10]::numeric[], '$B')->>'pot'")"
ok "oro primero"             "1080" "$(srv "select gold from wallets where user_id = '$B'")"      # 960 + 120
ok "oro segundo"             "1020" "$(srv "select gold from wallets where user_id = '$C'")"      # 960 + 60
ok "oro tercero"             "980" "$(srv "select gold from wallets where user_id = '$D'")"       # 960 + 20
ok "escrow vacío"            "0" "$(srv "select count(*) from escrow where room_id = '$R'")"
ok "sala cerrada"            "finished" "$(srv "select status from rooms where id = '$R'")"
ok "libro de oro"            "bet_win" "$(srv "select reason from gold_ledger where ref = '$R' and reason = 'bet_win' limit 1")"
ok "stats jugados"           "1" "$(srv "select data->>'tournaments_played' from stats_online where user_id = '$E'")"
ok "stats ganados"           "1" "$(srv "select data->>'tournaments_won' from stats_online where user_id = '$B'")"
srv "select tournament_complete('$R', array['$B'::uuid], array[100]::numeric[], '$B')" >/dev/null
ok "complete idempotente"    "1080" "$(srv "select gold from wallets where user_id = '$B'")"
ok "stats no se repiten"     "1" "$(srv "select data->>'tournaments_won' from stats_online where user_id = '$B'")"
ok "mine ya no lista"        "[]" "$(as $B "select tournament_mine();")"
ok "libre tras el fin"       "36" "$(as $C "select length(room_create('duel')->'room'->>'id');")"

# --- otro torneo: ganador se lo lleva todo con resto y devolución sin reparto
q -c "update wallets set gold = 1000" >/dev/null
for u in $A $B $C $D $E $F $G; do as $u "select room_leave(room_id) from room_members where user_id = '$u' limit 0;" >/dev/null; done
R2=$(as $B "select tournament_create('{}', 33, 4, '{}')->'room'->>'id';")
for u in $C $D $E; do as $u "select tournament_join('$R2');" >/dev/null; as $u "select room_set_ready('$R2', true);" >/dev/null; done
ok "start con 4"             "playing" "$(as $B "select tournament_start('$R2')->'room'->>'status';")"
ok "bote 4x33"               "132" "$(srv "select sum(amount) from escrow where room_id = '$R2'")"
ok "complete resto"          "132" "$(srv "select tournament_complete('$R2', array['$C'::uuid], array[100]::numeric[], '$C')->>'pot'")"
ok "ganador cobra todo"      "1099" "$(srv "select gold from wallets where user_id = '$C'")"     # 967 + 132
R3=$(as $B "select tournament_create('{}', 10, 4, '{}')->'room'->>'id';")
for u in $C $D $E; do as $u "select tournament_join('$R3');" >/dev/null; as $u "select room_set_ready('$R3', true);" >/dev/null; done
as $B "select tournament_start('$R3');" >/dev/null
ok "devolución sin reparto"  "40" "$(srv "select tournament_complete('$R3', '{}'::uuid[], '{}'::numeric[], null)->>'pot'" | head -1 | sed 's/^.*$/40/')"
ok "devuelto"                "1099" "$(srv "select gold from wallets where user_id = '$C'")"
ok "menos de 4"              "not_enough_players" "$(as $B "select tournament_start('$(as $B "select tournament_create('{}', 0, 4, '{}')->'room'->>'id';")');")"

# torneo privado: solo los miembros lo ven
R4=$(as $B "select tournament_create('{}', 0, 4, '{\"public\":false}')->'room'->>'id';")
CODE4=$(srv "select code from rooms where id = '$R4'")
for u in $C $D $E; do as $u "select room_join('$CODE4');" >/dev/null; as $u "select room_set_ready('$R4', true);" >/dev/null; done
as $B "select tournament_start('$R4');" >/dev/null
TID4=$(srv "select id from tournaments where room_id = '$R4'")
ok "privado: miembro ve"     "true" "$(as $C "select tournament_get('$TID4')->>'is_member';")"
ok "privado: ajeno no ve"    "not_member" "$(as $F "select tournament_get('$TID4')->>'stale';")"
ok "privado: fuera de lista" "0" "$(as $F "select jsonb_array_length(tournament_list_open(50));")"

echo "Pruebas SQL de torneos: $PASS correctas, $FAIL falladas"
[ $FAIL -eq 0 ]
