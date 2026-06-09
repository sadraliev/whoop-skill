#!/usr/bin/env bash
# Shared helpers for whoop scripts. Source me; don't run me directly.

WHOOP_DIR=${WHOOP_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}
ENV_FILE="$WHOOP_DIR/.env"
TOKEN_FILE="$WHOOP_DIR/.whoop.json"
# DATA_DIR is set by load_env after sourcing .env (so WHOOP_DATA_DIR can override).

AUTH_URL='https://api.prod.whoop.com/oauth/oauth2/auth'
TOKEN_URL='https://api.prod.whoop.com/oauth/oauth2/token'
API_BASE='https://api.prod.whoop.com/developer'

CURL=/usr/bin/curl
SED=/usr/bin/sed

# Open a URL in the user's default browser (macOS / Linux / Windows / WSL).
# Returns 0 if a launcher was found, 1 otherwise.
open_url() {
  local url=$1
  if command -v open >/dev/null 2>&1; then                 # macOS
    open "$url"
  elif command -v xdg-open >/dev/null 2>&1; then           # Linux desktop
    xdg-open "$url" >/dev/null 2>&1 &
  elif command -v wslview >/dev/null 2>&1; then            # WSL with wslu
    wslview "$url"
  elif [[ -n "${WSL_DISTRO_NAME:-}" ]] && command -v cmd.exe >/dev/null 2>&1; then
    cmd.exe /c start "" "$url" 2>/dev/null                 # WSL fallback
  elif command -v cygstart >/dev/null 2>&1; then           # Cygwin
    cygstart "$url"
  elif command -v start >/dev/null 2>&1; then              # Git Bash / MSYS
    start "" "$url"
  else
    return 1
  fi
}

# Parse common CLI flags. Sets *_CLI vars that win over .env in load_env.
# Supported: --data-dir, --client-id, --client-secret, --redirect-uri, -h/--help.
# Pass "$@" from the caller. Unknown flags abort.
parse_args() {
  while [[ $# -gt 0 ]]; do
    case $1 in
      --data-dir)       WHOOP_DATA_DIR_CLI=$2;       shift 2 ;;
      --client-id)      WHOOP_CLIENT_ID_CLI=$2;      shift 2 ;;
      --client-secret)  WHOOP_CLIENT_SECRET_CLI=$2;  shift 2 ;;
      --redirect-uri)   REDIRECT_URI_CLI=$2;         shift 2 ;;
      -h|--help)
        cat <<EOF
Usage: $(basename "$0") [options]
  --data-dir       PATH   where to store fetched data (overrides WHOOP_DATA_DIR / default)
  --client-id      ID     WHOOP developer client id (overrides .env)
  --client-secret  SECRET WHOOP developer client secret (overrides .env)
  --redirect-uri   URL    OAuth redirect URL (overrides .env)
  -h, --help              show this help
EOF
        exit 0 ;;
      *) echo "Unknown argument: $1" >&2; exit 2 ;;
    esac
  done
}

load_env() {
  # .env is optional — values can also come from the environment or --flags.
  if [[ -f "$ENV_FILE" ]]; then
    set -a; source "$ENV_FILE"; set +a
  fi
  # CLI wins over .env / inherited env
  [[ -n "${WHOOP_CLIENT_ID_CLI:-}"     ]] && WHOOP_CLIENT_ID=$WHOOP_CLIENT_ID_CLI
  [[ -n "${WHOOP_CLIENT_SECRET_CLI:-}" ]] && WHOOP_CLIENT_SECRET=$WHOOP_CLIENT_SECRET_CLI
  [[ -n "${REDIRECT_URI_CLI:-}"        ]] && REDIRECT_URI=$REDIRECT_URI_CLI
  [[ -n "${WHOOP_DATA_DIR_CLI:-}"      ]] && WHOOP_DATA_DIR=$WHOOP_DATA_DIR_CLI

  : "${WHOOP_CLIENT_ID:?missing — set in .env or pass --client-id}"
  : "${WHOOP_CLIENT_SECRET:?missing — set in .env or pass --client-secret}"
  REDIRECT_URI=${REDIRECT_URI:-http://localhost:3000/callback}

  # Data dir: supports ~ expansion; relative paths resolve against WHOOP_DIR.
  local d=${WHOOP_DATA_DIR:-data}
  d=${d/#\~/$HOME}
  if [[ "$d" = /* ]]; then DATA_DIR=$d; else DATA_DIR="$WHOOP_DIR/$d"; fi
}

# Extract a JSON field (string or number) from given text. Flat top-level only.
json_str() { printf '%s' "$1" | "$SED" -nE 's/.*"'"$2"'"[[:space:]]*:[[:space:]]*"([^"]*)".*/\1/p' | head -1; }
json_num() { printf '%s' "$1" | "$SED" -nE 's/.*"'"$2"'"[[:space:]]*:[[:space:]]*([0-9]+).*/\1/p' | head -1; }

save_token() {
  # $1 = token JSON response from /token endpoint
  local resp=$1
  local now expires_in expires_at
  now=$(date +%s)
  expires_in=$(json_num "$resp" expires_in)
  expires_at=$(( now + ${expires_in:-3600} ))
  # inject expires_at into the JSON (assumes single-line, no trailing newline issues)
  printf '%s' "$resp" | "$SED" -E 's/\}[[:space:]]*$/,"expires_at":'"$expires_at"'}/' > "$TOKEN_FILE"
  echo "Saved $TOKEN_FILE (access expires at $(date -r "$expires_at"))"
}

refresh_token_now() {
  local refresh_token resp
  refresh_token=$(json_str "$(< "$TOKEN_FILE")" refresh_token)
  [[ -n "$refresh_token" ]] || { echo "No refresh_token in $TOKEN_FILE. Run ./auth.sh." >&2; exit 1; }
  echo "Refreshing access token..." >&2
  resp=$("$CURL" -sS -X POST "$TOKEN_URL" \
    --data-urlencode 'grant_type=refresh_token' \
    --data-urlencode "refresh_token=$refresh_token" \
    --data-urlencode 'scope=offline' \
    --data-urlencode "client_id=$WHOOP_CLIENT_ID" \
    --data-urlencode "client_secret=$WHOOP_CLIENT_SECRET")
  [[ "$(json_str "$resp" access_token)" ]] || { echo "Refresh failed: $resp" >&2; exit 1; }
  save_token "$resp"
}

ensure_fresh_token() {
  [[ -f "$TOKEN_FILE" ]] || { echo "No $TOKEN_FILE. Run ./auth.sh first." >&2; exit 1; }
  local now expires_at
  now=$(date +%s)
  expires_at=$(json_num "$(< "$TOKEN_FILE")" expires_at)
  if [[ -z "$expires_at" || "$now" -ge "$(( expires_at - 60 ))" ]]; then
    refresh_token_now
  fi
}

# whoop_fetch <category> <path>  →  writes data/YYYY-MM-DD/category-UNIXTIME.json
whoop_fetch() {
  local category=$1 path=$2
  local day; day=$(date +%F)
  local ts; ts=$(date +%s)
  local dir="$DATA_DIR/$day"
  mkdir -p "$dir"
  local token out code
  token=$(json_str "$(< "$TOKEN_FILE")" access_token)
  out="$dir/${category}-${ts}.json"
  code=$("$CURL" -sS -H "Authorization: Bearer $token" "$API_BASE$path" -o "$out" -w '%{http_code}')
  echo "[$code] $path -> $out"
  [[ "$code" == "200" ]] || { echo "Fetch failed ($code). Body:" >&2; "/bin/cat" "$out" >&2; exit 1; }
}
