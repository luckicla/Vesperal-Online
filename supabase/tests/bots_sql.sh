#!/bin/bash
# Prueba SQL de los bots de la cola (migración 0027): cuenta interna, emparejamiento con bot tras la espera (0042: adaptativa)
# (y nunca si hay una persona esperando), personaje (nombre, retrato del juego, puntuación cercana), mazo del bot,
# cierre con match_commit sin Elo ni victorias oficiales (y con ranked_elo_factor), sin oro, y bots desactivados.
# Usa la base `vtest_bots`. Uso: PGHOST=... PGPORT=... PGUSER=postgres supabase/tests/bots_sql.sh
set -u
cd "$(dirname "$0")/../.."
DB=${DB:-vtest_bots}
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
BOT=b0000000-0000-4000-8000-00000000b075
q -c "insert into auth.users(id, raw_user_meta_data) values ('$A','{\"username\":\"alice\"}'),('$B','{\"username\":\"bob\"}'),('$C','{\"username\":\"carol\"}')"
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
# hace que el jugador lleve N segundos en la cola
waited() { q -c "update match_queue set joined_at = now() - make_interval(secs => $2) where user_id = '$1'" >/dev/null; }

# --- cuenta interna ---------------------------------------------------------------------------
ok "config bots"            "t" "$(srv "select (value->>'enabled')::boolean and (value->>'after_s')::int = 25 and value->'modes' ? 'ranked' from server_config where key = 'bots'")"
ok "cuenta del bot"         "t" "$(srv "select is_bot and display_name = 'Rival' and username::text ~ '^u_[0-9a-f]{8}$' from profiles where id = '$BOT'")"
ok "bot siempre en partida" "match" "$(srv "select public._presence_json('$BOT')->>'where'")"
ok "_bot_user"              "$BOT" "$(srv "select public._bot_user()")"
ok "fuera de clasificación" "0" "$(as $A "select jsonb_array_length(leaderboard(100, 0)) - jsonb_array_length(leaderboard(100, 0)) + (select count(*) from jsonb_array_elements(leaderboard(100, 0)) e where e->>'id' = '$BOT')::int;")"
ok "migración idempotente"  "1" "$(q -f supabase/migrations/0027_bots.sql >/dev/null && srv "select count(*) from profiles where is_bot")"
ok "sin funciones para el cliente" "permission denied" "$(as $A "select public._queue_match_bot('$A');")"

# --- personaje ----------------------------------------------------------------------------------
P=$(srv "select public._bot_persona(1500)")
ok "personaje: nombre"      "t" "$(srv "select char_length(('$P'::jsonb)->>'name') between 3 and 16 and (('$P'::jsonb)->>'name') ~ '^[A-Za-z0-9_-]+$' and ('$P'::jsonb)->>'username' = lower(('$P'::jsonb)->>'name')")"
ok "personaje: retrato"     "t" "$(srv "select (value ? (('$P'::jsonb)->>'avatar')) from server_config where key = 'bot_avatars'")"
ok "personaje: puntuación"  "t" "$(srv "select abs((('$P'::jsonb)->>'rating')::int - 1500) <= 60 and (('$P'::jsonb)->>'level')::int = 3")"
ok "personaje: historial"   "t" "$(srv "select (('$P'::jsonb)->>'wins')::int >= 0 and (('$P'::jsonb)->>'losses')::int >= 0 and (('$P'::jsonb)->>'wins')::int + (('$P'::jsonb)->>'losses')::int > 0")"
ok "nivel 1 con poca puntuación" "1" "$(srv "select public._bot_persona(800)->>'level'")"
# los nombres no repiten el de un jugador real (con todos ocupados menos uno, sale ese)
ok "nombres variados"       "t" "$(srv "select count(distinct public._bot_persona(1000)->>'name') > 20 from generate_series(1, 60)")"
ok "todos los retratos existen en art/retratos" "t" "$(srv "select bool_and(x ~ '^art/retratos/[a-z]+\.png$') from server_config s, jsonb_array_elements_text(s.value) x where s.key = 'bot_avatars'")"

# --- cola: antes de tiempo no hay bot; después, sí ----------------------------------------------
ok "A entra en ranked"      "waiting" "$(as $A "select queue_join('ranked')->>'status';")"
waited $A 4
ok "a los 4 s sigue"        "waiting" "$(as $A "select queue_poll()->>'status';")"
waited $A 26
R=$(as $A "select queue_poll();")
ok "a los 26 s: bot"        "matched" "$(echo "$R" | python3 -c "import sys,json; print(json.load(sys.stdin)['status'])")"
MATCH=$(echo "$R" | python3 -c "import sys,json; print(json.load(sys.stdin)['match_id'])")
ROOM=$(echo "$R" | python3 -c "import sys,json; print(json.load(sys.stdin)['room_id'])")
ok "sala marcada"           "t|ranked|0|playing" "$(srv "select vs_bot, mode, bet, status from rooms where id = '$ROOM'")"
ok "miembros: A y el bot"   "2" "$(srv "select count(*) from room_members where room_id = '$ROOM' and user_id in ('$A', '$BOT')")"
ok "partida con personaje"  "t" "$(srv "select bot->>'user_id' = '$BOT' and bot ? 'name' and bot ? 'avatar' and abs((bot->>'rating')::int - 1000) <= 60 from matches where id = '$MATCH'")"
ok "spec del bot"           "t|auto|0" "$(srv "select (state->'specs'->1->>'bot')::boolean, state->'specs'->1->>'deck', jsonb_array_length(state->'specs'->1->'mazo') from matches where id = '$MATCH'")"
ok "spec de A (su mazo)"    "17" "$(srv "select jsonb_array_length(state->'specs'->0->'mazo') from matches where id = '$MATCH' and state->'specs'->0->>'user_id' = '$A'")"
ok "A en partida"           "match" "$(srv "select \"where\" from presence where user_id = '$A'")"
ok "my_active_match de A"   "$MATCH" "$(as $A "select my_active_match()->>'match_id';")"
ok "cola entregada una vez" "idle" "$(as $A "select queue_poll()->>'status';")"

# --- cierre: A gana al bot -> sin Elo, sin victorias oficiales, contador aparte -------------------
q -c "update stats_online set rating = 1000, wins = 0, losses = 0, data = '{}' where user_id in ('$A', '$BOT')" >/dev/null
R=$(srv "select match_commit('$MATCH', 0, '{}'::jsonb, null, null, '[]', '{\"winners\": [\"$A\"], \"losers\": [\"$BOT\"], \"reason\": \"normal\"}')")
ok "commit sin Elo"         "t" "$(srv "select ('$R'::jsonb)->'rating' = 'null'::jsonb or not (('$R'::jsonb) ? 'rating') or ('$R'::jsonb)->>'rating' is null")"
ok "A: puntuación igual"    "1000|0|0|1" "$(srv "select rating, wins, losses, data->>'bot_wins' from stats_online where user_id = '$A'")"
ok "bot: sin estadísticas"  "1000|0|0" "$(srv "select rating, wins, losses from stats_online where user_id = '$BOT'")"
ok "resultado vs_bot"       "t|0" "$(srv "select (result->>'vs_bot')::boolean and result->'rating' = 'null'::jsonb, result->>'bet' from matches where id = '$MATCH'")"
ok "sala terminada"         "finished" "$(srv "select status from rooms where id = '$ROOM'")"
ok "A vuelve a online"      "online" "$(srv "select \"where\" from presence where user_id = '$A'")"
ok "bot sigue en partida"   "match" "$(srv "select public._presence_json('$BOT')->>'where'")"
ok "sin oro movido"         "0" "$(srv "select count(*) from gold_ledger where ref = '$ROOM' or ref = '$MATCH'")"

# --- partida rápida (duel) y el bot gana: data.bot_losses ---------------------------------------
ok "A entra en duel"        "waiting" "$(as $A "select queue_join('duel')->>'status';")"
waited $A 40
R=$(as $A "select queue_poll();")
M2=$(echo "$R" | python3 -c "import sys,json; print(json.load(sys.stdin).get('match_id'))")
ok "duel con bot"           "t|duel" "$(srv "select r.vs_bot, r.mode from matches m join rooms r on r.id = m.room_id where m.id = '$M2'")"
srv "select match_commit('$M2', 0, '{}'::jsonb, null, null, '[]', '{\"winners\": [\"$BOT\"], \"losers\": [\"$A\"], \"reason\": \"surrender\"}')" >/dev/null
ok "derrota contra bot"     "1000|0|0|1|1" "$(srv "select rating, wins, losses, data->>'bot_wins', data->>'bot_losses' from stats_online where user_id = '$A'")"

# --- ranked_elo_factor > 0: solo se mueve la puntuación del jugador, con ese factor -------------
q -c "update server_config set value = value || '{\"ranked_elo_factor\": 0.5}' where key = 'bots'" >/dev/null
as $A "select queue_join('ranked');" >/dev/null; waited $A 30
M3=$(as $A "select queue_poll()->>'match_id';")
q -c "update matches set bot = bot || '{\"rating\": 1000}' where id = '$M3'" >/dev/null
R=$(srv "select match_commit('$M3', 0, '{}'::jsonb, null, null, '[]', '{\"winners\": [\"$A\"], \"losers\": [\"$BOT\"]}')")
ok "Elo reducido (16 * 0,5 = 8)" "1008" "$(srv "select rating from stats_online where user_id = '$A'")"
ok "Elo del resultado"      "8|t" "$(srv "select result->'rating'->>'delta', (result->'rating'->>'vs_bot')::boolean from matches where id = '$M3'")"
ok "bot sin Elo"            "1000" "$(srv "select rating from stats_online where user_id = '$BOT'")"
q -c "update server_config set value = value || '{\"ranked_elo_factor\": 0}' where key = 'bots'" >/dev/null

# --- con una persona esperando, nunca bot (aunque se haya pasado el tiempo) ---------------------
as $B "select queue_join('ranked');" >/dev/null; waited $B 120
as $C "select queue_join('ranked');" >/dev/null
ok "B y C se emparejan"     "f|2" "$(srv "select r.vs_bot, count(*) from rooms r join room_members m on m.room_id = r.id where m.room_id = (select room_id from room_members where user_id = '$B' order by joined_at desc limit 1) group by r.vs_bot")"
ok "ninguno con el bot"     "0" "$(srv "select count(*) from room_members m where m.user_id = '$BOT' and m.room_id in (select room_id from room_members where user_id in ('$B', '$C'))")"
# y la clasificatoria entre personas sigue moviendo Elo
MBC=$(srv "select id from matches where room_id = (select room_id from room_members where user_id = '$B' order by joined_at desc limit 1)")
q -c "update stats_online set rating = 1000 where user_id in ('$B', '$C')" >/dev/null
srv "select match_commit('$MBC', 0, '{}'::jsonb, null, null, '[]', '{\"winners\": [\"$B\"], \"losers\": [\"$C\"]}')" >/dev/null
ok "Elo entre personas"     "1016|984|1|1" "$(srv "select (select rating from stats_online where user_id = '$B'), (select rating from stats_online where user_id = '$C'), (select wins from stats_online where user_id = '$B'), (select losses from stats_online where user_id = '$C')")"

# --- bots desactivados o modo sin bots: se sigue esperando ----------------------------------------
q -c "update server_config set value = value || '{\"enabled\": false}' where key = 'bots'" >/dev/null
as $A "select queue_join('ranked');" >/dev/null; waited $A 90
ok "desactivados: espera"   "waiting" "$(as $A "select queue_poll()->>'status';")"
as $A "select queue_leave();" >/dev/null
q -c "update server_config set value = value || '{\"enabled\": true, \"modes\": [\"duel\"]}' where key = 'bots'" >/dev/null
as $A "select queue_join('ranked');" >/dev/null; waited $A 90
ok "ranked sin bots: espera" "waiting" "$(as $A "select queue_poll()->>'status';")"
as $A "select queue_leave();" >/dev/null
q -c "update server_config set value = value || '{\"modes\": [\"duel\", \"ranked\"], \"after_s\": 0}' || jsonb_build_object('wait', value->'wait' || '{\"enabled\": false}') where key = 'bots'" >/dev/null
ok "after_s = 0 (espera fija): bot al entrar" "matched" "$(as $A "select queue_join('ranked')->>'status';")"

echo "Pruebas SQL de bots: $PASS correctas, $FAIL falladas"
[ $FAIL -eq 0 ]
