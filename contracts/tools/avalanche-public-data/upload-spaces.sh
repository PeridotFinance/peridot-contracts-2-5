#!/usr/bin/env bash
# upload-spaces.sh : publish the Avalanche pilot public data file to the DigitalOcean Spaces bucket under avalanche/, public-read, Cache-Control max-age 300.
#
#   plan                      (default) offline: bucket, region, endpoint, key, public URL, ACL, cache header, credential files (paths only). No network.
#   check                     read-only: HEAD the bucket and list the avalanche/ prefix (signed requests; prints no secret).
#   upload [--unattended] F   validates F (JSON, schemaVersion 1, finite numbers), then PUTs it to avalanche/public-data.json with
#                             x-amz-acl: public-read and Cache-Control: public, max-age=300. Interactive: typed word UPLOAD. --unattended skips the typed word
#                             (used only by the systemd service; it still validates and still refuses a non-valid file).
#   verify                    read-only, anonymous: GET the public URL, show status, Cache-Control, Content-Type and whether the CORS header is returned for a browser Origin.
#   cors-show                 read-only: GET bucket CORS (needs a key allowed to read bucket settings; a bucket-limited key usually gets AccessDenied).
#   cors-apply                typed word CORS: PUTs cors.xml (bucket-wide CORS: GET/HEAD from any origin). NOT part of the daily job; the lead applies it once.
#
# Credentials: ONLY the two files below (never on a command line, never in the environment, never printed; spaces_s3.py reads them inside the process and refuses
# files that are group/world readable):
#   SPACES_ACCESS_KEY_FILE (default /Users/joshua/Peridot/secrets/spaces-access-key)   SPACES_SECRET_KEY_FILE (default /Users/joshua/Peridot/secrets/spaces-secret-key)
# Settings (env, all non-secret):
#   SPACES_BUCKET (default peridot-evidence: found by signed HEAD, see the measurement doc)   SPACES_REGION (default fra1)   SPACES_PREFIX (default avalanche/)
#   SPACES_OBJECT (default public-data.json)
# Tool: python3 standard library (spaces_s3.py, AWS Signature V4). No aws cli, s3cmd or rclone is needed or installed.
set -euo pipefail
case $- in *x*) echo "refusing to run under xtrace (set -x)" >&2; exit 2;; esac
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PY="${PYTHON_BIN:-python3}"
BUCKET="${SPACES_BUCKET:-peridot-evidence}"
REGION="${SPACES_REGION:-fra1}"
PREFIX="${SPACES_PREFIX:-avalanche/}"
OBJECT="${SPACES_OBJECT:-public-data.json}"
KEY="${PREFIX}${OBJECT}"
export SPACES_REGION="$REGION"
export SPACES_ACCESS_KEY_FILE="${SPACES_ACCESS_KEY_FILE:-/Users/joshua/Peridot/secrets/spaces-access-key}"
export SPACES_SECRET_KEY_FILE="${SPACES_SECRET_KEY_FILE:-/Users/joshua/Peridot/secrets/spaces-secret-key}"
URL="https://${BUCKET}.${REGION}.digitaloceanspaces.com/${KEY}"
S3="$PY -I $HERE/spaces_s3.py"

[[ "$BUCKET" =~ ^[a-z0-9][a-z0-9.-]{2,62}$ ]] || { echo "bad SPACES_BUCKET" >&2; exit 2; }
[[ "$REGION" =~ ^[a-z0-9]{3,6}$ ]] || { echo "bad SPACES_REGION" >&2; exit 2; }
[[ "$PREFIX" == avalanche/* ]] || { echo "REFUSING: SPACES_PREFIX must start with avalanche/ (this tool writes only there)" >&2; exit 2; }

confirm_word() { [ -t 0 ] || { echo "stdin is not a terminal: the confirmation must be typed by the operator; refusing" >&2; return 1; }
  local ans; printf '%s' "$2"; read -r ans; [ "$ans" = "$1" ]; }

validate_file() { "$PY" -I - "$1" <<'PYV'
import json, math, sys
p = sys.argv[1]
try:
    with open(p, "r", encoding="utf-8") as fh:
        raw = fh.read()
    d = json.loads(raw, parse_constant=lambda c: (_ for _ in ()).throw(ValueError("non-finite constant " + c)))
except Exception as e:
    sys.exit("invalid JSON: %s" % type(e).__name__)
def walk(o):
    if isinstance(o, float) and not math.isfinite(o):
        sys.exit("non-finite number")
    if isinstance(o, dict):
        [walk(x) for x in o.values()]
    elif isinstance(o, list):
        [walk(x) for x in o]
walk(d)
if d.get("schemaVersion") != 1 or d.get("chainId") != 43114:
    sys.exit("not a schemaVersion 1 / chain 43114 public data file")
for k in ("prices", "markets", "vaults", "block", "updatedAt"):
    if k not in d:
        sys.exit("missing key " + k)
for n, v in d["vaults"].items():
    if not (isinstance(v.get("tvlUsd"), (int, float)) and v["tvlUsd"] >= 0):
        sys.exit("vault %s: tvlUsd missing or negative" % n)
print("file ok: block %s, updatedAt %s, %d bytes" % (d["block"], d["updatedAt"], len(raw.encode())))
PYV
}

mode="${1:-plan}"; shift || true
case "$mode" in
  plan)
    cat <<EOF
bucket      : $BUCKET   (region $REGION, endpoint https://$REGION.digitaloceanspaces.com)
object key  : $KEY
public URL  : $URL
ACL         : public-read       Cache-Control: public, max-age=300       Content-Type: application/json
credentials : files only: $SPACES_ACCESS_KEY_FILE and $SPACES_SECRET_KEY_FILE (read inside spaces_s3.py; never printed)
tool        : $PY $HERE/spaces_s3.py (SigV4, standard library)
modes       : check | upload [--unattended] FILE | verify | cors-show | cors-apply
EOF
    ;;
  check)
    echo "== head-bucket $BUCKET"; $S3 head-bucket --bucket "$BUCKET"
    echo "== list $PREFIX"; $S3 list --bucket "$BUCKET" --prefix "$PREFIX" | grep -E '^HTTP|<Key>|<KeyCount>|<IsTruncated>' || true
    ;;
  upload)
    unattended=0; [ "${1:-}" = "--unattended" ] && { unattended=1; shift; }
    f="${1:?usage: upload [--unattended] FILE}"
    [ -f "$f" ] || { echo "no such file: $f" >&2; exit 2; }
    validate_file "$f"
    if [ "$unattended" = 0 ]; then
      echo "About to PUBLISH $f to $URL (public-read, max-age=300). The object becomes world readable."
      confirm_word UPLOAD "type UPLOAD to continue: " || { echo "not confirmed; nothing uploaded" >&2; exit 1; }
    fi
    $S3 put-object --bucket "$BUCKET" --key "$KEY" --file "$f" --acl public-read --cache-control "public, max-age=300" --content-type application/json
    echo "uploaded: $URL"
    ;;
  verify)
    echo "== anonymous GET $URL (Origin: https://example.org)"
    curl -4 -sS -m 20 -D - -o /dev/null -H "Origin: https://example.org" "$URL" | grep -i -E '^HTTP|^cache-control|^content-type|^access-control|^etag|^last-modified' || true
    echo "(CORS is in place for browsers only if an access-control-allow-origin line is shown above)"
    ;;
  cors-show) $S3 get-cors --bucket "$BUCKET" ;;
  cors-apply)
    echo "About to SET the CORS configuration of bucket $BUCKET (bucket-wide): GET/HEAD from any origin, from $HERE/cors.xml:"; cat "$HERE/cors.xml"
    confirm_word CORS "type CORS to continue: " || { echo "not confirmed; nothing changed" >&2; exit 1; }
    $S3 put-cors --bucket "$BUCKET" --file "$HERE/cors.xml"
    ;;
  *) echo "usage: $0 plan|check|upload [--unattended] FILE|verify|cors-show|cors-apply" >&2; exit 2;;
esac
