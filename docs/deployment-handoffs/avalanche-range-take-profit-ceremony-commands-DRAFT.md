# Range take-profit ceremony: the exact commands (DRAFT, date to be set after the tester window). Run in order. Ledger = 0x064eFE76812F5f18Bd1aA9708739Fb33C810B2dD

**DRAFT. Nothing here has been run on a real network.** The Ledger is the signer of every transaction in sections D and F; the throwaway deployer signs section B; the user runs every command in his own terminal (where `AVALANCHE_MAINNET_RPC_URL` is set). The design, the gates and the safe-state table are in `avalanche-range-take-profit-ceremony-DRAFT.md`. Values marked **TO BE FILLED** exist only after the final source is committed and deployed.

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
| New: custodian implementation / proxy / adapter v2 / four implementations | **TO BE FILLED** (printed by stage B, saved in `contracts/ceremony/range-addresses.env`) |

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
A1. Pin the final source (must be committed; the lead fills the three values into the DRAFT first):
```
cd /Users/joshua/Peridot/peridot-contracts-2-5
git status --short contracts/range-tp/src contracts/range-tp/script     # must print nothing (committed)
git rev-parse HEAD                                                      # MUST equal the pinned commit: TO BE FILLED
cd contracts/range-tp && (find src script -name '*.sol' | LC_ALL=C sort | xargs shasum -a 256) | shasum -a 256     # MUST equal the pinned sources sha256: TO BE FILLED
forge build --skip test --sizes 2>&1 | grep -E "^\| (RangeTakeProfit|IsolatedMargin(Executor|RiskEngine|Liquidator)Upgradeable \(src|MarginOrderRegistry \(src|AvalancheMarginCloseAdapter \(src)"
```
The sizes must read: custodian 22,649; executor 24,211; risk engine 17,979; liquidator 18,739; registry 6,957; adapter 5,089 (TO BE CONFIRMED on the commit). Any other value: STOP.

A2. Rehearsal 6 on your own endpoint (one fork job at a time; it holds `/tmp/pilot-fork.lock`; it picks the block itself: head minus 3, recorded in the log; exit 42 means a rate limit: STOP and use a better endpoint, do not read the result as a pass):
```
cd /Users/joshua/Peridot/peridot-contracts-2-5/contracts/range-tp
./rehearsal6.sh; echo "exit=$?"
```
It writes `/Users/joshua/Peridot/.scratch/range-tp-run6/run6-<UTC time>.log` and `.summary.txt`, with every URL and host redacted. Expected: 17 tests passed, 0 failed (`test_00`, `test_00b`, `test_05` which runs the stage-0 deploy script and its `verify()` against the live chain, `test_10` to `test_14`, `test_20`, `test_21`, `test_30` to `test_34`, `test_40`, `test_41`; the exact count is in the summary). If the log or the terminal shows your endpoint text, the script overwrites it in the log and says so; do not share the raw terminal output. Paste the summary path into the DRAFT (pin "rehearsal 6").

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
The script compiles; **it has never been executed** (its constants are the live addresses, so it can only run against the live chain; rehearsal 6 `test_05` is its first run, B1 below is the second). Read the B1 output before B2.
B1. Simulate the deployment (no broadcast); it prints the gas and every address it would create:
```
cd /Users/joshua/Peridot/peridot-contracts-2-5/contracts/range-tp
forge script script/DeployRangeStage1.s.sol:DeployRangeStage1 --sender $RANGE_DEPLOYER 2>&1 | grep -E "^RANGE_|Estimated|Script ran|Error"
```
B2. Deploy (forge asks for the keystore password):
```
forge script script/DeployRangeStage1.s.sol:DeployRangeStage1 --sender $RANGE_DEPLOYER --account range-deployer --broadcast --slow 2>&1 | tee /Users/joshua/Peridot/.scratch/range-tp-run6/deploy-stage1.log | grep -E "^RANGE_|Error"
grep '^RANGE_' /Users/joshua/Peridot/.scratch/range-tp-run6/deploy-stage1.log | sed 's/^/export /' > ../ceremony/range-addresses.env     # the log has no RPC URL: forge prints none on success
cat ../ceremony/range-addresses.env        # RANGE_CUSTODIAN_IMPL RANGE_CUSTODIAN RANGE_ADAPTER_V2 RANGE_EXEC_IMPL RANGE_RISK_IMPL RANGE_LIQ_IMPL RANGE_REG_IMPL: write them into the DRAFT
. ../ceremony/range-addresses.env
```
B3. Verify the deployment, read-only. Every line must print OK:
```
forge script script/DeployRangeStage1.s.sol:DeployRangeStage1 --sig 'verify()' 2>&1 | grep -E "^(OK|FAIL)|Error"
cast call $EXEC 'nextPositionId()(uint256)' ; cast call $REG 'nextOrderId()(uint256)'          # unchanged
for p in $EXEC $RISK $LIQ $REG; do cast implementation $p; done                                 # still the four OLD implementations
```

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
cast call $RANGE_ADAPTER_V2 'rangeCustodian()(address)'    # = $RANGE_CUSTODIAN
cast call $RANGE_ADAPTER_V2 'oracle()(address)'            # = 0x7BAB5406Cb4929f9b9492e1b2a43b65BF93AaFC0
cast call $RANGE_ADAPTER_V2 'registry()(address)'          # = $REG
for pa in $PA_EXEC $PA_RISK $PA_LIQ $PA_REG; do cast call $pa 'owner()(address)'; done     # four times $LEDGER
cast call $EXEC 'nextPositionId()(uint256)' ; cast call $REG 'nextOrderId()(uint256)'      # the values recorded in the gate (3 and 5 at block 101,802,665, or higher if users acted)
```
Then the first live check, by the user, with a small position and the frontend: open a position of a few USDC at 2x, create a preset 4 order, read `cast call $RANGE_CUSTODIAN 'getOrder(uint256)' <id>`, cancel it (`unwind`), close the position. Nothing else is claimed until this has been done once.

## E. The range keeper (a separate, later job)
Not part of this session. See `avalanche-range-take-profit.md` section 6 (config `wake` block, the WebSocket variable name). Without it nothing is finalised, and the product must not be offered to anyone else.

## F. The brake and the rollback (sections 8.1 and 8.2 of the DRAFT)
Brake, immediate (Ledger; repeat for ids 1, 2, 3 and 4):
```
cast send --ledger --from $LEDGER $RANGE_CUSTODIAN 'setPreset(uint8,bool,uint8,int24[3],int24[3],uint16[3])' 4 false 0 '[0,0,0]' '[0,0,0]' '[0,0,0]' --gas-limit 200000
cast call $RANGE_CUSTODIAN 'getPreset(uint8)((bool,uint8,int24[3],int24[3],uint16[3]))' 4        # (false, 0, ...)
```
Preset choice before T5 (section 7 of the DRAFT): the same command for ids 1, 2 and 3 only.

Order of actions: (1) the brake above, (2) read `cast call $RANGE_CUSTODIAN 'activeOrders()(uint256)'`, (3) only when it prints 0, the rollback below. Simulate each with `cast call --from $LEDGER ...` first. The initializers are used up (`_initialized` stays 3 / 2 / 2 / 2 after a rollback), so a later re-upgrade to a range-aware implementation takes EMPTY init data (`0x`) and keeps the old storage; the custodian address stored in the executor and the liquidator cannot be changed without a new implementation, and the registry and executor keep pointing at adapter v2.
```
cast send --ledger --from $LEDGER $PA_RISK 'upgradeAndCall(address,address,bytes)' $RISK $OLD_RISK_IMPL 0x --gas-limit 300000
cast send --ledger --from $LEDGER $PA_EXEC 'upgradeAndCall(address,address,bytes)' $EXEC $OLD_EXEC_IMPL 0x --gas-limit 300000
cast send --ledger --from $LEDGER $PA_LIQ  'upgradeAndCall(address,address,bytes)' $LIQ  $OLD_LIQ_IMPL  0x --gas-limit 300000
cast send --ledger --from $LEDGER $PA_REG  'upgradeAndCall(address,address,bytes)' $REG  $OLD_REG_IMPL  0x --gas-limit 300000
for p in $EXEC $RISK $LIQ $REG; do cast implementation $p; done       # the four old implementations
```
After the rollback `executor.orderExecutor()` and `registry.adapter()` still point at adapter v2 (nothing in the old code can change them): the stop-loss and take-profit path keeps working through adapter v2 as long as the custodian proxy stays callable. Do not retire the custodian proxy after a rollback.
