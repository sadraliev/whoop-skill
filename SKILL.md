---
name: whoop
description: Fetch the user's personal WHOOP data (profile, body measurements, cycles, sleep, recovery, workouts) via the WHOOP v2 OAuth API. Use when the user wants to pull their WHOOP stats, inspect recent sleep/recovery/strain trends, run first-time authorization against developer.whoop.com, or refresh an expired access token. Credentials can come from `.env`, environment variables, or CLI flags — no `.env` is strictly required.
---

# WHOOP

Pure-bash skill — no Node, no Python, no `jq` required. Uses `curl`, `nc`, `openssl`, `sed`, `awk` (all preinstalled on macOS / most Linux distros).

## Layout

```
whoop/
├── .env / .env.example     # optional credentials file
├── .whoop.json             # access + refresh + expires_at (created by auth.sh)
├── .gitignore              # ignores .env, .whoop.json, data/
├── SKILL.md
├── scripts/
│   ├── util.sh             # shared: parse_args, load_env, ensure_fresh_token,
│   │                       #         whoop_fetch, open_url (cross-platform)
│   ├── auth.sh             # one-time browser OAuth flow
│   └── fetch-{profile,body,cycles,sleep,recovery,workouts}.sh
└── data/                   # default; override with --data-dir or WHOOP_DATA_DIR
    └── YYYY-MM-DD/
        └── <category>-<unix-timestamp>.json
```

## Setup (one time)

1. Register an app at https://developer.whoop.com/ and enable scopes
   `read:profile`, `read:body_measurement`, `read:cycles`, `read:recovery`,
   `read:sleep`, `read:workout`. Add `http://localhost:3000/callback` as a redirect URL.
2. Provide credentials in one of:
   - copy `.env.example` → `.env` and fill in `WHOOP_CLIENT_ID` / `WHOOP_CLIENT_SECRET`, or
   - pass them via CLI flags to each script (see below), or
   - export them in the environment.
3. Run `./scripts/auth.sh` — opens the default browser (works on macOS / Linux / WSL / Windows Git Bash via `open_url`); after consent the script writes `.whoop.json` with access token, refresh token, and `expires_at`.

## Fetching data

Each category has its own script. Access tokens are auto-refreshed when within 60s of expiry — no browser needed after the first auth:

```bash
./scripts/fetch-profile.sh
./scripts/fetch-body.sh
./scripts/fetch-cycles.sh
./scripts/fetch-sleep.sh
./scripts/fetch-recovery.sh
./scripts/fetch-workouts.sh
```

Each writes `data/YYYY-MM-DD/<category>-<unix-timestamp>.json`. Files are never overwritten — the unix suffix keeps every run unique.

## Configuration precedence

For every option: **CLI flag > inline env var > `.env` > built-in default**. So `.env` is fully optional — an automation can drive everything via flags.

### CLI flags (all scripts)

```
--data-dir       PATH    where to store fetched data
--client-id      ID      WHOOP developer client id
--client-secret  SECRET  WHOOP developer client secret
--redirect-uri   URL     OAuth redirect URL (default http://localhost:3000/callback)
-h, --help               show usage
```

### Examples

```bash
# zero-config (everything in .env)
./scripts/fetch-sleep.sh

# override data dir for one run
./scripts/fetch-sleep.sh --data-dir /tmp/whoop-dump

# completely .env-less
./scripts/fetch-profile.sh \
  --client-id "$CID" --client-secret "$CSECRET" \
  --data-dir ~/whoop-archive
```

`WHOOP_DATA_DIR` (env or `.env`) accepts absolute paths, `~` (expanded to `$HOME`), and relative paths (resolved against the skill folder).

## How auth works

- `auth.sh` builds the authorize URL with scopes `read:* + offline`, opens it in the default browser (`open_url` picks the right launcher per OS), spins up a one-shot `nc -l 3000` listener for the callback, exchanges the `code` for tokens at `https://api.prod.whoop.com/oauth/oauth2/token`, then writes `.whoop.json` with an injected `expires_at` (unix seconds).
- `util.sh::ensure_fresh_token` checks `expires_at` before each fetch and posts `grant_type=refresh_token` if expiry is within 60s. The `offline` scope is what makes refresh tokens long-lived.

## Adding a new category

`whoop_fetch <category> <api-path>` does the work. A new script is 7 lines:

```bash
#!/usr/bin/env bash
set -euo pipefail
source "$(cd "$(dirname "$0")" && pwd)/util.sh"
parse_args "$@"
load_env
ensure_fresh_token
whoop_fetch workout-detail "/v2/activity/workout/$1"
```

## Gotchas

- WHOOP's OAuth server only accepts the `scope` param with literal `:` and `+` for space — **not** URL-encoded `%3A` / `%20`. `auth.sh` hand-assembles the URL for that reason.
- macOS `nc` (BSD) is one-shot. If the OAuth callback errors (bad scope, denied consent, expired state), re-run `auth.sh` for a fresh `state`.
- Browser-based first-time auth is unavoidable: `id.whoop.com` is behind Cloudflare Turnstile, so headless `curl` cannot complete the login. Subsequent refreshes are fully headless.
- The token file (`.whoop.json`) is a flat single-line JSON; the helpers use sed-based field extraction, which assumes no nested values.
- List endpoints return up to 25 records (max page size). For deeper history, extend `whoop_fetch` to follow the `nextToken` pagination cursor.

## API reference

- Auth host: `https://api.prod.whoop.com/oauth/oauth2/{auth,token}`
- API host: `https://api.prod.whoop.com/developer/v2/...`
- Endpoints used:
  - `GET /v2/user/profile/basic`
  - `GET /v2/user/measurement/body`
  - `GET /v2/cycle?limit=25`
  - `GET /v2/activity/sleep?limit=25`
  - `GET /v2/recovery?limit=25`
  - `GET /v2/activity/workout?limit=25`
- Access tokens live 1 hour; refresh tokens live until revoked.
