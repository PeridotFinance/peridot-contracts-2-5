#!/usr/bin/env bash
# REHEARSAL 6: the REAL range take-profit upgrade on a fork of CURRENT mainnet (Foundry fork only; nothing is signed or sent to any network).
#
#   AVALANCHE_MAINNET_RPC_URL=<your endpoint>  ./rehearsal6.sh            # fork block = head minus 3, recorded in the log
#   REHEARSAL6_BLOCK=101802000 AVALANCHE_MAINNET_RPC_URL=...  ./rehearsal6.sh   # or a block you choose
#
# The endpoint is read from the ENVIRONMENT, is never printed and is never written: every URL and provider host in the forge output is
# redacted BEFORE it reaches the log. Takes the shared fork lock (/tmp/pilot-fork.lock, one fork job at a time); exits 42 on any HTTP 429 /
# rate-limit text (then STOP forking and report). Result logs (readable, URL-free) go to /Users/joshua/Peridot/.scratch/range-tp-run6/.
set -u
cd "$(dirname "$0")"
: "${AVALANCHE_MAINNET_RPC_URL:?AVALANCHE_MAINNET_RPC_URL must be set in the environment (not on the command line, never printed)}"
OUTDIR="${REHEARSAL6_OUT:-/Users/joshua/Peridot/.scratch/range-tp-run6}"
mkdir -p "$OUTDIR"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
LOG="$OUTDIR/run6-$STAMP.log"
SUMMARY="$OUTDIR/run6-$STAMP.summary.txt"

scrub() { sed -u -E -e 's#[a-zA-Z][a-zA-Z0-9+.-]*://[^[:space:]"'"'"'),;]+#<url-redacted>#g' -e 's#(provider )[^[:space:];,]+#\1<host-redacted>#g'; }

export ETH_RPC_URL="$AVALANCHE_MAINNET_RPC_URL"   # cast and forge read it from the environment; it is never passed as an argument
if [ -z "${REHEARSAL6_BLOCK:-}" ]; then
  HEAD="$(cast block-number 2>/dev/null)"
  case "$HEAD" in ''|*[!0-9]*) echo "cannot read the chain head (is AVALANCHE_MAINNET_RPC_URL valid?)" >&2; exit 1;; esac
  REHEARSAL6_BLOCK=$((HEAD - 3))
fi
export REHEARSAL6_BLOCK

LOCK=/tmp/pilot-fork.lock
until mkdir "$LOCK" 2>/dev/null; do sleep 20; done
trap 'rmdir "$LOCK" 2>/dev/null' EXIT INT TERM

{
  echo "REHEARSAL 6 (fork only) started $(date -u +%Y-%m-%dT%H:%M:%SZ)  fork block $REHEARSAL6_BLOCK  (head minus 3 unless REHEARSAL6_BLOCK was given)"
  echo "forge $(forge --version | head -1)  git $(git rev-parse --short HEAD 2>/dev/null) (working tree may be dirty: the sources are hashed below)"
  echo "sources sha256 (src/ and test/RangeUpgradeRehearsal6.t.sol):"
  (find src -name '*.sol' | sort; echo test/RangeUpgradeRehearsal6.t.sol) | while read -r f; do shasum -a 256 "$f"; done
} 2>&1 | scrub | tee "$LOG"

# STORAGE LAYOUT of the four live proxies, old (the committed originals) against new (the range-aware copies), and the proof that the old source IS the live
# code (cast code). Printed into the log and the summary. A changed existing slot, or a live implementation that is not the committed original, FAILS the run.
: > "$SUMMARY"
python3 tools/layout-compare.py --live 2>&1 | scrub | tee -a "$LOG" "$SUMMARY"
layout_status=${PIPESTATUS[0]}
if [ "$layout_status" != 0 ]; then echo "STORAGE LAYOUT CHECK FAILED (exit $layout_status): do not upgrade; read the table above" | tee -a "$LOG" "$SUMMARY" >&2; fi

forge test --threads 1 --match-contract RangeUpgradeRehearsal6 --match-test "${REHEARSAL6_MATCH:-.}" -vv 2>&1 | scrub | tee -a "$LOG"
status=${PIPESTATUS[0]}

# a readable summary: the pass/fail lines and the logged numbers, without the compiler warnings
grep -E "^(REHEARSAL|forge |sources)|^\[(PASS|FAIL)|^  [A-Za-z0-9 ()/_,.%=:-]+[:=] |Suite result|^Ran |Encountered|RATE LIMIT" "$LOG" \
  | grep -vE "^  (oracle \(PW30|insuranceFund|config |feeDistributor|vault |riskEngine |quoter|swapModule|accountFactory|executorImpl|executor |liquidator |flashVault|clAdapter|registryImpl|registry |closeAdapter|wire done)" >> "$SUMMARY" || true
echo "exit status of forge: $status; layout check: $layout_status" | tee -a "$LOG" "$SUMMARY"
if [ "$layout_status" != 0 ] && [ "$status" = 0 ]; then status=44; fi
# last line of defence: the literal endpoint (and its host) must not be in the log; if it is, it is overwritten in place and the run is reported
LEAK=$(NEEDLE_URL="$AVALANCHE_MAINNET_RPC_URL" LOGFILES="$LOG:$SUMMARY" python3 - <<'PY'
import os,re
url=os.environ["NEEDLE_URL"]; hit=0
needles={url}
m=re.match(r"^[a-zA-Z][a-zA-Z0-9+.-]*://([^/:@]+)",url)
if m: needles.add(m.group(1))
for f in os.environ["LOGFILES"].split(":"):
    t=open(f).read(); o=t
    for n in needles:
        if n and n in t: t=t.replace(n,"<redacted>"); hit=1
    if t!=o: open(f,"w").write(t)
print(hit)
PY
)
if [ "$LEAK" = "1" ]; then echo "WARNING: the endpoint appeared in the output and was overwritten in the log; do not share the raw terminal output" >&2; fi
if grep -qiE "(HTTP|status|code|error)[^a-z0-9]{0,4}429|429 too many|rate.?limit|too many requests|compute units" "$LOG"; then
  echo "RATE LIMIT SEEN (HTTP 429 or rate-limit text) - stop fork work and report" | tee -a "$LOG" "$SUMMARY" >&2
  exit 42
fi
echo "log:     $LOG"
echo "summary: $SUMMARY"
exit "$status"
