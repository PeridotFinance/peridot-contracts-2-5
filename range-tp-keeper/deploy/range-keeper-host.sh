#!/usr/bin/env bash
# The range take-profit keeper's host role "rangekeeper" on the order keeper's Droplet (104.248.42.205), with its OWN NEW hot wallet, its OWN volume, its OWN
# systemd unit. Modelled on order-keeper/deploy/orderkeeper-host.sh. NOTHING here starts the keeper.
#   bootstrap <ip>                         ships range-tp-keeper/ sources, builds the image ON the Droplet, mounts the data volume, generates the keystore ON
#                                          the Droplet if absent (password written to /etc/pilot/rangekeeper.env, root 600, never leaves it); prints ONLY the public
#                                          address and the funding command template.
#   stage <ip> <host.json> <custodian>     writes the public config to the volume with the custodian address filled in (the ONLY placeholder of config/host.json;
#                                          the zero address is refused), writes AVALANCHE_MAINNET_RPC_URL (and AVALANCHE_MAINNET_WS_URL if set) into
#                                          /etc/pilot/rangekeeper.env from THIS shell's environment through a pipe (never an argument, never printed), installs the
#                                          systemd unit WITHOUT enabling or starting it.
#   plan <bootstrap|stage> <args...>       prints what would run; no ssh, no network, nothing written.
# The data volume `pilot-rangekeeper-data` must exist and be attached to the Droplet first (the bootstrap stops with a clear message if it is not).
# Starting is a separate, explicit step:  ssh root@<ip> systemctl enable --now pilot-range-keeper
set -euo pipefail
PLAN=0
if [ "${1:-}" = "plan" ]; then PLAN=1; shift; fi
CMD="${1:?bootstrap|stage}"; IP="${2:?ip}"
HERE="$(cd "$(dirname "$0")" && pwd)"; SRC="$(cd "$HERE/.." && pwd)"
SSHBIN="${SSH_BIN:-ssh}"
SSH=("$SSHBIN" -i "${PILOT_SSH_KEY:-$HOME/.ssh/peridot-pilot_ed25519}" -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new "root@$IP")
VOL=/mnt/pilot_rangekeeper_data
KS=range-keeper.json
say() { printf '%s\n' "$*"; }
unit_text() { cat <<'UNIT'
[Unit]
Description=pilot range take-profit keeper
After=docker.service network-online.target
Requires=docker.service

[Service]
Restart=always
RestartSec=10
ExecStartPre=-/usr/bin/docker rm -f range-keeper
ExecStart=/usr/bin/docker run --name range-keeper --read-only --tmpfs /tmp --cap-drop ALL --security-opt no-new-privileges --env-file /etc/pilot/rangekeeper.env -e RANGE_KEEPER_CONFIG=/data/config/host.json -v /mnt/pilot_rangekeeper_data:/data pilot-range-keeper:local run
ExecStop=/usr/bin/docker stop -t 60 range-keeper

[Install]
WantedBy=multi-user.target
UNIT
}
case "$CMD" in
bootstrap)
  if [ "$PLAN" = 1 ]; then
    say "[plan] ssh root@$IP: wait for cloud-init, ensure 2G swap"
    say "[plan] tar $SRC (without node_modules, dist, dist-prod, state) | ssh root@$IP: unpack to /opt/pilot/range-tp-keeper, docker build -t pilot-range-keeper:local"
    say "[plan] ssh root@$IP: mount /dev/disk/by-id/scsi-0DO_Volume_pilot-rangekeeper-data at $VOL (stops if the volume is not attached), create keystore/state/config (owner 1000)"
    say "[plan] ssh root@$IP: generate $VOL/keystore/$KS ON the Droplet if absent; password into /etc/pilot/rangekeeper.env (root 600); print the address only"
    exit 0
  fi
  "${SSH[@]}" 'until [ -f /opt/pilot/cloud-init-done ]; do sleep 3; done; if ! swapon --show | grep -q .; then fallocate -l 2G /swapfile && chmod 600 /swapfile && mkswap /swapfile >/dev/null && swapon /swapfile && echo "/swapfile none swap sw 0 0" >> /etc/fstab; fi' </dev/null
  tar --exclude node_modules --exclude dist --exclude dist-prod --exclude state -czf - -C "$SRC" . | "${SSH[@]}" 'rm -rf /opt/pilot/range-tp-keeper && mkdir -p /opt/pilot/range-tp-keeper && tar xzf - -C /opt/pilot/range-tp-keeper && docker build -q -t pilot-range-keeper:local /opt/pilot/range-tp-keeper' | sed 's/^/  build: /'
  OUT="$("${SSH[@]}" bash -s <<'REMOTE'
set -euo pipefail
VOL=/mnt/pilot_rangekeeper_data
KS=range-keeper.json
if ! mountpoint -q "$VOL"; then
  DEV=/dev/disk/by-id/scsi-0DO_Volume_pilot-rangekeeper-data
  for i in $(seq 1 30); do [ -e "$DEV" ] && break; sleep 2; done
  [ -e "$DEV" ] || { echo "data volume pilot-rangekeeper-data is not attached to this Droplet: create and attach it first" >&2; exit 1; }
  mkdir -p "$VOL" && mount -o defaults,nofail,discard,noatime "$DEV" "$VOL"
  grep -q "$VOL" /etc/fstab || echo "$DEV $VOL ext4 defaults,nofail,discard,noatime 0 2" >> /etc/fstab
fi
mkdir -p "$VOL/keystore" "$VOL/state" "$VOL/config" /etc/pilot && chown -R 1000:1000 "$VOL/keystore" "$VOL/state" "$VOL/config" && chmod 700 "$VOL/keystore"
if [ -f "$VOL/keystore/$KS" ]; then echo "keystore exists, nothing generated"; echo "ADDRESS $(cat "$VOL/address.txt")"; exit 0; fi
umask 077
PW="$(openssl rand -base64 36)"
printf 'RANGE_KEEPER_KEYSTORE_PASSWORD=%s\n' "$PW" > /etc/pilot/rangekeeper.env; chmod 600 /etc/pilot/rangekeeper.env
trap 'shred -u /root/.rksenv 2>/dev/null || rm -f /root/.rksenv' EXIT
printf 'KS_PASSWORD=%s\n' "$PW" > /root/.rksenv
docker run --rm --user 1000:1000 --env-file /root/.rksenv -v "$VOL/keystore:/out" --entrypoint node pilot-range-keeper:local -e '
const { Wallet } = require("ethers"); const fs = require("fs");
(async () => { const w = Wallet.createRandom(); fs.writeFileSync("/out/range-keeper.json", await w.encrypt(process.env.KS_PASSWORD), { mode: 0o600 }); console.log(w.address); })();' > "$VOL/address.txt"
shred -u /root/.rksenv 2>/dev/null || rm -f /root/.rksenv
chmod 600 "$VOL/keystore/$KS"
echo "ADDRESS $(cat "$VOL/address.txt")"
REMOTE
)"
  say "$OUT"
  ADDR="$(printf '%s\n' "$OUT" | sed -n 's/^ADDRESS //p' | tail -1)"
  say ""
  say "range keeper wallet: $ADDR"
  say "fund it (the Ledger signs; amount per the ceremony DRAFT, section 9):"
  say "  cast send $ADDR --value <N>ether --ledger --from 0x064eFE76812F5f18Bd1aA9708739Fb33C810B2dD"
  ;;
stage)
  CFG="${3:?host.json}"; CUSTODIAN="${4:?custodian address}"
  [[ "$CUSTODIAN" =~ ^0x[0-9a-fA-F]{40}$ ]] || { echo "custodian must be a 0x address of 40 hex digits" >&2; exit 2; }
  if [ "$(printf '%s' "$CUSTODIAN" | tr 'A-F' 'a-f')" = "0x0000000000000000000000000000000000000000" ]; then echo "the zero address is the placeholder: pass the deployed custodian proxy address" >&2; exit 2; fi
  FILLED="$(python3 - "$CFG" "$CUSTODIAN" <<'PY'
import json, sys
c = json.load(open(sys.argv[1]))
assert c["custodian"] == "0x0000000000000000000000000000000000000000", "the config's custodian is not the placeholder"
assert c["chainId"] == 43114 and c["alerts"]["prefix"] == "[Avalanche]"
c["custodian"] = sys.argv[2]
print(json.dumps(c, indent=2))
PY
)"
  if [ "$PLAN" = 1 ]; then
    say "[plan] ssh root@$IP: write $VOL/config/host.json (custodian $CUSTODIAN), owner 1000, mode 644"
    say "[plan] ssh root@$IP: write AVALANCHE_MAINNET_RPC_URL (and AVALANCHE_MAINNET_WS_URL if set) into /etc/pilot/rangekeeper.env from the environment through a pipe"
    say "[plan] ssh root@$IP: install /etc/systemd/system/pilot-range-keeper.service, daemon-reload; NOT enabled, NOT started"
    exit 0
  fi
  : "${AVALANCHE_MAINNET_RPC_URL:?AVALANCHE_MAINNET_RPC_URL must be set in the environment}"
  printf '%s\n' "$FILLED" | "${SSH[@]}" "cat > $VOL/config/host.json && chown 1000:1000 $VOL/config/host.json && chmod 644 $VOL/config/host.json"
  { printf 'AVALANCHE_MAINNET_RPC_URL=%s\n' "$AVALANCHE_MAINNET_RPC_URL"; if [ -n "${AVALANCHE_MAINNET_WS_URL:-}" ]; then printf 'AVALANCHE_MAINNET_WS_URL=%s\n' "$AVALANCHE_MAINNET_WS_URL"; fi; } | "${SSH[@]}" "set -e; umask 077; sed -i -e '/^AVALANCHE_MAINNET_RPC_URL=/d' -e '/^AVALANCHE_MAINNET_WS_URL=/d' /etc/pilot/rangekeeper.env; cat >> /etc/pilot/rangekeeper.env; chmod 600 /etc/pilot/rangekeeper.env; grep -c '^AVALANCHE_.*_URL=' /etc/pilot/rangekeeper.env | sed 's/^/  env lines with endpoints: /'"
  unit_text | "${SSH[@]}" "cat > /etc/systemd/system/pilot-range-keeper.service && systemctl daemon-reload && echo \"  unit enabled: \$(systemctl is-enabled pilot-range-keeper 2>&1)  active: \$(systemctl is-active pilot-range-keeper 2>&1)\"" || true
  say "  staged range keeper: nothing started"
  ;;
*) echo "bad command" >&2; exit 2 ;;
esac
