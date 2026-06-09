#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "$0")" && pwd)/util.sh"
parse_args "$@"
load_env
ensure_fresh_token
whoop_fetch profile /v2/user/profile/basic
