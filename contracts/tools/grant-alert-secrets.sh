#!/usr/bin/env bash
# grant-alert-secrets: SOURCE this file (". contracts/tools/grant-alert-secrets.sh") to load the alert secrets from /Users/joshua/Peridot/secrets/ into YOUR shell
# environment for grant-telegram-alerts.sh and grant-deadman.sh. Nothing is printed except which variables were set. Files (each mode 600):
#   telegram-bot-token, telegram-chat-id, healthchecks-ping-urls.env (written by grant-healthchecks-create.sh apply)
# `unset TELEGRAM_BOT_TOKEN TELEGRAM_CHAT_ID DEADMAN_URL_OP1 DEADMAN_URL_OP2 DEADMAN_URL_KEEPER DEADMAN_URL_REBALANCER DEADMAN_URL_ORDERKEEPER DEADMAN_URL_DLMMKEEPER` when done.
_S="${ALERT_SECRETS_DIR:-/Users/joshua/Peridot/secrets}"
_ok() { [ -f "$1" ] || { echo "missing $1" >&2; return 1; }; [ "$(stat -f '%Lp' "$1" 2>/dev/null || stat -c '%a' "$1")" = 600 ] || { echo "$1 must be mode 600" >&2; return 1; }; }
if _ok "$_S/telegram-bot-token"; then TELEGRAM_BOT_TOKEN="$(tr -d '[:space:]' < "$_S/telegram-bot-token")"; export TELEGRAM_BOT_TOKEN; echo "set TELEGRAM_BOT_TOKEN"; fi
if _ok "$_S/telegram-chat-id"; then TELEGRAM_CHAT_ID="$(tr -d '[:space:]' < "$_S/telegram-chat-id")"; export TELEGRAM_CHAT_ID; echo "set TELEGRAM_CHAT_ID"; fi
if _ok "$_S/healthchecks-ping-urls.env"; then . "$_S/healthchecks-ping-urls.env"; echo "set $(grep -c '^export DEADMAN_URL_' "$_S/healthchecks-ping-urls.env") DEADMAN_URL_* variables"; fi
unset _S
