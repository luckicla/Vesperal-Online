#!/usr/bin/env bash
# Deja la autenticación del proyecto como pide Vesperal Online: solo correo (contraseña, registro y enlace mágico).
#   - añade http://localhost:51735/callback (el launcher) a las redirecciones permitidas, sin quitar las que ya hubiera
#   - desactiva GitHub (no se usa ningún OAuth). Otros proveedores que estuvieran activos solo se avisan, no se tocan.
# Usa la API de gestión de Supabase (SUPABASE_ACCESS_TOKEN, SUPABASE_PROJECT_REF). No imprime secretos: del estado solo se muestran campos públicos.
set -euo pipefail
: "${SUPABASE_ACCESS_TOKEN:?}" "${SUPABASE_PROJECT_REF:?}"
API="https://api.supabase.com/v1/projects/${SUPABASE_PROJECT_REF}/config/auth"
REDIRECT="http://localhost:51735/callback"
AUTH=(-H "Authorization: Bearer ${SUPABASE_ACCESS_TOKEN}")

cur="$(curl -sS --fail-with-body "${AUTH[@]}" "$API")"
patch="$(jq -c --arg r "$REDIRECT" '
  ((.uri_allow_list // "") | split(",") | map(gsub("^\\s+|\\s+$"; "")) | map(select(. != ""))) as $l
  | { uri_allow_list: (if ($l | index($r)) then $l else $l + [$r] end | join(",")),
      external_email_enabled: true,
      external_github_enabled: false }' <<<"$cur")"
curl -sS --fail-with-body -X PATCH "${AUTH[@]}" -H "Content-Type: application/json" -d "$patch" "$API" >/dev/null

new="$(curl -sS --fail-with-body "${AUTH[@]}" "$API")"
echo "site_url:           $(jq -r '.site_url' <<<"$new")"
echo "uri_allow_list:     $(jq -r '.uri_allow_list' <<<"$new")"
echo "email habilitado:   $(jq -r '.external_email_enabled' <<<"$new")"
echo "registro cerrado:   $(jq -r '.disable_signup' <<<"$new")"
echo "confirmar correo:   $(jq -r '.mailer_autoconfirm | not' <<<"$new")"
echo "otros proveedores activos: $(jq -r '[to_entries[] | select(.key|test("^external_.*_enabled$")) | select(.value==true) | .key | ltrimstr("external_") | rtrimstr("_enabled")] | map(select(. != "email" and . != "phone" and . != "anonymous_users")) | if length==0 then "ninguno" else join(", ") end' <<<"$new")"
jq -e --arg r "$REDIRECT" '((.uri_allow_list // "") | split(",") | index($r)) != null and .external_github_enabled == false and .external_email_enabled == true' <<<"$new" >/dev/null \
  || { echo "::error::La configuracion de Auth no quedo como se esperaba"; exit 1; }
