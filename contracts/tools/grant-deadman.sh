#!/usr/bin/env bash
# grant-deadman.sh : EXTERNAL DEAD-MAN for the Avalanche pilot hosts, through Healthchecks.io. One check per role (six): op1 op2 keeper rebalancer orderkeeper dlmmkeeper.
# A bare "the Droplet is up" ping proves nothing, so each Droplet runs a systemd timer (every minute) whose script pings a role's check ONLY IF
#   (a) the role's systemd unit is active, AND
#   (b) the role's STATE FILE was written within a role-specific bound (a cycle completed recently; a hung or looping process stops writing it).
# If either fails nothing is sent, and Healthchecks alerts you after its grace time. If the whole Droplet or its network is down, nothing is sent either: same alert.
#
#   plan                (default) offline: roles, units, state files, bounds, files installed, the Healthchecks settings to use. No ssh, no network.
#   apply <host|all>    typed word DEADMAN. Per Droplet: read-only preflight (which role units exist), then writes through ssh:
#                         /etc/pilot/deadman.env        (root, mode 600; the ping URLs, written THROUGH A PIPE from your shell variables, never on a command line, never printed)
#                         /usr/local/sbin/pilot-deadman (root, 755; the checker, contains no secret)
#                         /etc/systemd/system/pilot-deadman.service and .timer, then enable --now of the TIMER only. It never starts, stops or restarts a pilot unit.
#   test <host|all>     runs the checker once on the Droplet in verbose mode: sends exactly ONE ping per role whose conditions hold, and says why for a role that does not.
#   status <host|all>   read-only: timer state and the last log lines of the checker (the log never contains a URL).
#   remove <host|all>   typed word REMOVE: disables the timer and deletes the four files (the env file is shredded). PAUSE the checks in Healthchecks first, or they alert.
#
#   hosts: op1 op2 keeper rebalancer orderkeeper   (dlmmkeeper is the same Droplet as orderkeeper: both roles are handled together; a role whose unit is not installed is skipped)
#   YOUR shell variables for apply (type them with read -rs, see grant-deadman.md):  DEADMAN_URL_OP1 DEADMAN_URL_OP2 DEADMAN_URL_KEEPER DEADMAN_URL_REBALANCER DEADMAN_URL_ORDERKEEPER DEADMAN_URL_DLMMKEEPER
#                       each must look like  https://hc-ping.com/<uuid>  (or https://hc-ping.com/<ping-key>/<slug>)
#   env:   PILOT_SSH_KEY (default ~/.ssh/peridot-pilot_ed25519)   SSH_BIN (test stub).  There is NO way to point it at another address: see ALLOWLIST below.
# The checker calls only  curl -fsS -m 10 --retry 2  with an https://hc-ping.com URL taken from /etc/pilot/deadman.env (the URL goes to curl on STDIN, not on its command
# line) and sends no body, no query and no host data. See grant-deadman.md. Run it from your Mac, never under `set -x`.
set -euo pipefail
case $- in *x*) echo "refusing to run under xtrace (set -x)" >&2; exit 2;; esac

SSH_BIN="${SSH_BIN:-ssh}"
KEY="${PILOT_SSH_KEY:-$HOME/.ssh/peridot-pilot_ed25519}"
DROPLETS="op1 op2 keeper rebalancer orderkeeper"
ROLES_ALL="op1 op2 keeper rebalancer orderkeeper dlmmkeeper"
URL_RE='^https://hc-ping\.com/[A-Za-z0-9_-]+(/[A-Za-z0-9_-]+)?$'

# ---- HARD ALLOWLIST: the Avalanche pilot hosts only (name:IP, avalanche-pilot-hosts.md; the order keeper / DLMM keeper Droplet from avalanche-order-keeper.md).
ALLOWLIST="op1:188.166.161.148 op2:164.92.141.163 keeper:68.183.219.154 rebalancer:139.59.209.151 orderkeeper:104.248.42.205 dlmmkeeper:104.248.42.205"

# ---- per-role facts. State files and cadence from the code (poll = monitor.pollSeconds of the committed configs):
#   op1, op2    operator `run`            state.json              rewritten EVERY cycle (poll 30 s)    bound 180 s  (6 polls)
#   keeper      operator `run`            state.json              every cycle (poll 60 s)              bound 300 s  (5 polls)
#   rebalancer  operator `rebalance`      state-rebalancer.json   every cycle (poll 120 s; it only ACTS at most hourly, but the file is rewritten each poll)  bound 600 s (5 polls)
#   orderkeeper order-keeper `run`        order-keeper.json       every cycle, also while halted (poll 15 s)   bound 120 s
#   dlmmkeeper  dlmm-keeper `run`         dlmm-keeper.json        every cycle EXCEPT while halted (a HALT file stops the writes: the dead-man then alerts too, on purpose) (poll 3 s)  bound 300 s
rf() { # role field
  local r="$1" f="$2" v="" ip droplet unit vol file bound
  case "$r" in
    op1)         ip=188.166.161.148; droplet=op1;         unit=pilot;               vol=/mnt/pilot_op1_data;         file=state.json;             bound=180;;
    op2)         ip=164.92.141.163;  droplet=op2;         unit=pilot;               vol=/mnt/pilot_op2_data;         file=state.json;             bound=180;;
    keeper)      ip=68.183.219.154;  droplet=keeper;      unit=pilot;               vol=/mnt/pilot_keeper_data;      file=state.json;             bound=300;;
    rebalancer)  ip=139.59.209.151;  droplet=rebalancer;  unit=pilot;               vol=/mnt/pilot_rebalancer_data;  file=state-rebalancer.json; bound=600;;
    orderkeeper) ip=104.248.42.205;  droplet=orderkeeper; unit=pilot-order-keeper;  vol=/mnt/pilot_orderkeeper_data; file=order-keeper.json;     bound=120;;
    dlmmkeeper)  ip=104.248.42.205;  droplet=orderkeeper; unit=pilot-dlmm-keeper;   vol=/mnt/pilot_dlmmkeeper_data;  file=dlmm-keeper.json;      bound=300;;
    *) echo "unknown host '$r' (one of: $ROLES_ALL, or all)" >&2; return 2;;
  esac
  case "$f" in ip) v="$ip";; droplet) v="$droplet";; unit) v="$unit";; vol) v="$vol";; file) v="$vol/state/$file";; bound) v="$bound";;
    var) v="DEADMAN_URL_$(printf '%s' "$r" | tr 'a-z' 'A-Z')";; esac
  printf '%s' "$v"
}
roles_of() { # droplet -> its roles
  case "$1" in orderkeeper) echo "orderkeeper dlmmkeeper";; op1|op2|keeper|rebalancer) echo "$1";; *) return 2;; esac
}
targets() { # name|all -> droplets (dlmmkeeper = the orderkeeper Droplet)
  case "$1" in
    all) echo "$DROPLETS";;
    dlmmkeeper) echo orderkeeper;;
    op1|op2|keeper|rebalancer|orderkeeper) echo "$1";;
    *) echo "unknown host '$1' (one of: $DROPLETS, or all)" >&2; return 2;;
  esac
}
allowed_ip() { local e; for e in $ALLOWLIST; do [ "${e#*:}" = "$1" ] && return 0; done; return 1; }
doc_crosscheck() {
  local d="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." 2>/dev/null && pwd)/docs/deployment-handoffs" e n i
  [ -f "$d/avalanche-pilot-hosts.md" ] || { echo "note: hosts doc not found next to this script; relying on the embedded allowlist only" >&2; return 0; }
  for e in $ALLOWLIST; do n="${e%%:*}"; i="${e#*:}"
    case "$n" in
      op1|op2|keeper|rebalancer) { grep -q "$i" "$d/avalanche-pilot-hosts.md" && grep -q "pilot-$n" "$d/avalanche-pilot-hosts.md"; } || { echo "REFUSING: allowlisted $n $i is not in avalanche-pilot-hosts.md" >&2; return 1; };;
      orderkeeper|dlmmkeeper) grep -q "$i" "$d/avalanche-order-keeper.md" 2>/dev/null || { echo "REFUSING: allowlisted $n $i is not in avalanche-order-keeper.md" >&2; return 1; };;
    esac
  done
}
redact() { sed -E 's#(https?|wss?)://[^[:space:]"'"'"')]+#<url-redacted>#g; s#bot[0-9]{6,}:[A-Za-z0-9_-]{20,}#bot<token-redacted>#g; s#hc-ping\.com/[A-Za-z0-9_/-]+#hc-ping.com/<redacted>#g'; }
ssh_to() { local ip="$1"; shift; allowed_ip "$ip" || { echo "REFUSING: $ip is not an Avalanche pilot host in the allowlist" >&2; return 97; }
  "$SSH_BIN" ${SSH_NOSTDIN:+-n} -i "$KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=15 -o StrictHostKeyChecking=accept-new "root@$ip" "$@"; }
confirm_word() { # word prompt   (reads the operator's keyboard; no bypass)
  [ -t 0 ] || { echo "stdin is not a terminal: the confirmation must be typed by the operator; refusing" >&2; return 1; }
  local ans; printf '%s' "$2"; read -r ans
  [ "$ans" = "$1" ]
}

# ---- the files installed on a Droplet (no secret in any of them)
checker_script() { # roles-lines ("name|unit|statefile|bound" per line)
  cat <<'CHECKER_HEAD'
#!/bin/bash
# pilot-deadman: installed by grant-deadman.sh. Pings a Healthchecks.io check per role ONLY IF the role's unit is active AND its state file was written within
# the bound (a cycle completed recently). The URLs are read from /etc/pilot/deadman.env (root, 600). Sends an empty GET and nothing else: no body, no host data.
# usage: pilot-deadman            quiet (normal timer run: logs only the reasons for NOT pinging)
#        pilot-deadman --once     verbose, one ping per healthy role (used by grant-deadman.sh test)
set -u
ENVF="${PILOT_DEADMAN_ENV:-/etc/pilot/deadman.env}"
RE='^https://hc-ping\.com/[A-Za-z0-9_-]+(/[A-Za-z0-9_-]+)?$'
verbose=0; [ "${1:-}" = "--once" ] && verbose=1
say() { [ "$verbose" = 1 ] && echo "$*"; return 0; }
[ -r "$ENVF" ] || { echo "pilot-deadman: cannot read $ENVF; nothing pinged"; exit 1; }
rc=0
CHECKER_HEAD
  printf 'ROLES=%s\n' "'$1'"
  cat <<'CHECKER_TAIL'
while IFS='|' read -r name unit file bound; do
  [ -n "$name" ] || continue
  var="DEADMAN_URL_$(printf '%s' "$name" | tr 'a-z' 'A-Z')"
  url="$(sed -n "s/^$var=//p" "$ENVF" | head -1)"
  if ! printf '%s' "$url" | grep -Eq "$RE"; then echo "$name: no valid hc-ping.com URL for $var in $ENVF; not pinging"; rc=1; continue; fi
  if ! systemctl is-active --quiet "$unit"; then echo "$name: unit $unit is not active; not pinging"; rc=1; continue; fi
  m="$(stat -c %Y "$file" 2>/dev/null)" || { echo "$name: state file $file is missing; not pinging"; rc=1; continue; }
  age=$(( $(date +%s) - m ))
  if [ "$age" -gt "$bound" ]; then echo "$name: state file is $age s old (bound $bound s): no cycle completed recently; not pinging"; rc=1; continue; fi
  if printf 'url = "%s"\n' "$url" | curl -fsS -m 10 --retry 2 -o /dev/null -K -; then say "$name: unit active, state $age s old (bound $bound s): pinged"; else echo "$name: ping failed (see curl message above)"; rc=1; fi
done <<< "$ROLES"
exit $rc
CHECKER_TAIL
}
service_unit() {
  cat <<'UNIT'
[Unit]
Description=pilot dead-man ping (Healthchecks.io): pings only while the pilot unit is active and its state file is fresh
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/pilot-deadman
TimeoutStartSec=100
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=full
UNIT
}
timer_unit() {
  cat <<'UNIT'
[Unit]
Description=pilot dead-man ping, every minute

[Timer]
OnCalendar=minutely
AccuracySec=10s
Persistent=false

[Install]
WantedBy=timers.target
UNIT
}
roles_lines() { # roles actually installed on the droplet -> "name|unit|statefile|bound" lines
  local r; for r in $1; do printf '%s|%s|%s|%s\n' "$r" "$(rf "$r" unit)" "$(rf "$r" file)" "$(rf "$r" bound)"; done
}

# ---- remote command that merges "KEY=value" lines (stdin) into /etc/pilot/deadman.env; temp file in the same directory, root 600, atomic rename; the old file is never printed
env_merge_cmd() { # key...
  local k pats=""
  for k in "$@"; do pats="$pats -e '^${k}='"; done
  printf '%s' "set -e; umask 077; f=/etc/pilot/deadman.env; mkdir -p /etc/pilot; [ -e \$f ] || { : > \$f; chmod 600 \$f; }; n=\$(mktemp \$f.new.XXXXXX); t=\$(mktemp \$f.tmp.XXXXXX); cat > \$n; { grep -v $pats \$f || true; cat \$n; } > \$t; chown root:root \$t; chmod 600 \$t; mv \$t \$f; shred -u \$n 2>/dev/null || rm -f \$n; echo \"env: \$(grep -c '^DEADMAN_URL_' \$f) URL line(s), mode \$(stat -c %a \$f), owner \$(stat -c %U \$f)\""
}

installed_roles() { # droplet -> roles whose unit exists on the host (read-only ssh); prints roles one per line, "ERR ..." on failure
  local d="$1" ip r cmd="" out
  ip="$(rf "$(roles_of "$d" | cut -d' ' -f1)" ip)"
  for r in $(roles_of "$d"); do cmd="$cmd systemctl cat $(rf "$r" unit) >/dev/null 2>&1 && echo \"role $r installed\" || echo \"role $r missing\";"; done
  cmd="$cmd command -v curl >/dev/null && echo curl-ok || echo curl-MISSING; command -v systemctl >/dev/null && echo systemd-ok || echo systemd-MISSING;"
  for r in $(roles_of "$d"); do cmd="$cmd test -d $(rf "$r" vol)/state && echo \"dir $r ok\" || echo \"dir $r missing\";"; done
  out="$(SSH_NOSTDIN=1 ssh_to "$ip" "$cmd" 2>&1 | redact)" || { echo "ERR ssh failed: $(echo "$out" | tr '\n' ' ')"; return 1; }
  printf '%s\n' "$out"
}

do_plan() {
  local d r
  echo "PLAN (offline; nothing is contacted). External dead-man through Healthchecks.io: one check per role, pinged from the Droplet only while the unit is active AND the state file is fresh."
  echo "ALLOWLIST (the only hosts this script can touch; anything else is refused): $ALLOWLIST"
  echo "Never touched: Droplet linkoraclemonad, firewall peridot-web, any non-Avalanche host."
  echo
  for d in $DROPLETS; do
    echo "[$d]  root@$(rf "$(roles_of "$d" | cut -d' ' -f1)" ip)   timer pilot-deadman.timer (every minute) -> pilot-deadman.service -> /usr/local/sbin/pilot-deadman"
    echo "  ping URLs   /etc/pilot/deadman.env (root, mode 600), written through a pipe from your shell variables"
    for r in $(roles_of "$d"); do
      echo "  role $r: pings variable $(rf "$r" var) | only if unit '$(rf "$r" unit)' is active and $(rf "$r" file) was written within $(rf "$r" bound) s"
    done
  done
  echo
  echo "Healthchecks.io settings to use (create these in the web UI, see grant-deadman.md): six checks named '[Avalanche] op1', '[Avalanche] op2', '[Avalanche] keeper', '[Avalanche] rebalancer', '[Avalanche] orderkeeper', '[Avalanche] dlmmkeeper'."
  echo "  Period 1 minute, Grace 5 minutes (rebalancer: 10 minutes). Notification: email, plus the Telegram integration of Healthchecks (see the .md for what that is). Only create dlmmkeeper's check once its unit exists."
  echo "  Detection time = bound + grace: about 8 minutes for op1/op2, 10 for keeper, 15 for the rebalancer, 7 for orderkeeper, 10 for dlmmkeeper."
  echo "The checker calls only: curl -fsS -m 10 --retry 2 -o /dev/null -K -   (URL on stdin) to an https://hc-ping.com URL from the env file. No body, no query, no host data. A role whose unit is not installed is skipped by apply."
  echo "Next: type the URLs into your shell with read -rs (grant-deadman.md), then  $0 apply all   then  $0 test all."
}

do_apply() {
  local target="$1" d r ip pre roles keys url rc=0 miss
  local dl; dl="$(targets "$target")" || return 2
  doc_crosscheck || return 1
  echo "APPLY: $dl  (installs a timer that only reads state and pings; it never touches a pilot unit)"
  # 1. read-only preflight of every Droplet first, then the URL variables for the roles found, BEFORE anything is written
  for d in $dl; do
    pre="$(installed_roles "$d")" || { echo "FAIL $d: preflight: $pre"; return 1; }
    case "$pre" in *systemd-ok*) ;; *) echo "FAIL $d: systemd not found on the host"; return 1;; esac
    case "$pre" in *curl-ok*) ;; *) echo "FAIL $d: curl is not installed on the host"; return 1;; esac
    roles=""
    for r in $(roles_of "$d"); do
      case "$pre" in
        *"role $r installed"*)
          if [ "$r" = dlmmkeeper ] && [ -z "${DEADMAN_URL_DLMMKEEPER:-}" ]; then echo "  $d: role dlmmkeeper has a unit but DEADMAN_URL_DLMMKEEPER is not set: skipped (create its check, set the variable, re-run apply)"; continue; fi
          case "$pre" in *"dir $r ok"*) roles="$roles $r";; *) echo "FAIL $d: unit of $r exists but $(rf "$r" vol)/state is missing"; return 1;; esac;;
        *) echo "  $d: role $r has no unit on the host: skipped (no check needed for it)";;
      esac
    done
    roles="${roles# }"
    [ -n "$roles" ] || { echo "FAIL $d: no role unit installed on the host; nothing to monitor"; return 1; }
    eval "ROLES_$d=\"$roles\""
    for r in $roles; do
      local v; v="$(rf "$r" var)"; url="${!v:-}"
      [ -n "$url" ] || { echo "FAIL $d: $v is not set in YOUR shell (type it with read -rs, see grant-deadman.md); nothing was changed on any host"; return 1; }
      printf '%s' "$url" | grep -Eq "$URL_RE" || { echo "FAIL $d: $v does not look like https://hc-ping.com/<uuid> (value not shown); nothing was changed on any host"; return 1; }
    done
    echo "  $d: roles to monitor: $roles   (curl present, state directories present)"
  done
  confirm_word DEADMAN "Type DEADMAN to install the dead-man timer on: $dl : " || { echo "not confirmed; nothing changed"; return 1; }
  for d in $dl; do
    eval "roles=\$ROLES_$d"
    ip="$(rf "$(echo "$roles" | cut -d' ' -f1)" ip)"
    echo "--- $d ($ip)  roles: $roles"
    keys=""; local lines=""
    for r in $roles; do local v; v="$(rf "$r" var)"; keys="$keys $v"; lines="$lines$v=${!v}"$'\n'; done
    # a. URLs: values only on stdin
    if printf '%s' "$lines" | ssh_to "$ip" "$(env_merge_cmd $keys)" 2>&1 | redact | sed 's/^/  /'; then :; else echo "  FAIL $d: env write"; rc=1; continue; fi
    # b. checker, c. units, d. timer
    checker_script "$(roles_lines "$roles")" | ssh_to "$ip" "set -e; cat > /usr/local/sbin/pilot-deadman.new; bash -n /usr/local/sbin/pilot-deadman.new; chown root:root /usr/local/sbin/pilot-deadman.new; chmod 755 /usr/local/sbin/pilot-deadman.new; mv /usr/local/sbin/pilot-deadman.new /usr/local/sbin/pilot-deadman; echo checker installed" 2>&1 | redact | sed 's/^/  /' || { echo "  FAIL $d: checker install"; rc=1; continue; }
    service_unit | ssh_to "$ip" "cat > /etc/systemd/system/pilot-deadman.service && chmod 644 /etc/systemd/system/pilot-deadman.service && echo service installed" 2>&1 | sed 's/^/  /' || { echo "  FAIL $d: service install"; rc=1; continue; }
    timer_unit | ssh_to "$ip" "cat > /etc/systemd/system/pilot-deadman.timer && chmod 644 /etc/systemd/system/pilot-deadman.timer && systemctl daemon-reload && systemctl enable --now pilot-deadman.timer && echo \"timer: \$(systemctl is-enabled pilot-deadman.timer) / \$(systemctl is-active pilot-deadman.timer)\"" 2>&1 | sed 's/^/  /' || { echo "  FAIL $d: timer install"; rc=1; continue; }
  done
  echo "Done (rc=$rc). Next: $0 test $target  (sends ONE ping per role), then look at the checks in Healthchecks: they turn green."
  return $rc
}

do_test() {
  local target="$1" d ip rc=0 out
  local dl; dl="$(targets "$target")" || return 2
  doc_crosscheck || return 1
  echo "TEST: the checker runs once per Droplet in verbose mode: ONE ping per role whose conditions hold; a role whose conditions fail says why and sends nothing"
  for d in $dl; do
    ip="$(rf "$(roles_of "$d" | cut -d' ' -f1)" ip)"
    if out="$(SSH_NOSTDIN=1 ssh_to "$ip" "/usr/local/sbin/pilot-deadman --once" 2>&1 | redact)"; then echo "PASS $d ($ip):"; else echo "FAIL $d ($ip):"; rc=1; fi
    echo "$out" | sed 's/^/    /'
  done
  return $rc
}

do_status() {
  local target="$1" d ip
  local dl; dl="$(targets "$target")" || return 2
  doc_crosscheck || return 1
  for d in $dl; do
    ip="$(rf "$(roles_of "$d" | cut -d' ' -f1)" ip)"
    echo "--- $d ($ip)"
    SSH_NOSTDIN=1 ssh_to "$ip" "echo \"timer: \$(systemctl is-enabled pilot-deadman.timer 2>&1) / \$(systemctl is-active pilot-deadman.timer 2>&1)\"; systemctl list-timers pilot-deadman.timer --no-pager 2>&1 | head -3; echo \"env file: \$(stat -c '%a %U' /etc/pilot/deadman.env 2>&1), \$(grep -c '^DEADMAN_URL_' /etc/pilot/deadman.env 2>/dev/null) URL line(s)\"; echo 'last log lines (only reasons for NOT pinging are logged in normal runs):'; journalctl -u pilot-deadman -n 6 --no-pager -o cat 2>&1" 2>&1 | redact | sed 's/^/  /' || true
  done
}

do_remove() {
  local target="$1" d ip rc=0
  local dl; dl="$(targets "$target")" || return 2
  doc_crosscheck || return 1
  echo "REMOVE the dead-man from: $dl. Pause the matching checks in Healthchecks FIRST, or they will alert."
  confirm_word REMOVE "Type REMOVE to continue: " || { echo "not confirmed; nothing changed"; return 1; }
  for d in $dl; do
    ip="$(rf "$(roles_of "$d" | cut -d' ' -f1)" ip)"
    echo "--- $d ($ip)"
    SSH_NOSTDIN=1 ssh_to "$ip" "systemctl disable --now pilot-deadman.timer 2>&1 | tail -1; rm -f /etc/systemd/system/pilot-deadman.timer /etc/systemd/system/pilot-deadman.service /usr/local/sbin/pilot-deadman; (shred -u /etc/pilot/deadman.env 2>/dev/null || rm -f /etc/pilot/deadman.env); systemctl daemon-reload; echo removed" 2>&1 | redact | sed 's/^/  /' || { echo "  FAIL $d"; rc=1; }
  done
  return $rc
}

main() {
  local mode="plan" target="" a
  for a in "$@"; do case "$a" in plan|apply|test|status|remove) mode="$a";; -h|--help) sed -n '2,/^set -euo/p' "$0" | sed '$d'; return 0;; *) [ -z "$target" ] && target="$a" || { echo "unexpected argument: $a" >&2; return 2; };; esac; done
  case "$mode" in
    plan) do_plan;;
    apply|test|status|remove) [ -n "$target" ] || { echo "$mode needs a host (one of: $DROPLETS, all)" >&2; return 2; }; "do_$mode" "$target";;
  esac
}
if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; fi
