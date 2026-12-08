#!/bin/bash
# Prueba de la migración 0040 (foil por carta y Tienda solo estética) sobre una base con datos de ANTES:
# aplica las migraciones hasta la 0039 y el seed, crea jugadores que compran estilos de foil, el lote de foils, mazos de
# duelo y barajas de póker y consiguen foils; después aplica 0040 y comprueba los reembolsos, el inventario, los mazos
# concedidos y que cada foil que ya existía tiene su estilo (con los pesos). Repite 0040 para ver que no devuelve dos veces.
# Uso: PGHOST=... PGUSER=postgres supabase/tests/foil_migracion_sql.sh
set -u
cd "$(dirname "$0")/../.."
DB=${DB:-vtest_foilmig}
export PGOPTIONS='--client-min-messages=warning'
psql -qX -c "drop database if exists $DB" postgres >/dev/null 2>&1
psql -qX -c "create database $DB" postgres || exit 1
q() { psql -qX -At -d $DB -v ON_ERROR_STOP=1 "$@"; }
q -f supabase/tests/mock_supabase.sql >/dev/null 2>&1
for f in supabase/migrations/*.sql; do
  case "$(basename "$f")" in 004*|005*|006*|007*|008*|009*) continue;; esac
  q -f "$f" >/dev/null || { echo "FALLO migración $f"; exit 1; }
done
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
ok()   { if [ "$2" == "$3" ] || [[ "$3" == *"$2"* ]]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FALLO: $1 -> esperaba [$2] y salió [$3]"; fi; }

q -c "update wallets set gold = 100000" >/dev/null
# A: compra un estilo de foil y lo lleva puesto, un mazo de duelo, una baraja de póker y abre sobres de foils
ok "antes: compra foil_style:holo" "foil_style:holo" "$(as $A "select buy_item('foil_style:holo')->>'item';")"
ok "antes: lo equipa"              "foil_style:holo" "$(as $A "select equip_cosmetic('foil_style', 'foil_style:holo')->>'item';")"
ok "antes: compra deck:eclipse"    "deck:eclipse" "$(as $A "select buy_item('deck:eclipse')->>'item';")"
ok "antes: compra poker_deck:cristal" "poker_deck:cristal" "$(as $A "select buy_item('poker_deck:cristal')->>'item';")"
for i in 1 2 3 4 5 6 7 8; do as $A "select buy_pack('foil');" >/dev/null; done
# B: compra el lote de foils (estilos + título)
BP=$(as $B "select buy_offer('bundle:foil_total', null)->>'price';")
ok "antes: B compra el lote de foils" "t" "$( [ "${BP:-0}" -gt 0 ] && echo t || echo f)"
for i in 1 2 3 4 5 6; do as $B "select buy_pack('foil');" >/dev/null; done
# C: no compra nada de eso
GA=$(srv "select gold from wallets where user_id = '$A'"); GB=$(srv "select gold from wallets where user_id = '$B'"); GC=$(srv "select gold from wallets where user_id = '$C'")
PA=$(( $(srv "select price from shop_items where id = 'foil_style:holo'") + $(srv "select price from shop_items where id = 'deck:eclipse'") ))
FOILS=$(srv "select sum(foils) from collections")
echo "  antes: $FOILS foils; A pagó $PA (holo + eclipse), B pagó $BP por el lote"

ok "0040 se aplica" "ok" "$(q -f supabase/migrations/0040_foil_por_carta.sql >/dev/null && echo ok)"
ok "reembolso A (estilo + mazo)"  "$((GA + PA))" "$(srv "select gold from wallets where user_id = '$A'")"
ok "reembolso B (lote entero)"    "$((GB + BP))" "$(srv "select gold from wallets where user_id = '$B'")"
ok "C sin reembolso"              "$GC" "$(srv "select gold from wallets where user_id = '$C'")"
ok "reembolso anotado"            "2|1" "$(srv "select (select count(*) from gold_ledger where user_id = '$A' and reason = 'refund_retired') || '|' || (select count(*) from gold_ledger where user_id = '$B' and reason = 'refund_retired')")"
ok "B conserva el título del lote" "true" "$(srv "select cosmetics->'owned'->'title'->>'title:domador_foil' from inventory where user_id = '$B'")"
ok "sin foil_style en inventarios" "0" "$(srv "select count(*) from inventory where cosmetics->'owned' ? 'foil_style' or cosmetics->'equipped' ? 'foil_style'")"
ok "sin foil_style equipado"      "0" "$(srv "select count(*) from profiles where foil_style_item is not null")"
ok "sin foil_style en el catálogo" "0" "$(srv "select count(*) from shop_items where kind = 'foil_style' or id = 'bundle:foil_total'")"
ok "A conserva su baraja de póker" "true" "$(srv "select decks->'pokerDecks'->>'cristal' from inventory where user_id = '$A'")"
ok "todos con todos los mazos"    "0" "$(srv "select count(*) from inventory where not ((decks->'decks') ?& array['starter','ember','tide','thorn','eclipse'])")"
ok "cada foil de antes con estilo" "$FOILS" "$(srv "select count(*) from foil_copies")"
ok "copias cuadradas por carta"   "0" "$(srv "select count(*) from collections k where k.foils <> (select count(*) from foil_copies f where f.user_id = k.user_id and f.card_id = k.card_id)")"
ok "estilos válidos"              "0" "$(srv "select count(*) from foil_copies f where not exists (select 1 from foil_styles s where s.id = f.style)")"
ok "get_foil_styles de A"         "$(srv "select sum(foils) from collections where user_id = '$A'")" "$(as $A "select sum(jsonb_array_length(v)) from jsonb_each(get_foil_styles()->'styles') t(k, v);")"
# migración de datos en grande: 4000 foils de antes, con los pesos
q -c "insert into collections(user_id, card_id, count, foils) select '$C', c.id, 1, 0 from card_catalog c where c.collectible on conflict do nothing" >/dev/null
q -c "alter table collections disable trigger collections_foil_sync; update collections set foils = 40 where user_id = '$C' and card_id in (select id from card_catalog where collectible order by id limit 100); alter table collections enable trigger collections_foil_sync" >/dev/null
q -f supabase/migrations/0040_foil_por_carta.sql >/dev/null
ok "repetir 0040: sin reembolso doble" "$((GA + PA))" "$(srv "select gold from wallets where user_id = '$A'")"
ok "repetir 0040: estilos de los foils nuevos de antes" "4000" "$(srv "select count(*) from foil_copies where user_id = '$C'")"
DIST=$(srv "select string_agg(style || ':' || n, ',' order by style) from (select style, count(*) n from foil_copies where user_id = '$C' group by 1) x")
echo "  reparto de 4000 foils migrados: $DIST"
ok "migración con los pesos" "True" "$(echo "$DIST" | python3 -c "
import sys
d=dict((k,int(v)) for k,v in (x.split(':') for x in sys.stdin.read().strip().split(',')))
W={'foil':340,'gold':220,'holo':160,'frost':110,'poly':80,'aurora':50,'glass':30,'eclipse':10}
print(all(abs(d.get(k,0)/4000 - w/1000) < max(0.02, w/1000*0.4) for k,w in W.items()))")"
echo "Pruebas migración 0040: $PASS correctas, $FAIL falladas"
[ $FAIL -eq 0 ]
