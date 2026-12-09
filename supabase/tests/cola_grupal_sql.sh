#!/bin/bash
# Prueba SQL de la partida rápida de los modos de grupo (migración 0048): cola de coop, relay y ffa, relleno con bots
# tras la espera adaptativa, equipos de relevos equilibrados, cierre de partida con bots (sin oro ni Elo).
# Usa la base `vtest_cola_grupal`. Uso: PGHOST=... PGPORT=... PGUSER=postgres supabase/tests/cola_grupal_sql.sh
set -u
cd "$(dirname "$0")/../.."
DB=${DB:-vtest_cola_grupal}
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
C=33333333-3333-3333-3333-333333333333
D=44444444-4444-4444-4444-444444444444
q -c "insert into auth.users(id, raw_user_meta_data) values ('$A','{\"username\":\"alice\"}'),('$B','{\"username\":\"bob\"}'),('$C','{\"username\":\"carol_x\"}'),('$D','{\"username\":\"dana\"}')"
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

j()    { echo "$1" | python3 -c "import sys,json; d=json.loads(sys.stdin.read()); print(eval(sys.argv[1]))" "$2"; }
leave() { for u in "$@"; do as $u "select queue_leave();" >/dev/null; done; }
members() { q -c "select count(*) from room_members where room_id = '$1'"; }
ok "modos de grupo activos" "t" "$(srv "select (_cfg('modes_enabled') ?& array['coop','relay','ffa'])")"
ok "bots de grupo configurados" "7" "$(srv "select jsonb_array_length(value->'group_user_ids') from server_config where key = 'bots'")"
ok "ocho cuentas de bot" "8" "$(srv "select cardinality(_bot_users(20))")"
ok "torneo no tiene cola" "invalid_mode" "$(as $A "select queue_join('tournament');")"
for M in ffa coop relay; do
  ok "$M: entras en la cola" "waiting" "$(as $A "select queue_join('$M')->>'status';")"
  ok "$M: la cola dice cuántos hay" "t" "$(as $A "select (queue_poll()->>'group')::boolean;")"
  ok "$M: sin tiempo no hay bots" "waiting" "$(as $A "select queue_poll()->>'status';")"
  waited $A 40
  R=$(as $A "select queue_poll();")
  ok "$M: pasada la espera, empareja" "matched" "$(j "$R" "d['status']")"
  MID=$(j "$R" "d['match_id']"); RID=$(j "$R" "d['room_id']")
  ok "$M: 4 miembros (1 persona y 3 bots)" "4" "$(members $RID)"
  ok "$M: 3 bots" "3" "$(q -c "select count(*) from room_members m join profiles p on p.id = m.user_id where m.room_id = '$RID' and p.is_bot")"
  ok "$M: sala vs_bot sin apuesta" "t|0|playing" "$(q -c "select vs_bot, bet, status from rooms where id = '$RID'" | tr -d ' ')"
  ok "$M: la partida lleva los personajes" "3" "$(q -c "select jsonb_array_length(bot->'bots') from matches where id = '$MID'")"
  ok "$M: specs con bot" "3" "$(q -c "select count(*) from matches m, jsonb_array_elements(m.state->'specs') s where m.id = '$MID' and (s->>'bot')::boolean")"
  ok "$M: ya no estás en la cola" "idle" "$(as $A "select queue_poll()->>'status';")"
  ok "$M: no puedes volver a la cola en partida" "already_in_match" "$(as $A "select queue_join('$M');")"
  if [ $M = relay ]; then
    ok "relay: equipos 2 y 2" "2|2" "$(q -c "select count(*) filter (where team = 1), count(*) filter (where team = 2) from room_members where room_id = '$RID'" | tr -d ' ')"
  fi
  # cierre: gana la persona -> bot_wins, sin victoria oficial
  q -c "select match_commit('$MID', 0, '{\"over\": true}'::jsonb, null, null, '[]'::jsonb, jsonb_build_object('winners', jsonb_build_array('$A'), 'losers', '[]'::jsonb, 'reason', 'normal'))" >/dev/null
  ok "$M: victoria contra bots aparte" "1|0" "$(q -c "select coalesce((data->>'bot_wins')::int, 0), wins from stats_online where user_id = '$A'" | tr -d ' ')"
  q -c "update stats_online set data = data - 'bot_wins' where user_id = '$A'" >/dev/null
done

# varias personas: se suman antes de que llegue el bot
ok "ffa: A entra" "waiting" "$(as $A "select queue_join('ffa')->>'status';")"
ok "ffa: B entra" "waiting" "$(as $B "select queue_join('ffa')->>'status';")"
ok "ffa: la cola cuenta 2" "2" "$(as $B "select queue_poll()->>'players';")"
ok "ffa: C entra" "waiting" "$(as $C "select queue_join('ffa')->>'status';")"
waited $A 40
R=$(as $B "select queue_poll();"); RID=$(j "$R" "d['room_id']")
ok "ffa: 3 personas + 1 bot" "4|1" "$(q -c "select count(*), count(*) filter (where p.is_bot) from room_members m join profiles p on p.id = m.user_id where m.room_id = '$RID'" | tr -d ' ')"
ok "ffa: la más antigua es anfitriona" "t" "$(q -c "select host = '$A' from rooms where id = '$RID'")"
ok "ffa: C también emparejada" "matched" "$(as $C "select queue_poll()->>'status';")"
ok "ffa: A también emparejada" "matched" "$(as $A "select queue_poll()->>'status';")"
q -c "update rooms set status = 'finished' where id = '$RID'" >/dev/null
# 4 personas: empieza al instante y sin bots
for U in $A $B $C; do as $U "select queue_join('coop');" >/dev/null; done
R=$(as $D "select queue_join('coop');")
ok "coop: 4 personas, al instante" "matched" "$(j "$R" "d['status']")"
RID=$(j "$R" "d['room_id']")
ok "coop: sin bots y sin vs_bot" "4|0|f" "$(q -c "select count(*), count(*) filter (where p.is_bot), (select vs_bot from rooms where id = '$RID') from room_members m join profiles p on p.id = m.user_id where m.room_id = '$RID'" | tr -d ' ')"
ok "coop: la partida sin personajes" "t" "$(q -c "select bot is null from matches where room_id = '$RID'")"
# el duelo sigue como siempre
q -c "update rooms set status = 'finished'" >/dev/null
ok "duelo: cola normal" "waiting" "$(as $A "select queue_join('duel')->>'status';")"
ok "duelo: empareja con otra persona" "matched" "$(as $B "select queue_join('duel')->>'status';")"
q -c "update rooms set status = 'finished'" >/dev/null
# bots desactivados: solo personas, con el mínimo
srv "update server_config set value = jsonb_set(value, '{enabled}', 'false') where key = 'bots'" >/dev/null
as $A "select queue_leave();" >/dev/null; as $B "select queue_leave();" >/dev/null
as $A "select queue_join('ffa');" >/dev/null; waited $A 100
ok "sin bots: una persona espera aunque pase el tiempo" "waiting" "$(as $A "select queue_poll()->>'status';")"
srv "update server_config set value = jsonb_set(value, '{enabled}', 'true') where key = 'bots'" >/dev/null

echo "Pruebas SQL de la cola de grupo: $PASS correctas, $FAIL falladas"
[ $FAIL -eq 0 ]
