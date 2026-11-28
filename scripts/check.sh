#!/bin/bash
# Live checks for the Russia copy, run from anywhere: bash scripts/check.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
# shellcheck source=/dev/null
. ./site.env
BASE="https://$HOST"
fail=0
check() { # $1 = label, rest = test command
  local label=$1; shift
  if "$@"; then echo "ok   $label"; else echo "FAIL $label"; fail=1; fi
}

body=$(curl -fsS -m 20 "$BASE/" 2>/dev/null || true)
check "home page (200)" test -n "$body"
check "title mentions $TITLE" grep -qi "<title>[^<]*$TITLE" <<<"$body"
code=$(curl -s -o /dev/null -m 20 -w '%{http_code}' "http://$HOST/")
check "HTTP redirects to HTTPS (got $code)" test "$code" = 301
hdrs=$(curl -sSI -m 20 "$BASE/" 2>/dev/null | tr -d '\r')
check "HSTS" grep -qi '^strict-transport-security:' <<<"$hdrs"
check "nosniff" grep -qi '^x-content-type-options: nosniff' <<<"$hdrs"
code=$(curl -s -o /dev/null -m 20 -w '%{http_code}' "$BASE/.git/config")
check "dotfiles hidden (got $code)" grep -qE '^(403|404)$' <<<"$code"
exit $fail
