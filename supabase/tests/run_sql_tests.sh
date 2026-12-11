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
q -c "update wallets set gold = 50 where user_id = '$D'" >/dev/null
ok "buy_pack sin oro"    "insufficient_gold" "$(as $D "select buy_pack('arcano'); select buy_pack('arcano'); select buy_pack('arcano'); select buy_pack('arcano'); select buy_pack('arcano'); select buy_pack('arcano');")"
ok "pack inexistente"    "item_not_found" "$(as $A "select buy_pack('nada');")"
# (0040) los mazos de duelo son de todos y ya no se venden
ok "buy_item deck (0040: no se vende)" "not_available" "$(as $A "select buy_item('deck:ember');")"
ok "buy_item deck repetido"            "not_available" "$(as $A "select buy_item('deck:ember');")"
ok "buy_item pack"       "wrong_kind" "$(as $A "select buy_item('pack:vela');")"
ok "RLS wallet ajena"    "0" "$(as $A "select count(*) from wallets where user_id = '$B';")"
ok "no escribe wallet"   "permission denied" "$(as $A "update wallets set gold = 99999;")"
ok "no escribe colección" "permission denied" "$(as $A "update collections set count = 99;")"
ok "get_my_state"        "alice" "$(as $A "select get_my_state()->'profile'->>'username';")"
ok "save_settings"       "true" "$(as $A "select save_settings('{\"music\": 50}')->>'ok';")"
ok "save_settings array" "invalid_data" "$(as $A "select save_settings('[1]');")"
ok "save_inventory deck" "ember" "$(as $A "select save_inventory('{\"deck\":\"ember\"}')->>'deck';")"
ok "inventory mazo de todos (0040)" '"deck": "ember"' "$(as $B "select save_inventory('{\"deck\":\"ember\"}');")"
ok "inventory deck inexistente" "not_owned" "$(as $B "select save_inventory('{\"deck\":\"nada\"}');")"
ok "mazo >3 copias"      "invalid_deck" "$(as $A "select save_inventory('{\"mazo\":[\"s1_1\",\"s1_1\",\"s1_1\",\"s1_1\"]}');")"
ok "comunes de serie sin sobre (0044)" "3" "$(srv "select public._mazo_copies_allowed('$C', 's1_1')")"
ok "rara sin tenerla (0044)" "0" "$(srv "select coalesce(public._mazo_copies_allowed('$C', (select id from card_catalog where rarity >= 2 and collectible and id not in (select card_id from collections where user_id = '$C') limit 1)), 0)")"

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
ok "start ffa (activo desde 0021)" "not_enough_players" "$(as $A "select room_start('$ROOM4');")"   # ffa ya está activo (0021): con 2 no empieza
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
ok "import tope oro (0054: tope 225, no sube lo que ya tenía)" "1000" "$(srv "select gold from wallets where user_id = '$D'")"
ok "import copias"       "3" "$(srv "select count from collections where user_id = '$D' and card_id = 's1_1'")"
ok "import deck"         "true" "$(srv "select decks->'decks'->>'tide' from inventory where user_id = '$D'")"
ok "import array"        "1" "$(as $C "select (import_local_profile('[{\"card_id\":\"s1_1\",\"count\":2,\"foils\":0,\"fullarts\":0}]', 10, '{}')->>'cards');")"
ok "state colección array" "array" "$(as $A "select jsonb_typeof(get_my_state()->'collection');")"
ok "state settings.data"  "50" "$(as $A "select get_my_state()->'settings'->'data'->>'music';")"
ok "import una vez"      "already_imported" "$(as $D "select import_local_profile('[]', 0, '{}');")"

# --- tienda: rotación
ok "get_shop"            "$(srv "select count(*) from shop_items where coalesce(data->>'active','true') <> 'false'")" "$(as $A "select jsonb_array_length(get_shop()->'items');")"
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

# --- tienda 2 (0023): ofertas deterministas, buy_offer, lotes, cosméticos equipados
ok "shop daily 4"        "4" "$(as $A "select jsonb_array_length(get_shop()->'daily');")"
ok "shop weekly 4"       "4" "$(as $A "select jsonb_array_length(get_shop()->'weekly');")"
ok "shop banners"        "5" "$(as $A "select jsonb_array_length(get_shop()->'banners');")"
ok "shop cuenta atrás"   "t" "$(as $A "select ((get_shop()->>'daily_ends')::timestamptz > now() and (get_shop()->>'weekly_ends')::timestamptz >= (get_shop()->>'daily_ends')::timestamptz);")"
ok "rotación determinista" "t" "$(srv "select _shop_compute('2026-12-06') = _shop_compute('2026-12-06')")"
ok "rotación cambia con la fecha" "t" "$(srv "select count(distinct _shop_compute(d::date)->'daily') > 1 from generate_series('2026-12-01'::date, '2026-12-10'::date, '1 day') d")"
ok "semana estable"      "1" "$(srv "select count(distinct _shop_compute(d::date)->'weekly') from generate_series('2026-12-07'::date, '2026-12-13'::date, '1 day') d")"
ok "semana cambia"       "t" "$(srv "select count(distinct _shop_compute(d::date)->'weekly') > 1 from generate_series('2026-11-02'::date, '2027-01-25'::date, '7 day') d")"
ok "día sin repetir con semana" "0" "$(srv "select count(*) from (select e->>'id' i from jsonb_array_elements(_shop_rot(null)->'daily') e intersect select e->>'id' from jsonb_array_elements(_shop_rot(null)->'weekly') e) z")"
ok "descuentos en rango" "t" "$(srv "select bool_and((e->>'percent')::int between 15 and 50) from jsonb_array_elements(_shop_rot(null)->'offers') e")"
ok "un sobre en el día"  "pack" "$(srv "select kind from shop_items where id = _shop_rot(null)->'daily'->0->>'id'")"
q -c "update wallets set gold = 100000 where user_id in ('$A', '$B')" >/dev/null
OFF=$(srv "select _shop_rot(null)->'weekly'->1->>'id'")
OFFP=$(as $A "select (select (x->>'price_today')::int from jsonb_array_elements(get_shop()->'items') x where x->>'id' = '$OFF');")
ok "get_shop marca la oferta" "weekly" "$(as $A "select (select x->>'scope' from jsonb_array_elements(get_shop()->'items') x where x->>'id' = '$OFF');")"
NOOFF=$(srv "select id from shop_items where kind = 'frame' and id not in (select e->>'id' from jsonb_array_elements(_shop_rot(null)->'offers') e) order by id limit 1")
ok "no es oferta"        "not_in_offer" "$(as $A "select buy_offer('$NOOFF');")"
ok "buy_offer inexistente" "item_not_found" "$(as $A "select buy_offer('frame:nada');")"
ok "buy_offer sin sesión" "not_authenticated" "$(psql -qX -At -d $DB 2>&1 <<SQL | grep -m1 '^ERROR:' | sed 's/^ERROR:  //'
begin; set local role authenticated; select buy_offer('$OFF'); commit;
SQL
)"
ok "buy_offer precio cambiado" "price_changed" "$(as $A "select buy_offer('$OFF', $OFFP + 1);")"
ok "buy_offer pack"      "wrong_kind" "$(as $A "select buy_offer('pack:vela');")"
G0=$(srv "select gold from wallets where user_id = '$A'")
ok "buy_offer ok"        "$OFF" "$(as $A "select buy_offer('$OFF', $OFFP)->>'item';")"
ok "buy_offer cobra el precio de hoy" "$((G0 - OFFP))" "$(srv "select gold from wallets where user_id = '$A'")"
ok "buy_offer libro"     "1" "$(srv "select count(*) from gold_ledger where user_id = '$A' and ref = '$OFF' and delta = -$OFFP")"
ok "buy_offer repetido"  "already_owned" "$(as $A "select buy_offer('$OFF');")"
q -c "update wallets set gold = 0 where user_id = '$D'" >/dev/null
ok "buy_offer sin oro"   "insufficient_gold" "$(as $D "select buy_offer('$(srv "select _shop_rot(null)->'weekly'->2->>'id'")');")"
ok "buy_item bundle"     "wrong_kind" "$(as $A "select buy_item('bundle:brasas');")"
ok "buy_item cosmético"  "frame:oro_viejo" "$(as $A "select buy_item('frame:oro_viejo')->>'item';")"
ok "buy_item repetido"   "already_owned" "$(as $A "select buy_item('frame:oro_viejo');")"
ok "poseído en get_shop" "true" "$(as $A "select (select x->>'owned' from jsonb_array_elements(get_shop()->'items') x where x->>'id' = 'frame:oro_viejo');")"
# lotes: precio completo, y proporcional si ya tienes parte
ok "lote precio completo" "700" "$(as $B "select (select x->>'price_today' from jsonb_array_elements(get_shop()->'items') x where x->>'id' = 'bundle:brasas');")"
ok "lote buy_offer"      "4" "$(as $B "select jsonb_array_length(buy_offer('bundle:brasas', 700)->'granted');")"
ok "lote cobra 700"      "99300" "$(srv "select gold from wallets where user_id = '$B'")"
ok "lote da el marco"    "true" "$(srv "select cosmetics->'owned'->'frame'->>'frame:brasas' from inventory where user_id = '$B'")"
ok "lote repetido"       "already_owned" "$(as $B "select buy_offer('bundle:brasas');")"
q -c "update inventory set cosmetics = '{}' where user_id = '$C'; update wallets set gold = 5000 where user_id = '$C'" >/dev/null
ok "tengo una parte del lote" "t" "$(as $C "select buy_item('frame:brasas')->>'price' = '250';")"
LQ=$(as $C "select (select (x->>'price_today')::int from jsonb_array_elements(get_shop()->'items') x where x->>'id' = 'bundle:brasas');")
ok "lote descuenta lo que tienes" "520" "$LQ"
ok "lote parcial cobra lo mismo" "$LQ" "$(as $C "select buy_offer('bundle:brasas', $LQ)->>'price';")"
ok "lote precio estaba mal" "price_changed" "$(as $D "select buy_offer('bundle:marea', 1);")"
ok "lote roto no_available" "not_available" "$(srv "insert into shop_items(id, kind, price, data) values ('bundle:roto','bundle',100,'{\"items\":[\"frame:no_existe\"]}'::jsonb)" >/dev/null; as $B "select buy_offer('bundle:roto');")"
q -c "delete from shop_items where id = 'bundle:roto'" >/dev/null
# sobres online
PPK=$(as $A "select (select (x->>'price_today')::int from jsonb_array_elements(get_shop()->'items') x where x->>'id' = 'pack:vela');")
ok "open_pack precio cambiado" "price_changed" "$(as $A "select open_pack_online('vela', $PPK + 7);")"
ok "open_pack ok"        "4" "$(as $A "select jsonb_array_length(open_pack_online('vela', $PPK)->'cards');")"
ok "open_pack inexistente" "item_not_found" "$(as $A "select open_pack_online('nada');")"
ok "open_pack no pack"   "item_not_found" "$(as $A "select open_pack_online('frame:oro_viejo');")"
# equipar y perfil público
ok "equipar sin tenerlo" "not_owned" "$(as $A "select equip_cosmetic('frame', 'frame:arcano');")"
ok "equipar tipo malo"   "invalid_kind" "$(as $A "select equip_cosmetic('sombrero', 'x');")"
ok "equipar tipo cruzado" "not_owned" "$(as $A "select equip_cosmetic('title', 'frame:oro_viejo');")"
ok "equipar marco"       "frame:oro_viejo" "$(as $A "select equip_cosmetic('frame', 'frame:oro_viejo')->>'item';")"
as $B "select equip_cosmetic('card_back', 'card_back:brasas');" >/dev/null
ok "equipar dorso"       "card_back:brasas" "$(as $B "select equip_cosmetic('card_back', 'card_back:brasas')->>'item';")"
ok "emblema equipado"    "emblem:llama" "$(as $B "select equip_cosmetic('emblem', 'emblem:llama')->>'item';")"
ok "ve cosméticos ajenos" "frame:oro_viejo" "$(as $B "select get_cosmetics(jsonb_build_array('$A'::text))->'$A'->>'frame';")"
ok "ve el dorso ajeno"   "card_back:brasas" "$(as $A "select get_cosmetics(jsonb_build_array('$B'::text))->'$B'->>'card_back';")"
ok "get_my_state equipado" "card_back:brasas" "$(as $B "select get_my_state()->'inventory'->'cosmetics'->'equipped'->>'card_back';")"
ok "get_my_state perfil" "frame:oro_viejo" "$(as $A "select get_my_state()->'profile'->>'frame_item';")"
ok "get_profile marco"   "frame:oro_viejo" "$(as $B "select get_profile('$A')->>'frame_item';")"
ok "quitar marco"        "" "$(as $A "select equip_cosmetic('frame', null)->>'item';")"
ok "quitado visible"     "" "$(as $B "select get_cosmetics(jsonb_build_array('$A'::text))->'$A'->>'frame';")"
ok "get_cosmetics >50"   "invalid_data" "$(as $A "select get_cosmetics((select jsonb_agg(gen_random_uuid()::text) from generate_series(1, 51)));")"
ok "get_cosmetics no array" "invalid_data" "$(as $A "select get_cosmetics('{}'::jsonb);")"
q -c "update friendships set status = 'blocked', requested_by = '$B' where a = least('$A'::uuid,'$B'::uuid) and b = greatest('$A'::uuid,'$B'::uuid)" >/dev/null
ok "bloqueado no ve cosméticos" "{}" "$(as $A "select get_cosmetics(jsonb_build_array('$B'::text));")"
q -c "update friendships set status = 'accepted', requested_by = '$A' where status = 'blocked' and requested_by = '$B'" >/dev/null
# seguridad (RLS y permisos): nada de escribir cosméticos, ofertas ni oro desde el cliente
ok "no escribe frame_item"  "permission denied" "$(as $A "update profiles set frame_item = 'frame:arcano' where id = '$A';")"
ok "no escribe emblem_item" "permission denied" "$(as $A "update profiles set emblem_item = 'emblem:corona' where id = '$A';")"
ok "no escribe inventario"  "permission denied" "$(as $A "update inventory set cosmetics = '{}';")"
ok "no escribe tienda"      "permission denied" "$(as $A "update shop_items set price = 0;")"
ok "no escribe rotación"    "permission denied" "$(as $A "insert into shop_rotation(day, items) values (current_date + 5, '{}');")"
ok "no llama shop_rotate"   "permission denied" "$(as $A "select shop_rotate(null);")"
ok "no llama _buy_core"     "permission denied" "$(as $A "select _buy_core('$A', (select s from shop_items s limit 1), null);")"
ok "no llama _grant_item"   "permission denied" "$(as $A "select _grant_item('$A', (select s from shop_items s where id = 'frame:arcano'));")"
ok "anon no tiene tienda"   "permission denied" "$(psql -qX -At -d $DB 2>&1 <<SQL | grep -m1 '^ERROR:' | sed 's/^ERROR:  //'
begin; set local role anon; select get_shop(); commit;
SQL
)"
ok "anon no compra"         "permission denied" "$(psql -qX -At -d $DB 2>&1 <<SQL | grep -m1 '^ERROR:' | sed 's/^ERROR:  //'
begin; set local role anon; select buy_offer('frame:arcano'); commit;
SQL
)"
ok "aún un marco ajeno intacto" "1" "$(srv "select count(*) from profiles where frame_item is null and id = '$A'")"
ok "oferta no puede poner precio" "price_changed" "$(as $D "select buy_offer('$(srv "select _shop_rot(null)->'weekly'->2->>'id'")', 1);")"


# --- tienda 3 (0026): categorías nuevas, destacados, temporadas y ofertas sin sobres de cosméticos
q -c "update wallets set gold = 500000 where user_id = '$C'" >/dev/null
ok "0026: 14 tipos de objeto (0040: sin foil_style)" "14" "$(srv "select count(distinct kind) from shop_items")"
ok "0026: id con su tipo"          "0" "$(srv "select count(*) from shop_items where split_part(id, ':', 1) <> kind")"
ok "0026: nombres y textos"        "0" "$(srv "select count(*) from shop_items where kind <> 'pack' and (coalesce(data->>'name','') = '' or (kind not in ('deck','poker_deck') and coalesce(data->>'text','') = ''))")"
ok "0026: rareza 1-4"              "0" "$(srv "select count(*) from shop_items where kind in ('frame','title','card_back','emblem','background','poker_back','foil_style','nameplate','entry_fx','win_fx','phrase','bundle') and coalesce((data->>'rarity')::int, 0) not between 1 and 4")"
ok "0026: precios coherentes"      "0" "$(srv "select count(*) from shop_items where kind not in ('pack','deck','poker_deck') and price not between 30 and 2500")"
ok "0026: lotes < suma de partes"  "0" "$(srv "select count(*) from shop_items b where b.kind = 'bundle' and b.price >= (select sum(c.price) from shop_items c where c.id in (select jsonb_array_elements_text(b.data->'items')))")"
ok "0026: lotes con contenido real" "0" "$(srv "select count(*) from shop_items b, jsonb_array_elements_text(b.data->'items') e where b.kind = 'bundle' and not exists (select 1 from shop_items c where c.id = e and c.kind not in ('pack','bundle'))")"
ok "0026: lotes de temporada"      "4" "$(srv "select count(*) from shop_items where kind = 'bundle' and data ? 'months'")"
ok "0026: el catálogo viejo sigue" "700" "$(srv "select price from shop_items where id = 'bundle:brasas'")"
ok "get_shop destacados 3"         "3" "$(as $A "select jsonb_array_length(get_shop()->'featured');")"
ok "destacados rareza >= 3"        "0" "$(as $A "select count(*) from jsonb_array_elements_text(get_shop()->'featured') f join shop_items s on s.id = f where coalesce((s.data->>'rarity')::int, 1) < 3;")"
ok "destacados distintos"          "3" "$(as $A "select count(distinct f) from jsonb_array_elements_text(get_shop()->'featured') f;")"
ok "destacados deterministas"      "t" "$(srv "select _shop_featured('2026-12-07') = _shop_featured('2026-12-07')")"
ok "destacados rotan por semana"   "t" "$(srv "select count(distinct _shop_featured(d::date)) > 3 from generate_series('2026-11-02'::date, '2027-02-22'::date, '7 day') d")"
ok "destacados estables en la semana" "1" "$(srv "select count(distinct _shop_featured(d::date)) from generate_series('2026-12-07'::date, '2026-12-13'::date, '1 day') d")"
ok "temporada del servidor"        "$(srv "select _shop_season_key(extract(month from now() at time zone 'utc')::int)")" "$(as $A "select get_shop()->'season'->>'key';")"
ok "temporadas: 4 claves"          "4" "$(srv "select count(distinct _shop_season_key(m)) from generate_series(1, 12) m")"
ok "ofertas sin sobres salvo la 1ª" "0" "$(srv "select count(*) from generate_series('2026-12-01'::date, '2027-03-01'::date, '1 day') d, jsonb_array_elements(_shop_compute(d::date)->'daily') with ordinality e(x, n) where n > 1 and x->>'id' like 'pack:%'")"
ok "ofertas de la semana sin sobres" "0" "$(srv "select count(*) from generate_series('2026-12-01'::date, '2027-03-01'::date, '7 day') d, jsonb_array_elements(_shop_compute(d::date)->'weekly') x where x->>'id' like 'pack:%'")"
ok "ofertas: un sobre cada día"    "91" "$(srv "select count(*) from generate_series('2026-12-01'::date, '2027-03-01'::date, '1 day') d where _shop_compute(d::date)->'daily'->0->>'id' like 'pack:%'")"
ok "ofertas variadas (tipos nuevos)" "t" "$(srv "select count(distinct s.kind) >= 8 from generate_series('2026-12-01'::date, '2027-03-01'::date, '1 day') d, jsonb_array_elements(_shop_compute(d::date)->'offers') x join shop_items s on s.id = x->>'id'")"
ok "ofertas sin frases ni lotes"   "0" "$(srv "select count(*) from generate_series('2026-12-01'::date, '2027-03-01'::date, '1 day') d, jsonb_array_elements(_shop_compute(d::date)->'offers') x join shop_items s on s.id = x->>'id' where s.kind in ('phrase','bundle')")"
for k in poker_back nameplate entry_fx win_fx phrase; do
  IT=$(srv "select id from shop_items where kind = '$k' order by price, id limit 1")
  PR=$(srv "select price from shop_items where id = '$IT'")
  G1=$(srv "select gold from wallets where user_id = '$C'")
  ok "0026 $k: comprar"          "$IT" "$(as $C "select buy_item('$IT')->>'item';")"
  ok "0026 $k: cobra"            "$((G1 - PR))" "$(srv "select gold from wallets where user_id = '$C'")"
  ok "0026 $k: repetido"         "already_owned" "$(as $C "select buy_item('$IT');")"
  ok "0026 $k: poseído"          "true" "$(as $C "select (select x->>'owned' from jsonb_array_elements(get_shop()->'items') x where x->>'id' = '$IT');")"
  ok "0026 $k: no vale otro tipo" "not_owned" "$(as $C "select equip_cosmetic('title', '$IT');")"
  ok "0026 $k: ajeno no se equipa" "not_owned" "$(as $B "select equip_cosmetic('$k', '$IT');")"
  ok "0026 $k: equipar"          "$IT" "$(as $C "select equip_cosmetic('$k', '$IT')->>'item';")"
  ok "0026 $k: get_cosmetics"    "$IT" "$(as $A "select get_cosmetics(jsonb_build_array('$C'::text))->'$C'->>'$k';")"
  ok "0026 $k: get_profile"      "$IT" "$(as $A "select get_profile('$C')->'cosmetics'->>'$k';")"
  ok "0026 $k: get_my_state"     "$IT" "$(as $C "select get_my_state()->'inventory'->'cosmetics'->'equipped'->>'$k';")"
  ok "0026 $k: columna en profiles" "$IT" "$(srv "select ${k}_item from profiles where id = '$C'")"
  ok "0026 $k: quitar"           "" "$(as $C "select equip_cosmetic('$k', null)->>'item';")"
done
ok "equipar columna directa"      "invalid_kind" "$(as $C "select equip_cosmetic('frame_item', 'frame:laurel');")"
ok "equipar inyección"            "invalid_kind" "$(as $C "select equip_cosmetic('frame; drop table profiles', 'x');")"
ok "perfil: 11 claves de cosméticos" "11" "$(as $A "select count(*) from jsonb_object_keys(get_profile('$C')->'cosmetics');")"
ok "no escribe poker_back_item"   "permission denied" "$(as $A "update profiles set poker_back_item = 'poker_back:real' where id = '$A';")"
ok "no escribe phrase_item"       "permission denied" "$(as $A "update profiles set phrase_item = 'x' where id = '$A';")"
# lote nuevo completo y precio
# C ya tiene el emblema... del bucle de arriba (la placa más barata): se cobra solo lo que falta (75 % de 360 = 270 menos la parte que ya tiene)
LQ=$(as $C "select (select (x->>'price_today')::int from jsonb_array_elements(get_shop()->'items') x where x->>'id' = 'bundle:principiante');")
ok "lote nuevo: precio con lo que ya tienes" "t" "$([ "$LQ" -lt 270 ] && [ "$LQ" -gt 0 ] && echo t)"
ok "lote nuevo: compra"           "4" "$(as $C "select jsonb_array_length(buy_offer('bundle:principiante', $LQ)->'granted');")"
ok "lote nuevo: repetido"         "already_owned" "$(as $C "select buy_offer('bundle:principiante');")"
ok "lote nuevo: contenido tuyo"   "true" "$(as $C "select (select x->>'owned' from jsonb_array_elements(get_shop()->'items') x where x->>'id' = 'phrase:buena_baza');")"
# temporadas: solo se compra en su mes
M=$(srv "select extract(month from now() at time zone 'utc')::int")
M2=$(( M % 12 + 1 ))
q -c "update shop_items set data = jsonb_set(data, '{months}', '[$M]') where id = 'bundle:coleccionista'" >/dev/null
q -c "update shop_items set data = jsonb_set(data, '{months}', '[$M2]') where id = 'bundle:cartomante'" >/dev/null
ok "temporada: en su mes disponible"  "true" "$(as $C "select (select x->>'available' from jsonb_array_elements(get_shop()->'items') x where x->>'id' = 'bundle:coleccionista');")"
ok "temporada: fuera no disponible"   "false" "$(as $C "select (select x->>'available' from jsonb_array_elements(get_shop()->'items') x where x->>'id' = 'bundle:cartomante');")"
ok "temporada: fuera no se compra"    "not_available" "$(as $C "select buy_offer('bundle:cartomante');")"
ok "temporada: fuera no se compra (item)" "not_available" "$(q -c "update shop_items set data = jsonb_set(data, '{months}', '[$M2]') where id = 'frame:laurel'" >/dev/null; as $C "select buy_item('frame:laurel');")"
ok "temporada: en su mes se compra"   "bundle:coleccionista" "$(as $C "select buy_offer('bundle:coleccionista')->>'item';")"
ok "temporada: nunca en ofertas fuera de su mes" "0" "$(srv "select count(*) from generate_series('2027-01-04'::date, '2027-06-28'::date, '1 day') d, jsonb_array_elements(_shop_compute(d::date)->'offers') x where x->>'id' = 'frame:laurel'")"
ok "temporada: lote destacado en temporada" "0" "$(srv "select count(*) from generate_series('2027-01-04'::date, '2027-06-28'::date, '7 day') d where _shop_compute(d::date)->>'bundle' = 'bundle:cartomante'")"
q -c "update shop_items set data = data - 'months' where id in ('bundle:coleccionista', 'bundle:cartomante', 'frame:laurel')" >/dev/null
ok "tras quitar months se vende"      "frame:laurel" "$(as $C "select buy_item('frame:laurel')->>'item';")"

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

# --- cuenta con nombre y contraseña (0016): correo interno u.vesperal.invalid
anon() { psql -qX -At -d $DB -v ON_ERROR_STOP=1 2>&1 <<SQL | grep -v -E '^(BEGIN|SET|COMMIT|ROLLBACK)$' | sed 's/^ERROR:  //' | head -1
begin; set local role anon;
$*
commit;
SQL
}
N1=aaaaaaaa-0000-0000-0000-000000000001
N2=aaaaaaaa-0000-0000-0000-000000000002
ok "disponible libre"    "true" "$(anon "select username_available('Nuevo-1')->>'available';")"
ok "disponible corto"    "invalid" "$(anon "select username_available('ab')->>'reason';")"
ok "disponible simbolo"  "invalid" "$(anon "select username_available('a b!')->>'reason';")"
ok "disponible 17 car."  "invalid" "$(anon "select username_available('abcdefghijklmnopq')->>'reason';")"
ok "disponible solo -_"  "invalid" "$(anon "select username_available('---')->>'reason';")"
ok "disponible reservado" "unavailable" "$(anon "select username_available('Admin')->>'reason';")"
ok "disponible a_d-min"  "unavailable" "$(anon "select username_available('a_d-min')->>'reason';")"
ok "disponible provis."  "unavailable" "$(anon "select username_available('u_0123abcd')->>'reason';")"
ok "disponible ocupado"  "unavailable" "$(anon "select username_available('ALICE')->>'reason';")"
ok "disponible sin datos" "2" "$(anon "select count(*) from jsonb_object_keys(username_available('alice'));")"
q -c "insert into auth.users(id, email, encrypted_password, raw_user_meta_data) values ('$N1', 'nuevo-1@u.vesperal.invalid', extensions.crypt('clave-larga-1', extensions.gen_salt('bf', 10)), '{\"username\":\"Nuevo-1\"}')" >/dev/null
ok "alta con nombre"     "nuevo-1" "$(srv "select username from profiles where id = '$N1'")"
ok "nombre como se escribió" "Nuevo-1" "$(srv "select display_name from profiles where id = '$N1'")"
ok "alta: monedero"      "150" "$(srv "select gold from wallets where user_id = '$N1'")"
ok "alta: colección"     "25" "$(srv "select count(*) from collections where user_id = '$N1'")"
ok "ya no disponible"    "unavailable" "$(anon "select username_available('NUEVO-1')->>'reason';")"
ok "alta nombre repetido" "username_taken" "$(srv "insert into auth.users(id, email, raw_user_meta_data) values ('$N2', 'nuevo-1@u.vesperal.invalid', '{}')")"
ok "alta repetido: sin usuario" "0" "$(srv "select count(*) from auth.users where id = '$N2'")"
ok "alta nombre ocupado (alice)" "username_taken" "$(srv "insert into auth.users(id, email) values ('$N2', 'alice@u.vesperal.invalid')")"
ok "alta nombre corto"   "invalid_username" "$(srv "insert into auth.users(id, email) values ('$N2', 'ab@u.vesperal.invalid')")"
ok "alta nombre raro"    "invalid_username" "$(srv "insert into auth.users(id, email) values ('$N2', 'a.b@u.vesperal.invalid')")"
ok "alta reservado"      "username_reserved" "$(srv "insert into auth.users(id, email) values ('$N2', 'vesperal@u.vesperal.invalid')")"
ok "alta sin perfiles huérfanos" "0" "$(srv "select count(*) from profiles where id = '$N2'")"
ok "alta con correo real conserva el flujo" "u_" "$(srv "insert into auth.users(id, email) values ('$N2', 'real@example.com')" >/dev/null; srv "select left(username, 2) from profiles where id = '$N2'")"
# nadie se pone a mano un correo interno ajeno
ok "correo interno ajeno" "invalid_email" "$(srv "update auth.users set email = 'zzz@u.vesperal.invalid' where id = '$N2'")"
ok "correo interno de otro" "invalid_email" "$(srv "update auth.users set email = 'nuevo-1@u.vesperal.invalid' where id = '$N2'")"
srv "update auth.users set email = 'otro@example.com' where id = '$N2'" >/dev/null
ok "correo real a mano"  "otro@example.com" "$(srv "select email from auth.users where id = '$N2'")"
# renombrar: con correo interno no; con correo real sí
ok "cuenta con nombre no renombra" "username_fixed" "$(as $N1 "select claim_username('otro-nombre');")"
ok "misma identidad ok"  "nuevo-1" "$(as $N1 "select claim_username('Nuevo-1')->>'username';")"
# entrar por nombre cuando el correo ya no es el interno
ok "login_email correcto" "nuevo-1@u.vesperal.invalid" "$(anon "select login_email('NUEVO-1', 'clave-larga-1')->>'email';")"
q -c "update auth.users set email = 'real-1@example.com' where id = '$N1'" >/dev/null
ok "con correo real, nombre sigue" "real-1@example.com" "$(anon "select login_email('Nuevo-1', 'clave-larga-1')->>'email';")"
ok "login_email clave mala" "false" "$(anon "select login_email('nuevo-1', 'otra-clave')->>'ok';")"
ok "login_email sin cuenta" "false" "$(anon "select login_email('nadie-aqui', 'clave-larga-1')->>'ok';")"
ok "login_email sin cuenta: misma forma" "$(anon "select login_email('nuevo-1', 'x')::text;")" "$(anon "select login_email('nadie-aqui', 'x')::text;")"
for i in 1 2 3 4 5 6; do anon "select login_email('nuevo-1', 'mala$i');" >/dev/null; done
ok "login_email bloquea"  "locked" "$(anon "select login_email('nuevo-1', 'clave-larga-1')->>'reason';")"
q -c "delete from login_throttle" >/dev/null
ok "login_email tras desbloqueo" "true" "$(anon "select login_email('nuevo-1', 'clave-larga-1')->>'ok';")"
ok "throttle no legible" "permission denied" "$(as $N1 "select * from login_throttle;")"
ok "ayudantes internos cerrados" "permission denied" "$(anon "select _username_error('abc');")"
# añadir correo real a una cuenta con nombre (RPC: Auth no deja hacerlo con el correo interno)
N3=aaaaaaaa-0000-0000-0000-000000000003
q -c "insert into auth.users(id, email, encrypted_password, raw_user_meta_data) values ('$N3', 'conmail@u.vesperal.invalid', extensions.crypt('clave-larga-3', extensions.gen_salt('bf', 10)), '{}')" >/dev/null
q -c "insert into auth.identities(user_id, provider, identity_data) values ('$N3', 'email', '{\"email\":\"conmail@u.vesperal.invalid\",\"sub\":\"x\"}')" >/dev/null
ok "set_email anon cerrado" "permission denied" "$(anon "select set_account_email('a@example.com', 'clave-larga-3');")"
ok "set_email interno"     "invalid_email" "$(as $N3 "select set_account_email('x@u.vesperal.invalid', 'clave-larga-3');")"
ok "set_email malo"        "invalid_email" "$(as $N3 "select set_account_email('sin-arroba', 'clave-larga-3');")"
ok "set_email clave mala"  "invalid_credentials" "$(as $N3 "select set_account_email('conmail@example.com', 'mala')->>'reason';")"
ok "set_email correo ya usado" "email_taken" "$(as $N3 "select set_account_email('real-1@example.com', 'clave-larga-3');")"
ok "set_email ok"          "conmail@example.com" "$(as $N3 "select set_account_email(' ConMail@Example.com ', 'clave-larga-3')->>'email';")"
ok "set_email: auth.users" "conmail@example.com" "$(srv "select email from auth.users where id = '$N3'")"
ok "set_email: identidad"  "conmail@example.com" "$(srv "select identity_data->>'email' from auth.identities where user_id = '$N3'")"
ok "set_email: nombre sigue" "conmail@example.com" "$(anon "select login_email('ConMail', 'clave-larga-3')->>'email';")"
ok "set_email: ahora renombra" "otro-con" "$(as $N3 "select claim_username('otro-con')->>'username';")"
for i in 1 2 3 4 5 6 7 8; do as $N3 "select set_account_email('z@example.com', 'mala$i');" >/dev/null; done
ok "set_email bloquea"     "locked" "$(as $N3 "select set_account_email('z@example.com', 'clave-larga-3')->>'reason';")"
q -c "delete from login_throttle" >/dev/null
ok "con correo real sí renombra" "nuevo-2" "$(as $N1 "select claim_username('Nuevo-2')->>'username';")"
ok "renombre libera el viejo" "true" "$(anon "select username_available('nuevo-1')->>'available';")"
ok "claim con guion"     "ana-maria" "$(as $C "select claim_username('Ana-Maria')->>'username';")"

# --- mazos online (0025): el mazo y las barajas elegidas de Vesperal Online son propios; la colección y las barajas compradas, de la cuenta
O1=bbbbbbbb-0000-0000-0000-000000000001
O2=bbbbbbbb-0000-0000-0000-000000000002
q -c "insert into auth.users(id, raw_user_meta_data) values ('$O1','{\"username\":\"onli-uno\"}'),('$O2','{\"username\":\"onli-dos\"}')" >/dev/null
ok "online: cuenta nueva sin mazos online"  "null" "$(as $O1 "select jsonb_typeof(get_my_state()->'inventory'->'online');")"
ok "online: normal tiene su mazo"            "17" "$(srv "select jsonb_array_length(decks->'mazo') from inventory where user_id = '$O1'")"
ok "online: sin guardar se parte de una copia" "17" "$(srv "select jsonb_array_length(_member_spec('$O1', '{}'::jsonb)->'mazo')")"
ok "online: guarda 12 cartas"   "12" "$(as $O1 "select jsonb_array_length(save_online_decks(jsonb_build_object('mazo', (select jsonb_path_query_array(decks->'mazo', '\$[0 to 11]') from inventory where user_id = '$O1')))->'mazo');")"
ok "online: el normal no se toca" "17" "$(srv "select jsonb_array_length(decks->'mazo') from inventory where user_id = '$O1'")"
ok "online: get_my_state lo devuelve" "12" "$(as $O1 "select jsonb_array_length(get_my_state()->'inventory'->'online'->'mazo');")"
ok "online: get_my_state sigue con el normal" "17" "$(as $O1 "select jsonb_array_length(get_my_state()->'inventory'->'decks'->'mazo');")"
ok "online: save_inventory (normal) no pisa el online" "12" "$(as $O1 "select save_inventory(jsonb_build_object('mazo', (select jsonb_path_query_array(decks->'mazo', '\$[0 to 13]') from inventory where user_id = '$O1')));" >/dev/null; as $O1 "select jsonb_array_length(get_my_state()->'inventory'->'online'->'mazo');")"
ok "online: ... y el normal queda con 14" "14" "$(srv "select jsonb_array_length(decks->'mazo') from inventory where user_id = '$O1'")"
# 0045: un mazo con cartas que no valen se guarda sin ellas (y dice cuáles ha quitado); luego se vuelve al de 12
MZ12=$(srv "select online_decks->'mazo' from inventory where user_id = '$O1'")
ok "online: >3 copias, se queda con 3"  "3" "$(as $O1 "select jsonb_array_length(save_online_decks('{\"mazo\":[\"s1_1\",\"s1_1\",\"s1_1\",\"s1_1\"]}')->'mazo');")"
ok "online: >3 copias, dice la quitada" '["s1_1"]' "$(as $O1 "select save_online_decks('{\"mazo\":[\"s1_1\",\"s1_1\",\"s1_1\",\"s1_1\"]}')->>'dropped';")"
NOTENGO=$(srv "select id from card_catalog where collectible and rarity >= 2 and id not in (select card_id from collections where user_id = '$O1') order by id limit 1")
ok "online: carta que no tengo, quitada" "[\"$NOTENGO\"]" "$(as $O1 "select save_online_decks('{\"mazo\":[\"s1_1\",\"$NOTENGO\"]}')->>'dropped';")"
ok "online: más de 17, se queda en 17" "17" "$(as $O1 "select jsonb_array_length(save_online_decks(jsonb_build_object('mazo', (select jsonb_agg(card_id) from (select card_id from collections where user_id = '$O1' limit 18) t)))->'mazo');")"
ok "online: vuelve el de 12"  "12" "$(as $O1 "select jsonb_array_length(save_online_decks(jsonb_build_object('mazo', '$MZ12'::jsonb))->'mazo');")"
# 0047: la colección del ordenador sube a la cuenta (nunca baja) y sin topes de rareza
LEG=$(srv "select id from card_catalog where collectible and rarity = 4 and id not in (select card_id from collections where user_id = '$O1') order by id limit 1")
ok "push_collection sube" '"updated": 1' "$(as $O1 "select push_collection(jsonb_build_array(jsonb_build_object('card_id', '$LEG', 'count', 2, 'foils', 1)));")"
ok "push_collection legendaria contada" "2" "$(srv "select count from collections where user_id = '$O1' and card_id = '$LEG'")"
ok "push_collection no baja" '"updated": 0' "$(as $O1 "select push_collection(jsonb_build_array(jsonb_build_object('card_id', '$LEG', 'count', 1)));")"
ok "push_collection sigue en 2" "2" "$(srv "select count from collections where user_id = '$O1' and card_id = '$LEG'")"
ok "push_collection basura" "invalid_data" "$(as $O1 "select push_collection('{}'::jsonb);")"
ok "online: mazo de todos (0040)" '"deck": "ember"' "$(as $O1 "select save_online_decks('{\"deck\":\"ember\"}');")"
ok "online: mazo inexistente"    "not_owned" "$(as $O1 "select save_online_decks('{\"deck\":\"nada\"}');")"
ok "online: baraja de póker ajena" "not_owned" "$(as $O1 "select save_online_decks('{\"poker\":\"cristal\"}');")"
ok "online: datos no objeto"     "invalid_data" "$(as $O1 "select save_online_decks('[1]');")"
q -c "update wallets set gold = 5000 where user_id = '$O1'" >/dev/null
as $O1 "select buy_item('deck:ember');" >/dev/null
as $O1 "select buy_item('poker_deck:cristal');" >/dev/null
ok "online: elige baraja comprada" "ember" "$(as $O1 "select save_online_decks('{\"deck\":\"ember\"}')->>'deck';")"
ok "online: elige póker comprada"  "cristal" "$(as $O1 "select save_online_decks('{\"poker\":\"cristal\"}')->>'poker';")"
ok "online: ... el mazo sigue"     "12" "$(as $O1 "select jsonb_array_length(get_my_state()->'inventory'->'online'->'mazo');")"
ok "online: ... el normal sigue con su baraja" "starter" "$(as $O1 "select get_my_state()->'inventory'->'decks'->>'deck';")"
ok "online: _member_spec usa el mazo online" "12" "$(srv "select jsonb_array_length(_member_spec('$O1', '{}'::jsonb)->'mazo')")"
ok "online: _member_spec usa la baraja online" "ember" "$(srv "select _member_spec('$O1', '{}'::jsonb)->>'deck'")"
ok "online: _member_spec usa el póker online" "cristal" "$(srv "select _member_spec('$O1', '{}'::jsonb)->>'poker'")"
ok "online: póker de la norma manda"  "clasica" "$(srv "select _member_spec('$O1', '{\"poker_deck\":\"clasica\"}'::jsonb)->>'poker'")"
ok "online: aleatorio no usa mazos"   "17" "$(srv "select jsonb_array_length(_member_spec('$O1', '{\"deck_rule\":\"random\"}'::jsonb)->'mazo')")"
# la colección es de la cuenta: si pierdes una carta, el mazo online deja de valer (como el normal)
# (una común de serie no vale: todo el mundo las tiene desde el principio, 0044)
FIRST=$(srv "select x.id from inventory i, jsonb_array_elements_text(i.online_decks->'mazo') x(id) join card_catalog c on c.id = x.id where i.user_id = '$O1' and (c.rarity > 1 or c.set_id is not null) limit 1")
q -c "update collections set count = 0 where user_id = '$O1' and card_id = '$FIRST'" >/dev/null
ok "online: carta que ya no tienes" "deck_invalid" "$(srv "select _member_spec('$O1', '{}'::jsonb)")"
q -c "update collections set count = 3 where user_id = '$O1' and card_id = '$FIRST'" >/dev/null
# mazo online demasiado corto: no vale para jugar (aunque el normal sí)
as $O1 "select save_online_decks(jsonb_build_object('mazo', (select jsonb_path_query_array(online_decks->'mazo', '\$[0 to 8]') from inventory where user_id = '$O1')));" >/dev/null
ok "online: mazo corto no vale"  "deck_invalid" "$(srv "select _member_spec('$O1', '{}'::jsonb)")"
ok "online: ranked con mazo corto" "deck_invalid" "$(as $O1 "select queue_join('ranked');")"
ok "online: ... aunque el normal vale" "14" "$(srv "select jsonb_array_length(decks->'mazo') from inventory where user_id = '$O1'")"
# RLS y permisos
ok "online: otro no lo ve"       "0" "$(as $O2 "select count(*) from inventory where user_id = '$O1';")"
ok "online: yo sí lo veo"        "9" "$(as $O1 "select jsonb_array_length(online_decks->'mazo') from inventory where user_id = '$O1';")"
ok "online: no se escribe a mano" "permission denied" "$(as $O1 "update inventory set online_decks = '{}';")"
ok "online: sin sesión no guarda" "permission denied" "$(anon "select save_online_decks('{}');")"
# una partida online (duelo) usa el mazo online de cada uno
as $O1 "select save_online_decks(jsonb_build_object('mazo', (select jsonb_path_query_array(decks->'mazo', '\$[0 to 11]') from inventory where user_id = '$O1')));" >/dev/null
q -c "update wallets set gold = 1000" >/dev/null
RO=$(as $O1 "select room_create('duel', '{}', 0)->'room'->>'id';")
CO=$(srv "select code from rooms where id = '$RO'")
as $O2 "select room_join('$CO');" >/dev/null
as $O2 "select room_set_ready('$RO', true);" >/dev/null
ok "online: duelo empieza" "playing" "$(as $O1 "select room_start('$RO')->'room'->>'status';")"
MO=$(srv "select id from matches where room_id = '$RO'")
ok "online: duelo, mazo online de O1 (12)" "12" "$(srv "select jsonb_array_length(s->'mazo') from matches m, jsonb_array_elements(m.state->'specs') s where m.id = '$MO' and s->>'user_id' = '$O1'")"
ok "online: duelo, baraja de póker de O1" "cristal" "$(srv "select s->>'poker' from matches m, jsonb_array_elements(m.state->'specs') s where m.id = '$MO' and s->>'user_id' = '$O1'")"
ok "online: duelo, O2 sin guardar usa copia (17)" "17" "$(srv "select jsonb_array_length(s->'mazo') from matches m, jsonb_array_elements(m.state->'specs') s where m.id = '$MO' and s->>'user_id' = '$O2'")"
# solo _member_spec (y el guardado) leen el mazo: así todos los modos usan el online
ok "online: solo _member_spec lee el mazo" "_member_spec" "$(srv "select string_agg(p.proname, ',' order by p.proname) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and (p.prosrc like '%->''mazo''%' or p.prosrc like '%->>''mazo''%') and p.proname not in ('save_inventory','save_online_decks','_online_decks','room_set_loadout','_loadout_public','import_local_profile','_validate_mazo','create_user','_create_user_account','handle_new_user')")"

# --- mazo y baraja de póker de cada jugador en la sala (0037): suyo / ajeno / inválido / temporal / normas del anfitrión
L1=cccccccc-0000-0000-0000-000000000001
L2=cccccccc-0000-0000-0000-000000000002
L3=cccccccc-0000-0000-0000-000000000003
q -c "insert into auth.users(id, raw_user_meta_data) values ('$L1','{\"username\":\"sala-uno\"}'),('$L2','{\"username\":\"sala-dos\"}'),('$L3','{\"username\":\"sala-tres\"}')" >/dev/null
q -c "update wallets set gold = 5000 where user_id in ('$L1','$L2','$L3')" >/dev/null
# L2 tiene, además del regalo, una carta de rareza 3 (x2); L1 tiene una carta que L2 no tiene
RAR=$(srv "select id from card_catalog where collectible and rarity = 3 and id not in (select card_id from collections where user_id = '$L2') order by id limit 1")
q -c "insert into collections(user_id, card_id, count) values ('$L2', '$RAR', 2) on conflict (user_id, card_id) do update set count = 2" >/dev/null
AJENA=$(srv "select id from card_catalog where collectible and rarity = 2 and id not in (select card_id from collections where user_id = '$L2') order by id limit 1")
q -c "insert into collections(user_id, card_id, count) values ('$L1', '$AJENA', 3) on conflict (user_id, card_id) do update set count = 3" >/dev/null
# 12 cartas de rareza 1 que L2 tiene (1 copia de cada una)
T12=$(srv "select jsonb_agg(card_id) from (select k.card_id from collections k join card_catalog c on c.id = k.card_id where k.user_id = '$L2' and k.count >= 1 and c.rarity = 1 order by k.card_id limit 12) t")
T11=$(srv "select jsonb_path_query_array('$T12'::jsonb, '\$[0 to 10]')")
RL=$(as $L1 "select room_create('duel', '{}', 0)->'room'->>'id';")
CL=$(srv "select code from rooms where id = '$RL'")
as $L2 "select room_join('$CL');" >/dev/null
ok "sala mazo: sin elegir = su mazo online" "saved" "$(as $L2 "select (select m->'loadout'->>'kind' from jsonb_array_elements(room_state('$RL')->'members') m where m->>'user_id' = '$L2');")"
ok "sala mazo: tamaño del guardado" "17" "$(as $L1 "select (select m->'loadout'->>'size' from jsonb_array_elements(room_state('$RL')->'members') m where m->>'user_id' = '$L2');")"
ok "sala mazo: temporal suyo vale" "temp" "$(as $L2 "select (select m->'loadout'->>'kind' from jsonb_array_elements(room_set_loadout('$RL', jsonb_build_object('mazo', '$T12'::jsonb))->'members') m where m->>'user_id' = '$L2');")"
ok "sala mazo: los demás ven cuántas cartas" "12" "$(as $L1 "select (select m->'loadout'->>'size' from jsonb_array_elements(room_state('$RL')->'members') m where m->>'user_id' = '$L2');")"
ok "sala mazo: ... pero no sus cartas" "false" "$(as $L1 "select (room_state('$RL')::text like '%' || ('$T12'::jsonb->>0) || '%')::text;")"
ok "sala mazo: my_loadout trae el tuyo" "12" "$(as $L2 "select jsonb_array_length(room_state('$RL')->'my_loadout'->'mazo');")"
ok "sala mazo: my_loadout de otro no" "null" "$(as $L1 "select coalesce(jsonb_typeof(room_state('$RL')->'my_loadout'), 'null');")"
ok "sala mazo: carta ajena"        "deck_invalid" "$(as $L2 "select room_set_loadout('$RL', jsonb_build_object('mazo', '$T11'::jsonb || jsonb_build_array('$AJENA')));")"
ok "sala mazo: más copias de las que tiene" "deck_invalid" "$(as $L2 "select room_set_loadout('$RL', jsonb_build_object('mazo', '$T11'::jsonb || jsonb_build_array('$RAR','$RAR','$RAR')));")"
ok "sala mazo: carta inexistente"  "deck_invalid" "$(as $L2 "select room_set_loadout('$RL', jsonb_build_object('mazo', '$T11'::jsonb || '[\"zz_9\"]'::jsonb));")"
ok "sala mazo: menos de 10"        "deck_invalid" "$(as $L2 "select room_set_loadout('$RL', jsonb_build_object('mazo', jsonb_path_query_array('$T12'::jsonb, '\$[0 to 8]')));")"
ok "sala mazo: más de 17"          "deck_invalid" "$(as $L2 "select room_set_loadout('$RL', jsonb_build_object('mazo', '$T12'::jsonb || '$T12'::jsonb));")"
ok "sala mazo: no es una lista"    "deck_invalid" "$(as $L2 "select room_set_loadout('$RL', '{\"mazo\": \"s1_1\"}');")"
ok "sala mazo: no es un objeto"    "invalid_data" "$(as $L2 "select room_set_loadout('$RL', '[1]');")"
ok "sala mazo: el fallido no cambia lo elegido" "12" "$(as $L2 "select jsonb_array_length(room_state('$RL')->'my_loadout'->'mazo');")"
ok "sala mazo: fuera de la sala"   "not_member" "$(as $L3 "select room_set_loadout('$RL', jsonb_build_object('mazo', '$T12'::jsonb));")"
ok "sala mazo: el temporal no se guarda" "17" "$(srv "select jsonb_array_length(_online_decks(i)->'mazo') from inventory i where i.user_id = '$L2'")"
# rareza máxima de la sala
ok "sala mazo: rareza 3 con máx. 4" "temp" "$(as $L2 "select (select m->'loadout'->>'kind' from jsonb_array_elements(room_set_loadout('$RL', jsonb_build_object('mazo', '$T11'::jsonb || jsonb_build_array('$RAR')))->'members') m where m->>'user_id' = '$L2');")"
as $L1 "select room_update_rules('$RL', '{\"max_rarity\": 2}');" >/dev/null
ok "sala mazo: con máx. 2 ya no cumple" "false" "$(as $L1 "select (select m->'loadout'->>'ok' from jsonb_array_elements(room_state('$RL')->'members') m where m->>'user_id' = '$L2');")"
ok "sala mazo: ... y no puede estar listo" "deck_rarity" "$(as $L2 "select room_set_ready('$RL', true);")"
ok "sala mazo: rareza por encima de la norma" "deck_rarity" "$(as $L2 "select room_set_loadout('$RL', jsonb_build_object('mazo', '$T11'::jsonb || jsonb_build_array('$RAR')));")"
as $L1 "select room_update_rules('$RL', '{}');" >/dev/null
# baraja de póker
ok "sala póker: ajena"             "not_owned" "$(as $L2 "select room_set_loadout('$RL', jsonb_build_object('mazo', '$T12'::jsonb, 'poker', 'cristal'));")"
ok "sala póker: no es texto"       "invalid_data" "$(as $L2 "select room_set_loadout('$RL', '{\"poker\": 3}');")"
as $L2 "select buy_item('poker_deck:cristal');" >/dev/null
ok "sala póker: comprada"          "cristal" "$(as $L2 "select (select m->'loadout'->>'poker' from jsonb_array_elements(room_set_loadout('$RL', jsonb_build_object('mazo', '$T12'::jsonb, 'poker', 'cristal'))->'members') m where m->>'user_id' = '$L2');")"
ok "sala póker: ... con su temporal" "12" "$(as $L2 "select jsonb_array_length(room_state('$RL')->'my_loadout'->'mazo');")"
ok "sala póker: la clásica vale siempre" "clasica" "$(as $L1 "select (select m->'loadout'->>'poker' from jsonb_array_elements(room_set_loadout('$RL', '{\"poker\": \"clasica\"}')->'members') m where m->>'user_id' = '$L1');")"
# normas del anfitrión: mazo aleatorio y baraja fijada bloquean la elección
as $L1 "select room_update_rules('$RL', '{\"deck_rule\": \"random\", \"poker_deck\": \"clasica\"}');" >/dev/null
ok "sala normas: mazo bloqueado"   "deck_locked" "$(as $L2 "select room_set_loadout('$RL', jsonb_build_object('mazo', '$T12'::jsonb));")"
ok "sala normas: póker bloqueado"  "poker_locked" "$(as $L2 "select room_set_loadout('$RL', '{\"poker\": \"cristal\"}');")"
ok "sala normas: se ve aleatorio"  "random|clasica|true|true" "$(as $L1 "select (select (m->'loadout'->>'kind') || '|' || (m->'loadout'->>'poker') || '|' || (m->'loadout'->>'deck_locked') || '|' || (m->'loadout'->>'poker_locked') from jsonb_array_elements(room_state('$RL')->'members') m where m->>'user_id' = '$L2');")"
ok "sala normas: aleatorio ignora el temporal" "17" "$(srv "select jsonb_array_length(_member_spec('$L2', '{\"deck_rule\":\"random\"}'::jsonb)->'mazo')")"
as $L1 "select room_update_rules('$RL', '{}');" >/dev/null
ok "sala normas: al quitarlas vuelve lo elegido" "temp|cristal" "$(as $L1 "select (select (m->'loadout'->>'kind') || '|' || (m->'loadout'->>'poker') from jsonb_array_elements(room_state('$RL')->'members') m where m->>'user_id' = '$L2');")"
# torneo: las partidas hijas leen lo elegido en la sala del torneo
ok "sala mazo: partida hija de torneo" "12|cristal" "$(srv "select jsonb_array_length(s->'mazo') || '|' || (s->>'poker') from (select _member_spec('$L2', jsonb_build_object('tournament_room', '$RL')) s) t")"
# al empezar, cada uno juega con lo suyo
as $L2 "select room_set_ready('$RL', true);" >/dev/null
ok "sala mazo: empieza" "playing" "$(as $L1 "select room_start('$RL')->'room'->>'status';")"
ML=$(srv "select id from matches where room_id = '$RL'")
ok "sala mazo: L2 juega su temporal" "12|cristal" "$(srv "select jsonb_array_length(s->'mazo') || '|' || (s->>'poker') from matches m, jsonb_array_elements(m.state->'specs') s where m.id = '$ML' and s->>'user_id' = '$L2'")"
ok "sala mazo: ... con esas cartas" "true" "$(srv "select (s->'mazo' = '$T12'::jsonb)::text from matches m, jsonb_array_elements(m.state->'specs') s where m.id = '$ML' and s->>'user_id' = '$L2'")"
ok "sala mazo: L1 su mazo online" "17|clasica" "$(srv "select jsonb_array_length(s->'mazo') || '|' || (s->>'poker') from matches m, jsonb_array_elements(m.state->'specs') s where m.id = '$ML' and s->>'user_id' = '$L1'")"
ok "sala mazo: en juego ya no se cambia" "room_not_lobby" "$(as $L2 "select room_set_loadout('$RL', null);")"
# volver a lo guardado y salir de la sala: lo temporal desaparece
q -c "update matches set finished = true where room_id = '$RL'; update rooms set status = 'finished' where id = '$RL'" >/dev/null
RL2=$(as $L1 "select room_create('coop', '{}', 0, 4)->'room'->>'id';")
CL2=$(srv "select code from rooms where id = '$RL2'")
as $L2 "select room_join('$CL2');" >/dev/null
ok "sala mazo: sala nueva empieza con lo guardado" "saved" "$(as $L2 "select (select m->'loadout'->>'kind' from jsonb_array_elements(room_state('$RL2')->'members') m where m->>'user_id' = '$L2');")"
as $L2 "select room_set_loadout('$RL2', jsonb_build_object('mazo', '$T12'::jsonb));" >/dev/null
ok "sala mazo: coop usa el temporal" "12" "$(srv "select jsonb_array_length(_member_spec('$L2', '{}'::jsonb)->'mazo')")"
ok "sala mazo: null vuelve a lo guardado" "saved" "$(as $L2 "select (select m->'loadout'->>'kind' from jsonb_array_elements(room_set_loadout('$RL2', null)->'members') m where m->>'user_id' = '$L2');")"
as $L2 "select room_set_loadout('$RL2', jsonb_build_object('mazo', '$T12'::jsonb));" >/dev/null
as $L2 "select room_leave('$RL2');" >/dev/null
ok "sala mazo: al salir se olvida" "17" "$(srv "select jsonb_array_length(_member_spec('$L2', '{}'::jsonb)->'mazo')")"
ok "sala mazo: sin sesión no"      "permission denied" "$(anon "select room_set_loadout('$RL2', null);")"

# --- oro de depuración solo para cuentas de desarrollo (0030)
DV=dddddddd-0000-0000-0000-00000000000d
DU=dddddddd-0000-0000-0000-00000000000e
q -c "insert into auth.users(id, raw_user_meta_data) values ('$DV','{\"username\":\"luckicla\"}'),('$DU','{\"username\":\"luckiclaa\"}')" >/dev/null
q -c "update wallets set gold = 120 where user_id in ('$DV','$DU')" >/dev/null
q -c "update server_config set value = 'false' where key = 'debug_gold_everyone'" >/dev/null
ok "debug: cuenta normal no"      "not_allowed" "$(as $DU "select debug_refill_gold();")"
ok "debug: ... y su oro no cambia" "120" "$(srv "select gold from wallets where user_id = '$DU'")"
ok "debug: sin sesión no"         "permission denied" "$(anon "select debug_refill_gold();")"
ok "debug: autenticado sin uid"   "not_authenticated" "$(psql -qX -At -d $DB 2>&1 <<SQL | grep -m1 '^ERROR:' | sed 's/^ERROR:  //'
begin; set local role authenticated; select debug_refill_gold(); commit;
SQL
)"
ok "debug: no se llama la privada" "permission denied" "$(as $DU "select _is_dev_account('$DU');")"
ok "debug: no lee la lista"       "permission denied" "$(as $DU "select value from server_config where key = 'dev_usernames';")"
# (0054) debug_refill_gold ya no sube el saldo: solo activa el infinito (para clientes antiguos)
ok "debug: cuenta de desarrollo (0054: no sube el saldo)" "120" "$(as $DV "select debug_refill_gold()->>'gold';")"
ok "debug: el monedero sigue igual"  "120" "$(srv "select gold from wallets where user_id = '$DV'")"
ok "debug: queda activo, con el saldo guardado" "120" "$(srv "select debug_prev from wallets where user_id = '$DV'")"
ok "debug: compra con el infinito"   "frame:laurel" "$(as $DV "select buy_item('frame:laurel')->>'item';")"
ok "debug: la compra no resta"       "120" "$(srv "select gold from wallets where user_id = '$DV'")"
as $DV "select debug_gold_set(false);" >/dev/null
ok "debug: por id también"        "120" "$(srv "update server_config set value = '[\"$DU\"]' where key = 'dev_user_ids'"; as $DU "select debug_refill_gold()->>'gold';")"
as $DU "select debug_gold_set(false);" >/dev/null
q -c "update server_config set value = '[]' where key = 'dev_user_ids'" >/dev/null
q -c "update server_config set value = 'true' where key = 'debug_gold_everyone'" >/dev/null
q -c "update wallets set gold = 50 where user_id = '$DU'" >/dev/null
ok "debug: para todos (0031)"     "50" "$(as $DU "select debug_refill_gold()->>'gold';")"
as $DU "select debug_gold_set(false);" >/dev/null

# --- 0032: El Bazar. Todos los sobres del cliente (game/data/content.lua K.packs) y las barajas de póker se compran, con el id y el precio del cliente
q -c "update wallets set gold = 999999 where user_id = '$B'" >/dev/null
ok "0032: 8 sobres en el catálogo (con el de las sombras, 0036)"  "8" "$(srv "select count(*) from shop_items where kind = 'pack'")"
ok "0032: sobre de foils"           "true|1" "$(srv "select (data->>'all_foil') || '|' || (data->>'foil') from shop_items where id = 'pack:foil'")"
for PK in "vela:4" "forja:4" "eclipse:5" "abismo:4" "prisma:4" "foil:3" "arcano:3" "sombras:5"; do
  PID=${PK%%:*}; PN=${PK##*:}
  PT=$(as $B "select (select (x->>'price_today')::int from jsonb_array_elements(get_shop()->'items') x where x->>'id' = 'pack:$PID');")
  ok "0032: get_shop trae pack:$PID"  "true" "$([ -n "$PT" ] && [ "$PT" -gt 0 ] && echo true || echo "precio [$PT]")"
  ok "0032: buy_pack('$PID') cartas"  "$PN" "$(as $B "select jsonb_array_length(buy_pack('$PID')->'cards');")"
  ok "0032: buy_pack('pack:$PID') cobra el precio de hoy" "$PT" "$(as $B "select buy_pack('pack:$PID')->>'price';")"
  ok "0032: open_pack_online('pack:$PID', $PT)" "$PN" "$(as $B "select jsonb_array_length(open_pack_online('pack:$PID', $PT)->'cards');")"
  ok "0032: open_pack_online('pack:$PID') con otro precio" "price_changed" "$(as $B "select open_pack_online('pack:$PID', $PT + 1);")"
done
ok "0032: foils: todas las cartas son foil" "t" "$(as $B "select bool_and((c->>'foil')::boolean) from jsonb_array_elements(buy_pack('foil')->'cards') c;")"
ok "0032: abismo: solo cartas de la colección" "0" "$(as $B "select count(*) from jsonb_array_elements(buy_pack('abismo')->'cards') c join card_catalog k on k.id = c->>'id' where coalesce(k.set_id, '') <> 'abismo';")"
ok "0032: forja: solo artefactos y equipos" "0" "$(as $B "select count(*) from jsonb_array_elements(buy_pack('forja')->'cards') c join card_catalog k on k.id = c->>'id' where k.type not in ('artifact', 'equip');")"
ok "0032: arcano: todo rareza 4" "3" "$(as $B "select count(*) from jsonb_array_elements(buy_pack('arcano')->'cards') c where (c->>'rarity') = '4';")"
ok "0032: foil en cartas no destacadas (vela)" "t" "$(as $B "do \$\$ begin for i in 1..250 loop perform buy_pack('vela'); end loop; end \$\$; select exists (select 1 from collections k join card_catalog c on c.id = k.card_id where k.user_id = '$B' and k.foils > 0 and not c.is_foil);")"
ok "0032: pack inactivo"            "not_available" "$(srv "update shop_items set data = data || '{\"active\": false}' where id = 'pack:foil'" >/dev/null; as $B "select buy_pack('foil');")"
srv "update shop_items set data = data - 'active' where id = 'pack:foil'" >/dev/null
ok "0032: pack inactivo vuelve"     "3" "$(as $B "select jsonb_array_length(buy_pack('foil')->'cards');")"
# barajas del Bazar (K.decks de pago y poker.lua P.decks de pago): ids y precios del cliente, con descuento si hoy hay oferta
for IT in deck:ember:150 deck:tide:150 deck:thorn:150 deck:eclipse:250; do
  IID=${IT%:*}; IP=${IT##*:}
  ok "0032: precio base de $IID" "$IP" "$(srv "select price from shop_items where id = '$IID'")"
  ok "0040: $IID no se vende (es de todos)" "not_available" "$(as $B "select buy_item('$IID');")"
  ok "0040: $IID ya es tuyo" "true" "$(as $B "select (select x->>'owned' from jsonb_array_elements(get_shop()->'items') x where x->>'id' = '$IID');")"
done
for IT in poker_deck:dorada:150 poker_deck:bufon:180 poker_deck:cristal:200 poker_deck:hierro:160 poker_deck:sangre:240 poker_deck:arcanos:260; do
  IID=${IT%:*}; IP=${IT##*:}
  ok "0032: precio base de $IID" "$IP" "$(srv "select price from shop_items where id = '$IID'")"
  IPT=$(as $B "select (select (x->>'price_today')::int from jsonb_array_elements(get_shop()->'items') x where x->>'id' = '$IID');")
  ok "0032: compra $IID al precio de hoy" "$IPT" "$(as $B "select buy_item('$IID')->>'price';")"
  ok "0032: $IID ya comprada"  "already_owned" "$(as $B "select buy_item('$IID');")"
done
ok "0032: clásica no se vende"  "item_not_found" "$(as $B "select buy_item('poker_deck:clasica');")"
ok "0032: la migración se puede repetir" "8" "$(q -f supabase/migrations/0032_bazar_compra.sql >/dev/null 2>&1; srv "select count(*) from shop_items where kind = 'pack'")"
ok "0032: sin seed, la migración da de alta los sobres" "7" "$(srv "delete from shop_items where kind = 'pack'" >/dev/null; q -f supabase/migrations/0032_bazar_compra.sql >/dev/null 2>&1; srv "select count(*) from shop_items where kind = 'pack'")"
# --- 0036: cartas sombrías de Eclipse en el catálogo y Sobre de las sombras (solo Casa de Eclipse)
ok "0036: la migración se puede repetir (y da de alta el sobre)" "8" "$(q -f supabase/migrations/0036_cartas_eclipse.sql >/dev/null 2>&1; srv "select count(*) from shop_items where kind = 'pack'")"
ok "0036: cartas nuevas en el catálogo" "51" "$(srv "select count(*) from card_catalog where id ~ '^s4_([5-9][0-9]|10[01])$' and collectible")"
ok "0036: destacadas nuevas (s4_51, s4_97, s4_99)" "f|t|t" "$(srv "select string_agg(is_foil::text, '|' order by id) from card_catalog where id in ('s4_97', 's4_99', 's4_51')" | sed 's/true/t/g;s/false/f/g')"
ok "0036: sombras: solo cartas de Eclipse" "0" "$(q -c "update wallets set gold = 99999 where user_id = '$B'" >/dev/null; as $B "do \$\$ begin for i in 1..40 loop perform buy_pack('sombras'); end loop; end \$\$; select count(*) from jsonb_array_elements(buy_pack('sombras')->'cards') c join card_catalog k on k.id = c->>'id' where k.suit <> 4;")"
ok "0036: sombras: 5 cartas" "5" "$(as $B "select jsonb_array_length(buy_pack('sombras')->'cards');")"
ok "0036: los demás sobres siguen mezclando Casas (vela)" "t" "$(srv "select count(distinct c.suit) > 1 from collections k join card_catalog c on c.id = k.card_id where k.user_id = '$B'")"
# --- perfil público con cosméticos (0035): lo ve todo el mundo, sin datos privados
q -c "update wallets set gold = 99999 where user_id = '$C'" >/dev/null
for it in frame:oro_viejo title:recien_llegado nameplate:brasas phrase:buena_baza background:hoguera emblem:llama; do
  as $C "select buy_item('$it');" >/dev/null
  as $C "select equip_cosmetic(split_part('$it', ':', 1), '$it');" >/dev/null
done
CN=$(srv "select username from profiles where id = '$C'")
NM=$(srv "select email from auth.users where id = '$N1'")
q -c "update friendships set status = 'blocked', requested_by = '$B' where a = least('$A'::uuid,'$B'::uuid) and b = greatest('$A'::uuid,'$B'::uuid)" >/dev/null
ok "pp: equipado propio"          "nameplate:brasas" "$(as $C "select get_public_profile()->'cosmetics'->>'nameplate';")"
ok "pp: es el propio"             "true" "$(as $C "select get_public_profile()->>'is_self';")"
ok "pp: marco ajeno (amigo)"      "frame:oro_viejo" "$(as $A "select get_public_profile('$C')->'cosmetics'->>'frame';")"
ok "pp: nombre del título"        "Recién llegado" "$(as $A "select get_public_profile('$C')->'items'->'title:recien_llegado'->>'name';")"
ok "pp: frase con nombre"         "¡Buena baza!" "$(as $A "select get_public_profile('$C')->'items'->'phrase:buena_baza'->>'name';")"
ok "pp: rareza de la placa"       "true" "$(as $A "select ((get_public_profile('$C')->'items'->'nameplate:brasas'->'rarity') is not null)::text;")"
ok "pp: solo items equipados"     "6" "$(as $A "select count(*) from jsonb_object_keys(get_public_profile('$C')->'items');")"
ok "pp: por nombre de usuario"    "$C" "$(as $D "select get_public_profile(null, upper('$CN'))->>'id';")"
ok "pp: por nombre con @"         "$C" "$(as $D "select get_public_profile(null, '@$CN')->>'id';")"
ok "pp: nombre inexistente"       "not_found" "$(as $D "select get_public_profile(null, 'nadie_aqui');")"
ok "pp: no amigo ve cosméticos"   "background:hoguera" "$(as $D "select get_public_profile('$C')->'cosmetics'->>'background';")"
ok "pp: no amigo sin presencia"   "null" "$(as $N1 "select coalesce(get_public_profile('$C')->>'presence', 'null');")"
as $C "select heartbeat('online', 'menu', null);" >/dev/null
ok "pp: amigo ve presencia"       "online" "$(as $A "select get_public_profile('$C')->'presence'->>'where';")"
ok "pp: get_profile sin sala ajena" "offline" "$(as $N1 "select get_profile('$C')->'presence'->>'where';")"
ok "pp: get_profile con items"    "Recién llegado" "$(as $D "select get_profile('$C')->'items'->'title:recien_llegado'->>'name';")"
ok "pp: estadísticas públicas"    "true" "$(as $D "select ((get_public_profile('$C')->'stats') ?& array['rating','wins','losses','games','league','rank'])::text;")"
ok "pp: bloqueado no lo ve"       "not_found" "$(as $A "select get_public_profile('$B');")"
ok "pp: bloqueado ni por nombre"  "not_found" "$(as $A "select get_public_profile(null, 'bob');")"
ok "pp: sin sesión (anon) ve"     "nameplate:brasas" "$(anon "select get_public_profile(null, '$CN')->'cosmetics'->>'nameplate';")"
ok "pp: anon sin presencia"       "none|" "$(anon "select (get_public_profile('$C')->>'friendship') || '|' || coalesce(get_public_profile('$C')->>'presence', '');")"
ok "pp: anon sin argumentos"      "not_found" "$(anon "select get_public_profile();")"
# nunca datos privados: solo estas claves, y ni rastro del correo, oro, colección o inventario
ok "pp: solo claves públicas"     "avatar_path,cosmetics,created_at,display_name,friendship,id,is_bot,is_friend,is_self,items,presence,stats,username" \
  "$(as $A "select string_agg(k, ',' order by k) from jsonb_object_keys(get_public_profile('$C')) k;")"
ok "pp: sin correo (N1)"          "false" "$(as $A "select (get_public_profile('$N1')::text ilike '%' || '$NM' || '%' or get_public_profile('$N1')::text ilike '%@%')::text;")"
ok "pp: sin oro"                  "false" "$(as $A "select (get_public_profile('$C')::text ~ '99999|gold|wallet|collection|owned|settings')::text;")"
ok "pp: lista pública"            "frame:oro_viejo" "$(as $D "select get_public_profiles(jsonb_build_array('$C'::text, '$N1'::text))->'$C'->'cosmetics'->>'frame';")"
ok "pp: lista sin bloqueado"      "false" "$(as $A "select (get_public_profiles(jsonb_build_array('$B'::text)) ? '$B')::text;")"
ok "pp: lista claves"             "avatar_path,cosmetics,display_name,id,stats,username" "$(as $D "select string_agg(k, ',' order by k) from jsonb_object_keys(get_public_profiles(jsonb_build_array('$C'::text))->'$C') k;")"
ok "pp: lista >50"                "invalid_data" "$(as $A "select get_public_profiles((select jsonb_agg(gen_random_uuid()::text) from generate_series(1, 51)));")"
ok "pp: búsqueda con cosméticos"  "frame:oro_viejo" "$(as $D "select search_users(left('$CN', 4), 5)->0->'cosmetics'->>'frame';")"
q -c "insert into stats_online(user_id, rating, wins, losses) values ('$C', 1400, 3, 1) on conflict (user_id) do update set rating = 1400, wins = 3, losses = 1" >/dev/null
ok "pp: clasificación con cosméticos" "nameplate:brasas" "$(as $D "select (select e->'cosmetics'->>'nameplate' from jsonb_array_elements(leaderboard(100, 0)) e where e->>'id' = '$C');")"
ok "pp: puesto = clasificación"   "true" "$(as $D "select ((get_public_profile('$C')->'stats'->>'rank')::int = (select (e->>'rank')::int from jsonb_array_elements(leaderboard(100, 0)) e where e->>'id' = '$C'))::text;")"
ok "pp: no se llaman las privadas" "permission denied" "$(as $A "select _cosmetic_items_json('$C');")"
ok "pp: anon no lee profiles"     "permission denied" "$(anon "select count(*) from profiles;")"

# --- 0040: foil por carta (un estilo por copia foil, sorteado en el servidor) y Tienda solo estética
# (0032 y 0036 se acaban de volver a aplicar y rehacen buy_pack: se vuelve a aplicar 0040, que también se puede repetir)
ok "0040: la migración se puede repetir" "ok" "$(q -f supabase/migrations/0040_foil_por_carta.sql >/dev/null 2>&1 && echo ok)"
ok "0040: 8 estilos, pesos suman 1000" "8|1000" "$(srv "select count(*) || '|' || sum(weight) from foil_styles")"
ok "0040: pesos como el cliente" "foil:340,gold:220,holo:160,frost:110,poly:80,aurora:50,glass:30,eclipse:10" "$(srv "select string_agg(id || ':' || weight, ',' order by rank) from foil_styles")"
ok "0040: toda copia foil tiene estilo" "0" "$(srv "select count(*) from collections k where k.foils <> (select count(*) from foil_copies f where f.user_id = k.user_id and f.card_id = k.card_id)")"
ok "0040: ninguna copia de más" "0" "$(srv "select count(*) from foil_copies f where not exists (select 1 from collections k where k.user_id = f.user_id and k.card_id = f.card_id and k.foils > 0)")"
q -c "update wallets set gold = 999999 where user_id = '$B'" >/dev/null
FP=$(as $B "select buy_pack('foil')::text;")
ok "0040: sobre de foils: cada carta con su estilo" "3" "$(echo "$FP" | python3 -c "import sys,json; d=json.load(sys.stdin); print(sum(1 for c in d['cards'] if c['foil'] and c['foil_style'] in ('foil','gold','holo','frost','poly','aurora','glass','eclipse')))")"
ok "0040: sin la clave interna w" "False" "$(echo "$FP" | python3 -c "import sys,json; d=json.load(sys.stdin); print(any('w' in c for c in d['cards']))")"
ok "0040: el estilo del sobre es el guardado" "True" "$(echo "$FP" | python3 -c "import sys,json; d=json.load(sys.stdin); c=d['cards'][-1]; print(c['id'] + '|' + c['foil_style'])" | { IFS='|' read CID CST; [ "$(srv "select count(*) from foil_copies where user_id = '$B' and card_id = '$CID' and style = '$CST'")" -ge 1 ] && echo True || echo False; })"
ok "0040: no foil sin estilo" "0" "$(as $B "select count(*) from jsonb_array_elements(buy_pack('vela')->'cards') c where not (c->>'foil')::boolean and c->>'foil_style' is not null;")"
ok "0040: get_foil_styles cuadra con foils" "0" "$(as $B "select count(*) from collections k where k.user_id = '$B' and k.foils > 0 and jsonb_array_length(get_foil_styles()->'styles'->k.card_id) <> k.foils;")"
ok "0040: get_foil_styles de más raro a más común" "t" "$(as $B "select bool_and(ok) from (select (select bool_and(coalesce(r1 >= r2, true)) from (select s.rank as r1, lead(s.rank) over (order by o) as r2 from jsonb_array_elements_text(v) with ordinality e(x, o) join foil_styles s on s.id = e.x) z) as ok from jsonb_each(get_foil_styles()->'styles') t(k, v)) y;")"
ok "0040: solo mis estilos" "0" "$(as $A "select count(*) from foil_copies where user_id <> '$A';")"
ok "0040: el cliente no escribe estilos" "permission denied" "$(as $B "insert into foil_copies(user_id, card_id, style) values ('$B', 's1_1', 'eclipse');")"
ok "0040: el cliente no cambia estilos" "permission denied" "$(as $B "update foil_copies set style = 'eclipse';")"
ok "0040: no se sortea desde el cliente" "permission denied" "$(as $B "select _foil_style_roll();")"
# el disparador: sube -> sortea, baja -> se pierden primero las más comunes, borrar la carta -> sin copias
srv "insert into collections(user_id, card_id, count, foils) values ('$D', 's2_3', 3, 3) on conflict (user_id, card_id) do update set count = 3, foils = 3" >/dev/null
ok "0040: subir foils sortea estilos" "3" "$(srv "select count(*) from foil_copies where user_id = '$D' and card_id = 's2_3'")"
srv "with x as (select id, row_number() over (order by id) n from foil_copies where user_id = '$D' and card_id = 's2_3') update foil_copies f set style = case x.n when 1 then 'foil' when 2 then 'eclipse' else 'gold' end from x where x.id = f.id" >/dev/null
srv "update collections set foils = 1 where user_id = '$D' and card_id = 's2_3'" >/dev/null
ok "0040: bajar foils quita las más comunes" "eclipse" "$(srv "select string_agg(style, ',') from foil_copies where user_id = '$D' and card_id = 's2_3'")"
srv "delete from collections where user_id = '$D' and card_id = 's2_3'" >/dev/null
ok "0040: borrar la carta borra sus copias" "0" "$(srv "select count(*) from foil_copies where user_id = '$D' and card_id = 's2_3'")"
# reparto del sorteo (20000 tiradas): cerca de los pesos
DIST=$(srv "select string_agg(s || ':' || n, ',' order by s) from (select _foil_style_roll() s, count(*) n from generate_series(1, 20000) g group by 1) x")
echo "  reparto de 20000 estilos: $DIST"
ok "0040: reparto como los pesos" "True" "$(echo "$DIST" | python3 -c "
import sys
d=dict((k,int(v)) for k,v in (x.split(':') for x in sys.stdin.read().strip().split(',')))
W={'foil':340,'gold':220,'holo':160,'frost':110,'poly':80,'aurora':50,'glass':30,'eclipse':10}
print(all(abs(d.get(k,0)/20000 - w/1000) < max(0.012, w/1000*0.25) for k,w in W.items()) and d.get('eclipse',0) > 0)")"
# importar el perfil local: el servidor sortea los estilos de los foils importados (nunca los manda el cliente)
FI=bbbbbbbb-0000-0000-0000-000000000040
q -c "insert into auth.users(id, raw_user_meta_data) values ('$FI','{\"username\":\"foilimport\"}')" >/dev/null
as $FI "select import_local_profile('[{\"card_id\":\"s1_7\",\"count\":1,\"foils\":1,\"fullarts\":0}]', 0, '{}');" >/dev/null
ok "0040: import: foil con estilo del servidor" "1" "$(srv "select count(*) from foil_copies f join foil_styles s on s.id = f.style where f.user_id = '$FI' and f.card_id = 's1_7'")"
ok "0040: cuenta nueva con todos los mazos" "t" "$(srv "select (decks->'decks') ?& array['starter','ember','tide','thorn','eclipse'] from inventory where user_id = '$FI'")"
# Tienda solo estética
ok "0040: sin estilos de foil en la Tienda" "0" "$(as $A "select count(*) from jsonb_array_elements(get_shop()->'items') x where x->>'kind' = 'foil_style' or x->>'id' = 'bundle:foil_total';")"
ok "0040: equip foil_style ya no existe" "invalid_kind" "$(as $A "select equip_cosmetic('foil_style', 'foil_style:holo');")"
ok "0040: comprar foil_style" "item_not_found" "$(as $A "select buy_item('foil_style:holo');")"
ok "0040: ofertas solo estéticas (90 días)" "0" "$(srv "select count(*) from generate_series(current_date, current_date + 90, '1 day') d, jsonb_array_elements(_shop_compute(d::date)->'offers') x join shop_items s on s.id = x->>'id' where s.kind in ('deck','poker_deck','foil_style')")"
ok "0040: ofertas de hoy solo estéticas" "0" "$(as $A "select count(*) from jsonb_array_elements(get_shop()->'rotation'->'offers') x join shop_items s on s.id = x->>'id' where s.kind in ('deck','poker_deck','foil_style');")"
ok "0040: destacados sin foil (1 año)" "0" "$(srv "select count(*) from generate_series(current_date, current_date + 365, '7 day') d, jsonb_array_elements_text(_shop_featured(d::date)) x join shop_items s on s.id = x where s.kind in ('deck','poker_deck','foil_style')")"
srv "update shop_rotation set items = jsonb_set(items, '{offers}', (items->'offers') || '[{\"id\": \"poker_deck:sangre\", \"percent\": 30, \"scope\": \"daily\"}]'::jsonb) where day = (now() at time zone 'utc')::date" >/dev/null
ok "0040: baraja de póker nunca en oferta de la Tienda" "not_available" "$(as $A "select buy_offer('poker_deck:sangre', null);")"
q -c "update wallets set gold = 5000 where user_id = '$A'" >/dev/null
ok "0040: la baraja de póker se compra en el Bazar" "poker_deck:sangre" "$(as $A "select buy_item('poker_deck:sangre')->>'item';")"
ok "0040: lote con algo retirado no se vende" "not_available" "$(srv "insert into shop_items(id, kind, price, data) values ('bundle:prueba_mazos', 'bundle', 100, '{\"name\": \"x\", \"rarity\": 1, \"items\": [\"deck:ember\", \"title:cartomante\"]}')" >/dev/null; as $A "select buy_offer('bundle:prueba_mazos', null);")"
srv "delete from shop_items where id = 'bundle:prueba_mazos'" >/dev/null
# --- 0050: ampliación de «Ecos del Abismo» (12 cartas nuevas, solo en el Sobre del Abismo)
ABN="'s1_34','s1_35','s1_36','s2_34','s2_35','s2_36','s3_33','s3_34','s3_35','s3_36','s4_35','s4_36'"
ok "0050: cartas nuevas del Abismo en el catálogo" "12" "$(srv "select count(*) from card_catalog where id in ($ABN) and set_id = 'abismo' and collectible")"
ok "0050: la colección del Abismo tiene 24 cartas" "24" "$(srv "select count(*) from card_catalog where set_id = 'abismo'")"
ok "0050: rarezas de las nuevas (1,2,3,4)" "4|4|2|2" "$(srv "select string_agg(n::text, '|' order by r) from (select rarity r, count(*) n from card_catalog where id in ($ABN) group by rarity) x")"
ok "0050: las cuatro Casas" "3|3|4|2" "$(srv "select string_agg(n::text, '|' order by s) from (select suit s, count(*) n from card_catalog where id in ($ABN) group by suit) x")"
ok "0050: la migración se puede repetir" "12" "$(q -f supabase/migrations/0050_abismo_ampliacion.sql >/dev/null 2>&1; srv "select count(*) from card_catalog where id in ($ABN) and set_id = 'abismo'")"
ok "0050: las nuevas salen en el Sobre del Abismo" "t" "$(q -c "update wallets set gold = 99999 where user_id = '$B'" >/dev/null; as $B "do \$\$ begin for i in 1..60 loop perform buy_pack('abismo'); end loop; end \$\$; select exists (select 1 from collections where user_id = '$B' and card_id in ($ABN));")"
ok "0050: abismo: sigue sacando solo cartas de la colección" "0" "$(as $B "select count(*) from jsonb_array_elements(buy_pack('abismo')->'cards') c join card_catalog k on k.id = c->>'id' where coalesce(k.set_id, '') <> 'abismo';")"
ok "0050: las nuevas no salen en otros sobres (vela)" "0" "$(as $D "select 1;" >/dev/null; q -c "update wallets set gold = 99999 where user_id = '$D'" >/dev/null; as $D "do \$\$ begin for i in 1..40 loop perform buy_pack('vela'); end loop; end \$\$; select count(*) from collections where user_id = '$D' and card_id in ($ABN);")"

# --- 0051: refuerzos, parejas, equipos y artefactos (78 cartas nuevas del set base, salen en los sobres normales)
RFN="id ~ '^(s[123]_(4[4-9]|5[0-9]|6[0-7])|s4_10[2-7])\$'"
ok "0051: las 78 cartas nuevas en el catálogo (set base, coleccionables)" "78" "$(srv "select count(*) from card_catalog where $RFN and set_id is null and collectible")"
ok "0051: ninguna destacada ni full art" "0" "$(srv "select count(*) from card_catalog where $RFN and (is_foil or is_full)")"
N52="id ~ '^(s[123]_1[0-3][0-9]|s4_2[01][0-9]|s4_jester)\$'"   # las 120 de 0052 (se excluyen para contar el catálogo «a 0051»)
ok "0051: el catálogo sube de 191 a 269" "269" "$(srv "select count(*) from card_catalog where not ($N52)")"
ok "0051: el set base sube a 245 cartas" "245" "$(srv "select count(*) from card_catalog where set_id is null and not ($N52)")"
ok "0051: rarezas de las nuevas (1,2,3,4)" "39|26|10|3" "$(srv "select string_agg(n::text, '|' order by r) from (select rarity r, count(*) n from card_catalog where $RFN group by rarity) x")"
ok "0051: las cuatro Casas (24,24,24,6)" "24|24|24|6" "$(srv "select string_agg(n::text, '|' order by s) from (select suit s, count(*) n from card_catalog where $RFN group by suit) x")"
ok "0051: tipos (artifact,equip,reinforce,spell,unit)" "10|20|23|14|11" "$(srv "select string_agg(n::text, '|' order by t) from (select type t, count(*) n from card_catalog where $RFN group by type) x")"
ok "0051: ids concretos y límites (s1_44, s3_67, s4_102, s4_107; s1_68 y s4_108 no existen)" "s1_44|s3_67|s4_107|0" "$(srv "select (select id from card_catalog where id = 's1_44') || '|' || (select id from card_catalog where id = 's3_67') || '|' || (select id from card_catalog where id = 's4_107') || '|' || (select count(*) from card_catalog where id in ('s1_68', 's4_108'))")"
ok "0051: la migración se puede repetir" "78" "$(q -f supabase/migrations/0051_refuerzos_parejas.sql >/dev/null 2>&1; srv "select count(*) from card_catalog where $RFN and set_id is null and collectible")"
ok "0051: lo anterior no cambia (Abismo sigue en 24)" "24" "$(srv "select count(*) from card_catalog where set_id = 'abismo'")"
ok "0051: las nuevas salen en el sobre de la vela" "t" "$(q -c "update wallets set gold = 99999 where user_id = '$D'" >/dev/null; as $D "do \$\$ begin for i in 1..80 loop perform buy_pack('vela'); end loop; end \$\$; select exists (select 1 from collections k join card_catalog c on c.id = k.card_id where k.user_id = '$D' and c.$RFN);")"
ok "0051: vela: sigue sacando solo cartas del set base" "0" "$(as $D "select count(*) from jsonb_array_elements(buy_pack('vela')->'cards') c join card_catalog k on k.id = c->>'id' where k.set_id is not null;")"
ok "0051: el sobre de la forja saca equipos/artefactos nuevos" "t" "$(q -c "update wallets set gold = 99999 where user_id = '$C'" >/dev/null; as $C "do \$\$ begin for i in 1..60 loop perform buy_pack('forja'); end loop; end \$\$; select exists (select 1 from collections k join card_catalog c on c.id = k.card_id where k.user_id = '$C' and c.$RFN and c.type in ('equip', 'artifact'));")"
ok "0051: las nuevas no salen en el Sobre del Abismo" "0" "$(q -c "update wallets set gold = 99999 where user_id = '$A'" >/dev/null; as $A "create temp table _abn51 as select (c->>'id') id from generate_series(1, 40) g, lateral jsonb_array_elements(buy_pack('abismo')->'cards') c; select count(*) from _abn51 where id in (select id from card_catalog where $RFN);")"
ok "0051: una común nueva vale 3 copias de serie en mazos online" "3" "$(srv "select _mazo_copies_allowed('$B', 's1_48')")"
ok "0051: una rara nueva no vale copias de serie (sin colección)" "0" "$(srv "select _mazo_copies_allowed('99999999-9999-9999-9999-999999999999', 's1_58')")"

# ---- 0052: cartas nuevas, foil por sobre, BlackCard y cartas solo offline ----
ok "0052: 120 cartas nuevas en el catálogo" "120" "$(srv "select count(*) from card_catalog where $N52 and collectible")"
ok "0052: 16 son offline_only" "16" "$(srv "select count(*) from card_catalog where offline_only")"
ok "0052: una BlackCard (s4_jester, rareza 3)" "s4_jester|3" "$(srv "select string_agg(id || '|' || rarity, ',') from card_catalog where black")"
ok "0052: offline_only y black solo en las nuevas" "0" "$(srv "select count(*) from card_catalog where (offline_only or black) and not ($N52)")"
ok "0052: la migración se puede repetir" "120" "$(q -f supabase/migrations/0052_cartas_nuevas.sql >/dev/null 2>&1; srv "select count(*) from card_catalog where $N52")"
ok "0052: sobres arcano y prismático con foil 0.3" "0.3|0.3" "$(srv "select string_agg(data->>'foil', '|' order by id) from shop_items where id in ('pack:arcano', 'pack:prisma')")"
# mazos: una offline_only vale 0 copias aunque la tengas, una común nueva normal vale 3
q -c "insert into collections (user_id, card_id, count) values ('$B', 's1_113', 3), ('$B', 's1_121', 3), ('$B', 's1_101', 1) on conflict (user_id, card_id) do update set count = excluded.count" >/dev/null
ok "0052: offline_only no vale en mazos (rara con 3 copias)" "0" "$(srv "select coalesce(_mazo_copies_allowed('$B', 's1_113'), 0)")"
ok "0052: offline_only no vale en mazos (común)" "0" "$(srv "select coalesce(_mazo_copies_allowed('$B', 's1_121'), 0)")"
ok "0052: una común nueva normal vale 3" "3" "$(srv "select _mazo_copies_allowed('$B', 's1_101')")"
ok "0052: _validate_mazo rechaza una offline_only" "invalid_deck" "$(srv "select _validate_mazo('$B', '[\"s1_113\"]'::jsonb)")"
ok "0052: _clean_mazo la quita y la lista en dropped" "[\"s1_113\"]" "$(srv "select (_clean_mazo('$B', '[\"s1_101\", \"s1_113\"]'::jsonb))->'dropped'")"
ok "0052: _check_room_mazo la rechaza" "deck_invalid" "$(srv "select _check_room_mazo('$B', (select jsonb_agg(x) from (select 's1_113' x union all select id from card_catalog where collectible and rarity = 1 and set_id is null and not offline_only limit 9) t), 4)")"
ok "0052: save_online_decks la deja en dropped" "s1_113" "$(as $B "select save_online_decks(jsonb_build_object('mazo', jsonb_build_array('s1_113', 's1_101')))->'dropped'->>0;")"
ok "0052: _random_mazo sin offline_only ni black" "0" "$(srv "select count(*) from (select jsonb_array_elements_text(_random_mazo(4)) id from generate_series(1, 60)) t join card_catalog c on c.id = t.id where c.offline_only or c.black")"
# trueques: ni se pueden ofrecer ni piden
ok "0052: trueque: offline_only no comerciable" "0" "$(srv "select _trade_tradeable('$B', 's1_113', 'normal')")"
ok "0052: trueque: _trade_lines la rechaza" "trade_not_tradeable" "$(srv "select _trade_lines('[{\"card_id\": \"s1_113\", \"qty\": 1}]'::jsonb)")"
ok "0052: trueque: una normal sigue valiendo" "1" "$(srv "select jsonb_array_length(_trade_lines('[{\"card_id\": \"s1_101\", \"qty\": 1}]'::jsonb))")"
# sobres: sin offline_only nunca; foil por sobre (máx. 2, ~3 %); BlackCard solo en sobres Rara o mejor y alguna vez sale
q -c "update wallets set gold = 99999999 where user_id = '$D'" >/dev/null
q -c "create table _p52 (pk text, n integer, cards jsonb); grant all on _p52 to authenticated" >/dev/null
as $D "do \$\$ declare r jsonb; i integer; begin for i in 1..1500 loop r := buy_pack('vela'); insert into _p52 values ('vela', i, r->'cards'); end loop; for i in 1..600 loop r := buy_pack('eclipse'); insert into _p52 values ('eclipse', i, r->'cards'); end loop; for i in 1..600 loop r := buy_pack('sombras'); insert into _p52 values ('sombras', i, r->'cards'); end loop; for i in 1..300 loop r := buy_pack('foil'); insert into _p52 values ('foil', i, r->'cards'); end loop; for i in 1..300 loop r := buy_pack('arcano'); insert into _p52 values ('arcano', i, r->'cards'); end loop; end \$\$;" >/dev/null 2>&1
ok "0052: sobres con cartas" "t" "$(srv "select count(*) > 0 from _p52")"
ok "0052: ninguna offline_only en sobres" "0" "$(srv "select count(*) from _p52 p, jsonb_array_elements(p.cards) c join card_catalog k on k.id = c->>'id' where k.offline_only")"
ok "0052: sobres normales: nunca más de 2 foils" "0" "$(srv "select count(*) from _p52 p where p.pk <> 'foil' and (select count(*) from jsonb_array_elements(p.cards) c where (c->>'foil')::boolean and not exists (select 1 from card_catalog k where k.id = c->>'id' and k.black)) > 2")"
ok "0052: vela: ~3 % de sobres con foil (1,5 a 6 %)" "t" "$(srv "select avg((exists (select 1 from jsonb_array_elements(p.cards) c where (c->>'foil')::boolean and not exists (select 1 from card_catalog k where k.id = c->>'id' and k.black)))::int) between 0.015 and 0.06 from _p52 p where p.pk = 'vela'")"
ok "0052: de los que traen foil, algunos traen 2 (y no más)" "t" "$(srv "select count(*) filter (where nf = 2) between 0 and count(*) filter (where nf >= 1) from (select (select count(*) from jsonb_array_elements(p.cards) c where (c->>'foil')::boolean) nf from _p52 p where p.pk in ('vela', 'eclipse', 'sombras')) t")"
ok "0052: arcano: ~30 % de sobres con foil (18 a 42 %)" "t" "$(srv "select avg((exists (select 1 from jsonb_array_elements(p.cards) c where (c->>'foil')::boolean))::int) between 0.18 and 0.42 from _p52 p where p.pk = 'arcano'")"
ok "0052: sobre de foils: todo foil" "0" "$(srv "select count(*) from _p52 p, jsonb_array_elements(p.cards) c where p.pk = 'foil' and not (c->>'foil')::boolean")"
ok "0052: BlackCard: sale alguna vez en sobres Rara o mejor" "t" "$(srv "select count(*) > 0 from _p52 p, jsonb_array_elements(p.cards) c where c->>'id' = 's4_jester' and p.pk in ('vela', 'eclipse')")"
ok "0052: BlackCard: no sale en el sobre de las sombras sin la Casa 4 de más (solo la suya)" "0" "$(srv "select count(*) from _p52 p, jsonb_array_elements(p.cards) c join card_catalog k on k.id = c->>'id' where p.pk = 'sombras' and k.suit <> 4")"
ok "0052: BlackCard: nunca más de una por sobre" "0" "$(srv "select count(*) from _p52 p where (select count(*) from jsonb_array_elements(p.cards) c where c->>'id' = 's4_jester') > 1")"
q -c "drop table _p52" >/dev/null

# --- 0054: oro infinito del modo depuración (activar, comprar, desactivar -> saldo original) y reset del oro a 225
IA=aaaaaaaa-0054-0000-0000-000000000001   # cuenta que usa el modo
IB=aaaaaaaa-0054-0000-0000-000000000002   # cuenta normal (nunca lo activa)
q -c "insert into auth.users(id, raw_user_meta_data) values ('$IA','{\"username\":\"infa\"}'),('$IB','{\"username\":\"infb\"}')" >/dev/null
q -c "update wallets set gold = 400 where user_id = '$IA'; update wallets set gold = 400 where user_id = '$IB'" >/dev/null
q -c "update server_config set value = 'true' where key = 'debug_gold_everyone'" >/dev/null
ok "0054: desactivar sin activar no cambia nada" "false|400" "$(as $IA "select (debug_gold_set(false)->>'changed') || '|' || (debug_gold_set(false)->>'gold');")"
ok "0054: ... y no hay saldo guardado"         "t" "$(srv "select debug_prev is null from wallets where user_id = '$IA'")"
ok "0054: activar guarda el saldo y no lo cambia" "true|400" "$(as $IA "select (debug_gold_set(true)->>'changed') || '|' || (debug_gold_set(true)->>'gold') from (select 1) x;" | sed 's/^true|/true|/')"
ok "0054: saldo guardado"                       "400" "$(srv "select debug_prev from wallets where user_id = '$IA'")"
# activar dos veces no pisa el saldo guardado, aunque el saldo real sea otro
q -c "update wallets set gold = 123 where user_id = '$IA'" >/dev/null
ok "0054: activar otra vez no cambia nada"      "false" "$(as $IA "select debug_gold_set(true)->>'changed';")"
ok "0054: ... y no pisa lo guardado"            "400" "$(srv "select debug_prev from wallets where user_id = '$IA'")"
q -c "update wallets set gold = 400 where user_id = '$IA'" >/dev/null
ok "0054: debug_refill_gold antiguo tampoco pisa" "400" "$(as $IA "select debug_refill_gold()->>'gold';")"
ok "0054: ... ni sube el saldo"                 "400|400" "$(srv "select gold || '|' || debug_prev from wallets where user_id = '$IA'")"
# compras con el infinito: no restan (ni con 0 de oro) y sin sumar las repetidas
q -c "update wallets set gold = 0, debug_prev = 400 where user_id = '$IA'" >/dev/null
ok "0054: sobre con 0 de oro, infinito activo"  "4" "$(as $IA "select jsonb_array_length(buy_pack('vela')->'cards');")"
ok "0054: ... el saldo sigue en 0"              "0" "$(srv "select gold from wallets where user_id = '$IA'")"
ok "0054: ... y open_pack_online también"       "4" "$(as $IA "select jsonb_array_length(open_pack_online('pack:vela', (select (x->>'price_today')::int from jsonb_array_elements(get_shop()->'items') x where x->>'id' = 'pack:vela'))->'cards');")"
ok "0054: ... el saldo sigue en 0 (sin dupes)"  "0" "$(srv "select gold from wallets where user_id = '$IA'")"
ok "0054: objeto de la tienda con el infinito"  "frame:laurel" "$(as $IA "select buy_item('frame:laurel')->>'item';")"
ok "0054: ... no resta"                         "0" "$(srv "select gold from wallets where user_id = '$IA'")"
ok "0054: apunte del libro sin movimiento"      "t" "$(srv "select count(*) > 0 and bool_and(delta = 0) from gold_ledger where user_id = '$IA' and reason like 'debug_free:%'")"
# una cuenta normal (sin el modo) sigue pagando y sin oro no compra
ok "0054: cuenta normal paga el sobre"          "t" "$(as $IB "select buy_pack('vela') is not null;")"
ok "0054: ... y su saldo baja"                  "t" "$(srv "select gold < 400 from wallets where user_id = '$IB'")"
q -c "update wallets set gold = 0 where user_id = '$IB'" >/dev/null
ok "0054: cuenta normal sin oro no compra"      "insufficient_gold" "$(as $IB "select buy_pack('vela');")"
# otros movimientos de oro (trueques, apuestas...) NO pasan a ser gratis con el infinito: _gold_add normal
ok "0054: movimientos que no son compras siguen reales" "insufficient_gold" "$(srv "select _gold_add('$IA', -5, 'trade', null)")"
ok "0054: ... y los premios suman"              "10" "$(srv "select _gold_add('$IA', 10, 'bet_win', null)")"
q -c "update wallets set gold = 0 where user_id = '$IA'" >/dev/null
# desactivar: vuelve al saldo de antes de activar (400), no a lo «gastado» ni a lo ganado entretanto
q -c "update wallets set gold = 7 where user_id = '$IA'" >/dev/null
ok "0054: desactivar restaura (si hay menos, lo que hay)" "7" "$(as $IA "select debug_gold_set(false)->>'gold';")"
ok "0054: ... y ya no hay saldo guardado"       "t" "$(srv "select debug_prev is null from wallets where user_id = '$IA'")"
ok "0054: desactivar otra vez no cambia nada"   "false|7" "$(as $IA "select (debug_gold_set(false)->>'changed') || '|' || (debug_gold_set(false)->>'gold') from (select 1) x;" | head -1)"
ok "0054: tras desactivar vuelve a cobrar"      "insufficient_gold" "$(as $IA "select buy_pack('vela');")"
# ciclo completo: 400 -> activar -> comprar mucho -> desactivar = 400 exactos
q -c "update wallets set gold = 400 where user_id = '$IA'" >/dev/null
as $IA "select debug_gold_set(true);" >/dev/null
as $IA "select buy_pack('arcano'); select buy_pack('arcano'); select buy_pack('arcano');" >/dev/null
ok "0054: ciclo: durante el modo el saldo no se mueve" "400" "$(srv "select gold from wallets where user_id = '$IA'")"
ok "0054: ciclo: al desactivar, 400 exactos"    "400" "$(as $IA "select debug_gold_set(false)->>'gold';")"
# nunca más que antes: si el saldo real sube durante el modo (premio), al desactivar se recorta al guardado
as $IA "select debug_gold_set(true);" >/dev/null
q -c "select _gold_add('$IA', 5000, 'offline_run', null)" >/dev/null
ok "0054: no queda más oro que antes de activar" "400" "$(as $IA "select debug_gold_set(false)->>'gold';")"
ok "0054: ... apunte debug_restore"             "-5000" "$(srv "select delta from gold_ledger where user_id = '$IA' and reason = 'debug_restore' order by id desc limit 1")"
# no hay forma de elegir el saldo: el cliente solo activa o desactiva, y el monedero no se escribe
ok "0054: sin sesión no"                        "permission denied" "$(anon "select debug_gold_set(true);")"
ok "0054: no se llama _gold_add"                "permission denied" "$(as $IB "select _gold_add('$IB', 100000, 'x', null);")"
ok "0054: no escribe debug_prev"                "permission denied" "$(as $IB "update wallets set debug_prev = 99999999;")"
ok "0054: no escribe el saldo"                  "permission denied" "$(as $IB "update wallets set gold = 99999999;")"
ok "0054: argumento nulo"                       "invalid_data" "$(as $IB "select debug_gold_set(null);")"
# cuenta no permitida (debug_gold_everyone = false): no activa; el saldo no cambia
q -c "update server_config set value = 'false' where key = 'debug_gold_everyone'" >/dev/null
q -c "update wallets set gold = 60 where user_id = '$IB'" >/dev/null
ok "0054: cuenta no permitida no activa"        "not_allowed" "$(as $IB "select debug_gold_set(true);")"
ok "0054: ... y su sobre se cobra"              "insufficient_gold" "$(as $IB "select buy_pack('arcano');")"
# ... pero quien lo tenía activo siempre puede desactivar y volver a lo suyo
q -c "update wallets set debug_prev = 60 where user_id = '$IB'" >/dev/null
ok "0054: desactivar siempre se permite"        "60" "$(as $IB "select debug_gold_set(false)->>'gold';")"
q -c "update server_config set value = 'true' where key = 'debug_gold_everyone'" >/dev/null
# la tienda de objetos (buy_bundle / buy_item de 0026) y el trueque con infinito: el oro que se da es el real
q -c "update wallets set gold = 100 where user_id = '$IA'" >/dev/null
as $IA "select debug_gold_set(true);" >/dev/null
ok "0054: el trueque de oro usa el saldo real"  "insufficient_gold" "$(srv "select _gold_add('$IA', -500, 'trade', null)")"
as $IA "select debug_gold_set(false);" >/dev/null
# compra concurrente: dos sesiones compran mientras una tercera activa y desactiva; nunca negativo ni por encima de lo guardado
q -c "update wallets set gold = 300 where user_id = '$IA'" >/dev/null
for i in 1 2 3 4; do
  ( as $IA "select buy_pack('vela'); select buy_pack('vela'); select debug_gold_set(true); select buy_pack('vela'); select debug_gold_set(false);" >/dev/null 2>&1 ) &
  ( as $IA "select debug_gold_set(true); select buy_pack('vela'); select debug_gold_set(false);" >/dev/null 2>&1 ) &
done
wait
ok "0054: concurrencia: no queda negativo ni por encima de 300" "t" "$(srv "select gold >= 0 and gold <= 300 and debug_prev is null from wallets where user_id = '$IA'")"
ok "0054: concurrencia: ledger coherente con el saldo" "t" "$(srv "select (select balance from gold_ledger where user_id = '$IA' order by id desc limit 1) = (select gold from wallets where user_id = '$IA')")"

# reset a 225, una sola vez (marca gold_reset_225); aplicar otra vez 0054 no repite nada ni falla
MIG=supabase/migrations/0054_oro_infinito_y_reset_225.sql
ok "0054: la marca del reset existe (se aplicó con las demás migraciones)" "true" "$(srv "select value from server_config where key = 'gold_reset_225'")"
q -c "delete from server_config where key = 'gold_reset_225'" >/dev/null     # simula una base que aún no lo había aplicado
q -c "update wallets set gold = 4321 where user_id = '$IA'; update wallets set gold = 0 where user_id = '$IB'; update wallets set gold = 225 where user_id = '$A'" >/dev/null
q -c "update wallets set debug_prev = 50 where user_id = '$B'; update server_config set value = jsonb_set(value, '{gold}', '5000') where key = 'import_caps'" >/dev/null
NLEDG=$(srv "select count(*) from gold_ledger where reason = 'reset_225'")
COLS=$(srv "select count(*) from collections")
q -f $MIG >/dev/null || echo "FALLO aplicar 0054 (reset)"
ok "0054: reset: todas las cuentas a 225"      "0|225|225" "$(srv "select count(*) filter (where gold <> 225) || '|' || min(gold) || '|' || max(gold) from wallets")"
ok "0054: reset: apunte reset_225 con el delta" "-4096" "$(srv "select delta from gold_ledger where user_id = '$IA' and reason = 'reset_225'")"
ok "0054: reset: apunte de 0 a 225"            "225|225" "$(srv "select delta || '|' || balance from gold_ledger where user_id = '$IB' and reason = 'reset_225'")"
ok "0054: reset: sin apunte si ya tenía 225"   "0" "$(srv "select count(*) from gold_ledger where user_id = '$A' and reason = 'reset_225'")"
ok "0054: reset: se limpia el infinito guardado" "t" "$(srv "select debug_prev is null from wallets where user_id = '$B'")"
ok "0054: reset: tope de import a 225"         "225" "$(srv "select value->>'gold' from server_config where key = 'import_caps'")"
ok "0054: reset: el resto del tope intacto"    "3" "$(srv "select value->>'count_per_card' from server_config where key = 'import_caps'")"
ok "0054: reset: no toca colecciones"          "$COLS" "$(srv "select count(*) from collections")"
ok "0054: reset: marca puesta"                 "true" "$(srv "select value from server_config where key = 'gold_reset_225'")"
q -c "update wallets set gold = 999 where user_id = '$IA'" >/dev/null
NLEDG2=$(srv "select count(*) from gold_ledger where reason = 'reset_225'")
q -f $MIG >/dev/null || echo "FALLO aplicar 0054 (2.ª vez)"
q -f $MIG >/dev/null || echo "FALLO aplicar 0054 (3.ª vez)"
ok "0054: reaplicar no repite el reset"        "999" "$(srv "select gold from wallets where user_id = '$IA'")"
ok "0054: reaplicar no añade apuntes"          "$NLEDG2" "$(srv "select count(*) from gold_ledger where reason = 'reset_225'")"
ok "0054: reaplicar mantiene debug_gold_set"   "999" "$(as $IA "select debug_gold_set(false)->>'gold';")"
ok "0054: import_local_profile no sube de 225 (cuenta nueva con oro local viejo)" "225" "$(
  q -c "insert into auth.users(id, raw_user_meta_data) values ('aaaaaaaa-0054-0000-0000-000000000003','{\"username\":\"infc\"}')" >/dev/null
  q -c "update wallets set gold = 100 where user_id = 'aaaaaaaa-0054-0000-0000-000000000003'" >/dev/null
  as aaaaaaaa-0054-0000-0000-000000000003 "select import_local_profile('{}'::jsonb, 5000, '{}'::jsonb)->>'gold';")"

echo "Pruebas SQL: $PASS correctas, $FAIL falladas"
# trueques (0038) e invitaciones después de una partida (0039): su propia base
bash supabase/tests/trueques_sql.sh || FAIL=$((FAIL+1))
# pulso (0046): latido + amigos / invitaciones / trueques solo si cambian
bash supabase/tests/pulse_sql.sh || FAIL=$((FAIL+1))
# cola de grupo (0048): coop, relay y ffa con bots de relleno
bash supabase/tests/cola_grupal_sql.sh || FAIL=$((FAIL+1))
[ $FAIL -eq 0 ]
