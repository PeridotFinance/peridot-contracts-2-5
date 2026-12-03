#!/usr/bin/env bash
# grant-telegram-alerts.sh : switch the alert channel of every pilot host from "log" to Telegram (ONE bot shared by all chains; every message starts with "[Avalanche]"), credentials in the HOST environment only.
#
#   plan                (default) offline. Prints, per host: address, env file, variable names, config file, current/target channel and prefix, unit, test command. No ssh.
#   apply <host|all>    needs TELEGRAM_BOT_TOKEN and TELEGRAM_CHAT_ID in YOUR shell environment and the typed word APPLY. Per host:
#                         1. writes the two variables into the host's env file (root, mode 600) THROUGH A PIPE (never argv, never printed, nothing else in the file
#                            is read back or printed; the file is rewritten via a temp file and an atomic rename, owner and mode kept),
#                         2. sets alerts.channel = "telegram" and alerts.prefix = "[Avalanche]" in the host's config (host.json) with a python3 JSON rewrite (a .bak-pre-telegram copy is kept),
#                         3. verifies (counts only: both variables present, channel is telegram).
#                       The running process keeps its OLD configuration until it is restarted. RECOMMENDED: do NOT restart here; run grant-alert-rollout.sh next, whose single
#                       restart brings the new image up with Telegram and the prefix. Restart here is a separate explicit flag: --restart (restarts a unit ONLY if it is
#                       already active; it never starts a stopped unit, because starting a unit lets its process sign).
#   check <host|all>    read-only over ssh, prints per host: alerts.channel, alerts.prefix, how many of the two Telegram variables the env file holds (counts only), unit state.
#                       Exit 1 if any host is not channel=telegram, has no prefix or lacks a variable. Run it after every stage-host.sh / orderkeeper-host.sh stage.
#   test <host|all>     sends ONE test alert per host THROUGH THAT HOST'S OWN alert code: a throwaway container of the host's image, the host's env file and
#                       config, the image's compiled createSink -> TelegramSink. It does not use the running process and sends nothing to the chain.
#   chat-id             helper: lists the chat ids that have messaged your new bot (token read from TELEGRAM_BOT_TOKEN, passed to curl on stdin, never printed).
#
#   hosts: op1 op2 keeper rebalancer orderkeeper dlmmkeeper        (dlmmkeeper runs on the pilot-orderkeeper Droplet)
#   env:   PILOT_SSH_KEY (default ~/.ssh/peridot-pilot_ed25519)   SSH_BIN (test stub).  There is NO way to point it at another address: see ALLOWLIST below.
# See grant-telegram-alerts.md. This script signs nothing and sends nothing to a chain. Run it from your Mac, never under `set -x`.
set -euo pipefail
case $- in *x*) echo "refusing to run under xtrace (set -x)" >&2; exit 2;; esac

SSH_BIN="${SSH_BIN:-ssh}"
KEY="${PILOT_SSH_KEY:-$HOME/.ssh/peridot-pilot_ed25519}"
HOSTS_ALL="op1 op2 keeper rebalancer orderkeeper dlmmkeeper"
ALERT_PREFIX="[Avalanche]"   # the label the sink puts in front of every message (one bot, several chains); fixed here on purpose

# ---- per-host facts (IPs: docs/deployment-handoffs/avalanche-pilot-hosts.md and avalanche-order-keeper.md; env names and units: the code and deploy scripts of each package)
hf() { # host field
  local h="$1" f="$2" v="" ip role envf unit vol img pre kind ctr
  case "$h" in
    op1)         ip=188.166.161.148; role=op1;         envf=/etc/pilot/op1.env;         unit=pilot;                 vol=/mnt/pilot_op1_data;         img=pilot-operator:local;     pre=OPERATOR;     kind=operator;  ctr=pilot;;
    op2)         ip=164.92.141.163;  role=op2;         envf=/etc/pilot/op2.env;         unit=pilot;                 vol=/mnt/pilot_op2_data;         img=pilot-operator:local;     pre=OPERATOR;     kind=operator;  ctr=pilot;;
    keeper)      ip=68.183.219.154;  role=keeper;      envf=/etc/pilot/keeper.env;      unit=pilot;                 vol=/mnt/pilot_keeper_data;      img=pilot-operator:local;     pre=OPERATOR;     kind=operator;  ctr=pilot;;
    rebalancer)  ip=139.59.209.151;  role=rebalancer;  envf=/etc/pilot/rebalancer.env;  unit=pilot;                 vol=/mnt/pilot_rebalancer_data;  img=pilot-operator:local;     pre=OPERATOR;     kind=operator;  ctr=pilot;;
    orderkeeper) ip=104.248.42.205;  role=orderkeeper; envf=/etc/pilot/orderkeeper.env; unit=pilot-order-keeper;   vol=/mnt/pilot_orderkeeper_data; img=pilot-order-keeper:local; pre=ORDER_KEEPER; kind=sink-channel; ctr=order-keeper;;
    dlmmkeeper)  ip=104.248.42.205;  role=dlmmkeeper;  envf=/etc/pilot/dlmmkeeper.env;  unit=pilot-dlmm-keeper;    vol=/mnt/pilot_dlmmkeeper_data;  img=pilot-dlmm-keeper:local;  pre=DLMM_KEEPER;  kind=sink-channel; ctr=dlmm-keeper;;
    *) echo "unknown host '$h' (one of: $HOSTS_ALL, or all)" >&2; return 2;;
  esac
  case "$f" in ip) v="$ip";; envf) v="$envf";; unit) v="$unit";; vol) v="$vol";; img) v="$img";; pre) v="$pre";; kind) v="$kind";; ctr) v="$ctr";;
    cfg) v="$vol/config/host.json";; tokvar) v="${pre}_ALERT_TELEGRAM_TOKEN";; chatvar) v="${pre}_ALERT_TELEGRAM_CHAT_ID";; esac
  printf '%s' "$v"
}

# ---- HARD ALLOWLIST: the Avalanche pilot hosts only (name:IP, from docs/deployment-handoffs/avalanche-pilot-hosts.md; the order keeper / DLMM keeper host from
# avalanche-order-keeper.md). Every ssh goes through ssh_to, which refuses an address that is not exactly one of these. The Droplet "linkoraclemonad", the
# firewall "peridot-web" and every other host are NOT in the list and cannot be reached with this script.
ALLOWLIST="op1:188.166.161.148 op2:164.92.141.163 keeper:68.183.219.154 rebalancer:139.59.209.151 orderkeeper:104.248.42.205 dlmmkeeper:104.248.42.205"
allowed_ip() { local e; for e in $ALLOWLIST; do [ "${e#*:}" = "$1" ] && return 0; done; return 1; }
doc_crosscheck() { # if the committed docs are next to this script's repo, every allowlisted IP must appear in them (by name for the four pilot roles)
  local d="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." 2>/dev/null && pwd)/docs/deployment-handoffs" e n i
  [ -f "$d/avalanche-pilot-hosts.md" ] || { echo "note: hosts doc not found next to this script; relying on the embedded allowlist only" >&2; return 0; }
  for e in $ALLOWLIST; do n="${e%%:*}"; i="${e#*:}"
    case "$n" in
      op1|op2|keeper|rebalancer) grep -q "$i" "$d/avalanche-pilot-hosts.md" && grep -q "pilot-$n" "$d/avalanche-pilot-hosts.md" || { echo "REFUSING: allowlisted $n $i is not in avalanche-pilot-hosts.md" >&2; return 1; };;
      orderkeeper|dlmmkeeper) grep -q "$i" "$d/avalanche-order-keeper.md" 2>/dev/null || { echo "REFUSING: allowlisted $n $i is not in avalanche-order-keeper.md" >&2; return 1; };;
    esac
  done
}

redact() { sed -E 's#(https?|wss?)://[^[:space:]"'"'"')]+#<url-redacted>#g; s#bot[0-9]{6,}:[A-Za-z0-9_-]{20,}#bot<token-redacted>#g'; }
ssh_to() { local ip="$1"; shift; allowed_ip "$ip" || { echo "REFUSING: $ip is not an Avalanche pilot host in the allowlist" >&2; return 97; }; "$SSH_BIN" ${SSH_NOSTDIN:+-n} -i "$KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=15 -o StrictHostKeyChecking=accept-new "root@$ip" "$@"; }

targets() { if [ "$1" = all ]; then echo "$HOSTS_ALL"; else hf "$1" ip >/dev/null || return 2; echo "$1"; fi; }

# ---- the python that rewrites alerts.channel and alerts.prefix on the host (path, channel and prefix from argv, the script itself from stdin; no secret)
PY_SETALERTS='
import json, os, shutil, sys, tempfile
path, channel, prefix = sys.argv[1], sys.argv[2], sys.argv[3]
st = os.stat(path)
d = json.load(open(path))
a = d.get("alerts")
if not isinstance(a, dict) or "channel" not in a:
    print("FAIL no alerts.channel key in " + path + ": nothing changed"); sys.exit(3)
old, oldp = a["channel"], a.get("prefix")
if old != channel or oldp != prefix:
    bak = path + ".bak-pre-telegram"
    if not os.path.exists(bak): shutil.copy2(path, bak)
    a["channel"] = channel
    a["prefix"] = prefix
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".host.json.")
    with os.fdopen(fd, "w") as f: json.dump(d, f, indent=2); f.write("\n")
    os.chown(tmp, st.st_uid, st.st_gid); os.chmod(tmp, st.st_mode & 0o777)
    os.replace(tmp, path)
print("alerts.channel: %s -> %s ; alerts.prefix: %s -> %s" % (old, channel, oldp, prefix))
'

# ---- read-only remote check (stdin = this python): channel, prefix, count of the two variables in the env file (never the values)
PY_CHECK='
import json, sys
cfgp, envp, tv, cv = sys.argv[1:5]
try:
    a = json.load(open(cfgp)).get("alerts", {})
    ch, px = a.get("channel", "?"), a.get("prefix", "")
except Exception as e:
    ch, px = "unreadable", ""
n = 0
try:
    for line in open(envp):
        for k in (tv, cv):
            if line.startswith(k + "=") and len(line.strip()) > len(k) + 1: n += 1
except Exception:
    n = -1
print("channel=%s prefix=%s vars=%d" % (ch, px, n))
'

# ---- the JS the TEST runs inside the host's own image (stdin to `node -`); it uses the image's compiled createSink, i.e. the code the process itself uses
test_js() { # host
  local h="$1" kind aud arg
  kind="$(hf "$h" kind)"
  if [ "$kind" = operator ]; then aud="monitor-operator"; arg="cfg"; else aud="keeper-operator"; arg="cfg.alerts.channel, process.env, cfg.alerts.prefix"; fi
  cat <<JS
const fs = require("fs");
const cfg = JSON.parse(fs.readFileSync(process.env.CFG_PATH, "utf8"));
const ch = cfg.alerts && cfg.alerts.channel;
console.log("PREFIX " + JSON.stringify((cfg.alerts && cfg.alerts.prefix) || ""));
if (ch !== "telegram") { console.log("FAIL alerts.channel in the host config is '" + ch + "', not telegram (run apply first)"); process.exit(3); }
const { createSink } = require("/app/dist/src/alerts");
let sink; try { sink = createSink(${arg}); } catch (e) { console.log("FAIL " + String(e && e.message || e)); process.exit(4); }
sink.send({ kind: "action", key: "test:alert", severity: "info", audience: "${aud}", text: "TEST ALERT (one message) from pilot host '$h' at " + new Date().toISOString() + ". If you read this, the Telegram sink of this host works." })
  .then(() => { console.log("SENT"); }, (e) => { console.log("FAIL " + String(e && e.message || e).replace(/bot[0-9]+:[A-Za-z0-9_-]+/g, "bot<token-redacted>")); process.exit(1); });
JS
}
test_cmd() { # host -> the exact remote command (stdin = the JS)
  local h="$1"
  echo "docker run --rm -i --user 1000:1000 --read-only --tmpfs /tmp --cap-drop ALL --security-opt no-new-privileges --env-file $(hf "$h" envf) -e CFG_PATH=/data/config/host.json -v $(hf "$h" vol):/data:ro --entrypoint node $(hf "$h" img) -"
}

# ---- the remote command that merges the two variables into the env file; the VALUES arrive on stdin only
env_merge_cmd() { # host
  local h="$1" f tv cv
  f="$(hf "$h" envf)"; tv="$(hf "$h" tokvar)"; cv="$(hf "$h" chatvar)"
  # temp file in the same directory, same owner and mode, atomic rename; the old file is never printed
  printf '%s' "set -e; umask 077; f=$f; mkdir -p \$(dirname \$f); [ -e \$f ] || { : > \$f; chmod 600 \$f; }; n=\$(mktemp \$f.new.XXXXXX); t=\$(mktemp \$f.tmp.XXXXXX); cat > \$n; { grep -v -e '^${tv}=' -e '^${cv}=' \$f || true; cat \$n; } > \$t; chown --reference=\$f \$t; chmod 600 \$t; mv \$t \$f; shred -u \$n 2>/dev/null || rm -f \$n; echo \"env: \$(grep -c '^${tv}=' \$f) token line, \$(grep -c '^${cv}=' \$f) chat id line, mode \$(stat -c %a \$f), owner \$(stat -c %U \$f)\""
}

valid_creds() {
  : "${TELEGRAM_BOT_TOKEN:?TELEGRAM_BOT_TOKEN must be set in YOUR shell environment (see the .md for the BotFather steps)}"
  : "${TELEGRAM_CHAT_ID:?TELEGRAM_CHAT_ID must be set in YOUR shell environment}"
  [[ "$TELEGRAM_BOT_TOKEN" =~ ^[0-9]{6,}:[A-Za-z0-9_-]{30,}$ ]] || { echo "TELEGRAM_BOT_TOKEN does not look like a bot token (digits:letters); not printing it" >&2; return 2; }
  [[ "$TELEGRAM_CHAT_ID" =~ ^-?[0-9]{5,}$ ]] || { echo "TELEGRAM_CHAT_ID must be a number (a group id starts with -)" >&2; return 2; }
}

confirm_word() { # word prompt   (reads the operator's keyboard; no bypass)
  [ -t 0 ] || { echo "stdin is not a terminal: the confirmation must be typed by the operator; refusing" >&2; return 1; }
  local ans; printf '%s' "$2"; read -r ans
  [ "$ans" = "$1" ]
}

do_plan() {
  echo "PLAN (offline; nothing is contacted). ONE bot for all chains: the same TELEGRAM_BOT_TOKEN / TELEGRAM_CHAT_ID from YOUR shell are written into every host's env file through a pipe."
  echo "Every message starts with \"$ALERT_PREFIX\" (alerts.prefix in each host's config; the SINK adds it after masking). Other chains use the same bot and their own prefix."
  echo "ALLOWLIST (the only hosts this script can touch; anything else is refused): $ALLOWLIST"
  echo "Never touched: Droplet linkoraclemonad, firewall peridot-web, any non-Avalanche host."
  echo "Telegram sink: present in the code of ALL six roles (operator/src/alerts.ts, order-keeper/src/alerts.ts, dlmm-keeper/src/alerts.ts: TelegramSink). No role lacks one."
  local h
  for h in $HOSTS_ALL; do
    echo
    echo "[$h]  root@$(hf "$h" ip)  (ssh key $KEY)"
    echo "  env file     $(hf "$h" envf)  (root, mode 600)   variables: $(hf "$h" tokvar), $(hf "$h" chatvar)"
    echo "  config       $(hf "$h" cfg)   alerts.channel: log -> telegram, alerts.prefix -> $ALERT_PREFIX  (set by python3 on the host; backup host.json.bak-pre-telegram)"
    echo "  unit         $(hf "$h" unit)   image $(hf "$h" img)   (restart = separate flag --restart; only if the unit is already active)"
    echo "  test command ssh ... \"$(test_cmd "$h")\"   (stdin: a small JS that calls the image's createSink and sends ONE message)"
  done
  echo
  echo "ORDER OF WORK: apply <host> (variables first, channel and prefix second, NO restart)  ->  grant-alert-rollout.sh apply <host> (new image, ONE restart: Telegram and prefix take effect)  ->  test <host>  ->  check all."
  echo "Why the committed configs keep channel log: a process started with channel telegram and a missing variable REFUSES TO START (exit 78) and systemd restarts it every 10 s, so a stage on a host without the variables would stop a liquidator; a stage that turns Telegram off only loses alerts, and 'check' / the status script flag it."
  echo "So: stage-host.sh / orderkeeper-host.sh stage overwrite host.json from the committed config (channel log, prefix [Avalanche]). After ANY stage run: apply <host> again (idempotent), then check <host>."
  echo "The non-fatal sink (a Telegram outage cannot stall a cycle) is in the image that grant-alert-rollout.sh builds; before that rollout the operator and order-keeper hosts run an image whose AlertManager does not catch a failing send. Do the rollout right after apply."
  echo "Next: export TELEGRAM_BOT_TOKEN / TELEGRAM_CHAT_ID in your shell (read -rs, not on a command line), then  $0 apply <host>."
}

do_apply() {
  local target="$1" restart="$2" h ip unit rc=0
  targets "$target" >/dev/null || return 2
  doc_crosscheck || return 1
  valid_creds
  echo "APPLY: $(targets "$target" | tr '\n' ' ')   restart=$restart"
  echo "NOTE: without --restart the running processes keep channel log until grant-alert-rollout.sh restarts them (one restart per host, new image with the non-fatal sink and the prefix)."
  echo "This edits $(echo $(targets "$target") | wc -w | tr -d ' ') host(s): env file (credentials) and alerts.channel. It does not start anything."
  confirm_word APPLY "Type APPLY to continue: " || { echo "not confirmed; nothing changed"; return 1; }
  for h in $(targets "$target"); do
    ip="$(hf "$h" ip)"; unit="$(hf "$h" unit)"
    echo "--- $h ($ip)"
    local pre; pre="$(SSH_NOSTDIN=1 ssh_to "$ip" "test -f $(hf "$h" cfg) && echo cfg-ok || echo cfg-MISSING; test -d \$(dirname $(hf "$h" envf)) && echo envdir-ok || echo envdir-MISSING; systemctl cat $unit >/dev/null 2>&1 && echo unit-installed || echo unit-NOT-INSTALLED" 2>&1 | redact)" || true
    echo "  $(echo "$pre" | tr '\n' ' ')"
    case "$pre" in *cfg-ok*) ;; *) echo "  FAIL $h: no config on the host (not staged yet?): skipped, nothing changed"; rc=1; continue;; esac
    # 1. credentials: values only on stdin
    if printf '%s=%s\n%s=%s\n' "$(hf "$h" tokvar)" "$TELEGRAM_BOT_TOKEN" "$(hf "$h" chatvar)" "$TELEGRAM_CHAT_ID" | ssh_to "$ip" "$(env_merge_cmd "$h")" 2>&1 | redact | sed 's/^/  /'; then :; else echo "  FAIL $h: env write"; rc=1; continue; fi
    # 2. channel
    printf '%s' "$PY_SETALERTS" | ssh_to "$ip" "python3 - $(hf "$h" cfg) telegram '$ALERT_PREFIX'" 2>&1 | redact | sed 's/^/  config: /' || { echo "  FAIL $h: config edit"; rc=1; continue; }
    # 3. restart (only an active unit)
    if [ "$restart" = 1 ]; then
      local st; st="$(SSH_NOSTDIN=1 ssh_to "$ip" "systemctl is-active $unit" 2>&1 | redact | head -1)" || true
      if [ "$st" = active ]; then
        SSH_NOSTDIN=1 ssh_to "$ip" "systemctl restart $unit; sleep 8; echo \"unit after restart: \$(systemctl is-active $unit)\"" 2>&1 | redact | sed 's/^/  /'
      else
        echo "  unit is '$st': NOT started (starting a unit lets its process sign; that is a separate decision). The new channel takes effect when you start it."
      fi
    else
      echo "  not restarted: the running process still has channel log. Next: grant-alert-rollout.sh apply $h (one restart, new image). Without a rollout: apply $h --restart."
    fi
  done
  return $rc
}

do_test() {
  local target="$1" h ip rc=0 out
  targets "$target" >/dev/null || return 2
  doc_crosscheck || return 1
  echo "TEST: ONE alert per host, through each host's own alert code (throwaway container of the host's image; nothing is sent to a chain)"
  for h in $(targets "$target"); do
    ip="$(hf "$h" ip)"
    if out="$(test_js "$h" | ssh_to "$ip" "$(test_cmd "$h")" 2>&1 | redact | tail -3)" && [ "$(echo "$out" | tail -1)" = SENT ]; then echo "PASS $h ($ip): SENT, config prefix $(echo "$out" | sed -n 's/^PREFIX //p' | head -1) (check your Telegram chat for one message from this host; with the new image it starts with $ALERT_PREFIX)"
    else echo "FAIL $h ($ip): $(echo "$out" | tr '\n' ' ')"; rc=1; fi
  done
  return $rc
}

do_check() {
  local target="$1" h ip out rc=0 ch px nv
  targets "$target" >/dev/null || return 2
  doc_crosscheck || return 1
  echo "CHECK (read-only): alerts.channel, alerts.prefix and the number of Telegram variables in each host's env file (values are never read out)"
  for h in $(targets "$target"); do
    ip="$(hf "$h" ip)"
    out="$(printf '%s' "$PY_CHECK" | ssh_to "$ip" "python3 - $(hf "$h" cfg) $(hf "$h" envf) $(hf "$h" tokvar) $(hf "$h" chatvar)" 2>&1 | redact | tail -1)" || true
    ch="$(echo "$out" | sed -n 's/.*channel=\([^ ]*\).*/\1/p')"; px="$(echo "$out" | sed -n 's/.*prefix=\(.*\) vars=.*/\1/p')"; nv="$(echo "$out" | sed -n 's/.*vars=\(-*[0-9]*\).*/\1/p')"
    if [ "$ch" = telegram ] && [ "$px" = "$ALERT_PREFIX" ] && [ "$nv" = 2 ]; then echo "OK   $h ($ip): channel telegram, prefix $px, 2 of 2 variables"
    else echo "FAIL $h ($ip): channel '${ch:-?}' (want telegram), prefix '${px:-?}' (want $ALERT_PREFIX), variables ${nv:-?} of 2.  Fix: $0 apply $h   then restart through grant-alert-rollout.sh or  apply $h --restart  (raw: $out)"; rc=1; fi
  done
  return $rc
}

do_chatid() {
  : "${TELEGRAM_BOT_TOKEN:?TELEGRAM_BOT_TOKEN must be set in your shell}"
  echo "Chats that have messaged the bot (send it any message first; groups: add the bot, then write in the group):"
  printf 'url = "https://api.telegram.org/bot%s/getUpdates"\n' "$TELEGRAM_BOT_TOKEN" | curl -sS -K - \
    | python3 -c 'import json,sys
d=json.load(sys.stdin)
if not d.get("ok"): print("telegram said not ok:", d.get("description")); sys.exit(1)
seen={}
for u in d.get("result",[]):
    m=u.get("message") or u.get("channel_post") or u.get("my_chat_member") or {}
    c=m.get("chat") or {}
    if "id" in c: seen[c["id"]]=(c.get("type"), c.get("title") or c.get("username") or c.get("first_name"))
print("\n".join("chat id %s  type %s  name %s"%(k,v[0],v[1]) for k,v in seen.items()) or "none yet")'
}

main() {
  local mode="plan" target="" restart=0 a
  for a in "$@"; do case "$a" in plan|apply|test|check|chat-id) mode="$a";; --restart) restart=1;; -h|--help) sed -n '2,/^set -euo/p' "$0" | sed '$d'; return 0;; *) [ -z "$target" ] && target="$a" || { echo "unexpected argument: $a" >&2; return 2; };; esac; done
  case "$mode" in
    plan) do_plan;;
    apply) [ -n "$target" ] || { echo "apply needs a host (one of: $HOSTS_ALL, all)" >&2; return 2; }; do_apply "$target" "$restart";;
    test) [ -n "$target" ] || { echo "test needs a host (one of: $HOSTS_ALL, all)" >&2; return 2; }; do_test "$target";;
    check) [ -n "$target" ] || { echo "check needs a host (one of: $HOSTS_ALL, all)" >&2; return 2; }; do_check "$target";;
    chat-id) do_chatid;;
  esac
}
if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; fi
