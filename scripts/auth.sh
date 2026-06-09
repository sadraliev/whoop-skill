#!/usr/bin/env bash
# First-time browser-based OAuth. Saves whoop-token.json with access + refresh + expires_at.
set -euo pipefail
source "$(cd "$(dirname "$0")" && pwd)/util.sh"
parse_args "$@"
load_env

PORT=$(printf '%s' "$REDIRECT_URI" | "$SED" -E 's|.*://[^/]*:([0-9]+).*|\1|')
SCOPES='read:profile read:body_measurement read:cycles read:recovery read:sleep read:workout offline'
SCOPES_QS=${SCOPES// /+}
STATE=$(openssl rand -hex 16)
ENC_REDIRECT=$(printf '%s' "$REDIRECT_URI" | "$SED" 's|:|%3A|g; s|/|%2F|g')

URL="$AUTH_URL?response_type=code&client_id=$WHOOP_CLIENT_ID&redirect_uri=$ENC_REDIRECT&scope=$SCOPES_QS&state=$STATE"

if open_url "$URL"; then
  echo "Opened authorize URL in your browser."
else
  echo "Could not auto-open a browser. Paste this URL manually:"
  echo "$URL"
fi
echo "Listening on port $PORT for callback..."

BODY='<h1>Done. Return to your terminal.</h1>'
HTTP=$(printf 'HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s' "${#BODY}" "$BODY")
REQ=$({ printf '%s' "$HTTP"; sleep 1; } | nc -l "$PORT" | head -1)
echo "Got: $REQ"

QS=$(printf '%s' "$REQ" | "$SED" -E 's|^[A-Z]+ /[^?]*\?([^ ]+) HTTP.*|\1|')
get_param() { printf '%s' "$QS" | tr '&' '\n' | awk -F= -v k="$1" '$1==k{sub(/^[^=]*=/,""); print; exit}'; }

ERR=$(get_param error || true)
[[ -z "$ERR" ]] || { echo "OAuth error: $ERR — $(get_param error_description)" >&2; exit 1; }

CODE=$(get_param code)
RECV_STATE=$(get_param state)
[[ "$RECV_STATE" == "$STATE" ]] || { echo "state mismatch" >&2; exit 1; }
[[ -n "$CODE" ]] || { echo "no code in callback" >&2; exit 1; }

echo "Exchanging code for token..."
RESP=$("$CURL" -sS -X POST "$TOKEN_URL" \
  --data-urlencode 'grant_type=authorization_code' \
  --data-urlencode "code=$CODE" \
  --data-urlencode "redirect_uri=$REDIRECT_URI" \
  --data-urlencode "client_id=$WHOOP_CLIENT_ID" \
  --data-urlencode "client_secret=$WHOOP_CLIENT_SECRET")

[[ "$(json_str "$RESP" access_token)" ]] || { echo "Token exchange failed: $RESP" >&2; exit 1; }
save_token "$RESP"
