#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "$0")" && pwd)/util.sh"
parse_args "$@"
load_env
ensure_fresh_token
whoop_fetch cycles '/v2/cycle?limit=25'
