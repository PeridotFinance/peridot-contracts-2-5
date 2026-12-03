#!/usr/bin/env bash
# grant-journal-cap: cap systemd-journald at 300M on the Avalanche pilot Droplets (op1/op2 write about 88k lines a day, 658 MB so far).
#   usage: grant-journal-cap.sh plan                    show what would be done (default; touches nothing)
#          grant-journal-cap.sh status                  read-only: journal size and free disk on every host
#          grant-journal-cap.sh apply <host|all>        write the drop-in, restart journald, vacuum to the cap (asks you to type CAP)
#   hosts: rebalancer orderkeeper keeper op2 op1 (this order for `all`, least critical first)
# What `apply` changes on a host: /etc/systemd/journald.conf.d/50-pilot-cap.conf (SystemMaxUse=300M, RuntimeMaxUse=300M), a restart of
# systemd-journald only (no pilot unit is touched or restarted), and `journalctl --vacuum-size=300M` (deletes the OLDEST journal files above the cap).
# It prints only sizes. Hard allowlist of the five Droplets by name AND address; no override. Never touches linkoraclemonad or any other host.
# Measured 30 Nov 2026: op1 817M, op2 859M, keeper 424M over 21 days (about 40 MB a day on op1/op2), rebalancer 30M, orderkeeper 174M; roots 22 to 26% of 24G.
# Consequence: 300M holds about 7 days on op1/op2, so `grant-host-status.sh` "last action" (it looks back 14 days) shows nothing for a host that has not
# acted in that time.
set -uo pipefail
KEY="${PILOT_SSH_KEY:-$HOME/.ssh/peridot-pilot_ed25519}"
CAP="300M"
ORDER="rebalancer orderkeeper keeper op2 op1"
ip_of() { case "$1" in
  op1) echo 188.166.161.148;; op2) echo 164.92.141.163;; keeper) echo 68.183.219.154;;
  rebalancer) echo 139.59.209.151;; orderkeeper) echo 104.248.42.205;; *) return 1;; esac; }
ssh_to() { # ssh_to <ip> <remote command>; stdin is passed through
  local ip="$1"; shift
  case "$ip" in 188.166.161.148|164.92.141.163|68.183.219.154|139.59.209.151|104.248.42.205) ;; *) echo "refused: $ip is not an allowlisted pilot host" >&2; return 2;; esac
  ssh -4 -i "$KEY" -o BatchMode=yes -o ConnectTimeout=15 -o ServerAliveInterval=10 -o ServerAliveCountMax=3 -o StrictHostKeyChecking=yes "root@$ip" "$@"
}
REMOTE_STATUS='echo "journal: $(journalctl --disk-usage 2>/dev/null | sed "s/.*take up //;s/ on disk.*//;s/[.]$//")"; echo "root disk: $(df -h / | awk "NR==2{print \$3\" used of \"\$2\" (\"\$5\")\"}")"; if [ -f /etc/systemd/journald.conf.d/50-pilot-cap.conf ]; then echo "cap file: present"; else echo "cap file: absent"; fi; echo "oldest entry: $(journalctl --no-pager -o short-iso 2>/dev/null | head -2 | tail -1 | cut -c1-25)"'
REMOTE_APPLY='set -e
mkdir -p /etc/systemd/journald.conf.d
printf "[Journal]\nSystemMaxUse=300M\nRuntimeMaxUse=300M\n" > /etc/systemd/journald.conf.d/50-pilot-cap.conf
chmod 644 /etc/systemd/journald.conf.d/50-pilot-cap.conf
systemctl restart systemd-journald
sleep 2
journalctl --vacuum-size=300M 2>&1 | tail -1
systemctl is-active systemd-journald'
status_one() { local h="$1" ip; ip="$(ip_of "$h")" || { echo "unknown host $h" >&2; return 2; }; echo "== $h ($ip)"; ssh_to "$ip" "$REMOTE_STATUS" 2>&1 | sed 's/^/   /'; }
unit_ok() { local h="$1" ip; ip="$(ip_of "$h")"; if [ "$h" = orderkeeper ]; then ssh_to "$ip" 'systemctl is-active pilot-order-keeper' 2>/dev/null; else ssh_to "$ip" 'systemctl is-active pilot' 2>/dev/null; fi; }
apply_one() {
  local h="$1" ip; ip="$(ip_of "$h")" || { echo "unknown host $h" >&2; return 2; }
  echo "== $h ($ip): BEFORE"; ssh_to "$ip" "$REMOTE_STATUS" 2>&1 | sed 's/^/   /'
  printf 'type CAP to cap the journal of %s at %s (journald restart + vacuum; no pilot unit is touched): ' "$h" "$CAP"; read -r a
  [ "$a" = CAP ] || { echo "not confirmed; stopped" >&2; return 1; }
  ssh_to "$ip" "$REMOTE_APPLY" 2>&1 | sed 's/^/   /'
  echo "== $h: AFTER"; ssh_to "$ip" "$REMOTE_STATUS" 2>&1 | sed 's/^/   /'
  local u; u="$(unit_ok "$h")"; echo "   pilot unit: ${u:-unknown}"
  [ "$u" = active ] || { echo "the pilot unit is not active after the change: STOP and check $h" >&2; return 1; }
}
MODE="${1:-plan}"
case "$MODE" in
  plan) echo "Would cap the journal at $CAP on, in this order: $ORDER"; echo "Per host: write /etc/systemd/journald.conf.d/50-pilot-cap.conf, restart systemd-journald, journalctl --vacuum-size=$CAP, then check the pilot unit is still active."; echo "Read-only look first: $0 status";;
  status) for h in $ORDER; do status_one "$h"; done;;
  apply)
    T="${2:-}"; [ -n "$T" ] || { echo "usage: $0 apply <host|all>" >&2; exit 2; }
    if [ "$T" = all ]; then for h in $ORDER; do apply_one "$h" || exit 1; done
    else case " $ORDER " in *" $T "*) apply_one "$T";; *) echo "unknown host $T (allowed: $ORDER)" >&2; exit 2;; esac; fi;;
  *) echo "usage: $0 [plan|status|apply <host|all>]" >&2; exit 2;;
esac
