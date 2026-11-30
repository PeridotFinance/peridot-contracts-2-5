#!/usr/bin/env bash
# grant-alert-rollout.sh : roll the PATCHED operator / order-keeper image (non-fatal alert sink + alerts.prefix "[Avalanche]") onto the Avalanche pilot hosts,
# one host at a time, ONE restart per host. This script never changes the alert channel and never writes a credential.
#
#   ORDER OF WORK (the one-restart design): 1) grant-telegram-alerts.sh apply <host>   (env variables FIRST, then channel + prefix in host.json; NO restart)
#                                          2) THIS script, apply <host>              (rebuild the image on the host, ONE restart: new image + telegram + prefix)
#                                          3) grant-telegram-alerts.sh test <host>    (one real message, through the host's own new image)
#   Doing 2 before 1 is safe but costs a second restart (apply --restart) and the host stays on "log" in between.
#
#   plan                (default) offline: prints the order, the source of the image, what each step does, the rollback.
#   apply <host|all>    per host, in the safe order below, each needing the typed word RESTART:
#                         preflight (read-only) -> [typed RESTART] -> keep the current image under a timestamped tag -> rebuild the image ON the host with the
#                         existing host script (bootstrap only: keeps the keystore, never touches host.json or the env file) -> systemctl restart -> verify.
#                       Stops at the first host that does not verify (the later hosts are not touched) and prints the rollback command.
#   rollback <host>     typed ROLLBACK: re-tags the kept image as the running tag, restarts the unit, verifies.
#
#   safe order (least critical first): rebalancer, orderkeeper, keeper (treasury), op2, op1
#   source of the images (branch AND content are checked before anything is touched):
#          OPERATOR_WORKTREE     (default ~/Peridot/.wt-bp-keepers)          branch feat/bp-dlmm-keepers   = the operator the hosts run (share-oracle wrapper + poke) plus the alert fix (2b2e7fe3) plus the prefix
#          ORDERKEEPER_WORKTREE  (default ~/Peridot/.wt-alert-orderkeeper)   branch fix/alert-sink-nonfatal-orderkeeper, on top of the deployed 3aa1c56b
#   env:   PILOT_SSH_KEY (default ~/.ssh/peridot-pilot_ed25519)   SSH_BIN / BOOTSTRAP_OPERATOR / BOOTSTRAP_ORDERKEEPER (test stubs)   VERIFY_WAIT (default 180)
# dlmmkeeper is not part of this rollout (its image is built by its own host script). No secret is read or printed by this script. It signs nothing and
# sends nothing to a chain. Never run under `set -x`.
set -euo pipefail
case $- in *x*) echo "refusing to run under xtrace (set -x)" >&2; exit 2;; esac

SSH_BIN="${SSH_BIN:-ssh}"
KEY="${PILOT_SSH_KEY:-$HOME/.ssh/peridot-pilot_ed25519}"
OPWT="${OPERATOR_WORKTREE:-$HOME/Peridot/.wt-bp-keepers}"
OP_BRANCH=feat/bp-dlmm-keepers
OK_BRANCH=fix/alert-sink-nonfatal-orderkeeper
OKWT="${ORDERKEEPER_WORKTREE:-$HOME/Peridot/.wt-alert-orderkeeper}"
ORDER="rebalancer orderkeeper keeper op2 op1"
STAMP="$(date -u +%Y%m%d%H%M%S)"
VERIFY_WAIT="${VERIFY_WAIT:-180}"

# ---- HARD ALLOWLIST: identical to grant-telegram-alerts.sh (Avalanche pilot hosts only; never linkoraclemonad, peridot-web or anything else)
ALLOWLIST="op1:188.166.161.148 op2:164.92.141.163 keeper:68.183.219.154 rebalancer:139.59.209.151 orderkeeper:104.248.42.205"
hf() { # host field
  local h="$1" f="$2" v="" ip unit ctr vol img kind pre
  case "$h" in
    op1)         ip=188.166.161.148; unit=pilot; ctr=pilot; vol=/mnt/pilot_op1_data;         img=pilot-operator:local;     kind=operator; pre=OPERATOR;;
    op2)         ip=164.92.141.163;  unit=pilot; ctr=pilot; vol=/mnt/pilot_op2_data;         img=pilot-operator:local;     kind=operator; pre=OPERATOR;;
    keeper)      ip=68.183.219.154;  unit=pilot; ctr=pilot; vol=/mnt/pilot_keeper_data;      img=pilot-operator:local;     kind=operator; pre=OPERATOR;;
    rebalancer)  ip=139.59.209.151;  unit=pilot; ctr=pilot; vol=/mnt/pilot_rebalancer_data;  img=pilot-operator:local;     kind=operator; pre=OPERATOR;;
    orderkeeper) ip=104.248.42.205;  unit=pilot-order-keeper; ctr=order-keeper; vol=/mnt/pilot_orderkeeper_data; img=pilot-order-keeper:local; kind=orderkeeper; pre=ORDER_KEEPER;;
    *) echo "unknown host '$h' (one of: $ORDER, or all; dlmmkeeper is not part of this rollout)" >&2; return 2;;
  esac
  case "$f" in ip) v="$ip";; unit) v="$unit";; ctr) v="$ctr";; vol) v="$vol";; img) v="$img";; kind) v="$kind";;
    envf) v="/etc/pilot/$h.env";; tokvar) v="${pre}_ALERT_TELEGRAM_TOKEN";; chatvar) v="${pre}_ALERT_TELEGRAM_CHAT_ID";; esac
  printf '%s' "$v"
}
allowed_ip() { local e; for e in $ALLOWLIST; do [ "${e#*:}" = "$1" ] && return 0; done; return 1; }
ssh_to() { local ip="$1"; shift; allowed_ip "$ip" || { echo "REFUSING: $ip is not an Avalanche pilot host in the allowlist" >&2; return 97; }
  "$SSH_BIN" -i "$KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=15 -o StrictHostKeyChecking=accept-new "root@$ip" "$@"; }
redact() { sed -E 's#(https?|wss?)://[^[:space:]"'"'"')]+#<url-redacted>#g; s#bot[0-9]{6,}:[A-Za-z0-9_-]{20,}#bot<token-redacted>#g'; }
targets() { if [ "$1" = all ]; then echo "$ORDER"; else hf "$1" ip >/dev/null || return 2; echo "$1"; fi; }
confirm_word() { # word prompt  (the operator's keyboard; no bypass)
  [ -t 0 ] || { echo "stdin is not a terminal: the confirmation must be typed by the operator; refusing" >&2; return 1; }
  local ans; printf '%s' "$2"; read -r ans; [ "$ans" = "$1" ]
}
doc_crosscheck() {
  local d e n i; d="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." 2>/dev/null && pwd)/docs/deployment-handoffs"
  [ -f "$d/avalanche-pilot-hosts.md" ] || { echo "note: hosts doc not found; relying on the embedded allowlist" >&2; return 0; }
  for e in $ALLOWLIST; do n="${e%%:*}"; i="${e#*:}"
    case "$n" in
      op1|op2|keeper|rebalancer) { grep -q "$i" "$d/avalanche-pilot-hosts.md" && grep -q "pilot-$n" "$d/avalanche-pilot-hosts.md"; } || { echo "REFUSING: $n $i is not in avalanche-pilot-hosts.md" >&2; return 1; };;
      orderkeeper) grep -q "$i" "$d/avalanche-order-keeper.md" 2>/dev/null || { echo "REFUSING: $n $i is not in avalanche-order-keeper.md" >&2; return 1; };;
    esac
  done
}

# ---- source of the image: the right branch, the right content, committed, checked before anything is touched
# (the operator on the hosts is feat/bp-dlmm-keepers: it knows the share-oracle wrapper and the poke. The old branch fix/alert-sink-nonfatal-operator predates them and must NOT be used.)
check_worktrees() { # host-list
  local h need_op=0 need_ok=0 br
  for h in $1; do case "$(hf "$h" kind)" in operator) need_op=1;; orderkeeper) need_ok=1;; esac; done
  if [ "$need_op" = 1 ]; then
    br="$(git -C "$OPWT" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
    [ "$br" = "$OP_BRANCH" ] || { echo "REFUSING: $OPWT is on '$br', not $OP_BRANCH (the operator the hosts run; the old fix/alert-sink-nonfatal-operator branch predates the share-oracle wrapper)" >&2; return 1; }
    git -C "$OPWT" merge-base --is-ancestor 2b2e7fe3 HEAD 2>/dev/null || { echo "REFUSING: the non-fatal alert sink commit 2b2e7fe3 is not in $OPWT" >&2; return 1; }
    grep -q "prefixProblem" "$OPWT/operator/src/alerts.ts" 2>/dev/null || { echo "REFUSING: $OPWT/operator/src/alerts.ts has no alerts.prefix support (the [Avalanche] prefix commit is missing)" >&2; return 1; }
    grep -q "private async deliver" "$OPWT/operator/src/alerts.ts" 2>/dev/null || { echo "REFUSING: $OPWT/operator/src/alerts.ts has no non-throwing deliver()" >&2; return 1; }
    grep -q "poke" "$OPWT/operator/src/config.ts" 2>/dev/null || { echo "REFUSING: $OPWT/operator does not contain the share-oracle poke code (wrong branch?)" >&2; return 1; }
    git -C "$OPWT" diff --quiet HEAD -- operator/src operator/package.json operator/package-lock.json operator/Dockerfile operator/scripts operator/tsconfig.build.json operator/config/hosts || { echo "REFUSING: uncommitted changes in $OPWT/operator" >&2; return 1; }
    OPCOMMIT="$(git -C "$OPWT" rev-parse --short HEAD)"
  fi
  if [ "$need_ok" = 1 ]; then
    br="$(git -C "$OKWT" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
    [ "$br" = "$OK_BRANCH" ] || { echo "REFUSING: $OKWT is on '$br', not $OK_BRANCH" >&2; return 1; }
    git -C "$OKWT" merge-base --is-ancestor 3aa1c56b HEAD 2>/dev/null || { echo "REFUSING: the deployed order keeper commit 3aa1c56b is not an ancestor of $OKWT HEAD (the build would not be the deployed code plus the alert changes)" >&2; return 1; }
    git -C "$OKWT" merge-base --is-ancestor 6845e659 HEAD 2>/dev/null || { echo "REFUSING: the non-fatal alert sink commit 6845e659 is not in $OKWT" >&2; return 1; }
    grep -q "prefixProblem" "$OKWT/order-keeper/src/alerts.ts" 2>/dev/null || { echo "REFUSING: $OKWT/order-keeper/src/alerts.ts has no alerts.prefix support (the [Avalanche] prefix commit is missing)" >&2; return 1; }
    git -C "$OKWT" diff --quiet HEAD -- order-keeper/src order-keeper/package.json order-keeper/package-lock.json order-keeper/Dockerfile order-keeper/scripts order-keeper/tsconfig.build.json order-keeper/config || { echo "REFUSING: uncommitted changes in $OKWT/order-keeper" >&2; return 1; }
    OKCOMMIT="$(git -C "$OKWT" rev-parse --short HEAD)"
  fi
}
commit_of() { case "$(hf "$1" kind)" in operator) echo "${OPCOMMIT:-?}";; orderkeeper) echo "${OKCOMMIT:-?}";; esac; }
bootstrap_cmd() { # host -> the host script (existing mechanics; bootstrap keeps the keystore and does not touch host.json or the env file)
  case "$(hf "$1" kind)" in
    operator) echo "${BOOTSTRAP_OPERATOR:-$OPWT/operator/deploy/bootstrap-droplet.sh} $1 $(hf "$1" ip)";;
    orderkeeper) echo "${BOOTSTRAP_ORDERKEEPER:-$OKWT/order-keeper/deploy/orderkeeper-host.sh} bootstrap $(hf "$1" ip)";;
  esac
}

# ---- remote probe (read-only; stdin = script; args: unit container volume image)
PROBE='
U="$1"; C="$2"; V="$3"; IMG="$4"; ENVF="$5"; TV="$6"; CV="$7"
echo "now=$(date -u +%s)"
echo "installed=$(systemctl cat "$U" >/dev/null 2>&1 && echo yes || echo no)"
echo "active=$(systemctl is-active "$U" 2>&1 | head -1)"
echo "enabled=$(systemctl is-enabled "$U" 2>&1 | head -1)"
echo "channel=$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))[\"alerts\"][\"channel\"])" "$V/config/host.json" 2>/dev/null || echo unreadable)"
echo "prefix=$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))[\"alerts\"].get(\"prefix\",\"\"))" "$V/config/host.json" 2>/dev/null || echo unreadable)"
tv=$(grep -c -e "^$TV=." -e "^$CV=." "$ENVF" 2>/dev/null || true); echo "telvars=${tv:-0}"
echo "imgid=$(docker image inspect -f "{{.Id}}" "$IMG" 2>/dev/null || echo none)"
echo "ctrimg=$(docker inspect -f "{{.Image}}" "$C" 2>/dev/null || echo none)"
echo "ctrstatus=$(docker inspect -f "{{.State.Status}}" "$C" 2>/dev/null || echo none)"
echo "ctrrestarts=$(docker inspect -f "{{.RestartCount}}" "$C" 2>/dev/null || echo 0)"
echo "nrestarts=$(systemctl show "$U" -p NRestarts --value 2>/dev/null)"
echo "since=$(date -d "$(systemctl show "$U" -p ActiveEnterTimestamp --value 2>/dev/null)" +%s 2>/dev/null)"
echo "state_newest=$(find "$V/state" -type f -printf "%T@\n" 2>/dev/null | sort -n | tail -1 | cut -d. -f1)"
echo "pending=$(python3 - "$V/state" <<PY 2>/dev/null || echo unreadable
import glob,json,sys
bad=[]
def walk(o,p,f):
    if isinstance(o,dict):
        for k,v in o.items():
            if k in ("pending","halted") and v: bad.append(f.split("/")[-1]+":"+p+k)
            walk(v,p+k+".",f)
for f in glob.glob(sys.argv[1]+"/*.json"):
    try: walk(json.load(open(f)),"",f)
    except Exception: pass
print(",".join(bad) if bad else "none")
PY
)"
echo "lastlog=$(journalctl -u "$U" -n 1 --no-pager -o short-iso 2>/dev/null | tail -1 | cut -c1-300)"
'
probe() { # host -> key=value lines
  local h="$1"
  printf '%s' "$PROBE" | ssh_to "$(hf "$h" ip)" "bash -s -- $(hf "$h" unit) $(hf "$h" ctr) $(hf "$h" vol) $(hf "$h" img) $(hf "$h" envf) $(hf "$h" tokvar) $(hf "$h" chatvar)" 2>&1 | redact
}
val() { printf '%s\n' "$1" | sed -n "s/^$2=//p" | head -1; }

do_plan() {
  echo "PLAN (offline). Rolls the patched alert code (non-fatal sink + alerts.prefix) onto the Avalanche pilot hosts. This script does NOT change the alert channel."
  echo "ALLOWLIST (the only hosts this script can touch): $ALLOWLIST"
  echo "Image source: $OPWT (branch $OP_BRANCH, the operator the hosts run: share-oracle wrapper and poke, plus the alert fix 2b2e7fe3 and the prefix) for rebalancer, keeper, op2, op1;"
  echo "              $OKWT (branch $OK_BRANCH, on top of the deployed 3aa1c56b) for orderkeeper. dlmmkeeper is not part of this rollout (its image is built by dlmm-keeper-host.sh)."
  echo "              Checked before anything is touched: branch, ancestor commits, alerts.prefix and the non-throwing deliver() present, no uncommitted change in src or config."
  echo
  echo "ONE RESTART PER HOST (order of work):"
  echo "  1 grant-telegram-alerts.sh apply <host>   env variables FIRST, then alerts.channel = telegram and alerts.prefix = [Avalanche] in host.json. NO --restart: the running process keeps its old in-memory settings."
  echo "  2 this script, apply <host>              rebuilds the image on the host (bootstrap only: host.json and the env file are not touched) and restarts the unit ONCE: the process comes up on the new image with Telegram and the prefix."
  echo "  3 grant-telegram-alerts.sh test <host>   ONE real message through the host's own (new) image."
  echo "  If the order is reversed nothing breaks: the host restarts on 'log' now and needs one more restart after apply (grant-telegram-alerts.sh apply <host> --restart)."
  echo "  Safety check built in: if a host's channel is already telegram but its env file lacks the two variables, this script REFUSES the host (the restarted process would exit 78 and loop every 10 s)."
  echo
  echo "Safe order and why (least critical first):"
  echo "  1 rebalancer   no liquidation or protection role; it acts at most hourly (minimum interval 3,600 s); a few minutes down changes nothing."
  echo "  2 orderkeeper  executes take-profit / stop-loss orders; down for about a minute means orders wait (the unit stops with 'docker stop -t 60' so a cycle in flight finishes)."
  echo "  3 keeper       treasury keeper: acts only on DEFAULT_EXHAUSTED after two evaluations 60 s apart; rare; restart is safe when no payment is pending (checked). It also runs the share-oracle poke loop where enabled."
  echo "  4 op2          liquidator 2. Only when op1 is active (checked), so one liquidator is always up."
  echo "  5 op1          liquidator 1, last, only when op2 verified active and has run a cycle."
  echo
  echo "Per host (apply): 1 read-only preflight over ssh: unit installed and active, host.json alerts.channel and alerts.prefix and the number of Telegram variables in the env file (counts only), state files hold no pending/halted marker"
  echo "                     (a restart between two transactions of a liquidation HALTS the executor by design, so a pending marker REFUSES the host), partner liquidator active (op1/op2)."
  echo "                  2 typed RESTART (per host)."
  echo "                  3 keeps the running image: docker tag <img> <img>-prev-$STAMP (the tag is printed; rollback uses it). The building step runs on a 1 GB host with the process running: swap exists (2 GiB), but watch memory."
  echo "                  4 existing host script, bootstrap only: ships the sources, 'docker build -t <img>' on the host, keystore exists -> nothing generated; host.json and the env file are NOT touched."
  echo "                  5 systemctl restart <unit>; waits up to ${VERIFY_WAIT}s and requires: unit active, container running on the NEW image id, the state file written after the restart (= a cycle ran), channel unchanged, no pending/halted marker."
  echo "                  6 writes /opt/pilot/alert-rollout-<host>.txt on the host (commit, previous tag, time). A failed verification stops the run and prints the rollback command."
  echo "Rollback: grant-alert-rollout.sh rollback <host>  (typed ROLLBACK): docker tag <img>-prev-<stamp> <img>; systemctl restart <unit>; verify. The previous image is the one without the prefix: with channel telegram it still sends (without the prefix)."
  echo
  local h
  for h in $ORDER; do echo "  $h  root@$(hf "$h" ip)  unit $(hf "$h" unit)  image $(hf "$h" img)  host script: $(bootstrap_cmd "$h")"; done
  echo
  echo "After the rollout: grant-telegram-alerts.sh test <host>, then grant-deadman.sh (the external dead-man). A later stage-host.sh / orderkeeper-host.sh stage rewrites host.json from the committed config (channel log): run grant-telegram-alerts.sh apply <host> again afterwards."
}

verify_host() { # host restart_epoch newimg  -> 0 ok
  local h="$1" t0="$2" newimg="$3" waited=0 out ok=0 why=""
  while [ "$waited" -le "$VERIFY_WAIT" ]; do
    out="$(probe "$h")" || true
    why=""
    [ "$(val "$out" active)" = active ] || why="unit not active ($(val "$out" active))"
    [ -z "$why" ] && [ "$(val "$out" ctrstatus)" = running ] || [ -n "$why" ] || why="container not running ($(val "$out" ctrstatus))"
    [ -z "$why" ] && [ "$(val "$out" ctrimg)" = "$newimg" ] || [ -n "$why" ] || why="container runs image $(val "$out" ctrimg), not the new $newimg"
    local sn; sn="$(val "$out" state_newest)"
    [ -z "$why" ] && { [ -n "$sn" ] && [ "$sn" -ge "$t0" ] 2>/dev/null; } || [ -n "$why" ] || why="no state write since the restart yet (a cycle has not completed)"
    if [ -z "$why" ]; then ok=1; break; fi
    sleep 10; waited=$((waited+10))
  done
  if [ "$ok" = 1 ]; then
    local ch pend nr; ch="$(val "$out" channel)"; pend="$(val "$out" pending)"; nr="$(val "$out" nrestarts)"
    echo "    PASS $h: active, container on the new image, state written $(( $(val "$out" state_newest) - t0 )) s after the restart (a cycle ran); last log: $(val "$out" lastlog)"
    echo "    channel now: $ch   pending/halted: $pend   systemd restarts: $nr"
    [ "$pend" = none ] || { echo "    FAIL $h: pending/halted marker present after the restart: $pend"; return 1; }
    [ "$ch" = "$CHANNEL_BEFORE" ] || { echo "    FAIL $h: alert channel changed ($CHANNEL_BEFORE -> $ch)"; return 1; }
    return 0
  fi
  echo "    FAIL $h: $why (after ${VERIFY_WAIT}s). Last log: $(val "$out" lastlog)"
  return 1
}

do_apply() {
  local target="$1" h ip unit img pre partner rc=0
  targets "$target" >/dev/null || return 2
  doc_crosscheck || return 1
  check_worktrees "$(targets "$target")" || return 1
  echo "APPLY: $(targets "$target" | tr '\n' ' ')  (order: $ORDER; the channel is not changed; one restart per host)"
  for h in $ORDER; do
    case " $(targets "$target" | tr '\n' ' ') " in *" $h "*) ;; *) continue;; esac
    ip="$(hf "$h" ip)"; unit="$(hf "$h" unit)"; img="$(hf "$h" img)"
    echo "=== $h ($ip) image from commit $(commit_of "$h")"
    pre="$(probe "$h")" || true
    echo "    preflight: installed=$(val "$pre" installed) active=$(val "$pre" active) enabled=$(val "$pre" enabled) channel=$(val "$pre" channel) prefix='$(val "$pre" prefix)' telegram-variables=$(val "$pre" telvars)/2 pending/halted=$(val "$pre" pending) image=$(val "$pre" imgid | cut -c1-19)"
    if [ "$(val "$pre" channel)" = telegram ] && [ "$(val "$pre" telvars)" != 2 ]; then echo "    FAIL $h: alerts.channel is telegram but the env file has $(val "$pre" telvars) of 2 Telegram variables: the restarted process would refuse to start (exit 78). Run grant-telegram-alerts.sh apply $h first; stopping"; return 1; fi
    if [ "$(val "$pre" channel)" = log ]; then echo "    note $h: still on channel log (grant-telegram-alerts.sh apply $h has not been run): this restart will not turn Telegram on; a second restart will be needed after apply."; fi
    [ "$(val "$pre" installed)" = yes ] || { echo "    FAIL $h: unit not installed; stopping"; return 1; }
    [ "$(val "$pre" active)" = active ] || { echo "    FAIL $h: unit is not active; this tool does not start a stopped process (use grant-host-status.sh --restart-inactive); stopping"; return 1; }
    [ "$(val "$pre" pending)" = none ] || { echo "    FAIL $h: pending/halted marker in the state ($(val "$pre" pending)): a restart now would halt it or hide a halt; clear it deliberately first; stopping"; return 1; }
    [ "$(val "$pre" channel)" != unreadable ] || { echo "    FAIL $h: cannot read host.json alerts.channel; stopping"; return 1; }
    [ "$(val "$pre" imgid)" != none ] || { echo "    FAIL $h: no current image $img on the host; stopping"; return 1; }
    CHANNEL_BEFORE="$(val "$pre" channel)"
    case "$h" in op1|op2) partner=op2; [ "$h" = op2 ] && partner=op1
      [ "$(val "$(probe "$partner")" active)" = active ] || { echo "    FAIL $h: the other liquidator ($partner) is not active; not restarting the only one; stopping"; return 1; };; esac
    confirm_word RESTART "    Type RESTART to rebuild the image on $h and restart its unit '$unit' (about 2 to 5 minutes; the process is stopped for the restart only): " || { echo "    not confirmed: $h left as it is; stopping"; return 1; }
    local prev="${img}-prev-$STAMP"
    ssh_to "$ip" "docker tag $img $prev && echo kept previous image as $prev" 2>&1 </dev/null | redact | sed 's/^/    /'
    echo "    building on the host: $(bootstrap_cmd "$h")"
    if ! $(bootstrap_cmd "$h") </dev/null 2>&1 | redact | sed 's/^/      /'; then echo "    FAIL $h: bootstrap failed; the running process and its image are unchanged (previous image kept as $prev); stopping"; return 1; fi
    local newimg; newimg="$(val "$(probe "$h")" imgid)"
    [ -n "$newimg" ] && [ "$newimg" != "$(val "$pre" imgid)" ] || { echo "    FAIL $h: the image id did not change after the build ($newimg); not restarting; stopping"; return 1; }
    local t0; t0="$(val "$(probe "$h")" now)"
    ssh_to "$ip" "systemctl restart $unit; echo restarted" 2>&1 </dev/null | redact | sed 's/^/    /'
    if verify_host "$h" "$t0" "$newimg"; then
      ssh_to "$ip" "printf 'commit %s\nrolled %s\nprevious image tag %s\nprevious image id %s\nnew image id %s\n' $(commit_of "$h") $STAMP $prev $(val "$pre" imgid) $newimg > /opt/pilot/alert-rollout-$h.txt" </dev/null 2>&1 | redact | sed 's/^/    /' || true
      echo "    OK $h done. Rollback if needed: $0 rollback $h  (kept: $prev)"
    else
      echo "    STOPPING. $h did not verify. Rollback: $0 rollback $h   (previous image: $prev). Later hosts were not touched."
      return 1
    fi
  done
  echo "ROLLOUT COMPLETE for: $(targets "$target" | tr '\n' ' '). Channel unchanged (as reported per host above). Next: grant-telegram-alerts.sh test <host> (and apply <host> first for any host that still said channel log)."
  return $rc
}

do_rollback() {
  local h="$1" ip unit img prev out t0
  targets "$h" >/dev/null || return 2; [ "$h" != all ] || { echo "rollback is per host" >&2; return 2; }
  doc_crosscheck || return 1
  ip="$(hf "$h" ip)"; unit="$(hf "$h" unit)"; img="$(hf "$h" img)"
  prev="$(ssh_to "$ip" "docker images --format '{{.Repository}}:{{.Tag}}' | grep '^${img}-prev-' | sort | tail -1" </dev/null 2>/dev/null | head -1)"
  [ -n "$prev" ] || { echo "no kept image ${img}-prev-* on $h: nothing to roll back to" >&2; return 1; }
  CHANNEL_BEFORE="$(val "$(probe "$h")" channel)"
  echo "ROLLBACK $h: $prev -> $img, then restart $unit (channel stays $CHANNEL_BEFORE)"
  confirm_word ROLLBACK "Type ROLLBACK to continue: " || { echo "not confirmed; nothing changed"; return 1; }
  ssh_to "$ip" "docker tag $prev $img && echo retagged" </dev/null 2>&1 | redact | sed 's/^/  /'
  out="$(probe "$h")"; t0="$(val "$out" now)"
  ssh_to "$ip" "systemctl restart $unit; echo restarted" </dev/null 2>&1 | redact | sed 's/^/  /'
  verify_host "$h" "$t0" "$(val "$(probe "$h")" imgid)"
}

main() {
  local mode=plan target="" a
  for a in "$@"; do case "$a" in plan|apply|rollback) mode="$a";; -h|--help) sed -n '2,/^set -euo/p' "${BASH_SOURCE[0]}" | sed '$d'; return 0;; *) if [ -z "$target" ]; then target="$a"; else echo "unexpected argument: $a" >&2; return 2; fi;; esac; done
  case "$mode" in
    plan) do_plan;;
    apply) [ -n "$target" ] || { echo "apply needs a host (one of: $ORDER, all)" >&2; return 2; }; do_apply "$target";;
    rollback) [ -n "$target" ] || { echo "rollback needs a host" >&2; return 2; }; do_rollback "$target";;
  esac
}
if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; fi
