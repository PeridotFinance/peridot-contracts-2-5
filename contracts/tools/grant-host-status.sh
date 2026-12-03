#!/usr/bin/env bash
# grant-host-status.sh : is every pilot process running? READ-ONLY by default.
#
# For each role (op1, op2, treasury keeper = "keeper", rebalancer, orderkeeper, dlmmkeeper) it prints, over SSH (key ~/.ssh/peridot-pilot_ed25519):
#   systemctl is-active / is-enabled, unit uptime (and restart count), container state and uptime, the last log line WITH its timestamp, the last
#   "action" (the last journal line in 14 days that contains a transaction hash), the age of the newest state file on the data volume,
# and, from the PUBLIC chain endpoint (https://api.avax.network/ext/bc/C/rpc, not a secret; override with CHAIN_RPC_URL), for the role's wallet:
#   the transaction count (nonce), the AVAX balance and the TIME OF THE LAST TRANSACTION (found by a binary search over the historical nonce;
#   the public node serves only recent state, so a transaction older than its window is reported as "older than <block>" and, if it serves no
#   history at all, as UNAVAILABLE). Then PASS / FAIL / WARN lines per role and one final table. Exit code 1 if any role FAILs.
#
#   usage: grant-host-status.sh [--only role[,role]] [--no-chain] [--no-ssh] [--restart-inactive]
#     --restart-inactive   after the report, for each host whose unit is installed but NOT active: shows the state and asks you to type RESTART
#                          (per host, on the keyboard); then runs `systemctl restart <unit>` (it does not enable anything), waits 10 s and re-checks.
#                          A unit that is "disabled" is flagged: starting it lets its process sign.
#   env:   PILOT_SSH_KEY   PILOT_IP_<ROLE> (override an address)   CHAIN_RPC_URL   SSH_BIN (test stub)
# No secret is read: the remote probe reads no env file, no keystore, no password; every host-derived line is passed through a redactor
# (URLs, bot tokens, key=value secrets). Nothing is signed or sent to a chain.
set -euo pipefail
case $- in *x*) echo "refusing to run under xtrace (set -x)" >&2; exit 2;; esac
PYTHON="${PYTHON_BIN:-python3}"
IFS= read -r -d '' PYCODE <<'PY_END' || true
import json, os, re, signal, subprocess, sys, threading, time, urllib.request
import socket
_gai = socket.getaddrinfo
socket.getaddrinfo = lambda host, port, family=0, type=0, proto=0, flags=0: _gai(host, port, socket.AF_INET, type, proto, flags)  # IPv4 only: the IPv6 attempt cost 16 s per RPC call on this network
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone

SSH_BIN = os.environ.get("SSH_BIN", "ssh")
KEY = os.environ.get("PILOT_SSH_KEY", os.path.expanduser("~/.ssh/peridot-pilot_ed25519"))
CHAIN_RPC = os.environ.get("CHAIN_RPC_URL", "https://api.avax.network/ext/bc/C/rpc")
WRAPPER = os.environ.get("BP_WRAPPER", "0x939520DC0e93b23AD82aB123c728beBfD2979b1B")  # bpPHAR share-price wrapper (read-only: shareState())
ORDER_REGISTRY = os.environ.get("MARGIN_ORDER_REGISTRY", "0x4676C8Cf50CEd18683d255faEC4DaA882cbef440")  # MarginOrderRegistry proxy (read-only views)
ORDER_GAP_S = 60  # an order must be executable on two reads this far apart to count as missed (the keeper loop is 20 s)
ORDER_LOOKBACK = 200  # newest order ids examined
FLOORS = {"op1": 0.1}  # op1 refuses to poke below 0.1 AVAX (operator poke floor); every other role: AVAX_FLOOR
POKE_WARN_S, POKE_FAIL_S = 7 * 3600, 20 * 3600  # stored-price age: op1 pokes every 6 h after the poke change; the fallback window is 24 h.
_tl = threading.local()
AVAX_FLOOR = 0.04  # AVAX: the process alert floor from avalanche-pilot-hosts.md (minGasWei 40000000000000000)

# role: ip, unit, container, volume, wallet, source of the facts
ROLES = [
    dict(name="op1", ip="188.166.161.148", unit="pilot", ctr="pilot", vol="/mnt/pilot_op1_data", wallet="0xA7640fc537E2172eD6c4b4A809C9456AbD60fbF4", what="liquidator operator 1"),
    dict(name="op2", ip="164.92.141.163", unit="pilot", ctr="pilot", vol="/mnt/pilot_op2_data", wallet="0xfbb137eBcBb0F7eb2Ba70F59ff0be9B0A0c5125d", what="liquidator operator 2"),
    dict(name="keeper", ip="68.183.219.154", unit="pilot", ctr="pilot", vol="/mnt/pilot_keeper_data", wallet="0xaF0FAcd12A02b5b030eC7C3bf5dE0726C828935D", what="treasury keeper"),
    dict(name="rebalancer", ip="139.59.209.151", unit="pilot", ctr="pilot", vol="/mnt/pilot_rebalancer_data", wallet="0x70f341B85222cF2E590E40d596DdBD7bF0a3ddB9", what="vault rebalancer"),
    dict(name="orderkeeper", ip="104.248.42.205", unit="pilot-order-keeper", ctr="order-keeper", vol="/mnt/pilot_orderkeeper_data", wallet="0xccE2E97840b3Db6F03422b3e43aE78aBE6E7A61D", what="order keeper (TP/SL)"),
    dict(name="dlmmkeeper", ip="104.248.42.205", unit="pilot-dlmm-keeper", ctr="dlmm-keeper", vol="/mnt/pilot_dlmmkeeper_data", wallet="0xCf8387DE198413347BA4EEB2E7d3Bcc1fE3705d2", what="DLMM keeper (on the order keeper host; not deployed at the time of writing)"),
]
for r in ROLES:
    r["default_ip"] = r["ip"]
    ov = os.environ.get("PILOT_IP_" + r["name"].upper())
    if ov:
        r["ip"] = ov

REMOTE = r'''
U="$1"; C="$2"; V="$3"
echo "now=$(date -u +%s)"
echo "hostname=$(hostname)"
echo "installed=$(systemctl cat "$U" >/dev/null 2>&1 && echo yes || echo no)"
echo "active=$(systemctl is-active "$U" 2>&1 | head -1)"
echo "enabled=$(systemctl is-enabled "$U" 2>&1 | head -1)"
t="$(systemctl show "$U" -p ActiveEnterTimestamp --value 2>/dev/null)"
if [ -n "$t" ]; then echo "since=$(date -d "$t" +%s 2>/dev/null)"; fi
echo "nrestarts=$(systemctl show "$U" -p NRestarts --value 2>/dev/null)"
d="$(docker inspect -f '{{.State.Status}}|{{.State.StartedAt}}|{{.RestartCount}}|{{.State.ExitCode}}' "$C" 2>/dev/null || true)"
if [ -n "$d" ]; then
  echo "ctr_status=${d%%|*}"; rest="${d#*|}"; sa="${rest%%|*}"; echo "ctr_since=$(date -d "$sa" +%s 2>/dev/null)"
  rest="${rest#*|}"; echo "ctr_restarts=${rest%%|*}"; echo "ctr_exit=${rest#*|}"
else echo "ctr_status=none"; fi
R="${V#/mnt/pilot_}"; R="${R%_data}"
case "$R" in orderkeeper) P=ORDER_KEEPER;; dlmmkeeper) P=DLMM_KEEPER;; *) P=OPERATOR;; esac
echo "alert_channel=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("alerts",{}).get("channel",""))' "$V/config/host.json" 2>/dev/null)"
echo "alert_prefix=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("alerts",{}).get("prefix",""))' "$V/config/host.json" 2>/dev/null)"
echo "alert_vars=$(grep -c -e "^${P}_ALERT_TELEGRAM_TOKEN=." -e "^${P}_ALERT_TELEGRAM_CHAT_ID=." "/etc/pilot/$R.env" 2>/dev/null)"
echo "lastlog=$(journalctl -u "$U" -n 1 --no-pager -o short-iso 2>/dev/null | tail -1 | cut -c1-400)"
echo "lastaction=$(journalctl -u "$U" --since '14 days ago' -r --no-pager -o short-iso 2>/dev/null | grep -m1 -E '0x[0-9a-fA-F]{64}' | cut -c1-400)"
echo "open_alerts=$(journalctl -u "$U" --since '24 hours ago' --no-pager -o cat 2>/dev/null | grep -oE '"kind":"(new|resolved)","key":"[^"]+"' | awk -F'"' '{s[$8]=$4} END{for(k in s) if(s[k]=="new") printf "%s,",k}')"
echo "state_newest=$(find "$V/state" -type f -printf '%T@ %p\n' 2>/dev/null | sort -n | tail -1 | cut -d' ' -f1 | cut -d. -f1)"
'''

def redact(s: str) -> str:
    s = re.sub(r"(https?|wss?)://[^\s\"')]+", "<url-redacted>", s)
    s = re.sub(r"bot[0-9]{6,}:[A-Za-z0-9_-]{20,}", "bot<token-redacted>", s)
    s = re.sub(r"(?i)\b(password|passwd|secret|token|api[_-]?key|private[_-]?key)\b\s*[=:]\s*\S+", r"\1=<redacted>", s)
    return s

def ssh(ip, remote_cmd, stdin_text=None, timeout=60):
    argv = [SSH_BIN, "-i", KEY, "-o", "IdentitiesOnly=yes", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=3", "-o", "StrictHostKeyChecking=accept-new", "root@" + ip, remote_cmd]
    try:
        p = subprocess.Popen(argv, stdin=subprocess.PIPE if stdin_text is not None else subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True)
    except OSError as e:
        return 255, "", str(e)
    try:
        out, err = p.communicate(input=stdin_text.encode() if stdin_text is not None else None, timeout=timeout)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except Exception:
            pass
        try:
            p.communicate(timeout=3)
        except Exception:
            pass
        return 255, "", "timeout"
    return p.returncode, out.decode(errors="replace"), err.decode(errors="replace")

def probe(role):
    cmd = "bash -s -- %s %s %s" % (role["unit"], role["ctr"], role["vol"])
    rc, out, err = ssh(role["ip"], cmd, stdin_text=REMOTE)
    if rc != 0 and not out:
        return None, redact(err.strip().splitlines()[-1] if err.strip() else "ssh failed rc=%d" % rc)
    d = {}
    for line in out.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            d[k.strip()] = v.strip()
    return d, ""

# ------------------------------------------------------------------ chain (public endpoint)
class RpcError(Exception):
    pass

def rpc(method, params, timeout=8):
    dl = getattr(_tl, "deadline", None)
    if dl is not None and time.time() > dl:
        raise RpcError("search budget exceeded")
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode()
    req = urllib.request.Request(CHAIN_RPC, data=body, headers={"content-type": "application/json", "user-agent": "grant-host-status"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            j = json.loads(r.read())
    except Exception as e:
        raise RpcError(type(e).__name__)
    if "error" in j:
        raise RpcError(str(j["error"].get("message", "error"))[:80])
    return j["result"]

def block_ts(b):
    r = rpc("eth_getBlockByNumber", [hex(b), False])
    return int(r["timestamp"], 16)

def last_tx(addr, head, latest):
    """returns (text, epoch or None). Binary search over eth_getTransactionCount at historical blocks."""
    if latest == 0:
        return "never (nonce 0)", None
    lo = None          # (block, nonce) of the OLDEST block the node served, found by a ladder and then a bisection of the boundary
    ok_back, bad_back = 0, None
    for back in (1000, 10000, 100000, 1000000, 3000000):
        b = head - back
        if b <= 0:
            break
        try:
            n = int(rpc("eth_getTransactionCount", [addr, hex(b)]), 16)
        except RpcError:
            bad_back = back
            break
        lo = (b, n); ok_back = back
        if n < latest:
            break
    if bad_back is not None and lo is not None and lo[1] >= latest:
        # the node's state window ends between ok_back and bad_back: bisect it so the window is not under-used
        while bad_back - ok_back > 500:
            mid = (ok_back + bad_back) // 2
            try:
                n = int(rpc("eth_getTransactionCount", [addr, hex(head - mid)]), 16)
                ok_back = mid; lo = (head - mid, n)
                if n < latest:
                    break
            except RpcError:
                bad_back = mid
    if lo is None:
        return "UNAVAILABLE (the public node serves no historical state for this wallet)", None
    if lo[1] >= latest:
        try:
            ts = block_ts(lo[0])
        except RpcError:
            ts = None
        return "older than %s (block %d; the public node serves no older state)" % (iso(ts) if ts else "block %d" % lo[0], lo[0]), None
    a, b = lo[0], head  # nonce(a) < latest, nonce(b) == latest
    while b - a > 1:
        m = (a + b) // 2
        if int(rpc("eth_getTransactionCount", [addr, hex(m)]), 16) < latest:
            a = m
        else:
            b = m
    return "block %d" % b, block_ts(b)

def chain_info(role, head):
    out = {}
    _tl.deadline = None
    try:
        n = int(rpc("eth_getTransactionCount", [role["wallet"], "latest"]), 16)
        bal = int(rpc("eth_getBalance", [role["wallet"], "latest"]), 16) / 1e18
        out.update(nonce=n, avax=bal)
    except RpcError as e:
        out.update(error="public endpoint: %s" % e)
        return out
    _tl.deadline = time.time() + 20  # the last-transaction search is cosmetic: never let it stall the run
    try:
        txt, ts = last_tx(role["wallet"], head, n)
    except RpcError:
        txt, ts = "unknown (search budget exceeded)", None
    _tl.deadline = None
    out.update(lasttx=txt, lasttx_ts=ts)
    return out

def poke_state():
    """(live, stored, stored_at, using_fallback, seconds_left) from the wrapper's shareState(); None when unreadable."""
    try:
        h = rpc("eth_call", [{"to": WRAPPER, "data": "0x4745fe4f"}, "latest"])[2:]
        w = [int(h[i * 64:(i + 1) * 64], 16) for i in range(5)]
        return tuple(w)
    except (RpcError, ValueError):
        return None

def _word(h, i):
    return int(h[i * 64:(i + 1) * 64], 16)

def order_check():
    """Independent missed-order check from the chain only (not from the keeper's own log): reads MarginOrderRegistry views.
    An open order that canExecute() says is executable on TWO reads ORDER_GAP_S apart was not executed by the keeper."""
    _tl.deadline = None
    out = {}
    try:
        out["paused"] = _word(rpc("eth_call", [{"to": ORDER_REGISTRY, "data": "0x5c975abb"}, "latest"])[2:], 0) != 0
        nxt = _word(rpc("eth_call", [{"to": ORDER_REGISTRY, "data": "0x2a58b330"}, "latest"])[2:], 0)
        out["next"] = nxt
        first = max(1, nxt - ORDER_LOOKBACK)
        out["truncated"] = first > 1
        openids = []
        for i in range(first, nxt):
            h = rpc("eth_call", [{"to": ORDER_REGISTRY, "data": "0xd09ef241" + "%064x" % i}, "latest"])[2:]
            if _word(h, 10) == 1:  # status OPEN
                openids.append(i)
        out["open"] = len(openids)
        def reads(ids):
            res = {}
            for i in ids:
                h = rpc("eth_call", [{"to": ORDER_REGISTRY, "data": "0xcc63604a" + "%064x" % i}, "latest"])[2:]
                res[i] = (_word(h, 0) != 0, _word(h, 2))
            return res
        r1 = reads(openids)
        due = [i for i, (ex, _) in r1.items() if ex]
        out["oracle_wait"] = sum(1 for _, (ex, rs) in r1.items() if not ex and rs == 5)
        out["sweep"] = sum(1 for _, (ex, rs) in r1.items() if not ex and rs in (2, 3, 4))
        out["due_once"] = due
        if due:
            time.sleep(ORDER_GAP_S)
            r2 = reads(due)
            out["missed"] = [i for i in due if r2[i][0]]
            out["due_once"] = [i for i in due if not r2[i][0]]
        else:
            out["missed"] = []
    except (RpcError, ValueError) as e:
        out["error"] = str(e)[:80]
    return out

# ------------------------------------------------------------------ formatting
def iso(ts):
    return datetime.fromtimestamp(ts, timezone.utc).strftime("%Y-%m-%d %H:%M:%SZ") if ts else "-"

def dur(sec):
    if sec is None:
        return "-"
    sec = int(sec)
    d, r = divmod(sec, 86400); h, r = divmod(r, 3600); m, s = divmod(r, 60)
    return ("%dd%02dh" % (d, h)) if d else (("%dh%02dm" % (h, m)) if h else "%dm%02ds" % (m, s))

def num(d, k):
    try:
        return int(d.get(k, ""))
    except ValueError:
        return None

def parse_log_ts(line):
    m = re.match(r"(\d{4}-\d{2}-\d{2})T(\d{2}:\d{2}:\d{2})([+-]\d{2}):?(\d{2})", line or "")
    if not m:
        return None
    try:
        return int(datetime.strptime("%sT%s%s%s" % (m.group(1), m.group(2), m.group(3), m.group(4)), "%Y-%m-%dT%H:%M:%S%z").timestamp())
    except ValueError:
        return None

def evaluate(role, d, chain, now):
    """returns list of (level, text); level in PASS/FAIL/WARN/INFO and a verdict"""
    res = []
    if d is None:
        return [("FAIL", "ssh: cannot reach %s (%s)" % (role["ip"], chain.get("_ssh_err", "")))], "FAIL"
    if d.get("installed") != "yes":
        res.append(("INFO", "unit %s is NOT INSTALLED on this host (not deployed)" % role["unit"]))
        return res, "NOT-DEPLOYED"
    rnow = num(d, "now") or now
    act = d.get("active", "?")
    res.append(("PASS" if act == "active" else "FAIL", "systemctl is-active %s = %s" % (role["unit"], act)))
    en = d.get("enabled", "?")
    res.append(("PASS" if en == "enabled" else "WARN", "systemctl is-enabled %s = %s%s" % (role["unit"], en, "" if en == "enabled" else " (it will not come back after a reboot)")))
    cs = d.get("ctr_status", "none")
    res.append(("PASS" if cs == "running" else "FAIL", "container %s = %s" % (role["ctr"], cs)))
    nm = num(d, "state_newest")
    if nm is None:
        res.append(("WARN", "no state file found under %s/state" % role["vol"]))
    else:
        age = rnow - nm
        res.append(("PASS" if age < 600 else "WARN", "state file written %s ago (%s)" % (dur(age), iso(nm))))
    lt = parse_log_ts(d.get("lastlog"))
    if lt is None:
        res.append(("WARN", "no log line in the journal"))
    else:
        age = rnow - lt
        res.append(("PASS" if age < 1800 else "WARN", "last log line %s ago (the order keeper logs only on activity or every 20th cycle)" % dur(age)))
    if chain.get("error"):
        res.append(("WARN", "chain: " + chain["error"]))
    elif "avax" in chain:
        fl = FLOORS.get(role["name"], AVAX_FLOOR); bal = chain["avax"]
        lvl = "FAIL" if bal < fl else ("WARN" if bal < 2 * fl else "PASS")
        res.append((lvl, "wallet AVAX %.6f vs floor %.2f (2x floor %.2f)%s; nonce %d" % (bal, fl, 2 * fl, "  BELOW THE FLOOR" if lvl == "FAIL" else ("  below 2x the floor: top up" if lvl == "WARN" else ""), chain["nonce"])))
    ch_, pf_, nv_ = d.get("alert_channel", ""), d.get("alert_prefix", ""), d.get("alert_vars", "")
    if ch_ == "telegram" and pf_ == "[Avalanche]" and nv_ == "2":
        res.append(("PASS", "alerts: channel telegram, prefix [Avalanche], 2 of 2 Telegram variables in the env file"))
    else:
        res.append(("WARN", "alerts do NOT reach Telegram as intended: channel '%s' (want telegram), prefix '%s' (want [Avalanche]), Telegram variables %s of 2 (a restage resets the channel to the committed value)" % (ch_ or "?", pf_ or "none", nv_ or "?")))
    oa = [k for k in (d.get("open_alerts") or "").split(",") if k]
    if not oa:
        res.append(("PASS", "no open alert in the journal (last 24 h)"))
    for k in oa:
        res.append(("FAIL" if re.search(r"stall|expir|price-zero|missed|halt|fail|refus|error|gas", k) else "WARN", "OPEN ALERT %s (raised in the last 24 h and not resolved)" % k))
    if role["name"] == "op1" and chain.get("poke") is not None:
        live, stored, at, fb, left = chain["poke"]
        age = (chain.get("now") or now) - at
        if fb:
            res.append(("FAIL", "share price is being served from the FALLBACK now (%d s left): a vault feed is stale" % left))
        elif live == 0:
            res.append(("WARN", "the vault cannot answer live (live leg 0) and the fallback is not in use"))
        lvl = "FAIL" if age > POKE_FAIL_S else ("WARN" if age > POKE_WARN_S else "PASS")
        res.append((lvl, "wrapper stored price %s ago (poke every 6 h; WARN above %s, FAIL above %s); live leg %d, stored leg %d" % (dur(age), dur(POKE_WARN_S), dur(POKE_FAIL_S), live, stored)))
    elif role["name"] == "op1":
        res.append(("WARN", "wrapper shareState() could not be read from the public endpoint"))
    if role["name"] == "orderkeeper":
        oc = chain.get("orders")
        if oc is None:
            res.append(("WARN", "independent order check not run (no chain endpoint)"))
        elif oc.get("error"):
            res.append(("WARN", "independent order check could not read the registry: %s" % oc["error"]))
        else:
            if oc.get("paused"):
                res.append(("WARN", "the order registry is PAUSED: no order can execute"))
            if oc.get("missed"):
                res.append(("FAIL", "MISSED ORDER: order id(s) %s executable on two chain reads %d s apart and still open (the keeper did not execute them)" % (",".join(str(i) for i in oc["missed"]), ORDER_GAP_S)))
            if oc.get("due_once"):
                res.append(("WARN", "order id(s) %s executable on one read but gone on the next (executed in between; run again to confirm)" % ",".join(str(i) for i in oc["due_once"])))
            if oc.get("oracle_wait"):
                res.append(("WARN", "%d open order(s) cannot be evaluated: price feed unavailable (canExecute reason 5)" % oc["oracle_wait"]))
            if not oc.get("missed") and not oc.get("due_once") and not oc.get("paused"):
                res.append(("PASS", "independent chain check: %d open order(s) of %d ids, none executable and unexecuted%s%s" % (oc.get("open", 0), max(0, oc.get("next", 1) - 1), ("; %d to sweep" % oc["sweep"]) if oc.get("sweep") else "", " (newest %d ids)" % ORDER_LOOKBACK if oc.get("truncated") else "")))
    verdict = "FAIL" if any(l == "FAIL" for l, _ in res) else ("WARN" if any(l == "WARN" for l, _ in res) else "PASS")
    return res, verdict

def confirm(word, prompt):
    if not sys.stdin.isatty():
        print("stdin is not a terminal: the confirmation must be typed by the operator; skipped")
        return False
    return input(prompt).strip() == word

def main(argv):
    only = None; no_chain = False; no_ssh = False; restart = False
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--only": only = set(argv[i + 1].split(",")); i += 1
        elif a == "--no-chain": no_chain = True
        elif a == "--no-ssh": no_ssh = True
        elif a == "--restart-inactive": restart = True
        elif a in ("-h", "--help"): print("usage: grant-host-status.sh [--only role[,role]] [--no-chain] [--no-ssh] [--restart-inactive]   (see the header of the script and grant-host-status.md)"); return 0
        else: print("unknown argument: " + a, file=sys.stderr); return 2
        i += 1
    roles = [r for r in ROLES if not only or r["name"] in only]
    now = int(time.time())
    print("HOST STATUS at %s (read-only%s). Wallets from avalanche-pilot-hosts.md; orderkeeper from avalanche-order-keeper.md; dlmmkeeper from the UNCOMMITTED DLMM ceremony doc." % (iso(now), "; --restart-inactive armed" if restart else ""))
    head = None
    if not no_chain:
        try:
            head = int(rpc("eth_blockNumber", []), 16)
            print("public chain endpoint: head block %d (%s)" % (head, iso(block_ts(head))))
        except RpcError as e:
            print("WARN public chain endpoint unreachable: %s (nonce, balance and last-transaction columns will be empty)" % e)
    rows = []; failed = False
    pk = poke_state() if head is not None else None
    def gather(r):
        d, err = (None, "ssh skipped (--no-ssh)") if no_ssh else probe(r)
        ch = chain_info(r, head) if head is not None else {}
        return d, err, ch
    print("probing %d roles in parallel (each bounded to about 85 s)..." % len(roles), flush=True)
    ex = ThreadPoolExecutor(max_workers=max(1, len(roles)) + 1)
    ofut = ex.submit(order_check) if (head is not None and any(r["name"] == "orderkeeper" for r in roles)) else None
    futs = [(r, ex.submit(gather, r)) for r in roles]
    got = {}
    for r, f in futs:
        try:
            got[r["name"]] = f.result(timeout=85)
        except Exception as e:
            got[r["name"]] = (None, "probe timed out or failed (%s)" % type(e).__name__, {})
    ord_res = None
    if ofut is not None:
        try:
            ord_res = ofut.result(timeout=40)
        except Exception as e:
            ord_res = {"error": "check timed out or failed (%s)" % type(e).__name__}
    ex.shutdown(wait=False, cancel_futures=True)
    for r in roles:
        print("\n=== %s: %s  root@%s  unit %s" % (r["name"], r["what"], r["ip"], r["unit"]))
        d, err, ch = got[r["name"]]
        ch["_ssh_err"] = err
        if pk is not None:
            ch["poke"] = pk; ch["now"] = now
        if r["name"] == "orderkeeper" and ord_res is not None:
            ch["orders"] = ord_res
        if no_ssh:
            res, verdict = [("INFO", "ssh skipped")], "SKIPPED"
        else:
            res, verdict = evaluate(r, d, ch, now)
        for lvl, txt in res:
            print("%-5s %s: %s" % (lvl, r["name"], redact(txt)))
        if d and d.get("installed") == "yes":
            rnow = num(d, "now") or now
            since = num(d, "since"); csince = num(d, "ctr_since")
            print("      unit uptime %s (restarts by systemd: %s)   container uptime %s (docker restarts: %s)" % (dur(rnow - since) if since else "-", d.get("nrestarts", "-"), dur(rnow - csince) if csince else "-", d.get("ctr_restarts", "-")))
            print("      last log     %s" % (redact(d.get("lastlog", "")) or "(none)"))
            print("      last action  %s" % (redact(d.get("lastaction", "")) or "(no transaction hash in the journal in 14 days; the chain line below is authoritative)"))
        if ch.get("nonce") is not None:
            lt = ch.get("lasttx_ts")
            print("      wallet %s: nonce %d, %.6f AVAX, last transaction %s%s" % (r["wallet"], ch["nonce"], ch["avax"], ch.get("lasttx", "-"), (" at " + iso(lt) + " (" + dur(now - lt) + " ago)") if lt else ""))
        failed = failed or verdict == "FAIL"
        rows.append((r, d, ch, verdict))
    if restart:
        for idx, (r, d, ch, verdict) in enumerate(rows):
            if not d or d.get("installed") != "yes" or d.get("active") == "active":
                continue
            if r["ip"] != r["default_ip"]:
                print("\n--- %s: REFUSING to restart: the address %s was overridden and is not the built-in Avalanche pilot address %s" % (r["name"], r["ip"], r["default_ip"])); continue
            print("\n--- %s: unit %s is '%s' (enabled: %s)." % (r["name"], r["unit"], d.get("active"), d.get("enabled")))
            if d.get("enabled") != "enabled":
                print("    WARNING: the unit is not enabled: it was staged without being started (or stopped on purpose). Restarting it lets the process SIGN.")
            if not confirm("RESTART", "    Type RESTART to run 'systemctl restart %s' on %s (%s): " % (r["unit"], r["name"], r["ip"])):
                print("    not confirmed: left as it is"); continue
            rc, out, err = ssh(r["ip"], "systemctl restart %s; sleep 10; echo done" % r["unit"], stdin_text=None)
            print("    restart command rc=%d %s" % (rc, redact((err or out).strip()[-200:])))
            d2, e2 = probe(r)
            res, v2 = evaluate(r, d2, ch, now)
            for lvl, txt in res:
                print("    %-5s re-check %s: %s" % (lvl, r["name"], redact(txt)))
            if d2:
                print("    last log     %s" % redact(d2.get("lastlog", "")))
            rows[idx] = (r, d2, ch, v2)
            failed = any(x[3] == "FAIL" for x in rows)
    print("\n%-12s %-16s %-18s %-9s %-21s %-7s %-10s %-21s %s" % ("ROLE", "HOST", "ACTIVE/ENABLED", "UPTIME", "LAST LOG (UTC)", "NONCE", "AVAX", "LAST TX (UTC)", "VERDICT"))
    for r, d, ch, verdict in rows:
        if d and d.get("installed") == "yes":
            rnow = num(d, "now") or now; since = num(d, "since")
            ae = "%s/%s" % (d.get("active", "?"), d.get("enabled", "?")); up = dur(rnow - since) if since and d.get("active") == "active" else "-"
            ll = iso(parse_log_ts(d.get("lastlog")))
        else:
            ae = "-" if not d else "not installed"; up = "-"; ll = "-"
        print("%-12s %-16s %-18s %-9s %-21s %-7s %-10s %-21s %s" % (r["name"], r["ip"], ae, up, ll, ch.get("nonce", "-"), ("%.4f" % ch["avax"]) if "avax" in ch else "-", iso(ch.get("lasttx_ts")) if ch.get("lasttx_ts") else ("-" if "nonce" not in ch else ch.get("lasttx", "-")[:20]), verdict))
    print("\nOVERALL: %s" % ("FAIL" if failed else "PASS (no FAIL line; read the WARN lines)"))
    return 1 if failed else 0

if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
PY_END
if [ "${1:-}" = "--dump-python" ]; then printf '%s\n' "$PYCODE"; exit 0; fi
exec "$PYTHON" -I -c "$PYCODE" "$@"
