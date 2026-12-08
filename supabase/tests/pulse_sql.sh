#!/bin/bash
# Prueba SQL del pulso (migración 0046): pulse() hace el latido y devuelve amigos, invitaciones y trueques SOLO cuando
# cambian (firma), y presence_ttl_s pasa a 75 s. Base `vtest_pulso`.
# Uso: PGHOST=... PGPORT=... PGUSER=postgres supabase/tests/pulse_sql.sh   (también lo lanza run_sql_tests.sh al final)
set -u
cd "$(dirname "$0")/../.."
DB=${DB_PULSE:-vtest_pulso}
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
q -c "insert into auth.users(id, raw_user_meta_data) values ('$A','{\"username\":\"alice\"}'),('$B','{\"username\":\"bob\"}'),('$C','{\"username\":\"carol\"}')" >/dev/null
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
j() { echo "$1" | python3 -c "import sys,json; d=json.loads(sys.stdin.read()); print(eval(sys.argv[1]))" "$2"; }

ok "presence_ttl_s a 75"        "75" "$(srv "select value from server_config where key = 'presence_ttl_s'")"
ok "pulse_s 30"                 "30" "$(srv "select value from server_config where key = 'pulse_s'")"
ok "migración idempotente"      "75" "$(q -f supabase/migrations/0046_pulso.sql >/dev/null && srv "select value from server_config where key = 'presence_ttl_s'")"
ok "un ttl propio se respeta"   "60" "$(srv "update server_config set value = '60' where key = 'presence_ttl_s'" >/dev/null; q -f supabase/migrations/0046_pulso.sql >/dev/null; srv "select value from server_config where key = 'presence_ttl_s'")"
srv "update server_config set value = '75' where key = 'presence_ttl_s'" >/dev/null
ok "sin sesión"                 "not_authenticated" "$(psql -qX -At -d $DB 2>&1 <<SQL | grep -m1 '^ERROR:' | sed 's/^ERROR:  //'
begin; set local role authenticated; select pulse('online'); commit;
SQL
)"
ok "solo authenticated"         "permission denied" "$(psql -qX -At -d $DB 2>&1 <<SQL | grep -m1 '^ERROR:' | sed 's/^ERROR:  //'
begin; set local role anon; select pulse('online'); commit;
SQL
)"
ok "firma solo del servidor"    "permission denied" "$(as $A "select public._pulse_sig('[]', null);")"

# latido: como heartbeat (presencia y contadores); sin firmas no manda listas
P=$(as $A "select pulse('online', 'En el menú online');")
ok "pulse = latido"             "online|En el menú online" "$(srv "select \"where\" || '|' || detail from presence where user_id = '$A'")"
ok "contadores y intervalo"     "0 0 30" "$(j "$P" "d['invites'], d['trades'], d['interval']" | tr -d '(),')"
ok "sin firmas no hay listas"   "False False False" "$(j "$P" "'friends' in d, 'invite_list' in d, 'trade_list' in d" | tr -d '(),')"
ok "where inválido"             "invalid_where" "$(as $A "select pulse('nada');")"

# amigos: lista la primera vez, luego solo la firma; cambia con una solicitud o con la presencia (no con su hora)
as $A "select friend_request('$B');" >/dev/null; as $B "select friend_respond('$A', true);" >/dev/null
P=$(as $A "select pulse('online', null, null, '', '', '');")
FS=$(j "$P" "d['friends_sig']"); IS=$(j "$P" "d['invites_sig']"); TS=$(j "$P" "d['trades_sig']")
ok "primera vez: amigos"        "bob" "$(j "$P" "d['friends'][0]['username']")"
ok "primera vez: invitaciones"  "[]" "$(j "$P" "d['invite_list']")"
ok "primera vez: trueques"      "[]" "$(j "$P" "d['trade_list']")"
P=$(as $A "select pulse('online', null, null, '$FS', '$IS', '$TS');")
ok "sin cambios: sin listas"    "False False False" "$(j "$P" "'friends' in d, 'invite_list' in d, 'trade_list' in d" | tr -d '(),')"
ok "misma firma"                "$FS" "$(j "$P" "d['friends_sig']")"
as $B "select heartbeat('online');" >/dev/null
P=$(as $A "select pulse('online', null, null, '$FS', '$IS', '$TS');")
ok "bob se conecta: amigos"     "online" "$(j "$P" "d['friends'][0]['presence']['where']")"
FS=$(j "$P" "d['friends_sig']")
srv "update presence set updated_at = now() + interval '1 second' where user_id = '$B'" >/dev/null
P=$(as $A "select pulse('online', null, null, '$FS', '$IS', '$TS');")
ok "otro latido de bob: nada"   "False" "$(j "$P" "'friends' in d")"
as $C "select friend_request('$A');" >/dev/null
P=$(as $A "select pulse('online', null, null, '$FS', '$IS', '$TS');")
ok "solicitud nueva: amigos"    "True" "$(j "$P" "any(f['direction'] == 'incoming' for f in d['friends'])")"

# invitaciones: lista nueva al llegar una
R=$(as $B "select room_create('duel')->'room'->>'id';")
as $B "select invite_send('$A', '$R');" >/dev/null
P=$(as $A "select pulse('online', null, null, null, '$IS', null);")
ok "invitación: contador"       "1" "$(j "$P" "d['invites']")"
ok "invitación: lista"          "$R" "$(j "$P" "d['invite_list'][0]['room_id']")"
ok "sin firma de amigos no van" "False" "$(j "$P" "'friends' in d or 'trade_list' in d")"
IS=$(j "$P" "d['invites_sig']")
P=$(as $A "select pulse('online', null, null, null, '$IS', null);")
ok "invitación: ya no se repite" "False" "$(j "$P" "'invite_list' in d")"

# trueques: la hora del servidor de cada trueque no cambia la firma
F1=$(srv "select public._pulse_sig('[{\"id\":1,\"server_time\":\"a\"}]', 'server_time')")
F2=$(srv "select public._pulse_sig('[{\"id\":1,\"server_time\":\"b\"}]', 'server_time')")
ok "firma de trueques sin hora" "$F1" "$F2"
ok "firma vacía estable"        "$(srv "select public._pulse_sig('[]', null)")" "$(srv "select public._pulse_sig(null, null)")"

echo "Pruebas SQL del pulso: $PASS correctas, $FAIL falladas"
[ $FAIL -eq 0 ]
