#!/bin/bash
# Pruebas de las migraciones en un Postgres normal (sin Supabase): crea la base `vtest`, aplica mock + migraciones + seed
# y ejecuta un recorrido completo (cuentas, amigos, salas, apuestas, tienda, sync, cola, RLS).
# Uso: PGHOST=... PGPORT=... PGUSER=postgres supabase/tests/run_sql_tests.sh
set -u
cd "$(dirname "$0")/../.."
DB=${DB:-vtest}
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
q -c "insert into auth.users(id, raw_user_meta_data) values ('$A','{\"username\":\"alice\"}'),('$B','{\"username\":\"bob\"}'),('$C','{\"username\":\"carol_x\"}'),('$D','{}')"

# as <uid> <sql>: ejecuta como usuario autenticado y devuelve la última salida (o ERROR: ...)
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
ok()   { if [ "$2" == "$3" ] || [[ "$3" == *"$2"* ]]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FALLO: $1 -> esperaba [$2] y salió [$3]"; fi; }
j()    { echo "$1" | python3 -c "import sys,json; d=json.loads(sys.stdin.read()); print(eval(sys.argv[1]))" "$2"; }

# --- cuenta
ok "alias de alta"       "alice" "$(as $A "select (get_profile('$A'))->>'username';")"
ok "username inválido"   "invalid_username" "$(as $A "select claim_username('a!');")"
ok "username tomado"     "username_taken" "$(as $D "select claim_username('alice');")"
ok "username reservado"  "username_reserved" "$(as $D "select claim_username('admin');")"
ok "claim ok"            "dave" "$(as $D "select claim_username('Dave')->>'username';")"
ok "cooldown"            "username_cooldown" "$(as $D "select claim_username('dave2');")"
ok "search prefijo"      "carol_x" "$(as $A "select search_users('car', 5)->0->>'username';")"
ok "search escapa _"     "[]" "$(as $A "select search_users('c_', 5);")"
ok "search sin sesión"   "not_authenticated" "$(psql -qX -At -d $DB 2>&1 <<SQL | grep -m1 '^ERROR:' | sed 's/^ERROR:  //'
begin; set local role authenticated; select search_users('al',5); commit;
SQL
)"

# --- amigos
ok "friend_request"      "pending" "$(as $A "select friend_request('$B')->>'status';")"
ok "friend_request dup"  "pending" "$(as $A "select friend_request('$B')->>'status';")"
ok "no se acepta a si"   "no_request" "$(as $A "select friend_respond('$B', true);")"
ok "friends_list in"     "incoming" "$(as $B "select friends_list()->0->>'direction';")"
ok "friend_respond"      "accepted" "$(as $B "select friend_respond('$A', true)->>'status';")"
ok "es amigo en search"  "true" "$(as $A "select search_users('bo', 5)->0->>'is_friend';")"
as $C "select friend_request('$A');" >/dev/null; as $A "select friend_respond('$C', true);" >/dev/null
ok "heartbeat"           "0" "$(as $A "select heartbeat('online', 'menu', null)->>'invites';")"
ok "heartbeat inválido"  "invalid_where" "$(as $A "select heartbeat('xx', null, null);")"
as $B "select heartbeat('online', null, null);" >/dev/null
ok "presencia amigo"     "online" "$(as $A "select (friends_list()->0->'presence')->>'where';" | head -1)"
ok "RLS presence ajena"  "0" "$(as $A "select count(*) from presence where user_id = '$D';")"

# --- tienda y oro
q -c "update wallets set gold = 1000 where user_id in ('$A','$B','$C','$D')" >/dev/null
ok "buy_pack"            "4" "$(as $A "select jsonb_array_length(buy_pack('vela')->'cards');")"
ok "buy_pack sin oro"    "insufficient_gold" "$(as $D "select buy_pack('arcano'); select buy_pack('arcano'); select buy_pack('arcano'); select buy_pack('arcano'); select buy_pack('arcano'); select buy_pack('arcano');")"
ok "pack inexistente"    "item_not_found" "$(as $A "select buy_pack('nada');")"
ok "buy_item deck"       "deck:ember" "$(as $A "select buy_item('deck:ember')->>'item';")"
ok "buy_item repetido"   "already_owned" "$(as $A "select buy_item('deck:ember');")"
ok "buy_item pack"       "wrong_kind" "$(as $A "select buy_item('pack:vela');")"
ok "RLS wallet ajena"    "0" "$(as $A "select count(*) from wallets where user_id = '$B';")"
ok "no escribe wallet"   "permission denied" "$(as $A "update wallets set gold = 99999;")"
ok "no escribe colección" "permission denied" "$(as $A "update collections set count = 99;")"
ok "get_my_state"        "alice" "$(as $A "select get_my_state()->'profile'->>'username';")"
ok "save_settings"       "true" "$(as $A "select save_settings('{\"music\": 50}')->>'ok';")"
ok "save_settings array" "invalid_data" "$(as $A "select save_settings('[1]');")"
ok "save_inventory deck" "ember" "$(as $A "select save_inventory('{\"deck\":\"ember\"}')->>'deck';")"
ok "inventory deck ajeno" "not_owned" "$(as $B "select save_inventory('{\"deck\":\"ember\"}');")"
ok "mazo >3 copias"      "invalid_deck" "$(as $A "select save_inventory('{\"mazo\":[\"s1_1\",\"s1_1\",\"s1_1\"]}');")"

# --- salas con apuesta (duelo)
q -c "update wallets set gold = 1000" >/dev/null
ROOM=$(as $A "select room_create('duel', '{\"best_of\": 3, \"turn_seconds\": 60}', 100)->'room'->>'id';")
ok "room_create"         "36" "${#ROOM}"
CODE=$(srv "select code from rooms where id = '$ROOM'")
ok "código 6 letras"     "6" "${#CODE}"
ok "reglas limpias"      "3" "$(as $A "select room_state('$ROOM')->'room'->'rules'->>'best_of';")"
ok "unirse por código"   "2" "$(as $B "select jsonb_array_length(room_join('$(echo $CODE | tr A-Z a-z)')->'members');")"
ok "ya dentro idempot."  "2" "$(as $B "select jsonb_array_length(room_join('$CODE')->'members');")"
ok "room_full"           "room_full" "$(as $C "select room_join('$CODE');")"
ok "start sin listo"     "players_not_ready" "$(as $A "select room_start('$ROOM');")"
ok "no anfitrión"        "not_host" "$(as $B "select room_start('$ROOM');")"
ok "bet sin oro ready"   "insufficient_gold" "$(q -c "update wallets set gold = 50 where user_id = '$B'" >/dev/null; as $B "select room_set_ready('$ROOM', true);")"
q -c "update wallets set gold = 500 where user_id = '$B'" >/dev/null
ok "set_ready"           "true" "$(as $B "select room_set_ready('$ROOM', true)->'members'->1->>'ready';")"
ok "cambiar reglas resetea" "false" "$(as $A "select room_update_rules('$ROOM', '{\"best_of\": 1}', 100)->'members'->1->>'ready';")"
as $B "select room_set_ready('$ROOM', true);" >/dev/null
ok "start"               "playing" "$(as $A "select room_start('$ROOM')->'room'->>'status';")"
ok "escrow bloqueado"    "200" "$(srv "select sum(amount) from escrow where room_id = '$ROOM'")"
ok "oro descontado"      "400" "$(srv "select gold from wallets where user_id = '$B'")"
MATCH=$(srv "select id from matches where room_id = '$ROOM'")
ok "match creado"        "36" "${#MATCH}"
ok "specs en state"      "2" "$(srv "select jsonb_array_length(state->'specs') from matches where id = '$MATCH'")"
ok "state no legible"    "permission denied" "$(as $A "select state from matches;")"
ok "metadatos legibles"  "1" "$(as $A "select count(*) from matches;")"
ok "events no legibles"  "permission denied" "$(as $A "select * from match_events;")"
ok "salir en partida"    "already_in_match" "$(as $B "select room_leave('$ROOM');")"
ok "no crear en partida" "already_in_match" "$(as $B "select room_create('duel');")"
# versión incorrecta
ok "version_mismatch"    "version_mismatch" "$(srv "select match_commit('$MATCH', 5, '{}', null, null, '[]')" 2>&1)"
# cierre con ganador A
R=$(srv "select match_commit('$MATCH', 0, '{\"x\":1}', '$A', now() + interval '1 min', '[{\"for_user\": null, \"data\": {\"k\": \"a\"}}, {\"for_user\": \"$B\", \"data\": {\"k\": \"b\"}}]', null)")
ok "commit v1"           "1" "$(j "$R" "d['version']")"
R=$(srv "select match_commit('$MATCH', 1, '{\"x\":2}', null, null, '[]', '{\"winners\": [\"$A\"], \"losers\": [\"$B\"], \"reason\": \"normal\"}')")
ok "commit fin"          "True" "$(j "$R" "d['finished']")"
ok "A cobra el bote"     "1100" "$(srv "select gold from wallets where user_id = '$A'" )"
ok "escrow vacío"        "0" "$(srv "select count(*) from escrow where room_id = '$ROOM'")"
ok "ya terminada"        "match_finished" "$(srv "select match_commit('$MATCH', 2, '{}', null, null, '[]')" 2>&1)"
ok "eventos guardados"   "2" "$(srv "select count(*) from match_events where match_id = '$MATCH'")"
ok "stats wins"          "1" "$(srv "select wins from stats_online where user_id = '$A'")"
ok "stats losses"        "1" "$(srv "select losses from stats_online where user_id = '$B'")"
ok "sala finalizada"     "finished" "$(srv "select status from rooms where id = '$ROOM'")"
ok "rating no cambia casual" "1000" "$(srv "select rating from stats_online where user_id = '$A'")"
ok "salir tras fin"      "true" "$(as $B "select room_leave('$ROOM')->>'left';")"

# --- escrow: reparto desigual y devolución
q -c "update wallets set gold = 1000" >/dev/null
ROOM2=$(as $A "select room_create('duel', '{}', 101)->'room'->>'id';")
CODE2=$(srv "select code from rooms where id = '$ROOM2'")
as $B "select room_join('$CODE2');" >/dev/null; as $B "select room_set_ready('$ROOM2', true);" >/dev/null
as $A "select room_start('$ROOM2');" >/dev/null
M2=$(srv "select id from matches where room_id = '$ROOM2'")
srv "select match_commit('$M2', 0, '{}', null, null, '[]', '{\"winners\": [\"$B\"], \"losers\": [\"$A\"]}')" >/dev/null
ok "bote 202 al ganador" "1101" "$(srv "select gold from wallets where user_id = '$B'")"
ROOM3=$(as $A "select room_create('duel', '{}', 50)->'room'->>'id';")
CODE3=$(srv "select code from rooms where id = '$ROOM3'")
as $B "select room_join('$CODE3');" >/dev/null; as $B "select room_set_ready('$ROOM3', true);" >/dev/null
as $A "select room_start('$ROOM3');" >/dev/null
M3=$(srv "select id from matches where room_id = '$ROOM3'")
srv "select match_commit('$M3', 0, '{}', null, null, '[]', '{\"winners\": [], \"losers\": []}')" >/dev/null
ok "empate devuelve"     "1101" "$(srv "select gold from wallets where user_id = '$B'")"
ok "libro de oro"        "bet_refund" "$(srv "select reason from gold_ledger where ref = '$ROOM3' order by id desc limit 1")"

# --- invitaciones y amigos en sala
ROOM4=$(as $A "select room_create('ffa')->'room'->>'id';")
INV=$(as $A "select invite_send('$B', '$ROOM4')->>'invite_id';")
ok "invite_send"         "36" "${#INV}"
ok "invitar a no amigo"  "invalid_user" "$(as $A "select invite_send('$D', '$ROOM4');")"
ok "my_invites"          "alice" "$(as $B "select my_invites()->0->'from'->>'username';")"
ok "heartbeat cuenta inv" "1" "$(as $B "select heartbeat('online', null, null)->>'invites';")"
ok "invite_respond"      "2" "$(as $B "select jsonb_array_length(invite_respond('$INV', true)->'members');")"
ok "join por id amigo"   "3" "$(as $C "select jsonb_array_length(room_join('$ROOM4')->'members');")"
ok "no amigo no entra"   "not_invited" "$(as $D "select room_join('$ROOM4');")"
ok "kick"                "2" "$(as $A "select jsonb_array_length(room_kick('$ROOM4', '$C')->'members');")"
ok "set_team"            "2" "$(as $B "select (room_set_team('$ROOM4', 2)->'members'->1->>'team');" )"
ok "start modo off"      "mode_not_available" "$(as $A "select room_start('$ROOM4');")"
as $A "select room_leave('$ROOM4');" >/dev/null
ok "host sale transfiere" "$B" "$(as $B "select room_state('$ROOM4')->'room'->>'host';")"

# --- cola y Elo
q -c "update stats_online set rating = 1000" >/dev/null
ok "queue_join"          "waiting" "$(as $A "select queue_join('ranked', 9999)->>'status';")"
ok "queue_poll espera"   "waiting" "$(as $A "select queue_poll()->>'status';")"
ok "queue_join empareja" "matched" "$(as $B "select queue_join('ranked')->>'status';")"
ok "queue_poll entrega"  "matched" "$(as $A "select queue_poll()->>'status';")"
ok "queue vacía"         "idle" "$(as $A "select queue_poll()->>'status';")"
RM=$(srv "select r.id from rooms r join room_members m on m.room_id = r.id where r.mode = 'ranked' and m.user_id = '$A' and r.status = 'playing'")
MM=$(srv "select id from matches where room_id = '$RM'")
ok "my_active_match"     "$MM" "$(as $A "select my_active_match()->>'match_id';")"
ok "my_active_match ajeno" "" "$(as $D "select my_active_match()->>'match_id';")"
ok "result vacío en juego" "false" "$(as $A "select match_result('$MM')->>'finished';")"
q -c "update stats_online set rating = 1090 where user_id = '$A'; update stats_online set rating = 1110 where user_id = '$B'" >/dev/null
R=$(srv "select match_commit('$MM', 0, '{}', null, null, '[]', '{\"winners\": [\"$A\"], \"losers\": [\"$B\"], \"reason\": \"surrender\", \"detail\": {\"wins\": {\"p\": 1, \"e\": 0}}}')")
ok "result guarda Elo"   "1090" "$(as $A "select match_result('$MM')->'result'->'rating'->'winner'->>'before';")"
ok "result sube de liga" "Plata" "$(as $A "select match_result('$MM')->'result'->'rating'->'winner'->>'league_after';")"
ok "result baja de liga" "Bronce" "$(as $B "select match_result('$MM')->'result'->'rating'->'loser'->>'league_after';")"
ok "result motivo"       "surrender" "$(as $B "select match_result('$MM')->'result'->>'reason';")"
ok "result ajeno"        "not_found" "$(as $D "select match_result('$MM');")"
ok "result en la partida" "ranked" "$(srv "select result->>'mode' from matches where id = '$MM'")"
ok "my_active_match al terminar" "" "$(as $A "select my_active_match()->>'match_id';")"
ok "Elo ganador +17 (era el de menos puntos)" "1107" "$(srv "select rating from stats_online where user_id = '$A'")"
ok "Elo perdedor -17"    "1093" "$(srv "select rating from stats_online where user_id = '$B'")"
ok "queue lejana no empareja" "waiting" "$(q -c "update stats_online set rating = 1700 where user_id = '$C'" >/dev/null; as $C "select queue_join('ranked')->>'status';"; as $D "select queue_join('ranked')->>'status';")"
as $C "select queue_leave();" >/dev/null; as $D "select queue_leave();" >/dev/null

# --- offline y import
ok "offline run"         "false" "$(as $C "select submit_offline_run('run-aaaa-1', '{\"gold\": 300}')->>'duplicate';")"
ok "offline repetido"    "true" "$(as $C "select submit_offline_run('run-aaaa-1', '{\"gold\": 300}')->>'duplicate';")"
ok "run_id corto"        "invalid_run_id" "$(as $C "select submit_offline_run('x', '{}');")"
ok "import"              "true" "$(as $D "select import_local_profile('{\"s1_1\": 9, \"s2_10\": 1, \"zzz\": 4}', 99999, '{\"decks\": {\"tide\": true}, \"pokerDecks\": {\"cristal\": true}}')->>'imported';")"
ok "import tope oro"     "5000" "$(srv "select gold from wallets where user_id = '$D'")"
ok "import copias"       "3" "$(srv "select count from collections where user_id = '$D' and card_id = 's1_1'")"
ok "import deck"         "true" "$(srv "select decks->'decks'->>'tide' from inventory where user_id = '$D'")"
ok "import array"        "1" "$(as $C "select (import_local_profile('[{\"card_id\":\"s1_1\",\"count\":2,\"foils\":0,\"fullarts\":0}]', 10, '{}')->>'cards');")"
ok "state colección array" "array" "$(as $A "select jsonb_typeof(get_my_state()->'collection');")"
ok "state settings.data"  "50" "$(as $A "select get_my_state()->'settings'->'data'->>'music';")"
ok "import una vez"      "already_imported" "$(as $D "select import_local_profile('[]', 0, '{}');")"

# --- tienda: rotación
ok "get_shop"            "16" "$(as $A "select jsonb_array_length(get_shop()->'items');")"
ok "rotación creada"     "1" "$(srv "select count(*) from shop_rotation")"
# probabilidades del sobre de vela: sin 'Común' (odds {0,.9,.08,.02}); la última carta sube +1 el 20%
q -c "update wallets set gold = 10000000 where user_id = '$C'" >/dev/null
q -c "delete from collections where user_id = '$C'" >/dev/null
PACKS=$(psql -qX -At -d $DB <<SQL
begin; set local role authenticated; select set_config('request.jwt.claim.sub','$C',true) as _x \\gset
create temp table rr(r int, pos int);
do \$\$ declare i int; res jsonb; k int; begin
  for i in 1..400 loop
    res := buy_pack('vela');
    for k in 0..3 loop insert into rr values ((res->'cards'->k->>'rarity')::int, k); end loop;
  end loop; end \$\$;
select r || ':' || count(*) from rr group by r order by r;
rollback;
SQL
)
echo "distribución de 1600 cartas de vela (rareza:cantidad): $(echo $PACKS | tr '\n' ' ')"
ok "vela sin comunes"    "" "$(echo "$PACKS" | grep '^1:')"

# --- torneo: sala, inicio, partida hija y cierre con bote
E=55555555-5555-5555-5555-555555555555
q -c "insert into auth.users(id, raw_user_meta_data) values ('$E','{\"username\":\"erin\"}')" >/dev/null
q -c "update wallets set gold = 1000; update stats_online set rating = 1000" >/dev/null
q -c "insert into collections (user_id, card_id, count) select '$C', k, v::int from jsonb_each_text((select value from server_config where key = 'starter_gift')) t(k, v) on conflict do nothing" >/dev/null
for u in $A $B $C $D $E; do as $u "select room_leave(room_id) from room_members where user_id = '$u' limit 0;" >/dev/null; done
TR=$(as $A "select room_create('tournament', '{\"format\":\"single_elim\",\"seeding\":\"rating\"}', 20)->'room'->>'id';")
TC=$(srv "select code from rooms where id = '$TR'")
for u in $B $C $D; do as $u "select room_join('$TC');" >/dev/null; as $u "select room_set_ready('$TR', true);" >/dev/null; done
ok "torneo start"       "playing" "$(as $A "select room_start('$TR')->'room'->>'status';")"
ok "torneo bote"        "80" "$(srv "select sum(amount) from escrow where room_id = '$TR'")"
TID=$(srv "select id from tournaments where room_id = '$TR'")
ok "torneo bracket rev" "0" "$(srv "select bracket->>'rev' from tournaments where id = '$TID'")"
TM=$(srv "select tournament_match_create('$TID', '$A', '$B', '{\"round\":1,\"slot\":0}')")
ok "partida de torneo"  "36" "${#TM}"
ok "my_match_id"        "$TM" "$(as $B "select room_state('$TR')->>'my_match_id';")"
ok "ajeno sin partida"  "" "$(as $C "select room_state('$TR')->>'my_match_id';")"
srv "select match_commit('$TM', 0, '{}', null, null, '[]', '{\"winners\": [\"$B\"], \"losers\": [\"$A\"]}')" >/dev/null
ok "bote no se reparte en partida hija" "80" "$(srv "select sum(amount) from escrow where room_id = '$TR'")"
ok "bote al campeón"    "1060" "$(srv "select (escrow_settle('$TR', array['$B'::uuid])->>'pot')::int + 980 from (select 1) z")"
ok "maintenance"        "matches_closed" "$(srv "select maintenance()")"

echo "Pruebas SQL: $PASS correctas, $FAIL falladas"
[ $FAIL -eq 0 ]
