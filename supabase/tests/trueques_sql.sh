#!/bin/bash
# Pruebas SQL de los trueques (0038) y de las invitaciones después de una partida (0039). Base `vtest_trueques`.
# Uso: PGHOST=... PGPORT=... PGUSER=postgres supabase/tests/trueques_sql.sh   (también lo lanza run_sql_tests.sh al final)
set -u
cd "$(dirname "$0")/../.."
DB=${DB_TQ:-vtest_trueques}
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
BOT=b0000000-0000-4000-8000-00000000b075
q -c "insert into auth.users(id, raw_user_meta_data) values ('$A','{\"username\":\"alice\"}'),('$B','{\"username\":\"bob\"}'),('$C','{\"username\":\"carol\"}'),('$D','{\"username\":\"dani_nuevo\"}'),('$E','{\"username\":\"eva\"}')" >/dev/null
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
gold() { srv "select gold from wallets where user_id = '$1'"; }
# copias: count/foils/fullarts de una carta
cnt() { srv "select coalesce((select count || '/' || foils || '/' || fullarts from collections where user_id = '$1' and card_id = '$2'), '0/0/0')"; }
# total de copias de una carta entre todos (para ver que nada se duplica)
tot() { srv "select coalesce(sum(count), 0) || '/' || coalesce(sum(foils), 0) || '/' || coalesce(sum(fullarts), 0) from collections where card_id = '$1'"; }

# cuentas «viejas» (más de 24 h) menos D, que acaba de llegar
q -c "update profiles set created_at = now() - interval '5 days' where id in ('$A','$B','$C','$E')" >/dev/null
q -c "update wallets set gold = 1000 where user_id in ('$A','$B','$C','$D','$E')" >/dev/null
# cartas de prueba: tres coleccionables fuera del regalo inicial (X, Y, Z) y una del regalo (S = s1_1, 2 copias regaladas)
read X Y Z W <<<"$(srv "select string_agg(id, ' ' order by id) from (select id from card_catalog where collectible and not (coalesce((select value from server_config where key = 'starter_gift'), '{}'::jsonb) ? id) order by id limit 4) t")"
S=s1_1
q -c "insert into collections (user_id, card_id, count, foils, fullarts) values
  ('$A', '$X', 3, 1, 0), ('$A', '$Z', 1, 0, 0), ('$A', '$W', 2, 0, 1),
  ('$B', '$Y', 3, 0, 0), ('$B', '$W', 1, 0, 0),
  ('$C', '$Y', 2, 0, 0)
  on conflict (user_id, card_id) do update set count = excluded.count, foils = excluded.foils, fullarts = excluded.fullarts" >/dev/null
q -c "update collections set count = 2, foils = 0, fullarts = 0 where card_id = '$S'" >/dev/null
TOTX0=$(tot $X); TOTY0=$(tot $Y)

# --- colección comerciable ------------------------------------------------------------------------------------------
ok "colección: solo claves públicas"  "cards,user_id" "$(as $B "select string_agg(k, ',' order by k) from jsonb_object_keys(trade_collection('$A')) k;")"
ok "colección: foil aparte"         "1" "$(as $B "select e->>'qty' from jsonb_array_elements(trade_collection('$A')->'cards') e where e->>'card_id' = '$X' and e->>'variant' = 'foil';")"
ok "colección: normales sin foils"  "2" "$(as $B "select e->>'qty' from jsonb_array_elements(trade_collection('$A')->'cards') e where e->>'card_id' = '$X' and e->>'variant' = 'normal';")"
ok "colección: full art aparte"     "1|1" "$(as $B "select string_agg(e->>'qty', '|' order by e->>'variant') from jsonb_array_elements(trade_collection('$A')->'cards') e where e->>'card_id' = '$W';")"
ok "colección: regalo inicial fuera" "0" "$(as $B "select count(*) from jsonb_array_elements(trade_collection('$A')->'cards') e where e->>'card_id' = '$S';")"
q -c "update collections set count = 3 where user_id = '$A' and card_id = '$S'" >/dev/null
ok "colección: copia extra del regalo sí" "1" "$(as $B "select e->>'qty' from jsonb_array_elements(trade_collection('$A')->'cards') e where e->>'card_id' = '$S';")"
ok "colección propia: reservas"     "reserved" "$(as $A "select string_agg(k, ',' order by k) from jsonb_object_keys(trade_collection()) k;")"
ok "colección: sin oro ni mazos"    "false" "$(as $B "select (trade_collection('$A')::text ~ 'gold|mazo|deck|wallet|email')::text;")"
ok "colección del bot vacía"        "true|0" "$(as $A "select (trade_collection('$BOT')->>'bot') || '|' || jsonb_array_length(trade_collection('$BOT')->'cards');")"
ok "colección sin sesión"           "not_authenticated" "$(psql -qX -At -d $DB 2>&1 <<SQL | grep -m1 '^ERROR:' | sed 's/^ERROR:  //'
begin; set local role authenticated; select trade_collection('$A'); commit;
SQL
)"

# --- crear: validaciones ------------------------------------------------------------------------------------------
GIVE1="[{\"card_id\": \"$X\", \"variant\": \"foil\", \"qty\": 1}]"
WANT1="[{\"card_id\": \"$Y\", \"qty\": 2}]"
ok "vacío por un lado"      "trade_empty" "$(as $A "select trade_create('$B', '$GIVE1', '[]', 0, 0);")"
ok "vacío por el otro"      "trade_empty" "$(as $A "select trade_create('$B', '[]', '$WANT1', 0, 0);")"
ok "a uno mismo"            "trade_self" "$(as $A "select trade_create('$A', '$GIVE1', '$WANT1', 0, 0);")"
ok "al bot"                 "trade_bot" "$(as $A "select trade_create('$BOT', '$GIVE1', '[]', 0, 10);")"
ok "a cuenta nueva"         "trade_target_new" "$(as $A "select trade_create('$D', '$GIVE1', '[]', 0, 10);")"
ok "desde cuenta nueva"     "trade_new_account" "$(as $D "select trade_create('$A', '[]', '$GIVE1', 10, 0);")"
ok "carta inventada"        "trade_bad_card" "$(as $A "select trade_create('$B', '[{\"card_id\": \"no_existe\"}]', '$WANT1', 0, 0);")"
ok "id con inyección"       "trade_bad_card" "$(as $A "select trade_create('$B', '[{\"card_id\": \"x''; drop table trades; --\"}]', '$WANT1', 0, 0);")"
ok "variante rara"          "invalid_data" "$(as $A "select trade_create('$B', '[{\"card_id\": \"$X\", \"variant\": \"oro\"}]', '$WANT1', 0, 0);")"
ok "cantidad negativa"      "invalid_data" "$(as $A "select trade_create('$B', '[{\"card_id\": \"$X\", \"qty\": -1}]', '$WANT1', 0, 0);")"
ok "demasiadas copias"      "trade_too_many_lines" "$(as $A "select trade_create('$B', '[{\"card_id\": \"$X\", \"qty\": 9}]', '$WANT1', 0, 0);")"
ok "oro negativo"           "invalid_data" "$(as $A "select trade_create('$B', '$GIVE1', '$WANT1', -5, 0);")"
ok "oro por encima del tope" "trade_gold_limit" "$(as $A "select trade_create('$B', '$GIVE1', '$WANT1', 0, 100001);")"
ok "no la tengo"            "trade_card_unavailable" "$(as $A "select trade_create('$B', '[{\"card_id\": \"$Y\"}]', '$WANT1', 0, 0);")"
ok "más de las que tengo"   "trade_card_unavailable" "$(as $A "select trade_create('$B', '[{\"card_id\": \"$X\", \"variant\": \"foil\", \"qty\": 2}]', '$WANT1', 0, 0);")"
ok "regalo inicial no"      "trade_card_unavailable" "$(as $A "select trade_create('$B', '[{\"card_id\": \"$S\", \"qty\": 2}]', '$WANT1', 0, 0);")"
ok "él no la tiene"         "trade_they_lack" "$(as $A "select trade_create('$B', '$GIVE1', '[{\"card_id\": \"$Z\"}]', 0, 0);")"
ok "foil que él no tiene"   "trade_they_lack" "$(as $A "select trade_create('$B', '$GIVE1', '[{\"card_id\": \"$Y\", \"variant\": \"foil\"}]', 0, 0);")"
ok "oro que no tengo"       "insufficient_gold" "$(as $A "select trade_create('$B', '$GIVE1', '$WANT1', 5000, 0);")"
q -c "update server_config set value = value || '{\"blocked_cards\": [\"$Z\"]}' where key = 'trade'" >/dev/null
ok "carta no comerciable"   "trade_not_tradeable" "$(as $A "select trade_create('$B', '[{\"card_id\": \"$Z\"}]', '$WANT1', 0, 0);")"
q -c "update server_config set value = value || '{\"blocked_cards\": []}' where key = 'trade'" >/dev/null
q -c "insert into friendships (a, b, status, requested_by) values (least('$A'::uuid, '$E'::uuid), greatest('$A'::uuid, '$E'::uuid), 'blocked', '$E')" >/dev/null
ok "bloqueado"              "trade_blocked" "$(as $A "select trade_create('$E', '$GIVE1', '[]', 0, 10);")"
ok "bloqueado: no ve su colección" "not_found" "$(as $A "select trade_collection('$E');")"

# --- crear y aceptar: mi foil + 100 de oro por 2 cartas suyas ---------------------------------------------------------
T1=$(as $A "select trade_create('$B', '$GIVE1', '$WANT1', 100, 0)->>'id';")
ok "trade_create"           "36" "${#T1}"
ok "abierto"                "open" "$(as $A "select trade_get('$T1')->>'status';")"
ok "líneas con nombre"      "foil" "$(as $A "select trade_get('$T1')->'give'->0->>'variant';")"
ok "pareja: uno abierto"    "trade_limit_pair" "$(as $A "select trade_create('$B', '[{\"card_id\": \"$X\"}]', '$WANT1', 0, 0);")"
ok "pareja: tampoco al revés" "trade_limit_pair" "$(as $B "select trade_create('$A', '[{\"card_id\": \"$Y\"}]', '[{\"card_id\": \"$X\"}]', 0, 0);")"
ok "foil reservado"         "trade_card_unavailable" "$(as $A "select trade_create('$C', '$GIVE1', '[{\"card_id\": \"$Y\"}]', 0, 0);")"
ok "oro reservado"          "insufficient_gold" "$(as $A "select trade_create('$C', '[]', '[{\"card_id\": \"$Y\"}]', 901, 0);")"
ok "reservado en mi colección" "1" "$(as $A "select trade_collection()->'reserved'->0->>'qty';")"
ok "oro reservado visible"  "100" "$(as $A "select trade_collection()->>'reserved_gold';")"
ok "bandeja de B"           "1|false|true" "$(as $B "select jsonb_array_length(my_trades()) || '|' || (my_trades()->0->>'mine') || '|' || (my_trades()->0->>'can_accept');")"
ok "bandeja: pareja"        "alice" "$(as $B "select my_trades()->0->'partner'->>'username';")"
ok "aviso en el latido"     "1" "$(as $B "select heartbeat('online', null, null)->>'trades';")"
ok "A no acepta el suyo"    "trade_not_yours" "$(as $A "select trade_respond('$T1', true);")"
ok "C no lo ve"             "trade_not_found" "$(as $C "select trade_get('$T1');")"
ok "C no lo acepta"         "trade_not_found" "$(as $C "select trade_respond('$T1', true);")"
ok "C no lo cancela"        "trade_not_found" "$(as $C "select trade_cancel('$T1');")"
ok "B no lo cancela"        "trade_not_yours" "$(as $B "select trade_cancel('$T1');")"
ok "aceptar"                "accepted" "$(as $B "select trade_respond('$T1', true)->>'status';")"
ok "A: foil fuera"          "2/0/0" "$(cnt $A $X)"
ok "B: foil dentro"         "1/1/0" "$(cnt $B $X)"
ok "A: 2 cartas de B"       "2/0/0" "$(cnt $A $Y)"
ok "B: 2 menos"             "1/0/0" "$(cnt $B $Y)"
ok "oro A"                  "900" "$(gold $A)"
ok "oro B"                  "1100" "$(gold $B)"
ok "libro de oro"           "2" "$(srv "select count(*) from gold_ledger where reason = 'trade' and ref = '$T1'")"
ok "nada se duplica (X)"    "$TOTX0" "$(tot $X)"
ok "nada se duplica (Y)"    "$TOTY0" "$(tot $Y)"
ok "doble aceptación"       "trade_not_open" "$(as $B "select trade_respond('$T1', true);")"
ok "ni rechazar después"    "trade_not_open" "$(as $B "select trade_respond('$T1', false);")"
ok "oro sin tocar tras doble" "1100" "$(gold $B)"
ok "registro"               "created,accepted" "$(srv "select string_agg(event, ',' order by id) from trade_log where trade_id = '$T1'")"
ok "historial"              "accepted" "$(as $A "select my_trades('history')->0->>'status';")"
ok "ya no hay reserva"      "0" "$(as $A "select jsonb_array_length(trade_collection()->'reserved');")"

# --- la carta ya no está al aceptar: no se mueve nada -------------------------------------------------------------------
T2=$(as $A "select trade_create('$B', '[{\"card_id\": \"$Z\"}]', '[{\"card_id\": \"$Y\"}]', 0, 50)->>'id';")
ok "T2 creado"              "36" "${#T2}"
q -c "update collections set count = 0 where user_id = '$A' and card_id = '$Z'" >/dev/null
ok "problema visible"       "from_lacks_card" "$(as $B "select trade_get('$T2')->>'problem';")"
ok "no se puede aceptar"    "false" "$(as $B "select trade_get('$T2')->>'can_accept';")"
ok "aceptar falla"          "trade_they_lack" "$(as $B "select trade_respond('$T2', true);")"
ok "sigue abierto"          "open" "$(as $B "select trade_get('$T2')->>'status';")"
ok "oro intacto B"          "1100" "$(gold $B)"
ok "carta intacta B"        "1/0/0" "$(cnt $B $Y)"
q -c "update collections set count = 1 where user_id = '$A' and card_id = '$Z'" >/dev/null
# --- oro insuficiente al aceptar -----------------------------------------------------------------------------------
q -c "update wallets set gold = 10 where user_id = '$B'" >/dev/null
ok "B sin oro: aviso"       "to_lacks_gold" "$(as $B "select trade_get('$T2')->>'problem';")"
ok "B sin oro: falla"       "insufficient_gold" "$(as $B "select trade_respond('$T2', true);")"
ok "atómico: Z sigue en A"  "1/0/0" "$(cnt $A $Z)"
ok "atómico: oro A igual"   "900" "$(gold $A)"
q -c "update wallets set gold = 1100 where user_id = '$B'" >/dev/null
# --- yo ya no tengo lo que me piden ----------------------------------------------------------------------------------
q -c "update collections set count = 0 where user_id = '$B' and card_id = '$Y'" >/dev/null
ok "me falta a mí"          "trade_card_unavailable" "$(as $B "select trade_respond('$T2', true);")"
ok "atómico: oro B igual"   "1100" "$(gold $B)"
q -c "update collections set count = 1 where user_id = '$B' and card_id = '$Y'" >/dev/null
# --- caducidad ---------------------------------------------------------------------------------------------------------
q -c "update trades set expires_at = now() - interval '1 second' where id = '$T2'" >/dev/null
ok "caducado al aceptar"    "expired" "$(as $B "select trade_respond('$T2', true)->>'status';")"
ok "caducado: nada movido"  "1/0/0" "$(cnt $A $Z)"
ok "caducado: fuera de abiertos" "0" "$(as $B "select jsonb_array_length(my_trades());")"
ok "caducado en historial"  "expired" "$(as $B "select my_trades('history')->0->>'status';")"
ok "caducado no reserva"    "0" "$(as $A "select jsonb_array_length(trade_collection()->'reserved');")"

# --- rechazar, cancelar y contraofertar ----------------------------------------------------------------------------------
T3=$(as $A "select trade_create('$B', '[{\"card_id\": \"$Z\"}]', '[{\"card_id\": \"$Y\"}]', 0, 0)->>'id';")
ok "rechazar"               "declined" "$(as $B "select trade_respond('$T3', false)->>'status';")"
T4=$(as $A "select trade_create('$B', '[{\"card_id\": \"$Z\"}]', '[{\"card_id\": \"$Y\"}]', 0, 0)->>'id';")
ok "cancelar"               "cancelled" "$(as $A "select trade_cancel('$T4')->>'status';")"
ok "cancelado no se acepta" "trade_not_open" "$(as $B "select trade_respond('$T4', true);")"
T5=$(as $A "select trade_create('$B', '[{\"card_id\": \"$Z\"}]', '[{\"card_id\": \"$Y\"}]', 0, 0)->>'id';")
ok "A no contraoferta lo suyo" "trade_not_yours" "$(as $A "select trade_counter('$T5', '[]', '[]', 0, 0);")"
ok "contraoferta vacía"     "trade_empty" "$(as $B "select trade_counter('$T5', '[]', '[{\"card_id\": \"$Z\"}]', 0, 0);")"
ok "contraoferta fallida no cierra" "open" "$(as $B "select trade_get('$T5')->>'status';")"
T6=$(as $B "select trade_counter('$T5', '[{\"card_id\": \"$Y\"}]', '[{\"card_id\": \"$Z\"}]', 0, 25)->>'id';")
ok "contraoferta"           "36" "${#T6}"
ok "original contraofertado" "countered" "$(as $B "select trade_get('$T5')->>'status';")"
ok "nuevo de B a A"         "true|$T5" "$(as $B "select (trade_get('$T6')->>'mine') || '|' || (trade_get('$T6')->>'parent_id');")"
ok "A lo acepta"            "accepted" "$(as $A "select trade_respond('$T6', true)->>'status';")"
ok "contraoferta hecha: Z"  "1/0/0" "$(cnt $B $Z)"
ok "contraoferta hecha: oro" "875" "$(gold $A)"

# --- full art y foil son copias distintas ---------------------------------------------------------------------------
T7=$(as $A "select trade_create('$B', '[{\"card_id\": \"$W\", \"variant\": \"full\"}]', '[]', 0, 30)->>'id';")
ok "full art propuesto"     "full" "$(as $B "select trade_get('$T7')->'give'->0->>'variant';")"
ok "full art aceptado"      "accepted" "$(as $B "select trade_respond('$T7', true)->>'status';")"
ok "A: la full art fuera, la normal sigue" "1/0/0" "$(cnt $A $W)"
ok "B: full art dentro"     "2/0/1" "$(cnt $B $W)"

# --- límites de abiertos y del día ------------------------------------------------------------------------------------
q -c "update server_config set value = value || '{\"max_open\": 1}' where key = 'trade'" >/dev/null
T8=$(as $A "select trade_create('$C', '[]', '[{\"card_id\": \"$Y\"}]', 5, 0)->>'id';")
ok "límite de abiertos"     "trade_limit_open" "$(as $A "select trade_create('$B', '[]', '[{\"card_id\": \"$W\"}]', 5, 0);")"
as $A "select trade_cancel('$T8');" >/dev/null
q -c "update server_config set value = value || '{\"max_open\": 5, \"max_daily\": 3}' where key = 'trade'" >/dev/null
ok "límite diario"          "trade_limit_daily" "$(as $A "select trade_create('$C', '[]', '[{\"card_id\": \"$Y\"}]', 5, 0);")"
q -c "update server_config set value = value || '{\"max_daily\": 20}' where key = 'trade'" >/dev/null
q -c "update server_config set value = value || '{\"enabled\": false}' where key = 'trade'" >/dev/null
ok "desactivados"           "trade_disabled" "$(as $A "select trade_create('$C', '[]', '[{\"card_id\": \"$Y\"}]', 5, 0);")"
q -c "update server_config set value = value || '{\"enabled\": true}' where key = 'trade'" >/dev/null

# --- dos aceptaciones a la vez: solo una pasa -------------------------------------------------------------------------
T9=$(as $A "select trade_create('$C', '[]', '[{\"card_id\": \"$Y\"}]', 40, 0)->>'id';")
GA=$(gold $A); GC=$(gold $C)
( as $C "select pg_sleep(0.3); select trade_respond('$T9', true)->>'status';" > /tmp/tq_par1 ) &
( as $C "select pg_sleep(0.3); select trade_respond('$T9', true)->>'status';" > /tmp/tq_par2 ) &
wait
ok "a la vez: una aceptada" "accepted|trade_not_open" "$( (cat /tmp/tq_par1; cat /tmp/tq_par2) | sort | tr '\n' '|' | sed 's/|$//')"
ok "a la vez: oro una vez"  "$((GA - 40))|$((GC + 40))" "$(gold $A)|$(gold $C)"
ok "a la vez: carta una vez" "1/0/0" "$(cnt $C $Y)"

# --- seguridad: tablas y funciones internas --------------------------------------------------------------------------
ok "no se leen trueques"    "permission denied" "$(as $A "select count(*) from trades;")"
ok "no se leen líneas"      "permission denied" "$(as $A "select count(*) from trade_items;")"
ok "no se lee el registro"  "permission denied" "$(as $A "select count(*) from trade_log;")"
ok "no se escriben"         "permission denied" "$(as $A "update trades set status = 'accepted';")"
ok "_trade_move privada"    "permission denied" "$(as $A "select _trade_move('$B', '$A', '$Y', 'normal', 1, '{}');")"
ok "_trade_create privada"  "permission denied" "$(as $A "select _trade_create('$B', '$A', '[]', '[]', 1, 1, null);")"
ok "anon no"                "permission denied" "$(psql -qX -At -d $DB 2>&1 <<SQL | grep -m1 '^ERROR:' | sed 's/^ERROR:  //'
begin; set local role anon; select my_trades(); commit;
SQL
)"
ok "contraoferta caducada"  "expired" "$(T10=$(as $A "select trade_create('$B', '[]', '[{\"card_id\": \"$W\"}]', 5, 0)->>'id';"); q -c "update trades set expires_at = now() - interval '1 second' where id = '$T10'" >/dev/null; as $B "select trade_counter('$T10', '[]', '[]', 0, 0)->>'status';")"
ok "_trade_expire"          "0" "$(srv "select public._trade_expire(null)")"

# --- invitaciones después de una partida (0039) -------------------------------------------------------------------------
as $A "select friend_request('$B');" >/dev/null; as $B "select friend_respond('$A', true);" >/dev/null
as $A "select friend_request('$C');" >/dev/null; as $C "select friend_respond('$A', true);" >/dev/null
R1=$(as $A "select room_create('duel')->'room'->>'id';")
I1=$(as $A "select invite_send('$B', '$R1')->>'invite_id';")
IC=$(as $A "select invite_send('$C', '$R1')->>'invite_id';")
ok "inv: B entra"           "2" "$(as $B "select jsonb_array_length(invite_respond('$I1', true)->'members');")"
as $B "select room_set_ready('$R1', true);" >/dev/null
ok "inv: empieza"           "playing" "$(as $A "select room_start('$R1')->'room'->>'status';")"
ok "inv: la de C caduca al empezar" "expired" "$(srv "select status from invites where id = '$IC'")"
ok "inv: latido de C sin avisos" "0" "$(as $C "select heartbeat('online', null, null)->>'invites';")"
M1=$(srv "select id from matches where room_id = '$R1'")
srv "select match_commit('$M1', 0, '{}', null, null, '[]', '{\"winners\": [\"$A\"], \"losers\": [\"$B\"]}')" >/dev/null
ok "inv: terminada"         "finished" "$(srv "select status from rooms where id = '$R1'")"
ok "inv: a la sala vieja no" "room_not_lobby" "$(as $A "select invite_send('$B', '$R1');")"
R2=$(as $A "select room_create('duel')->'room'->>'id';")
I2=$(as $A "select invite_send('$B', '$R2')->>'invite_id';")
ok "inv: se vuelve a invitar" "36" "${#I2}"
ok "inv: le llega"          "$R2" "$(as $B "select my_invites()->0->>'room_id';")"
ok "inv: latido la cuenta"  "1" "$(as $B "select heartbeat('online', null, null)->>'invites';")"
ok "inv: entra en la nueva" "2" "$(as $B "select jsonb_array_length(invite_respond('$I2', true)->'members');")"
ok "inv: ya no está en la vieja" "0" "$(srv "select count(*) from room_members where room_id = '$R1' and user_id = '$B'")"
# otra partida más y otra invitación (tres seguidas)
as $B "select room_set_ready('$R2', true);" >/dev/null; as $A "select room_start('$R2');" >/dev/null
M2=$(srv "select id from matches where room_id = '$R2'")
srv "select match_commit('$M2', 0, '{}', null, null, '[]', '{\"winners\": [\"$B\"], \"losers\": [\"$A\"]}')" >/dev/null
R3=$(as $B "select room_create('duel')->'room'->>'id';")
ok "inv: ahora invita B"    "36" "$(I3=$(as $B "select invite_send('$A', '$R3')->>'invite_id';"); echo ${#I3})"
ok "inv: A la ve"           "$R3" "$(as $A "select my_invites()->0->>'room_id';")"

echo "Pruebas SQL de trueques e invitaciones: $PASS correctas, $FAIL falladas"
[ $FAIL -eq 0 ]
