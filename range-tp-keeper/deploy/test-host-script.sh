#!/usr/bin/env bash
# Tests range-keeper-host.sh with a STUB ssh (no network, no Droplet): argv is recorded, stdin is captured, canned answers are returned.
#   bash -n under bash 3.2, plan mode (no ssh at all), the custodian placeholder rule, the endpoint never in an argument or in stdout, nothing enabled or started.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; SCRIPT="$HERE/range-keeper-host.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; fail=1; }
cat > "$T/ssh" <<'STUB'
#!/usr/bin/env bash
echo "ARGV: $*" >> "$STUBLOG"
echo "---- stdin" >> "$STUBLOG"; cat >> "$STUBLOG"; echo "---- end" >> "$STUBLOG"
case "$*" in *"ADDRESS"*|*"bash -s"*) echo "ADDRESS 0x00000000000000000000000000000000000A11CE";; esac
exit 0
STUB
chmod +x "$T/ssh"
export STUBLOG="$T/log" SSH_BIN="$T/ssh" PILOT_SSH_KEY=/dev/null
SECRET="https://rpc.example.invalid/v2/SECRETKEY1234567890"
/bin/bash -n "$SCRIPT" && ok "bash -n under /bin/bash $(/bin/bash -c 'echo $BASH_VERSION')" || bad "bash -n"
: > "$T/log"; /bin/bash "$SCRIPT" plan bootstrap 192.0.2.1 > "$T/plan1.out" 2>&1; [ ! -s "$T/log" ] && grep -q '\[plan\]' "$T/plan1.out" && ok "plan bootstrap: prints a plan, makes no ssh call" || bad "plan bootstrap"
: > "$T/log"; AVALANCHE_MAINNET_RPC_URL="$SECRET" /bin/bash "$SCRIPT" plan stage 192.0.2.1 "$HERE/../config/host.json" 0x00000000000000000000000000000000000C0DE1 > "$T/plan2.out" 2>&1; [ ! -s "$T/log" ] && ok "plan stage: no ssh call" || bad "plan stage"
grep -q "SECRETKEY" "$T/plan2.out" && bad "plan output contains the endpoint" || ok "plan output does not contain the endpoint"
/bin/bash "$SCRIPT" stage 192.0.2.1 "$HERE/../config/host.json" 0x0000000000000000000000000000000000000000 >/dev/null 2>&1; [ $? -ne 0 ] && ok "stage refuses the zero-address placeholder" || bad "zero custodian accepted"
/bin/bash "$SCRIPT" stage 192.0.2.1 "$HERE/../config/host.json" 0x123 >/dev/null 2>&1; [ $? -ne 0 ] && ok "stage refuses a malformed custodian" || bad "malformed custodian accepted"
AVALANCHE_MAINNET_RPC_URL="" /bin/bash "$SCRIPT" stage 192.0.2.1 "$HERE/../config/host.json" 0x00000000000000000000000000000000000C0DE1 >/dev/null 2>&1; [ $? -ne 0 ] && ok "stage refuses to run without the endpoint in the environment" || bad "stage ran without an endpoint"
: > "$T/log"; /bin/bash "$SCRIPT" bootstrap 192.0.2.1 > "$T/boot.out" 2>&1
grep -q "range keeper wallet: 0x00000000000000000000000000000000000A11CE" "$T/boot.out" && ok "bootstrap prints only the address" || bad "bootstrap address"
grep -q "cast send 0x00000000000000000000000000000000000A11CE --value <N>ether --ledger --from 0x064eFE76812F5f18Bd1aA9708739Fb33C810B2dD" "$T/boot.out" && ok "bootstrap prints the funding command template" || bad "funding template"
grep -q "pilot-range-keeper:local" "$T/log" && grep -q "rangekeeper.env" "$T/log" && ok "bootstrap: own image, own env file" || bad "bootstrap targets"
grep -qE "systemctl (enable|start)|--now" "$T/log" && bad "bootstrap starts or enables something" || ok "bootstrap enables and starts nothing"
: > "$T/log"; AVALANCHE_MAINNET_RPC_URL="$SECRET" AVALANCHE_MAINNET_WS_URL="wss://ws.example.invalid/SECRETWS99" /bin/bash "$SCRIPT" stage 192.0.2.1 "$HERE/../config/host.json" 0x00000000000000000000000000000000000C0DE1 > "$T/stage.out" 2>&1
grep "^ARGV" "$T/log" | grep -q "SECRETKEY\|SECRETWS" && bad "an endpoint appears in an ssh ARGUMENT" || ok "no endpoint in any ssh argument"
grep -q "SECRETKEY" "$T/stage.out" && bad "an endpoint appears in the script's output" || ok "no endpoint in the script's output"
grep -q "AVALANCHE_MAINNET_RPC_URL=$SECRET" "$T/log" && ok "the endpoint travels on stdin (a pipe) into /etc/pilot/rangekeeper.env" || bad "endpoint not piped"
grep -q '"custodian": "0x00000000000000000000000000000000000C0DE1"' "$T/log" && ok "the pushed config has the custodian filled in" || bad "custodian not substituted"
grep -q '0x0000000000000000000000000000000000000000' <(sed -n '/---- stdin/,/---- end/p' "$T/log" | grep -v 'ADDRESS') && bad "a zero-address placeholder is left in the pushed config" || ok "no placeholder left in the pushed config"
grep -qE "systemctl (enable|start|restart)|--now" "$T/log" && bad "stage starts or enables something" || ok "stage installs the unit without enabling or starting it"
grep -q "nothing started" "$T/stage.out" && ok "stage says nothing started" || bad "stage message"
exit $fail
