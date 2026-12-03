#!/usr/bin/env bash
# grant-alchemy-rotate: rotate the Alchemy API key on the Avalanche pilot Droplets (env files + service restarts). Prepared 30 Nov 2026.
#
#   usage: grant-alchemy-rotate.sh plan                     what will happen, in order (default; touches nothing)
#          grant-alchemy-rotate.sh scan                     read-only: per host and env file, how many Alchemy URL lines and WHICH key (8-hex sha256 fingerprint only)
#          grant-alchemy-rotate.sh test                     read-only: asks Alchemy from each host with the NEW key (eth_blockNumber for every URL line); nothing is written
#          grant-alchemy-rotate.sh apply <host|all>         one host at a time: preflight, test the new key from the host, you type ROTATE, rewrite the env files,
#                                                           restart the active units, verify (unit active, a cycle ran, no pending marker, no auth errors, new key answers)
#          grant-alchemy-rotate.sh check-old                BEFORE you disable the old key: counts of the OLD key left on every host (env files, their backups, host configs)
#          grant-alchemy-rotate.sh local-scan               places on THIS laptop that still hold the OLD key (shell files and history, .env files, foundry.toml, Claude logs, git history of this repo)
#          grant-alchemy-rotate.sh cleanup <host|all>       AFTER the old key is disabled: delete the *.bak-pre-rotate copies (they hold the old key); you type CLEAN
#   hosts (order for `all`, least critical first): rebalancer orderkeeper keeper op2 op1
#
# TWO OLD KEYS were found on 30 Nov 2026 by `scan`: fingerprint 2b231e06 (rebalancer, orderkeeper) and 021ee574 (dlmmkeeper, keeper, op1, op2). `apply` replaces both with the one new key;
#          check-old and local-scan take both old keys in OLD_ALCHEMY_KEY separated by a comma. Disable BOTH in Alchemy (or confirm the second belongs to something else).
# SECRETS: the NEW key is read from the environment variable NEW_ALCHEMY_KEY and the OLD key (check-old, local-scan) from OLD_ALCHEMY_KEY. Set them WITHOUT echoing:
#          read -rs NEW_ALCHEMY_KEY; export NEW_ALCHEMY_KEY        (paste the bare key, the part after /v2/, then Enter)
# A key is sent to a host only on the ssh STANDARD INPUT, never on a command line, never printed, never written anywhere but the host's env file (root, mode 600).
# The scripts print only counts, file names and an 8-hex fingerprint of a key (sha256 prefix, not reversible).
#
# WHAT IS ROTATED (from the host docs and a read-only look on 30 Nov 2026): every line in /etc/pilot/<role>.env whose value contains "alchemy.com/v2/<key>", normally
# AVALANCHE_MAINNET_RPC_URL and AVALANCHE_LOGS_RPC_URL. Only the key segment is replaced, the rest of the line, the owner and the mode are kept. A copy of each file is kept once as
# <file>.bak-pre-rotate (mode 600, still holds the OLD key: `cleanup` removes it after the old key is disabled). No host.json is touched. Not `stage-host.sh`: it does not carry the key.
# ORDER FOR YOU: 1 create the new key in Alchemy (do not delete the old one)  2 `scan` and `test`  3 `apply all`  4 `grant-host-status.sh` (all PASS)  5 `check-old` and `local-scan`
#                6 update YOUR shell (the line that exports AVALANCHE_MAINNET_RPC_URL) to the new key  7 disable the old key in Alchemy  8 `cleanup all`
# Hard allowlist of the five Droplets by name AND address (no override). Never touches linkoraclemonad, peridot-web or any non-Avalanche host.
# Restart safety: a unit is restarted only if it is ACTIVE (a stopped unit is never started), no state file holds a non-null pending/halted marker (a restart between two transactions of a
# liquidation halts the executor by design), and for op1/op2 the OTHER liquidator is active.
set -uo pipefail
KEY="${PILOT_SSH_KEY:-$HOME/.ssh/peridot-pilot_ed25519}"
SSH_BIN="${SSH_BIN:-ssh}"
VERIFY_WAIT="${VERIFY_WAIT:-150}"
ORDER="rebalancer orderkeeper keeper op2 op1"

ip_of() { case "$1" in
  op1) echo 188.166.161.148;; op2) echo 164.92.141.163;; keeper) echo 68.183.219.154;;
  rebalancer) echo 139.59.209.151;; orderkeeper) echo 104.248.42.205;; *) return 1;; esac; }
roles_of() { case "$1" in orderkeeper) echo "orderkeeper dlmmkeeper";; *) echo "$1";; esac; }       # env/volume roles on a host
unit_of() { case "$1" in orderkeeper) echo pilot-order-keeper;; dlmmkeeper) echo pilot-dlmm-keeper;; *) echo pilot;; esac; }
partner_of() { case "$1" in op1) echo op2;; op2) echo op1;; *) echo "";; esac; }

ssh_to() { # ssh_to <ip> <remote command>; the caller's stdin is passed through
  local ip="$1"; shift
  case "$ip" in 188.166.161.148|164.92.141.163|68.183.219.154|139.59.209.151|104.248.42.205) ;; *) echo "refused: $ip is not an allowlisted pilot host" >&2; return 2;; esac
  "$SSH_BIN" -4 -i "$KEY" -o BatchMode=yes -o ConnectTimeout=15 -o ServerAliveInterval=10 -o ServerAliveCountMax=3 -o StrictHostKeyChecking=yes "root@$ip" "$@"
}

# ---- remote python: first stdin line = the key (may be empty), the rest of stdin = this code. Modes: scan | test | rewrite | count | clean
REMOTE_PY='
import sys, re, os, hashlib, glob, json, urllib.request, time
mode = sys.argv[1]; files = sys.argv[2:]
RE = re.compile(r"(alchemy\.com/v2/)([A-Za-z0-9_-]+)")
URL = re.compile(r"https?://[^\s\"\x27]+")
def fp(s): return hashlib.sha256(s.encode()).hexdigest()[:8]
K = k
if mode in ("test", "rewrite") and not re.fullmatch(r"[A-Za-z0-9_-]{16,80}", K):
    print("ERROR the key on stdin does not look like an Alchemy key"); sys.exit(3)
rc = 0
for f in files:
    try: lines = open(f).read().split("\n")
    except Exception as e: print("%s: unreadable (%s)" % (f, type(e).__name__)); rc = 1; continue
    hit = [(i, l) for i, l in enumerate(lines) if RE.search(l)]
    if mode == "scan":
        print("%s: alchemy_lines=%d key_fp=%s" % (f, len(hit), ",".join(sorted(set(fp(RE.search(l).group(2)) for _, l in hit))) or "-"))
    elif mode == "test":
        if not hit: print("%s: no alchemy line" % f); rc = 1
        for i, l in hit:
            name = l.split("=", 1)[0].replace("export ", "").strip()
            m = URL.search(l.split("=", 1)[1] if "=" in l else l)
            url = RE.sub(lambda mm: mm.group(1) + K, m.group(0)) if m else ""
            try:
                req = urllib.request.Request(url, data=json.dumps({"jsonrpc": "2.0", "id": 1, "method": "eth_blockNumber", "params": []}).encode(), headers={"content-type": "application/json", "user-agent": "pilot-rotate"})
                with urllib.request.urlopen(req, timeout=12) as r: j = json.loads(r.read())
                ok = "result" in j and int(j["result"], 16) > 0
                print("%s: %s -> %s" % (f, name, "OK block %d" % int(j["result"], 16) if ok else "ERROR %s" % str(j.get("error", {}).get("message", "no result"))[:60]))
                if not ok: rc = 1
            except Exception as e:
                code = getattr(e, "code", None)
                print("%s: %s -> FAIL %s%s" % (f, name, type(e).__name__, " http %s" % code if code else "")); rc = 1
    elif mode == "rewrite":
        if not hit: print("%s: no alchemy line, left alone" % f); rc = 1; continue
        st = os.stat(f); bak = f + ".bak-pre-rotate"
        olds = sorted(set(fp(RE.search(l).group(2)) for _, l in hit))
        if not os.path.exists(bak):
            fd = os.open(bak, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600); os.write(fd, "\n".join(lines).encode()); os.close(fd); os.chown(bak, st.st_uid, st.st_gid)
        for i, l in hit: lines[i] = RE.sub(lambda mm: mm.group(1) + K, l)
        tmp = f + ".rot.%d" % os.getpid(); fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600); os.write(fd, "\n".join(lines).encode()); os.close(fd)
        os.chmod(tmp, st.st_mode & 0o7777); os.chown(tmp, st.st_uid, st.st_gid); os.replace(tmp, f)
        print("%s: changed_lines=%d old_fp=%s new_fp=%s mode=%o" % (f, len(hit), ",".join(olds), fp(K), os.stat(f).st_mode & 0o7777))
    elif mode == "count":
        txt = open(f).read(); n = sum(txt.count(x) for x in K.split(",") if x) if K else -1
        if n: print("%s: old key occurrences=%d" % (f, n))
    elif mode == "clean":
        if f.endswith(".bak-pre-rotate") and os.path.isfile(f): os.remove(f); print("%s: removed" % f)
sys.exit(rc)
'
# run_py <ip> <key or empty> <mode> <files...>   (key on stdin, line 1; code after it)
run_py() { local ip="$1" key="$2" mode="$3"; shift 3
  { printf '%s\n' "$key"; printf '%s\n' "$REMOTE_PY"; } | ssh_to "$ip" "python3 -c 'import sys; k=sys.stdin.readline().strip(); exec(sys.stdin.read())' $mode $*" 2>&1; }

need_new() { [ -n "${NEW_ALCHEMY_KEY:-}" ] || { echo "NEW_ALCHEMY_KEY is not set. Run:  read -rs NEW_ALCHEMY_KEY; export NEW_ALCHEMY_KEY   (paste the bare key, Enter)" >&2; return 1; }
  printf '%s' "$NEW_ALCHEMY_KEY" | grep -Eq '^[A-Za-z0-9_-]{16,80}$' || { echo "NEW_ALCHEMY_KEY does not look like an Alchemy key (bare key only, no URL)" >&2; return 1; }; }
need_old() { [ -n "${OLD_ALCHEMY_KEY:-}" ] || { echo "OLD_ALCHEMY_KEY is not set. Run:  read -rs OLD_ALCHEMY_KEY; export OLD_ALCHEMY_KEY   (the hosts use TWO different keys on 30 Nov 2026: paste both, separated by a comma, no spaces; 'scan' shows which hosts use which)" >&2; return 1; }; }
envfiles() { local r f=""; for r in $(roles_of "$1"); do f="$f /etc/pilot/$r.env"; done; echo "$f"; }

PRE='V="/mnt/pilot_%s_data"; U="%s"
echo "installed=$(systemctl cat "$U" >/dev/null 2>&1 && echo yes || echo no)"
echo "active=$(systemctl is-active "$U" 2>/dev/null)"
echo "pending=$(python3 - "$V/state" <<PYX 2>/dev/null || echo unreadable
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
PYX
)"'
val() { printf '%s\n' "$1" | sed -n "s/^$2=//p" | head -1; }

pre_unit() { # pre_unit <ip> <role>
  ssh_to "$1" "$(printf "$PRE" "$2" "$(unit_of "$2")")" 2>&1; }

apply_one() {
  local h="$1" ip; ip="$(ip_of "$h")" || { echo "unknown host $h" >&2; return 2; }
  echo "== $h ($ip)"
  local p; p="$(partner_of "$h")"
  if [ -n "$p" ]; then
    local pa; pa="$(ssh_to "$(ip_of "$p")" 'systemctl is-active pilot' 2>/dev/null)"
    [ "$pa" = active ] || { echo "   FAIL: the partner liquidator $p is not active ($pa): rotating $h now would leave no liquidator running; stopping"; return 1; }
    echo "   partner liquidator $p: active"
  fi
  local r any=0 out
  for r in $(roles_of "$h"); do
    out="$(pre_unit "$ip" "$r")"
    echo "   $r: installed=$(val "$out" installed) active=$(val "$out" active) pending/halted=$(val "$out" pending)"
    [ "$(val "$out" installed)" = yes ] || { echo "   (unit for $r not installed here: its env file is still rewritten if it exists, nothing is restarted)"; continue; }
    [ "$(val "$out" pending)" = none ] || { echo "   FAIL: a pending/halted marker is in the state of $r: a restart could halt or hide it; clear it deliberately first; stopping"; return 1; }
    any=1
  done
  echo "   test of the NEW key from the host (nothing is changed yet):"
  local t trc; t="$(run_py "$ip" "$NEW_ALCHEMY_KEY" test $(envfiles "$h"))"; trc=$?
  printf '%s\n' "$t" | sed 's/^/     /'
  if [ "$trc" != 0 ] || printf '%s\n' "$t" | grep -q -e 'FAIL' -e 'ERROR' -e 'no alchemy line'; then echo "   FAIL: the new key does not answer from $h (or an env file has no Alchemy line); stopping before any change"; return 1; fi
  printf '   type ROTATE to rewrite the env files of %s and restart its active units: ' "$h"; read -r a
  [ "$a" = ROTATE ] || { echo "   not confirmed; stopped" >&2; return 1; }
  local rw rrc; rw="$(run_py "$ip" "$NEW_ALCHEMY_KEY" rewrite $(envfiles "$h"))"; rrc=$?
  printf '%s\n' "$rw" | sed 's/^/   /'
  run_py "$ip" "$NEW_ALCHEMY_KEY" scan $(envfiles "$h") | sed 's/^/   after: /'
  for r in $(roles_of "$h"); do
    local u; u="$(unit_of "$r")"
    out="$(pre_unit "$ip" "$r")"
    [ "$(val "$out" active)" = active ] || { echo "   $u is not active: not restarted (a stopped unit is never started by this tool)"; continue; }
    local t0; t0="$(ssh_to "$ip" 'date +%s')"
    echo "   restarting $u ..."
    ssh_to "$ip" "systemctl restart $u" 2>&1 | sed 's/^/     /'
    local waited=0 ok=0 st
    while [ "$waited" -lt "$VERIFY_WAIT" ]; do
      sleep 10; waited=$((waited + 10))
      st="$(ssh_to "$ip" "echo active=\$(systemctl is-active $u); echo newest=\$(find /mnt/pilot_${r}_data/state -type f -printf '%T@\n' 2>/dev/null | sort -n | tail -1 | cut -d. -f1)" 2>/dev/null)"
      if [ "$(val "$st" active)" = active ] && [ "$(val "$st" newest)" -ge "$t0" ] 2>/dev/null; then ok=1; break; fi
    done
    [ "$ok" = 1 ] || { echo "   FAIL $u: not active with a fresh state file after ${VERIFY_WAIT}s. Roll back: restore <env>.bak-pre-rotate on the host and restart $u"; return 1; }
    out="$(pre_unit "$ip" "$r")"; [ "$(val "$out" pending)" = none ] || { echo "   FAIL $u: pending/halted marker after the restart: $(val "$out" pending)"; return 1; }
    local bad; bad="$(ssh_to "$ip" "journalctl -u $u --since @$t0 --no-pager -o cat 2>/dev/null | grep -c -i -E 'unauthorized|rate.?limit|too many requests|invalid api key|HTTP 40[13]|HTTP 429'" 2>/dev/null)"
    echo "   $u: active, a cycle ran after the restart, no pending marker; auth/rate-limit lines in the journal since the restart: ${bad:-0}"
    [ "${bad:-0}" = 0 ] || { echo "   WARN: look at the journal of $u before going on"; }
  done
  [ "$rrc" = 0 ] || { echo "   FAIL: the rewrite reported a problem (see above)"; return 1; }
  echo "   test of the NEW key from the host (from the rewritten env files):"
  run_py "$ip" "$NEW_ALCHEMY_KEY" test $(envfiles "$h") | sed 's/^/     /'
  echo "== $h rotated"
}

MODE="${1:-plan}"
case "$MODE" in
  plan)
    echo "Alchemy key rotation (nothing is changed by this command)."
    echo "Order for 'apply all': $ORDER (op2 and op1 only while the other liquidator is active)."
    echo "Env files rotated: $(for h in $ORDER; do envfiles "$h"; done | tr -s ' ' '\n' | sort -u | grep -c .) files on 5 Droplets; units restarted if active: pilot (4 hosts), pilot-order-keeper, pilot-dlmm-keeper."
    echo "Your steps: create the new key; read -rs NEW_ALCHEMY_KEY; export NEW_ALCHEMY_KEY; scan; test; apply all; grant-host-status.sh; read -rs OLD_ALCHEMY_KEY; export OLD_ALCHEMY_KEY; check-old; local-scan; update your shell exports; disable the old key in Alchemy; cleanup all.";;
  scan) for h in $ORDER; do echo "== $h"; run_py "$(ip_of "$h")" "" scan $(envfiles "$h") | sed 's/^/   /'; done;;
  test) need_new || exit 1; for h in $ORDER; do echo "== $h"; run_py "$(ip_of "$h")" "$NEW_ALCHEMY_KEY" test $(envfiles "$h") | sed 's/^/   /'; done;;
  apply)
    need_new || exit 1
    T="${2:-}"; [ -n "$T" ] || { echo "usage: $0 apply <host|all>" >&2; exit 2; }
    if [ "$T" = all ]; then for h in $ORDER; do apply_one "$h" || { echo "STOPPED at $h; later hosts untouched" >&2; exit 1; }; done
    else case " $ORDER " in *" $T "*) apply_one "$T";; *) echo "unknown host $T (allowed: $ORDER)" >&2; exit 2;; esac; fi;;
  check-old)
    need_old || exit 1
    echo "Occurrences of the OLD key left on the hosts (env files, their backups, host configs). Only the backups (*.bak-pre-rotate) may still hold it before 'cleanup'."
    for h in $ORDER; do echo "== $h"; ip="$(ip_of "$h")"
      files="$(ssh_to "$ip" 'ls /etc/pilot/*.env /etc/pilot/*.bak* /mnt/pilot_*_data/config/*.json /opt/pilot/*.txt 2>/dev/null | tr "\n" " "' 2>/dev/null)"
      out="$(run_py "$ip" "$OLD_ALCHEMY_KEY" count $files)"; if [ -z "$out" ]; then echo "   none"; else printf '%s\n' "$out" | sed 's/^/   /'; fi; done;;
  local-scan)
    need_old || exit 1
    printf '%s\n' "$OLD_ALCHEMY_KEY" | python3 -I -c '
import sys, os, re, subprocess
keys = [x for x in sys.stdin.readline().strip().split(",") if x]
home = os.path.expanduser("~")
cands = [".zshrc", ".zprofile", ".zshenv", ".zlogin", ".bashrc", ".bash_profile", ".profile", ".zsh_history", ".bash_history", ".foundry/foundry.toml", ".config/fish/config.fish"]
paths = [os.path.join(home, c) for c in cands]
def walk(root, depth, pred, skip=("node_modules", ".git", "lib", "out", "cache", "broadcast", "cache_bpdlmm", "target", "dist", ".next", "Library")):
    root = os.path.abspath(root); base = root.count(os.sep)
    for d, dirs, files in os.walk(root):
        dirs[:] = [x for x in dirs if x not in skip]
        if d.count(os.sep) - base >= depth: dirs[:] = []
        for f in files:
            if pred(f): yield os.path.join(d, f)
paths += list(walk(os.path.join(home, "Peridot"), 4, lambda f: f.startswith(".env") or f.endswith(".env") or f == "foundry.toml" or f.endswith(".rehearsal.env")))
paths += list(walk(os.path.join(home, ".config"), 3, lambda f: True))
paths += list(walk(os.path.join(home, ".claude"), 5, lambda f: f.endswith((".jsonl", ".json", ".md", ".txt"))))
hits = 0; seen = set()
for p in paths:
    if p in seen or not os.path.isfile(p): continue
    seen.add(p)
    try:
        if os.path.getsize(p) > 200_000_000: continue
        data = open(p, "rb").read(); n = sum(data.count(x.encode()) for x in keys)
    except Exception: continue
    if n: hits += 1; print("%s: %d occurrence(s)" % (p.replace(home, "~"), n))
print("files scanned: %d, files holding the old key: %d" % (len(seen), hits))
repo = os.path.join(home, "Peridot/peridot-contracts-2-5")
try:
    tot = 0
    for k in keys:
        r = subprocess.run(["git", "-C", repo, "log", "--all", "--oneline", "-S" + k], capture_output=True, text=True, timeout=150)
        tot += len([l for l in r.stdout.splitlines() if l.strip()])
    print("git history of peridot-contracts-2-5 (all refs): %d commit(s) add or remove an old key" % tot)
except Exception as e:
    print("git history scan skipped (%s)" % type(e).__name__)
print("Also check by hand: the Alchemy dashboard (webhooks, allow-lists), CI secrets, any other machine, and the line in your shell startup that exports AVALANCHE_MAINNET_RPC_URL.")
'
    ;;
  cleanup)
    T="${2:-}"; [ -n "$T" ] || { echo "usage: $0 cleanup <host|all>" >&2; exit 2; }
    printf 'type CLEAN to delete the *.bak-pre-rotate copies (they hold the OLD key) on %s: ' "$T"; read -r a; [ "$a" = CLEAN ] || { echo "not confirmed" >&2; exit 1; }
    for h in $ORDER; do [ "$T" = all ] || [ "$T" = "$h" ] || continue; echo "== $h"; ip="$(ip_of "$h")"
      files="$(ssh_to "$ip" 'ls /etc/pilot/*.bak-pre-rotate 2>/dev/null | tr "\n" " "' 2>/dev/null)"
      if [ -z "$files" ]; then echo "   no backups"; else run_py "$ip" "" clean $files | sed 's/^/   /'; fi; done;;
  *) echo "usage: $0 [plan|scan|test|apply <host|all>|check-old|local-scan|cleanup <host|all>]" >&2; exit 2;;
esac
