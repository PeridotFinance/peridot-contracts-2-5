#!/usr/bin/env bash
# grant-healthchecks-create: create (or find) the six Healthchecks.io dead-man checks of the Avalanche pilot through the Healthchecks API, and store their ping URLs.
#   usage: grant-healthchecks-create.sh plan | apply
#   reads  : the Healthchecks project API key (READ-WRITE key, not the read-only one) from $HC_API_KEY_FILE (default /Users/joshua/Peridot/secrets/healthchecks-api-key)
#   writes : $HC_PING_FILE (default /Users/joshua/Peridot/secrets/healthchecks-ping-urls.env, mode 600, outside the repo): export DEADMAN_URL_<ROLE>='https://hc-ping.com/<uuid>'
# Nothing secret is printed: the output shows check names, whether each was created or found, and an 8-hex fingerprint of each ping URL. The API key and the ping URLs never
# appear on a command line (python reads the key file and talks to https://healthchecks.io directly). Idempotent: `unique: ["name"]` makes a second run find the existing check.
# Settings (from avalanche-alerts-setup-steps.md): period 1 minute, grace 5 minutes (rebalancer 10), channels "*" = every integration of the project (email, Telegram).
# After this: `. contracts/tools/grant-alert-secrets.sh` loads the Telegram token/chat id and these URLs into YOUR shell for grant-telegram-alerts.sh / grant-deadman.sh.
set -uo pipefail
MODE="${1:-plan}"
HC_API_KEY_FILE="${HC_API_KEY_FILE:-/Users/joshua/Peridot/secrets/healthchecks-api-key}"
HC_PING_FILE="${HC_PING_FILE:-/Users/joshua/Peridot/secrets/healthchecks-ping-urls.env}"
HC_API_BASE="${HC_API_BASE:-https://healthchecks.io}"
case "$MODE" in plan|apply) ;; *) echo "usage: $0 plan|apply" >&2; exit 2;; esac
[ -f "$HC_API_KEY_FILE" ] || { echo "missing $HC_API_KEY_FILE (put the project's read-write API key there, mode 600)" >&2; exit 1; }
perm="$(stat -f '%Lp' "$HC_API_KEY_FILE" 2>/dev/null || stat -c '%a' "$HC_API_KEY_FILE")"
[ "$perm" = 600 ] || { echo "$HC_API_KEY_FILE must be mode 600 (is $perm)" >&2; exit 1; }
HC_MODE="$MODE" HC_API_KEY_FILE="$HC_API_KEY_FILE" HC_PING_FILE="$HC_PING_FILE" HC_API_BASE="$HC_API_BASE" python3 -I - <<'PY'
import os, sys, json, hashlib, socket, urllib.request, urllib.error
_g = socket.getaddrinfo
socket.getaddrinfo = lambda h, p, family=0, type=0, proto=0, flags=0: _g(h, p, socket.AF_INET, type, proto, flags)  # IPv4 only
mode = os.environ["HC_MODE"]; base = os.environ["HC_API_BASE"].rstrip("/")
key = open(os.environ["HC_API_KEY_FILE"]).read().strip()
CHECKS = [("op1", 300), ("op2", 300), ("keeper", 300), ("rebalancer", 600), ("orderkeeper", 300), ("dlmmkeeper", 300)]
def fp(s): return hashlib.sha256(s.encode()).hexdigest()[:8]
if mode == "plan":
    for role, grace in CHECKS: print("would create or find: [Avalanche] %s  period 60 s  grace %d s  channels *  tags avalanche" % (role, grace))
    print("ping URLs would be written to %s (mode 600)" % os.environ["HC_PING_FILE"]); sys.exit(0)
out = []; rc = 0
for role, grace in CHECKS:
    body = json.dumps({"name": "[Avalanche] %s" % role, "tags": "avalanche", "timeout": 60, "grace": grace, "channels": "*", "unique": ["name"],
                       "desc": "Dead-man for the Avalanche pilot %s process (pings only while the unit is active and a cycle ran recently)" % role}).encode()
    req = urllib.request.Request(base + "/api/v3/checks/", data=body, method="POST", headers={"X-Api-Key": key, "content-type": "application/json", "user-agent": "pilot-hc-create"})
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            j = json.loads(r.read()); created = (r.status == 201)
        url = j.get("ping_url") or ""
        if not url.startswith("https://hc-ping.com/"): raise ValueError("no ping_url in the answer")
        out.append((role, url)); print("%-12s %s  ping url fp %s  channels: %s" % (role, "CREATED" if created else "found  ", fp(url), "set" if j.get("channels") is not None else "n/a"))
    except urllib.error.HTTPError as e:
        print("%-12s FAIL http %s (%s)" % (role, e.code, "wrong or read-only API key" if e.code in (401, 403) else "see healthchecks.io")); rc = 1
    except Exception as e:
        print("%-12s FAIL %s" % (role, type(e).__name__)); rc = 1
if len(out) == len(CHECKS):
    p = os.environ["HC_PING_FILE"]
    fd = os.open(p + ".tmp", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    os.write(fd, ("".join("export DEADMAN_URL_%s='%s'\n" % (r.upper(), u) for r, u in out)).encode()); os.close(fd); os.replace(p + ".tmp", p)
    print("wrote %d ping URLs to %s (mode 600)" % (len(out), p))
else:
    print("not all checks exist: no file written"); rc = rc or 1
sys.exit(rc)
PY
