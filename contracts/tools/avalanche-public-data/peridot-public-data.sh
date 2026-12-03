#!/usr/bin/env bash
# peridot-public-data (installed at /usr/local/sbin/peridot-public-data by install-daily-timer.sh): build the public JSON from chain, then upload it.
# build-public-json.py exits 2 and leaves the previous file untouched when any read fails or validation fails; with set -e nothing is uploaded then, and the
# previous object in Spaces stays (its updatedAt shows how old it is). No secret is printed. Settings come from /etc/pilot/public-data.env (no secrets in it).
set -euo pipefail
LIB="${PERIDOT_PUBLIC_LIB:-/usr/local/lib/peridot-public}"
OUT="${PERIDOT_PUBLIC_OUT:-/var/lib/peridot-public/public-data.json}"
mkdir -p "$(dirname "$OUT")"
python3 -I "$LIB/build-public-json.py" --out "$OUT" --state "$(dirname "$OUT")/scan-state.json"
"$LIB/upload-spaces.sh" upload --unattended "$OUT"
