#!/usr/bin/env bash
# install-daily-timer.sh : install the DAILY public-data job (build the JSON from chain, upload to Spaces) as a systemd timer on ONE allowlisted Droplet.
#
#   plan            (default) offline: what would be installed where, the schedule, the credential handling. No ssh, no network.
#   apply           typed word PUBLICDATA. Read-only preflight (python3 >= 3.8, systemd, /etc/pilot), then writes through ssh:
#                     /usr/local/lib/peridot-public/{build-public-json.py,spaces_s3.py,upload-spaces.sh}   (root 755, no secret)
#                     /usr/local/sbin/peridot-public-data                                                  (root 755, the runner)
#                     /etc/pilot/public-data.env        (root 644, NO secret; written only if absent, never overwritten)
#                     /etc/pilot/spaces-access-key and /etc/pilot/spaces-secret-key (root, mode 600; piped from YOUR two local secret files, never on a command line, never printed)
#                     /etc/systemd/system/peridot-public-data.service and .timer, then  enable --now  of the TIMER only.
#                   It never starts the service (no upload happens at install time) and never touches a pilot unit.
#   status          read-only: timer next/last run, last service result, last log lines (the log contains no secret), age of the local JSON on the host.
#   run-now         typed word RUNNOW: starts the service once (builds and UPLOADS the file to Spaces: a live action).
#   remove          typed word REMOVE: disables the timer, deletes units, runner, library, JSON and the two key files (shredded). Leaves public-data.env.
#
# Where it runs: the order-keeper Droplet 104.248.42.205 (see avalanche-vault-yield-measurement-20261203.md for why). HARD ALLOWLIST below; no way to aim it elsewhere.
# env: PILOT_SSH_KEY (default ~/.ssh/peridot-pilot_ed25519)   SSH_BIN (test stub)   SPACES_ACCESS_KEY_FILE / SPACES_SECRET_KEY_FILE (local sources)
# Run it from your Mac, never under `set -x`.
set -euo pipefail
case $- in *x*) echo "refusing to run under xtrace (set -x)" >&2; exit 2;; esac

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SSH_BIN="${SSH_BIN:-ssh}"
KEY="${PILOT_SSH_KEY:-$HOME/.ssh/peridot-pilot_ed25519}"
AK_SRC="${SPACES_ACCESS_KEY_FILE:-/Users/joshua/Peridot/secrets/spaces-access-key}"
SK_SRC="${SPACES_SECRET_KEY_FILE:-/Users/joshua/Peridot/secrets/spaces-secret-key}"

# ---- HARD ALLOWLIST: the order-keeper Droplet only (avalanche-order-keeper.md, avalanche-pilot-hosts.md).
ALLOWLIST="orderkeeper:104.248.42.205"
HOST_NAME=orderkeeper; HOST_IP=104.248.42.205

allowed_ip() { local e; for e in $ALLOWLIST; do [ "${e#*:}" = "$1" ] && return 0; done; return 1; }
doc_crosscheck() {
  local d="$(cd "$HERE/../../.." 2>/dev/null && pwd)/docs/deployment-handoffs"
  [ -f "$d/avalanche-order-keeper.md" ] || { echo "note: hosts doc not found next to this script; relying on the embedded allowlist only" >&2; return 0; }
  grep -q "$HOST_IP" "$d/avalanche-order-keeper.md" || { echo "REFUSING: $HOST_IP is not in avalanche-order-keeper.md" >&2; return 1; }
}
ssh_to() { allowed_ip "$HOST_IP" || { echo "REFUSING: $HOST_IP is not in the allowlist" >&2; return 97; }
  "$SSH_BIN" -i "$KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=15 -o StrictHostKeyChecking=accept-new "root@$HOST_IP" "$@"; }
confirm_word() { [ -t 0 ] || { echo "stdin is not a terminal: the confirmation must be typed by the operator; refusing" >&2; return 1; }
  local ans; printf '%s' "$2"; read -r ans; [ "$ans" = "$1" ]; }
redact() { sed -E 's#(https?|wss?)://[^[:space:]"'"'"')]+#<url-redacted>#g'; }
put() { # put MODE REMOTE_PATH LOCAL_FILE : writes through stdin, never a secret on a command line
  local mode="$1" remote="$2" local_f="$3"
  ssh_to "umask 077; cat > '$remote.new' && chmod $mode '$remote.new' && mv -f '$remote.new' '$remote'" < "$local_f"
}
secret_ok() { [ -f "$1" ] || { echo "missing local secret file $1" >&2; return 1; }
  local m; m="$(stat -f %Lp "$1" 2>/dev/null || stat -c %a "$1")"; case "$m" in 600|400) :;; *) echo "REFUSING: $1 mode $m (must be 600)" >&2; return 1;; esac; }

mode="${1:-plan}"
case "$mode" in
  plan)
    cat <<EOF
host         : $HOST_NAME $HOST_IP (hard allowlist)
schedule     : daily 00:15 UTC (OnCalendar=*-*-* 00:15:00 UTC, Persistent=true: a missed run is made up at next boot)
installs     : /usr/local/lib/peridot-public/{build-public-json.py,spaces_s3.py,upload-spaces.sh}  /usr/local/sbin/peridot-public-data
               /etc/pilot/public-data.env (no secret, only if absent)  /etc/systemd/system/peridot-public-data.{service,timer}
credentials  : /etc/pilot/spaces-access-key and /etc/pilot/spaces-secret-key, root, mode 600, piped from $AK_SRC and $SK_SRC (never printed, never on a command line)
RPC          : public endpoint by default (about 80 read calls per run); no private RPC key is installed
output       : /var/lib/peridot-public/public-data.json  ->  avalanche/public-data.json (public-read, Cache-Control public, max-age=300)
modes        : apply (typed PUBLICDATA) | status | run-now (typed RUNNOW; uploads) | remove (typed REMOVE)
EOF
    ;;
  apply)
    doc_crosscheck
    for f in build-public-json.py spaces_s3.py upload-spaces.sh peridot-public-data.sh peridot-public-data.service peridot-public-data.timer public-data.env.example; do [ -f "$HERE/$f" ] || { echo "missing $HERE/$f" >&2; exit 2; }; done
    secret_ok "$AK_SRC"; secret_ok "$SK_SRC"
    echo "== read-only preflight on $HOST_NAME"
    ssh_to 'python3 -c "import sys; assert sys.version_info >= (3, 8), sys.version; print(\"python3\", sys.version.split()[0])"; systemctl --version | head -1; test -d /etc/pilot && echo "/etc/pilot exists"; command -v curl >/dev/null && echo "curl present"' 2>&1 | redact
    echo "This will install the daily public-data timer on $HOST_NAME $HOST_IP and copy the two Spaces key files (root, 600). It does not start the service."
    confirm_word PUBLICDATA "type PUBLICDATA to continue: " || { echo "not confirmed; nothing installed" >&2; exit 1; }
    ssh_to 'install -d -m 755 /usr/local/lib/peridot-public /var/lib/peridot-public && { test -d /etc/pilot || install -d -m 700 /etc/pilot; }'
    put 755 /usr/local/lib/peridot-public/build-public-json.py "$HERE/build-public-json.py"
    put 755 /usr/local/lib/peridot-public/spaces_s3.py "$HERE/spaces_s3.py"
    put 755 /usr/local/lib/peridot-public/upload-spaces.sh "$HERE/upload-spaces.sh"
    put 755 /usr/local/sbin/peridot-public-data "$HERE/peridot-public-data.sh"
    ssh_to 'test -e /etc/pilot/public-data.env && echo "public-data.env exists: kept" || echo "public-data.env absent: writing the example"'
    ssh_to 'test -e /etc/pilot/public-data.env' || put 644 /etc/pilot/public-data.env "$HERE/public-data.env.example"
    put 600 /etc/pilot/spaces-access-key "$AK_SRC"
    put 600 /etc/pilot/spaces-secret-key "$SK_SRC"
    put 644 /etc/systemd/system/peridot-public-data.service "$HERE/peridot-public-data.service"
    put 644 /etc/systemd/system/peridot-public-data.timer "$HERE/peridot-public-data.timer"
    ssh_to 'systemctl daemon-reload && systemctl enable --now peridot-public-data.timer && systemctl list-timers peridot-public-data.timer --no-pager' | redact
    ssh_to 'stat -c "%U:%G %a %n" /etc/pilot/spaces-access-key /etc/pilot/spaces-secret-key'
    echo "installed. The service has NOT been run. Use: $0 run-now (uploads) or wait for 00:15 UTC."
    ;;
  status)
    doc_crosscheck
    ssh_to 'systemctl list-timers peridot-public-data.timer --no-pager; echo; systemctl show peridot-public-data.service -p ActiveState -p Result -p ExecMainStatus -p ExecMainExitTimestamp; echo; journalctl -u peridot-public-data.service -n 15 --no-pager; echo; ls -l --time-style=long-iso /var/lib/peridot-public/ 2>&1' | redact
    ;;
  run-now)
    doc_crosscheck
    confirm_word RUNNOW "type RUNNOW to build and UPLOAD the file now: " || { echo "not confirmed" >&2; exit 1; }
    ssh_to 'systemctl start peridot-public-data.service; systemctl show peridot-public-data.service -p Result -p ExecMainStatus; journalctl -u peridot-public-data.service -n 12 --no-pager' | redact
    ;;
  remove)
    doc_crosscheck
    confirm_word REMOVE "type REMOVE to uninstall the timer, units, library, JSON and the key files: " || { echo "not confirmed" >&2; exit 1; }
    ssh_to 'systemctl disable --now peridot-public-data.timer 2>/dev/null; rm -f /etc/systemd/system/peridot-public-data.service /etc/systemd/system/peridot-public-data.timer /usr/local/sbin/peridot-public-data; rm -rf /usr/local/lib/peridot-public /var/lib/peridot-public; (shred -u /etc/pilot/spaces-access-key /etc/pilot/spaces-secret-key 2>/dev/null || rm -f /etc/pilot/spaces-access-key /etc/pilot/spaces-secret-key); systemctl daemon-reload; echo removed'
    ;;
  *) echo "usage: $0 plan|apply|status|run-now|remove" >&2; exit 2;;
esac
