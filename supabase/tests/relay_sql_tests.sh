#!/bin/bash
# Pruebas SQL del modo relevos (0020): normas, límites de jugadores, equipos, apuesta bloqueada y reparto por equipo.
# Necesita la base `vtest` creada por run_sql_tests.sh (todas las migraciones). Uso: PGHOST=... PGPORT=... PGUSER=postgres supabase/tests/relay_sql_tests.sh
set -u
DB=${DB:-vtest}
export PGOPTIONS='--client-min-messages=warning'
q() { psql -qX -At -d $DB -v ON_ERROR_STOP=1 "$@"; }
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
PASS=0; FAIL=0
ok() { if [ "$2" == "$3" ] || [[ "$3" == *"$2"* ]]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FALLO: $1 -> esperaba [$2] y salió [$3]"; fi; }
U() { printf 'b2b2b2b2-0000-0000-0000-%012d' $1; }
for i in 1 2 3 4 5 6 7; do q -c "insert into auth.users(id, raw_user_meta_data) values ('$(U $i)','{\"username\":\"rs_$i\"}') on conflict do nothing" >/dev/null; done
q -c "update stats_online set wins = 0, losses = 0 where user_id::text like 'b2b2b2b2%'; update wallets set gold = 1000 where user_id::text like 'b2b2b2b2%'; delete from rooms where host::text like 'b2b2b2b2%'" >/dev/null
A=$(U 1)

ok "relay activo"            "t" "$(q -c "select (value ? 'relay') from server_config where key = 'modes_enabled'")"
ok "otros modos intactos"    "t" "$(q -c "select (value ? 'duel') and (value ? 'tournament') from server_config where key = 'modes_enabled'")"
ok "normas por defecto"      '"auto"' "$(as $A "select room_create('relay', '{}', 0, 4)->'room'->'rules'->'rotation';")"
as $A "select room_leave(id) from rooms where host = '$A' limit 0;" >/dev/null
q -c "delete from rooms where host = '$A'" >/dev/null
R=$(as $A "select room_create('relay', '{\"win\":\"rounds\",\"round_turns\":9,\"rounds\":3,\"rotation\":\"fixed\",\"team_hp\":60,\"team_names\":[\"Brasas\",\"Mareas\"],\"basura\":1}', 0, 6)->'room'->>'id';")
ok "round_turns se limita a 4" "4" "$(q -c "select rules->>'round_turns' from rooms where id = '$R'")"
ok "win y rounds"            "rounds|3|fixed" "$(q -c "select (rules->>'win') || '|' || (rules->>'rounds') || '|' || (rules->>'rotation') from rooms where id = '$R'")"
ok "claves desconocidas fuera" "f" "$(q -c "select rules ? 'basura' from rooms where id = '$R'")"
ok "nombres de equipo"       "Mareas" "$(q -c "select rules->'team_names'->>1 from rooms where id = '$R'")"
ok "rotation inválida"       "invalid_rules" "$(as $A "select room_update_rules('$R', '{\"rotation\":\"zig\"}', 0);")"
ok "win inválida"            "invalid_rules" "$(as $A "select room_update_rules('$R', '{\"win\":\"zzz\"}', 0);")"
ok "update_rules conserva"   "last_table|4" "$(as $A "select (room_update_rules('$R', '{\"win\":\"last_table\",\"round_turns\":4}', 0)->'room'->'rules'->>'win') || '|' || (room_state('$R')->'room'->'rules'->>'round_turns');")"
# relevo por reloj (0029): rotate_seconds, 25 por defecto, 0 = clásico, 15-90
ok "reloj por defecto 25"    "25" "$(q -c "select rules->>'rotate_seconds' from rooms where id = '$R'")"
ok "reloj 0 = clásico"       "0" "$(as $A "select room_update_rules('$R', '{\"rotate_seconds\":0}', 0)->'room'->'rules'->>'rotate_seconds';")"
ok "reloj mínimo 15"         "15" "$(as $A "select room_update_rules('$R', '{\"rotate_seconds\":4}', 0)->'room'->'rules'->>'rotate_seconds';")"
ok "reloj máximo 90"         "90" "$(as $A "select room_update_rules('$R', '{\"rotate_seconds\":500}', 0)->'room'->'rules'->>'rotate_seconds';")"
ok "reloj y demás normas"  "30|4|last_table" "$(as $A "select (x->>'rotate_seconds') || '|' || (x->>'round_turns') || '|' || (x->>'win') from (select room_update_rules('$R', '{\"rotate_seconds\":30,\"win\":\"last_table\",\"round_turns\":4}', 0)->'room'->'rules' as x) q;")"
ok "reloj solo en relevos"   "f" "$(q -c "select public._rules_clean('ffa', '{\"rotate_seconds\":30}', 0) ? 'rotate_seconds'")"
ok "max_players impar"       "invalid_max_players" "$(as $A "select room_create('relay', '{}', 0, 5);")"
ok "max_players mínimo"      "invalid_max_players" "$(as $A "select room_create('relay', '{}', 0, 2);")"
ok "max_players máximo"      "invalid_max_players" "$(as $A "select room_create('relay', '{}', 0, 14);")"
CODE=$(q -c "select code from rooms where id = '$R'")
ok "start sin jugadores"     "not_enough_players" "$(as $A "select room_start('$R');")"
for i in 2 3 4 5; do as $(U $i) "select room_join('$CODE');" >/dev/null; as $(U $i) "select room_set_ready('$R', true);" >/dev/null; done
ok "start impar (5)"         "odd_players" "$(as $A "select room_start('$R');")"
as $(U 6) "select room_join('$CODE');" >/dev/null; as $(U 6) "select room_set_ready('$R', true);" >/dev/null
ok "equipos 3 y 3"           "3|3" "$(q -c "select count(*) filter (where team = 1) || '|' || count(*) filter (where team = 2) from room_members where room_id = '$R'")"
as $(U 2) "select room_set_team('$R', 1);" >/dev/null
ok "set_team equipo lleno"   "invalid_team" "$(as $(U 4) "select room_set_team('$R', 1);")"
q -c "update room_members set team = 1 where room_id = '$R' and user_id in ('$(U 2)','$(U 3)','$(U 4)')" >/dev/null
ok "start equipos desiguales" "teams_unbalanced" "$(as $A "select room_start('$R');")"
q -c "update room_members set team = case when seat <= 3 then 1 else 2 end where room_id = '$R'" >/dev/null
ok "bet con oro"             "50" "$(as $A "select (room_update_rules('$R', '{\"win\":\"team_hp\"}', 50)->'room'->>'bet');")"
q -c "update room_members set ready = true where room_id = '$R'" >/dev/null
ok "start ok"                "playing" "$(as $A "select room_start('$R')->'room'->>'status';")"
ok "escrow 6 x 50"           "300" "$(q -c "select sum(amount) from escrow where room_id = '$R'")"
M=$(q -c "select id from matches where room_id = '$R'")
ok "6 specs con equipo y seat" "6" "$(q -c "select count(*) from matches m, jsonb_array_elements(m.state->'specs') s where m.id = '$M' and s ? 'team' and s ? 'seat'")"
ok "modo en la partida"      "relay" "$(q -c "select mode from matches where id = '$M'")"
# reparto: gana el equipo 2 (usuarios 4, 5 y 6): cada uno recibe 100
W="'$(U 4)','$(U 5)','$(U 6)'"
q -c "select match_commit('$M', 0, '{}', null, null, '[]', '{\"winners\": [$(echo $W | sed "s/'/\"/g")], \"losers\": [\"$(U 1)\",\"$(U 2)\",\"$(U 3)\"], \"reason\": \"team_hp\"}')" >/dev/null
ok "ganadores 1050"          "1050|1050|1050" "$(q -c "select string_agg(gold::text, '|' order by user_id) from wallets where user_id in ($W)")"
ok "perdedores 950"          "950|950|950" "$(q -c "select string_agg(gold::text, '|' order by user_id) from wallets where user_id in ('$(U 1)','$(U 2)','$(U 3)')")"
ok "victorias del equipo"    "3,3" "$(q -c "select sum(wins) || ',' || sum(losses) from stats_online where user_id::text like 'b2b2b2b2%' and user_id <> '$(U 7)'")"
ok "sin escrow tras el fin"  "0" "$(q -c "select count(*) from escrow where room_id = '$R'")"
# empate: se devuelve a cada uno lo suyo
R2=$(as $A "select room_create('relay', '{}', 40, 4)->'room'->>'id';")
CODE2=$(q -c "select code from rooms where id = '$R2'")
for i in 2 3 4; do as $(U $i) "select room_join('$CODE2');" >/dev/null; as $(U $i) "select room_set_ready('$R2', true);" >/dev/null; done
as $A "select room_start('$R2');" >/dev/null
M2=$(q -c "select id from matches where room_id = '$R2'")
G0=$(q -c "select sum(gold) from wallets where user_id in ('$(U 1)','$(U 2)','$(U 3)','$(U 4)')")
q -c "select match_commit('$M2', 0, '{}', null, null, '[]', '{\"winners\": [], \"losers\": [], \"reason\": \"round_cap\"}')" >/dev/null
G1=$(q -c "select sum(gold) from wallets where user_id in ('$(U 1)','$(U 2)','$(U 3)','$(U 4)')")
ok "empate devuelve 160"     "$((G0 + 160))" "$G1"
ok "empate sin estadísticas" "3,3" "$(q -c "select sum(wins) || ',' || sum(losses) from stats_online where user_id::text like 'b2b2b2b2%' and user_id <> '$(U 7)'")"
echo "Pruebas SQL de relevos: $PASS correctas, $FAIL falladas"
[ $FAIL -eq 0 ]
