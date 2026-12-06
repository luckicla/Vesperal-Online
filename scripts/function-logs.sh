#!/usr/bin/env bash
# Muestra los ultimos registros de las Edge Functions del proyecto (API de gestion). Solo para diagnosticar.
# Se quitan claves y tokens de cada linea antes de imprimirla.
set -uo pipefail
: "${SUPABASE_ACCESS_TOKEN:?}" "${SUPABASE_PROJECT_REF:?}"
sleep 25
end="$(date -u +%Y-%m-%dT%H:%M:%SZ)"; start="$(date -u -d '-20 minutes' +%Y-%m-%dT%H:%M:%SZ)"
sql='select timestamp, event_message from function_logs order by timestamp desc limit 25'
curl -sS -G "https://api.supabase.com/v1/projects/${SUPABASE_PROJECT_REF}/analytics/endpoints/logs.all" \
  -H "Authorization: Bearer ${SUPABASE_ACCESS_TOKEN}" \
  --data-urlencode "sql=${sql}" --data-urlencode "iso_timestamp_start=${start}" --data-urlencode "iso_timestamp_end=${end}" \
  | jq -r '.result[]? | "\(.timestamp) \(.event_message)"' \
  | sed -E 's/sb_(secret|publishable)_[A-Za-z0-9_-]+/<clave>/g; s/eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]*/<jwt>/g' | cut -c1-700
exit 0
