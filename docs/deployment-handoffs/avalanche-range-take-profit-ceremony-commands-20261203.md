# Range take-profit ceremony: the exact commands (3 Dec 2026, to run BEFORE the Avalanche team's testing starts). Run in order. Ledger = 0x064eFE76812F5f18Bd1aA9708739Fb33C810B2dD

**Prepared 3 Dec 2026. Nothing below has been run on a real network yet** (rehearsal 6 ran on a fork of mainnet on 1 Dec: 17 of 17). The Ledger is the signer of every transaction in sections D and F; the throwaway deployer signs section B; the user runs every command in his own terminal (where `AVALANCHE_MAINNET_RPC_URL` is set). The design, the gates and the safe-state table are in `avalanche-range-take-profit-ceremony-DRAFT.md`. Pinned source: commit `2f9c073bcb544a29b9dba2beed404475810a50f4` (branch `feat/range-take-profit`), sources sha256 `cbe0ec1d5896abb4018df3bb5aaace1c02513f420b162fda88baf74834929243`. Values marked **TO BE FILLED** exist only after stage 0 deploys. Decisions of 1 and 3 Dec 2026 built in (the range keeper wallet is funded with 0.8 AVAX; there is no open position, so the ceremony runs before the testers start): preset 4 only, the stub, the zero-open gate before T3, `gasPerExecution` 3,500,000, the range keeper on the order keeper's Droplet with its own wallet.

## The steps in order (each is detailed below)
| # | What | Signer | Section |
|---|---|---|---|
| 1 | Pin and size check of the committed source | none | A1 |
| 2 | Your two suites pass (old-pin suites and `rehearsal6.sh`, layout table, exit 0) | none | A2 |
| 3 | Throwaway deployer keystore, funded 1 AVAX | Ledger (1 transfer) | A3, A4 |
| 4 | Simulate stage 0, then deploy the contracts and verify (nothing wired) | deployer | B1 to B3 |
| 5 | Order keeper `gasPerExecution` 3,500,000 (file already edited), stage and restart | you (ssh) | B2 |
| 6 | Range keeper host: bootstrap, wallet printed, fund 0.8 AVAX (needs the volume first) | Ledger (1 transfer) | B3 |
| 7 | THE GATE: zero open positions and zero open orders | none | C0 |
| 8 | T1 custodian unwinders, T2 liquidator, T3 registry, T4 executor, T5 risk engine | Ledger (5 transactions) | C |
| 9 | Final read-backs | none | D |
| 10 | Range keeper: stage with the custodian address, enable, check journal | you (ssh) | E |
| 11 | One small live check through the frontend (open, create preset 4 order, cancel, close) | you | D (end) |

## Addresses (live, read from chain 30 Nov 2026, block 101,802,665)

| Item | Address |
|---|---|
| Ledger (owner of every ProxyAdmin, custodian admin) | `0x064eFE76812F5f18Bd1aA9708739Fb33C810B2dD` |
| Executor proxy / ProxyAdmin / live implementation | `0x445D51c8A684139e0Ec215C3Ed827D94Ee8b53af` / `0x5c82dDF8DbB64Fbd9b4D8f81848e34A829aeD514` / `0xc62dF326F43AAc75fDc2Bb5FC9658C8da17736f0` |
| Risk engine proxy / ProxyAdmin / live implementation | `0xE022c90DB98ea8B1615c5B422Cbf46878B76a470` / `0x632eFea26E42ae95f3a6b71E622cE3AbCb6a1E2e` / `0x98B5d2b3cFC88C2a9228d4036E7938F843F714E2` |
| Liquidator proxy / ProxyAdmin / live implementation | `0xaB9B345A32a338B15C2Bde6EFB0B42CDDFee3578` / `0x95B32444D03262F0AEc106f3B74101Fe5Ac3Ff39` / `0xb819F206607D448b0768081Af60bF11F0cE61B37` |
| Order registry proxy / ProxyAdmin / live implementation | `0x4676C8Cf50CEd18683d255faEC4DaA882cbef440` / `0xCd313165f45E47ef4124ab86A314DE9B78c5A068` / `0xA744A226C9C29586Dd949BE5d53f0D0dD503a7D3` |
| Close adapter v1 (live, stays deployed, unused afterwards) | `0x669715b4fcb5731554fF79C67931DC4f821A9de8` |
| Oracle the margin stack reads (NOT the controller's wrapper `0x939520DC...`) | `0x7BAB5406Cb4929f9b9492e1b2a43b65BF93AaFC0` |
| New: custodian implementation / proxy / adapter v2 / four implementations / stub | **TO BE FILLED** (printed by stage B, saved in `contracts/ceremony/range-addresses.env`) |
| Order keeper and range keeper Droplet | 104.248.42.205 |

Every terminal: `export ETH_RPC_URL="$AVALANCHE_MAINNET_RPC_URL"` (never type the URL into a command). Ledger: Avalanche app open, blind signing ON, compare the calldata printed by each step with the device. If any simulation does not print what is stated, STOP.

```
export LEDGER=0x064eFE76812F5f18Bd1aA9708739Fb33C810B2dD
export EXEC=0x445D51c8A684139e0Ec215C3Ed827D94Ee8b53af   PA_EXEC=0x5c82dDF8DbB64Fbd9b4D8f81848e34A829aeD514   OLD_EXEC_IMPL=0xc62dF326F43AAc75fDc2Bb5FC9658C8da17736f0
export RISK=0xE022c90DB98ea8B1615c5B422Cbf46878B76a470   PA_RISK=0x632eFea26E42ae95f3a6b71E622cE3AbCb6a1E2e   OLD_RISK_IMPL=0x98B5d2b3cFC88C2a9228d4036E7938F843F714E2
export LIQ=0xaB9B345A32a338B15C2Bde6EFB0B42CDDFee3578    PA_LIQ=0x95B32444D03262F0AEc106f3B74101Fe5Ac3Ff39    OLD_LIQ_IMPL=0xb819F206607D448b0768081Af60bF11F0cE61B37
export REG=0x4676C8Cf50CEd18683d255faEC4DaA882cbef440    PA_REG=0xCd313165f45E47ef4124ab86A314DE9B78c5A068    OLD_REG_IMPL=0xA744A226C9C29586Dd949BE5d53f0D0dD503a7D3
export ADAPTER_V1=0x669715b4fcb5731554fF79C67931DC4f821A9de8
export INIT_SLOT=0xf0c57e16840df040f15088dc2f81fe391c3923bec73e23a9662efc9c229c6a00   # OpenZeppelin 5 Initializable version slot
```

## A. Before the session
A1. Pin the committed source. The ceremony runs from your main checkout (the range files are untracked there, identical to the feature branch); the checks prove that:
```
cd /Users/joshua/Peridot/peridot-contracts-2-5
git rev-parse feat/range-take-profit          # MUST print 2f9c073bcb544a29b9dba2beed404475810a50f4
for f in $(git ls-tree -r --name-only feat/range-take-profit contracts/range-tp/src contracts/range-tp/script); do git show feat/range-take-profit:$f | cmp -s - $f || echo "DIFFERS from the commit: $f"; done; echo compared     # MUST print only: compared
cd contracts/range-tp && (find src script -name '*.sol' | LC_ALL=C sort | xargs shasum -a 256) | shasum -a 256     # MUST print cbe0ec1d5896abb4018df3bb5aaace1c02513f420b162fda88baf74834929243
forge build --skip test --sizes 2>&1 | grep -E "\(src/engine|^\| RangeTakeProfit" | awk -F'|' '{print $2,$3}'
```
The sizes must read: custodian (RangeTakeProfit) 21,775; stub 16,469; executor 24,211; risk engine 17,979; liquidator 18,739; registry 6,957; adapter 5,089 (confirmed on this commit 3 Dec 2026). Any other value: STOP.

A2. Rehearsal 6 on your own endpoint (one fork job at a time; it holds `/tmp/pilot-fork.lock`; it picks the block itself: head minus 3, recorded in the log; exit 42 means a rate limit: STOP and use a better endpoint, do not read the result as a pass):
```
cd /Users/joshua/Peridot/peridot-contracts-2-5/contracts/range-tp
./rehearsal6.sh; echo "exit=$?"
```
It writes `/Users/joshua/Peridot/.scratch/range-tp-run6/run6-<UTC time>.log` and `.summary.txt`, with every URL and host redacted. Expected: 20 tests passed, 0 failed (`test_00`, `test_00b`, `test_05` which runs the stage-0 deploy script and its `verify()` against the live chain, `test_10` to `test_16`, `test_20`, `test_21`, `test_30` to `test_34`, `test_40` to `test_42`; the exact count is in the summary). The user's run of 1 Dec had the first 17 (17 of 17, block 101,908,648); `test_15` (preset 4 only), `test_16` (the gate) and `test_42` (the stub) came after and have run offline only. **The run also prints the STORAGE LAYOUT TABLE** of the four proxies, old (the committed originals, proved equal to the live implementations with `cast code`) against new, flagged same / NEW / GAP SHIFTED / CHANGED, and **fails (exit 44, text `STORAGE LAYOUT CHECK FAILED`) if any existing non-gap slot changed**. Read that table once; it is in the log and the summary. If the log or the terminal shows your endpoint text, the script overwrites it in the log and says so; do not share the raw terminal output. Paste the summary path into the DRAFT (pin "rehearsal 6").

A3. Throwaway deployer keystore (the password prompt is hidden; write it down for the session, then it is worthless):
```
cast wallet new ~/.foundry/keystores range-deployer -p      # prints the new Address
export RANGE_DEPLOYER=0x<that address>
```
A4. Fund the deployer from the Ledger (one plain transfer; the deployments are about 22 million gas, so 1 AVAX is generous at 25 gwei, to be replaced by the figure of the B1 simulation):
```
cast balance $LEDGER --ether
cast send --ledger --from $LEDGER $RANGE_DEPLOYER --value 1ether --gas-limit 21000
cast balance $RANGE_DEPLOYER --ether
```

## B. Stage 0: deploy (nothing is wired; the live system does not change)
The script ran once inside rehearsal 6 (`test_05`, against a fork of the live chain, passing); B1 below is its first run as a script. Read the B1 output before B2.
B1. Simulate the deployment (no broadcast); it prints the gas and every address it would create:
```
cd /Users/joshua/Peridot/peridot-contracts-2-5/contracts/range-tp
forge script script/DeployRangeStage1.s.sol:DeployRangeStage1 --sender $RANGE_DEPLOYER 2>&1 | grep -E "RANGE_|Estimated|Script ran|Error"
```
B2. Deploy (forge asks for the keystore password):
```
forge script script/DeployRangeStage1.s.sol:DeployRangeStage1 --sender $RANGE_DEPLOYER --account range-deployer --broadcast --slow 2>&1 | tee /Users/joshua/Peridot/.scratch/range-tp-run6/deploy-stage1.log | grep -E "RANGE_|Error"
grep -E '^ *RANGE_[A-Z0-9_]+=0x' /Users/joshua/Peridot/.scratch/range-tp-run6/deploy-stage1.log | sed -E 's/^ */export /' | sort -u > ../ceremony/range-addresses.env     # the log has no RPC URL: forge prints none on success
cat ../ceremony/range-addresses.env        # RANGE_CUSTODIAN_IMPL RANGE_CUSTODIAN RANGE_ADAPTER_V2 RANGE_EXEC_IMPL RANGE_RISK_IMPL RANGE_LIQ_IMPL RANGE_REG_IMPL RANGE_STUB: write them into the DRAFT
. ../ceremony/range-addresses.env
```
B3. Verify the deployment, read-only. Every line must print OK:
```
forge script script/DeployRangeStage1.s.sol:DeployRangeStage1 --sig 'verify()' 2>&1 | grep -E "^ *(OK|FAIL)|Error"
cast call $EXEC 'nextPositionId()(uint256)' ; cast call $REG 'nextOrderId()(uint256)'          # unchanged
for p in $EXEC $RISK $LIQ $REG; do cast implementation $p; done                                 # still the four OLD implementations
cast implementation $RANGE_CUSTODIAN                                                              # = $RANGE_CUSTODIAN_IMPL, NOT $RANGE_STUB
```

## B2. Stage H: the order keeper's host config (before the gate; NOT inside the T3 to T4 window)
`gasPerExecution` 2,200,000 becomes **3,500,000** (your number): file `order-keeper/config/host.json`, key `limits.gasPerExecution`. **Already edited in your checkout on 3 Dec 2026** (the file is untracked). Check and push it:
```
cd /Users/joshua/Peridot/peridot-contracts-2-5 && python3 -c "import json;c=json.load(open('order-keeper/config/host.json'));print(c['limits']['gasPerExecution'])"   # 3500000
export PILOT_SSH_KEY=$HOME/.ssh/peridot-pilot_ed25519
order-keeper/deploy/orderkeeper-host.sh stage 104.248.42.205 order-keeper/config/host.json     # pushes the config; starts nothing
ssh -i $PILOT_SSH_KEY root@104.248.42.205 systemctl restart pilot-order-keeper                  # the one explicit restart
contracts/tools/grant-host-status.sh --only orderkeeper                                         # PASS
```

## B3. Stage I (part 1): the range keeper host and its own wallet (independent of the custodian address; can be done before stage 0)
The data volume `pilot-rangekeeper-data` must exist and be attached to the Droplet first (the script stops with a message if not). Nothing below starts the keeper. The other pilot volumes are 1 GiB in fra1; the order keeper Droplet is `pilot-orderkeeper`, id 618113088 (read 3 Dec 2026):
```
doctl compute volume create pilot-rangekeeper-data --region fra1 --size 1GiB --fs-type ext4
doctl compute volume-action attach $(doctl compute volume list --format ID,Name --no-header | awk '$2=="pilot-rangekeeper-data"{print $1}') 618113088
doctl compute volume list --format Name,Size,DropletIDs --no-header | grep rangekeeper        # attached to [618113088]
cd /Users/joshua/Peridot/peridot-contracts-2-5/range-tp-keeper
deploy/range-keeper-host.sh plan bootstrap 104.248.42.205        # read the plan first: no ssh, no network
deploy/range-keeper-host.sh bootstrap 104.248.42.205             # builds the image on the Droplet, mounts the volume, generates the keystore ON the Droplet; prints ONLY the address
export RANGE_KEEPER=0x<the printed address>
cast send $RANGE_KEEPER --value 0.8ether --ledger --from $LEDGER --gas-limit 21000        # the funding (0.8 AVAX is your figure; the derivation in section 9b of the ceremony doc was 1.6 for 30 executions at 25 gwei, so 0.8 covers about 15); the Ledger signs
cast balance $RANGE_KEEPER --ether                                                       # 0.8
```

## C0. THE GATE: zero open positions and zero open orders, RIGHT BEFORE T3 (hard; write the numbers down; if any is not zero, STOP)
The script (read-only, exits non-zero on failure; needs the live addresses in the environment through ETH_RPC_URL):
```
cd /Users/joshua/Peridot/peridot-contracts-2-5/contracts/range-tp
forge script script/DeployRangeStage1.s.sol:DeployRangeStage1 --sig 'gateZeroOpen()' 2>&1 | grep -E "^ *(OK|open positions|scanned)|GATE FAILED|Error"
# MUST print:  open positions 0, open orders on them 0, stale open orders on finished positions <n> (do not block)   and   OK   gate: zero open positions and zero open orders
```
The same with plain `cast` (so that two independent reads agree; position status 1 OPENING, 2 ACTIVE, 3 CLOSING, 4 LIQUIDATING are open, 0, 5 CLOSED, 6 LIQUIDATED are not; order status 1 is OPEN):
```
N=$(cast call $EXEC 'nextPositionId()(uint256)'); echo "positions 1..$((N-1))"
for i in $(seq 1 $((N-1))); do printf 'position %s status ' $i; cast call $EXEC 'positions(uint256)(uint256,address,address,address,address,address,uint256,uint256,uint256,uint16,uint8,uint8)' $i | tail -1; done
M=$(cast call $REG 'nextOrderId()(uint256)'); echo "orders 1..$((M-1))"
for i in $(seq 1 $((M-1))); do printf 'order %s: ' $i; cast call $REG 'getOrder(uint256)((uint256,address,uint8,bool,uint256,uint16,uint16,uint64,uint64,uint64,uint8))' $i | tr -d '(),' | awk '{print "position", $1, "status", $NF}'; done
```
Every position line must end in 0, 5 or 6. Every order whose status is 1 must belong to a position whose status is 0, 5 or 6 (a STALE order: it executes nothing; cancel it with `cast send $REG 'executeOrder(uint256,bytes)' <id> 0x --from <any funded wallet>` or let the order keeper's sweep do it). Tested in `RangeUpgradeScenarios.test_16` (counts, stale, sweep).

## C. The five Ledger transactions (each block: simulate, compare, sign, read back)
For each: the simulation must print `0x` (success, no return value). A revert text means STOP. `--gas-limit` is explicit (an estimate can undershoot when a call swallows a failure).

**T1 custodian: admit the liquidator and adapter v2 as unwind callers**
```
cast calldata 'setUnwinders(address,address)' $LIQ $RANGE_ADAPTER_V2                                     # compare with the device
cast call --from $LEDGER $RANGE_CUSTODIAN 'setUnwinders(address,address)' $LIQ $RANGE_ADAPTER_V2         # 0x
cast send --ledger --from $LEDGER $RANGE_CUSTODIAN 'setUnwinders(address,address)' $LIQ $RANGE_ADAPTER_V2 --gas-limit 200000
cast call $RANGE_CUSTODIAN 'liquidator()(address)'      # = $LIQ
cast call $RANGE_CUSTODIAN 'orderAdapter()(address)'    # = $RANGE_ADAPTER_V2
```
**T2 liquidator**
```
D2=$(cast calldata 'initializeRangeCustodian(address)' $RANGE_CUSTODIAN)
cast calldata 'upgradeAndCall(address,address,bytes)' $LIQ $RANGE_LIQ_IMPL $D2                          # compare with the device
cast call --from $LEDGER $PA_LIQ 'upgradeAndCall(address,address,bytes)' $LIQ $RANGE_LIQ_IMPL $D2       # 0x
cast send --ledger --from $LEDGER $PA_LIQ 'upgradeAndCall(address,address,bytes)' $LIQ $RANGE_LIQ_IMPL $D2 --gas-limit 400000
cast implementation $LIQ                       # = $RANGE_LIQ_IMPL
cast call $LIQ 'rangeCustodian()(address)'     # = $RANGE_CUSTODIAN
cast storage $LIQ $INIT_SLOT                   # ...0002
cast call $LIQ 'riskEngine()(address)'         # = $RISK (unchanged)
```
**T3 registry (the order-execution window opens: sign T4 immediately after)**
```
D3=$(cast calldata 'initializeV2(address)' $RANGE_ADAPTER_V2)
cast calldata 'upgradeAndCall(address,address,bytes)' $REG $RANGE_REG_IMPL $D3
cast call --from $LEDGER $PA_REG 'upgradeAndCall(address,address,bytes)' $REG $RANGE_REG_IMPL $D3        # 0x
cast send --ledger --from $LEDGER $PA_REG 'upgradeAndCall(address,address,bytes)' $REG $RANGE_REG_IMPL $D3 --gas-limit 400000
cast implementation $REG                       # = $RANGE_REG_IMPL
cast call $REG 'adapter()(address)'            # = $RANGE_ADAPTER_V2
cast call $REG 'nextOrderId()(uint256)'        # unchanged
cast storage $REG $INIT_SLOT                   # ...0002
```
**T4 executor (the window closes)**
```
D4=$(cast calldata 'initializeRange(address,address)' $RANGE_CUSTODIAN $RANGE_ADAPTER_V2)
cast calldata 'upgradeAndCall(address,address,bytes)' $EXEC $RANGE_EXEC_IMPL $D4
cast call --from $LEDGER $PA_EXEC 'upgradeAndCall(address,address,bytes)' $EXEC $RANGE_EXEC_IMPL $D4     # 0x
cast send --ledger --from $LEDGER $PA_EXEC 'upgradeAndCall(address,address,bytes)' $EXEC $RANGE_EXEC_IMPL $D4 --gas-limit 400000
cast implementation $EXEC                      # = $RANGE_EXEC_IMPL
cast call $EXEC 'rangeCustodian()(address)'    # = $RANGE_CUSTODIAN
cast call $EXEC 'orderExecutor()(address)'     # = $RANGE_ADAPTER_V2
cast storage $EXEC $INIT_SLOT                  # ...0003
cast call $EXEC 'nextPositionId()(uint256)'    # unchanged
```
**T5 risk engine (the enabling transaction: only now can a range order be created)**
```
D5=$(cast calldata 'initializeRangeCustodian(address)' $RANGE_CUSTODIAN)
cast calldata 'upgradeAndCall(address,address,bytes)' $RISK $RANGE_RISK_IMPL $D5
cast call --from $LEDGER $PA_RISK 'upgradeAndCall(address,address,bytes)' $RISK $RANGE_RISK_IMPL $D5     # 0x
cast send --ledger --from $LEDGER $PA_RISK 'upgradeAndCall(address,address,bytes)' $RISK $RANGE_RISK_IMPL $D5 --gas-limit 400000
cast implementation $RISK                      # = $RANGE_RISK_IMPL
cast call $RISK 'rangeCustodian()(address)'    # = $RANGE_CUSTODIAN
cast storage $RISK $INIT_SLOT                  # ...0002
```

## D. The final read-backs (the ceremony is complete only after these; they are the equalities rehearsal 6 asserts)
```
cast call $RANGE_CUSTODIAN 'executor()(address)'           # = $EXEC
cast call $RANGE_CUSTODIAN 'riskEngine()(address)'         # = $RISK
cast call $RANGE_CUSTODIAN 'oracle()(address)'             # = 0x7BAB5406Cb4929f9b9492e1b2a43b65BF93AaFC0 (the oracle the risk engine reads: cast call $RISK 'oracle()(address)')
cast call $RANGE_CUSTODIAN 'config()(address)'             # = 0x5d59C647CC4bD6C05b4E9205c23062d490699631
cast call $RANGE_CUSTODIAN 'registry()(address)'           # = $REG
cast call $RANGE_CUSTODIAN 'pool()(address)'               # = 0xf01449C0bA930B6e2CaCA3DEF3CCBd7a3E589534
cast call $RANGE_CUSTODIAN 'positionManager()(address)'    # = 0x0B4478e810D48B5882D4019D435A2f864Bab4F39
cast call $RANGE_CUSTODIAN 'admin()(address)'              # = $LEDGER
cast call $RANGE_CUSTODIAN 'tickSpacing()(int24)'          # 10
cast call $RANGE_CUSTODIAN 'activeOrders()(uint256)'       # 0
cast call $RANGE_CUSTODIAN 'getPreset(uint8)((bool,uint8,int24[3],int24[3],uint16[3]))' 4     # (true, 3, [100,300,490], [200,200,200], [7000,2000,1000])
CPA=$(cast storage $RANGE_CUSTODIAN 0xb53127684a568b3173ae13b9f8a6016e243e63b6e8ee1178d6a717850b5d6103 | sed 's/0x000000000000000000000000/0x/')
cast call $CPA 'owner()(address)'                          # = $LEDGER (the custodian's own ProxyAdmin)
cast implementation $RANGE_CUSTODIAN                       # = $RANGE_CUSTODIAN_IMPL
cast call $RANGE_CUSTODIAN 'getPreset(uint8)((bool,uint8,int24[3],int24[3],uint16[3]))' 1     # (false, ...): presets 1, 2, 3 disabled; only the ladder (4) is offered
cast implementation $RANGE_CUSTODIAN                       # = $RANGE_CUSTODIAN_IMPL (NOT the stub)
cast call $RANGE_ADAPTER_V2 'rangeCustodian()(address)'    # = $RANGE_CUSTODIAN
cast call $RANGE_ADAPTER_V2 'oracle()(address)'            # = 0x7BAB5406Cb4929f9b9492e1b2a43b65BF93AaFC0
cast call $RANGE_ADAPTER_V2 'registry()(address)'          # = $REG
for pa in $PA_EXEC $PA_RISK $PA_LIQ $PA_REG; do cast call $pa 'owner()(address)'; done     # four times $LEDGER
cast call $EXEC 'nextPositionId()(uint256)' ; cast call $REG 'nextOrderId()(uint256)'      # the values recorded in the gate (3 and 5 at block 101,802,665, or higher if users acted)
```
Then the first live check, by the user, with a small position and the frontend: open a position of a few USDC at 2x, create a preset 4 order, read `cast call $RANGE_CUSTODIAN 'getOrder(uint256)' <id>`, cancel it (`unwind`), close the position. Nothing else is claimed until this has been done once.

## E. Stage I (part 2): the range keeper, after stage 0 and after T5
```
cd /Users/joshua/Peridot/peridot-contracts-2-5/range-tp-keeper
. ../contracts/ceremony/range-addresses.env
deploy/range-keeper-host.sh plan stage 104.248.42.205 config/host.json $RANGE_CUSTODIAN
deploy/range-keeper-host.sh stage 104.248.42.205 config/host.json $RANGE_CUSTODIAN      # needs AVALANCHE_MAINNET_RPC_URL in this shell (piped, never an argument); installs the unit, starts nothing
# only after T5 and section D:
ssh -i $PILOT_SSH_KEY root@104.248.42.205 systemctl enable --now pilot-range-keeper
ssh -i $PILOT_SSH_KEY root@104.248.42.205 "journalctl -u pilot-range-keeper -n 30 --no-pager"      # first lines: no error; with no order it only waits
```
Without the keeper nothing is finalised and the product must not be offered to anyone else. Stop it with `systemctl stop pilot-range-keeper` (orders then wait; owners can still cancel, close and be liquidated).

## F. The brake and the rollback (sections 8.1 and 8.2 of the DRAFT)
Brake, immediate (Ledger; repeat for ids 1, 2, 3 and 4):
```
cast send --ledger --from $LEDGER $RANGE_CUSTODIAN 'setPreset(uint8,bool,uint8,int24[3],int24[3],uint16[3])' 4 false 0 '[0,0,0]' '[0,0,0]' '[0,0,0]' --gas-limit 200000
cast call $RANGE_CUSTODIAN 'getPreset(uint8)((bool,uint8,int24[3],int24[3],uint16[3]))' 4        # (false, 0, ...)
```
Presets 1, 2 and 3 are already disabled by the initialiser (section 7 of the DRAFT); to offer one later: `cast send --ledger --from $LEDGER $RANGE_CUSTODIAN 'setPreset(uint8,bool,uint8,int24[3],int24[3],uint16[3])' 1 true 1 '[100,0,0]' '[200,0,0]' '[10000,0,0]'` (distance 100, 300 or 490 for 1, 2, 3).

**The emergency stub (section 8.4 of the DRAFT), the Ledger, immediate:**
```
CPA=$(cast storage $RANGE_CUSTODIAN 0xb53127684a568b3173ae13b9f8a6016e243e63b6e8ee1178d6a717850b5d6103 | sed 's/0x000000000000000000000000/0x/')
cast call --from $LEDGER $CPA 'upgradeAndCall(address,address,bytes)' $RANGE_CUSTODIAN $RANGE_STUB 0x
cast send --ledger --from $LEDGER $CPA 'upgradeAndCall(address,address,bytes)' $RANGE_CUSTODIAN $RANGE_STUB 0x --gas-limit 300000
cast implementation $RANGE_CUSTODIAN                     # = $RANGE_STUB
cast call $RANGE_CUSTODIAN 'activeOrders()(uint256)'     # unchanged
cast call --from 0x000000000000000000000000000000000000dEaD $RANGE_CUSTODIAN 'createRangeOrder(uint256,uint8,uint256)' 1 4 0     # reverts StubOnlyReturnsLiquidity()
```
After it, owners can still cancel, close and be liquidated and a keeper can still `finalize`; nothing new can be created and no preset or unwinder can change. To go back, or to repair, upgrade the same ProxyAdmin to the custodian implementation or to a fixed one.

Order of actions: (1) the brake above, (2) read `cast call $RANGE_CUSTODIAN 'activeOrders()(uint256)'`, (3) only when it prints 0, the rollback below. Simulate each with `cast call --from $LEDGER ...` first. The initializers are used up (`_initialized` stays 3 / 2 / 2 / 2 after a rollback), so a later re-upgrade to a range-aware implementation takes EMPTY init data (`0x`) and keeps the old storage; the custodian address stored in the executor and the liquidator cannot be changed without a new implementation, and the registry and executor keep pointing at adapter v2.
```
cast send --ledger --from $LEDGER $PA_RISK 'upgradeAndCall(address,address,bytes)' $RISK $OLD_RISK_IMPL 0x --gas-limit 300000
cast send --ledger --from $LEDGER $PA_EXEC 'upgradeAndCall(address,address,bytes)' $EXEC $OLD_EXEC_IMPL 0x --gas-limit 300000
cast send --ledger --from $LEDGER $PA_LIQ  'upgradeAndCall(address,address,bytes)' $LIQ  $OLD_LIQ_IMPL  0x --gas-limit 300000
cast send --ledger --from $LEDGER $PA_REG  'upgradeAndCall(address,address,bytes)' $REG  $OLD_REG_IMPL  0x --gas-limit 300000
for p in $EXEC $RISK $LIQ $REG; do cast implementation $p; done       # the four old implementations
```
After the rollback `executor.orderExecutor()` and `registry.adapter()` still point at adapter v2 (nothing in the old code can change them): the stop-loss and take-profit path keeps working through adapter v2 as long as the custodian proxy stays callable. Do not retire the custodian proxy after a rollback.
