#!/usr/bin/env bash
# Source: https://github.com/infraguide-org/setup-sandbox
# Copyright (c) 2026 infraguide.org, MIT License
set -euo pipefail

ENABLED_FILE="/infraguide/setup-sandbox/conf/download-enabled"
DISABLED_FILE="/infraguide/setup-sandbox/conf/download-disabled"
TOKEN_FILE="/infraguide/setup-sandbox/conf/token"

[ -f "$ENABLED_FILE" ] || exit 0
[ -f "$TOKEN_FILE" ] || exit 0

# the service stays active this long after the first successful access
KEEP_ACTIVE_SEC=600

TOKEN="$(cat "$TOKEN_FILE")"

# time of the first successful access with the token, as epoch seconds, e.g.
# "1765448102.123456 host python3[812]: ... \"GET /<token>/infraguide HTTP/1.1\" 200 -"
# -> 1765448102, empty without such an access
FIRST_ACCESS=$(journalctl -u download.service --no-pager -q -o short-unix 2>/dev/null |
  grep -m 1 -E "\"GET /${TOKEN}/[^ ]* HTTP/[0-9.]+\" 200" |
  cut -d. -f1 || true
)
[ -n "$FIRST_ACCESS" ] || exit 0

if (( $(date +%s) - FIRST_ACCESS >= KEEP_ACTIVE_SEC ))
then
  systemctl stop download.service
  systemctl disable download.service
  mv "$ENABLED_FILE" "$DISABLED_FILE"
fi
