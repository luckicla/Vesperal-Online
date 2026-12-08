#!/bin/bash
# Prueba SQL de la espera adaptativa del bot (migración 0042): cuantos menos jugadores hay (presencia reciente de Vesperal
# Online, otros en la misma cola o en la otra, gente en salas y partidas), antes llega el rival automático.
# Usa la base `vtest_bots_espera`. Uso: PGHOST=... PGPORT=... PGUSER=postgres supabase/tests/bots_espera_sql.sh
set -u
cd "$(dirname "$0")/../.."
DB=${DB:-vtest_bots_espera}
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
BOT=b0000000-0000-4000-8000-00000000b075
q -c "insert into auth.users(id, raw_user_meta_data) values ('$A','{\"username\":\"alice\"}'),('$B','{\"username\":\"bob\"}')"
# 60 jugadores de relleno (sin presencia reciente al principio)
q -c "insert into auth.users(id, raw_user_meta_data) select ('00000000-0000-4000-8000-' || lpad(i::text, 12, '0'))::uuid,
        jsonb_build_object('username', 'relleno' || i) from generate_series(1, 60) i"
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
waited() { q -c "update match_queue set joined_at = now() - make_interval(secs => $2) where user_id = '$1'" >/dev/null; }
# n jugadores de relleno con presencia reciente en `where` (el resto, desconectados)
crowd() {
  q -c "update presence set \"where\" = 'offline', updated_at = now() - interval '1 hour' where user_id::text like '00000000-0000-4000-8000-%'" >/dev/null
  [ "$2" -gt 0 ] && q -c "update presence set \"where\" = '$1', updated_at = now()
     where user_id in (select ('00000000-0000-4000-8000-' || lpad(i::text, 12, '0'))::uuid from generate_series(${3:-1}, ${3:-1} + $2 - 1) i)" >/dev/null
}
wait_s() { srv "select public._bot_wait_s('$A', '${1:-ranked}')"; }
between() { srv "select ($1)::numeric between $2 and $3"; }

# --- configuración ----------------------------------------------------------------------------------
ok "config wait"             "t|7|24|30" "$(srv "select (value->'wait'->>'enabled')::boolean, value->'wait'->>'min_s', value->'wait'->>'max_s', value->'wait'->>'full_load' from server_config where key = 'bots'")"
ok "after_s se conserva"     "25" "$(srv "select value->>'after_s' from server_config where key = 'bots'")"
ok "migración idempotente"   "7" "$(q -f supabase/migrations/0042_bots_espera_adaptativa.sql >/dev/null && srv "select value->'wait'->>'min_s' from server_config where key = 'bots'")"
ok "un ajuste propio sobrevive a la migración" "5" "$(q -c "update server_config set value = jsonb_set(value, '{wait,min_s}', '5') where key = 'bots'" >/dev/null; q -f supabase/migrations/0042_bots_espera_adaptativa.sql >/dev/null; srv "select value->'wait'->>'min_s' from server_config where key = 'bots'")"
q -c "update server_config set value = jsonb_set(value, '{wait,min_s}', '7') where key = 'bots'" >/dev/null
ok "funciones solo del servidor" "permission denied" "$(as $A "select public._bot_wait_s('$A', 'ranked');")"

# --- la espera según la gente ------------------------------------------------------------------------
crowd online 0
ok "sola: el mínimo (7 s)"   "7.0" "$(wait_s)"
ok "el bot no cuenta"        "0" "$(srv "select public._bot_load('$A', 'ranked')")"
q -c "update presence set \"where\" = 'online', updated_at = now() where user_id = '$A'" >/dev/null
ok "yo no cuento"            "0" "$(srv "select public._bot_load('$A', 'ranked')")"
crowd online 3
ok "3 en el menú: ~10 s"     "t" "$(between "$(wait_s)" 9.5 10.5)"
crowd launcher 20
ok "el launcher no cuenta"   "7.0" "$(wait_s)"
crowd offline 20
ok "desconectados no cuentan" "7.0" "$(wait_s)"
# presencia vieja (más de presence_ttl_s) no cuenta
crowd online 20; q -c "update presence set updated_at = now() - interval '2 minutes' where user_id::text like '00000000-0000-4000-8000-%'" >/dev/null
ok "presencia caducada no cuenta" "7.0" "$(wait_s)"
crowd online 10; q -c "update presence set \"where\" = 'match', updated_at = now() where user_id in (select ('00000000-0000-4000-8000-' || lpad(i::text, 12, '0'))::uuid from generate_series(11, 14) i)" >/dev/null
ok "10 en el menú y 4 jugando: ~16 s" "t" "$(between "$(wait_s)" 15 16.5)"
crowd lobby 10
ok "salas pesan menos que el menú" "t" "$(srv "select public._bot_wait_s('$A', 'ranked') < (select 7 + 17 * power(10 / 30.0, 0.75))")"
crowd online 30
ok "mucha gente: el máximo (24 s)" "24.0" "$(wait_s)"
crowd online 60
ok "más gente: no pasa del máximo" "24.0" "$(wait_s)"
ok "crece con la gente"      "t" "$(srv "select bool_and(a <= b) from (select n, w as a, lead(w) over (order by n) as b from (select n, 7 + 17 * power(least(1, n / 30.0), 0.75) as w from generate_series(0, 40) n) x) y where b is not null")"

# --- otros en la cola pesan mucho más -----------------------------------------------------------------
crowd online 0
as $B "select queue_join('ranked');" >/dev/null
ok "otro en mi cola: ~13 s"  "t" "$(between "$(wait_s ranked)" 12.5 14)"
ok "otro en la otra cola: ~10 s" "t" "$(between "$(wait_s duel)" 9.5 10.5)"
ok "en cola no cuenta dos veces" "8" "$(srv "select public._bot_load('$A', 'ranked')::int")"
as $B "select queue_leave();" >/dev/null
q -c "update presence set \"where\" = 'offline' where user_id = '$B'" >/dev/null

# --- la cola de verdad: sola, el bot llega a los ~7 s --------------------------------------------------
crowd online 0
ok "A entra (sola)"          "waiting" "$(as $A "select queue_join('ranked')->>'status';")"
waited $A 6
ok "a los 6 s sigue"         "waiting" "$(as $A "select queue_poll()->>'status';")"
waited $A 7.2
ok "a los 7 s: bot"          "matched" "$(as $A "select queue_poll()->>'status';")"
ok "es el bot"               "t" "$(srv "select r.vs_bot from rooms r join room_members m on m.room_id = r.id where m.user_id = '$A' order by r.created_at desc limit 1")"
# cerrar la partida para poder volver a la cola
M=$(srv "select m.id from matches m join rooms r on r.id = m.room_id where r.vs_bot order by r.created_at desc limit 1")
srv "select match_commit('$M', 0, '{}'::jsonb, null, null, '[]', '{\"winners\": [\"$A\"], \"losers\": [\"$BOT\"]}')" >/dev/null

# --- con mucha gente, se espera más -------------------------------------------------------------------
crowd online 40
ok "A entra (lleno)"         "waiting" "$(as $A "select queue_join('duel')->>'status';")"
waited $A 20
ok "a los 20 s sigue (lleno)" "waiting" "$(as $A "select queue_poll()->>'status';")"
waited $A 24.5
ok "a los 24 s: bot (lleno)" "matched" "$(as $A "select queue_poll()->>'status';")"
M=$(srv "select m.id from matches m join rooms r on r.id = m.room_id where r.vs_bot order by r.created_at desc limit 1")
srv "select match_commit('$M', 0, '{}'::jsonb, null, null, '[]', '{\"winners\": [\"$A\"], \"losers\": [\"$BOT\"]}')" >/dev/null

# --- configurable -------------------------------------------------------------------------------------
crowd online 0
q -c "update server_config set value = jsonb_set(jsonb_set(value, '{wait,min_s}', '4'), '{wait,max_s}', '12') where key = 'bots'" >/dev/null
ok "min_s configurable"      "4.0" "$(wait_s)"
crowd online 60
ok "max_s configurable"      "12.0" "$(wait_s)"
q -c "update server_config set value = jsonb_set(value, '{wait,full_load}', '120') where key = 'bots'" >/dev/null
ok "full_load: escala más lenta" "t" "$(between "$(wait_s)" 8.5 9.2)"
q -c "update server_config set value = jsonb_set(jsonb_set(value, '{wait,full_load}', '60'), '{wait,curve}', '1') where key = 'bots'" >/dev/null
ok "curve 1: lineal"         "12.0" "$(wait_s)"
crowd online 30
ok "curve 1: mitad"          "8.0" "$(wait_s)"
q -c "update server_config set value = jsonb_set(value, '{wait,w_online}', '0') where key = 'bots'" >/dev/null
ok "pesos configurables"     "4.0" "$(wait_s)"
q -c "update server_config set value = jsonb_set(jsonb_set(value, '{wait,min_s}', '30'), '{wait,max_s}', '10') where key = 'bots'" >/dev/null
ok "max < min: se usa min"   "30.0" "$(wait_s)"
q -c "update server_config set value = jsonb_set(value, '{wait,enabled}', 'false') where key = 'bots'" >/dev/null
ok "wait desactivado: after_s fijo" "25" "$(wait_s)"
q -c "update server_config set value = value - 'wait' where key = 'bots'" >/dev/null
ok "sin wait: after_s fijo"  "25" "$(wait_s)"

echo "Pruebas SQL de la espera del bot: $PASS correctas, $FAIL falladas"
[ $FAIL -eq 0 ]
