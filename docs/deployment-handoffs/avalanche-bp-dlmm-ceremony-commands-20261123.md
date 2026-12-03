# bpPHAR-USDC ceremony: the exact commands (Monday 23 Nov 2026). Run in order. Ledger = 0x064eFE76812F5f18Bd1aA9708739Fb33C810B2dD

## Deployed addresses (for reference while running the commands)

| Item | Address |
|---|---|
| bpPHAR-USDC market (pToken, PErc20Delegator) | `0x696Cd6f727cD3D35DB22044b12cD2ffB41c6a667` |
| Share-price oracle wrapper v3 (the controller's `oracle()`) | `0x939520DC0e93b23AD82aB123c728beBfD2979b1B` |
| pToken delegate | `0xE55bFCD921d1D810EEd73B0BFfD282B3090F87B5` |
| Underlying: Pharaoh DLMM USDC/USDt vault (ERC-4626, 6 decimals) | `0x278B1b625C74B1926C5F989ddE601f3C5Ba27f7D` |
| Vault owner Safe (1-of-1) | `0x80f4207e0810EA2C39B6C8387E5ffC6FF34dfB12` |
| Controller (Unitroller) | `0xbE938cD7C25E0E4d0604Fa3F9f0a8b5b67b3D51A` |
| pUSDC / pWAVAX | `0x0f7849CD9E54ffb027aacaEec82007cca9470098` / `0x12f1F4Fc057a76f473B781ce2Fa88E55ef8581B1` |
| Previous oracle (wrapper's base oracle, rollback target) | `0x7BAB5406Cb4929f9b9492e1b2a43b65BF93AaFC0` |
| Operators: op1 (poker) / op2 / treasury keeper | `0xA7640fc537E2172eD6c4b4A809C9456AbD60fbF4` / `0xfbb137eBcBb0F7eb2Ba70F59ff0be9B0A0c5125d` / `0xaF0FAcd12A02b5b030eC7C3bf5dE0726C828935D` |
| Admin / pause guardian / sole signer (Ledger) | `0x064eFE76812F5f18Bd1aA9708739Fb33C810B2dD` |
(Deployed 23 Nov 2026 08:58 UTC by the throwaway deployer; sources pinned to commit e89d6e08, sha256 74d7bcb6…1176; verify-deployed and `verify-listing live 4` pass. Same values in `avalanche-pilot-addresses.json`.)

Every terminal: `export ETH_RPC_URL="$AVALANCHE_MAINNET_RPC_URL"` (never type the URL into a command). Ledger: Avalanche app open, blind signing ON, compare the CALLDATA printed by each step with the device screen. If any simulation does not print what is stated, STOP.

## A. Before the session
A1. Close vault deposits (Safe tx, ONE Ledger signature). Skip only if already signed:
```
cd /Users/joshua/Peridot/.wt-dlmm-int/contracts/vault-dlmm
export VAULT=0x278B1b625C74B1926C5F989ddE601f3C5Ba27f7D
tools/dlmm-close-deposits.sh simulate        # must print: SIMULATION ... true
tools/dlmm-close-deposits.sh send            # confirm on the Ledger; ends with: READ-BACK OK
```
A2. Throwaway deployer keystore (password prompt is hidden; write the password down for the session, then it is worthless):
```
cast wallet new ~/.foundry/keystores bp-deployer -p        # prints the new Address
export BP_DEPLOYER=0x<that address>
```
A3. Fund the deployer 0.3 AVAX and op1 0.3 AVAX from the Ledger (plain transfers, 2 signatures):
```
export LEDGER=0x064eFE76812F5f18Bd1aA9708739Fb33C810B2dD
cast balance $LEDGER --ether                                # must cover 0.6 AVAX plus the ceremony gas
cast send --ledger --from $LEDGER $BP_DEPLOYER --value 0.3ether --gas-limit 21000
cast send --ledger --from $LEDGER 0xA7640fc537E2172eD6c4b4A809C9456AbD60fbF4 --value 0.3ether --gas-limit 21000
cast balance $BP_DEPLOYER --ether ; cast balance 0xA7640fc537E2172eD6c4b4A809C9456AbD60fbF4 --ether
```

## B. Stage 0: pin and deploy (nothing is listed)
```
cd /Users/joshua/Peridot/.wt-bp-core2/contracts
tools/bp-dlmm-ceremony.sh pin live
```
MUST print: git commit e89d6e08df264f24ecb3ad0431fe6665235a3309, sources sha256 74d7bcb61194b48ced3e262ed411fb05dbb7daa03db23e765649b56013261176, runtime sizes 19379 / 6251 / 3628 / 2752. Any other value: STOP.
```
tools/bp-dlmm-ceremony.sh check live                         # every line OK
export BP_DEPLOYER_ACCOUNT=bp-deployer
tools/bp-dlmm-ceremony.sh deploy live                        # forge asks for the keystore password; writes ceremony/bp-dlmm-addresses.env; runs verify-deployed
tools/bp-dlmm-ceremony.sh verify-deployed live               # every line OK
cat ceremony/bp-dlmm-addresses.env                           # BP_DELEGATE, BP_MARKET, BP_ORACLE (= the wrapper): write them down
date -u; cast block latest --field timestamp                 # the DEPLOYMENT TIME: the 24 h fallback window starts here
tools/bp-dlmm-poke.sh state                                  # live leg == stored leg, fallback NOT in use
```

## C. Stage 1: hosts (before the oracle swap; one host at a time)
```
cd /Users/joshua/Peridot/.wt-bp-keepers/operator
npm run build
python3 /Users/joshua/Peridot/.scratch/bp-dlmm-20261118/apply-share-config.py . /Users/joshua/Peridot/.wt-bp-core2/contracts/ceremony/bp-dlmm-addresses.env
for r in op1 op2 keeper; do OPERATOR_CONFIG=config/hosts/$r.json node dist/src/main.js validate-config 2>&1 | tail -2; done   # 3 x "configuration valid"; the allow-list lists BOTH oracles
git status --short                                           # exactly config/hosts/{op1,op2,keeper}.json modified. NEVER run deploy/make-host-configs.py
export PILOT_SSH_KEY=$HOME/.ssh/peridot-pilot_ed25519
```
For each host in this order: op1 188.166.161.148, op2 164.92.141.163, keeper 68.183.219.154 (role names op1 / op2 / keeper). First check the journal shows no transaction in flight, then:
```
IP=188.166.161.148 ; ROLE=op1                                # then 164.92.141.163 / op2, then 68.183.219.154 / keeper
ssh -i $PILOT_SSH_KEY root@$IP "docker tag pilot-operator:local pilot-operator:pre-bp-share"
deploy/stage-host.sh $ROLE $IP                               # builds the image on the Droplet, pushes the config, starts nothing (needs AVALANCHE_MAINNET_RPC_URL in this shell)
ssh -i $PILOT_SSH_KEY root@$IP "systemctl restart pilot"
ssh -i $PILOT_SSH_KEY root@$IP "grep -c oracleWrapper /mnt/pilot_${ROLE}_data/config/host.json"    # must print 1
ssh -i $PILOT_SSH_KEY root@$IP "journalctl -u pilot -n 40 --no-pager" | grep -E "startup|oracleAllowList|failed|refused" | tail -5   # allow-list lists BOTH oracles, no 'refused'
```
After the three hosts:
```
cd /Users/joshua/Peridot/peridot-contracts-2-5 && contracts/tools/grant-host-status.sh --only op1,op2,keeper     # all PASS
```
GATE: all three hosts healthy and showing both oracles. Only then stage 2.

## D. Stage 2: the Ledger transactions T1 to T8 (each: simulate, compare calldata, sign, read back)
```
cd /Users/joshua/Peridot/.wt-bp-core2/contracts
tools/bp-dlmm-ceremony.sh print-ledger-calls live 1          # T1 oracle swap: run the printed `cast call --from ...` (must print 0) THEN the printed `cast send --ledger ...` (carries --gas-limit 1500000)
tools/bp-dlmm-ceremony.sh verify-listing live 1
tools/bp-dlmm-ceremony.sh print-ledger-calls live 2          # T2 borrow cap, T3 list, T4 borrow pause (simulate, then send, for each)
tools/bp-dlmm-ceremony.sh verify-listing live 2
tools/bp-dlmm-ceremony.sh print-ledger-calls live 3          # T5 approve seed, T6 mint seed, T7 mint pause, T8 seed to the dead address
tools/bp-dlmm-ceremony.sh verify-listing live 3
cd /Users/joshua/Peridot/peridot-contracts-2-5 && contracts/tools/grant-host-status.sh --only op1,op2,keeper      # hosts still PASS after the swap (no 'neither the configured guarded oracle nor the wrapper')
cd /Users/joshua/Peridot/.wt-bp-core2/contracts && tools/bp-dlmm-ceremony.sh members live <block of T3>              # accounts that entered the market (before any rollback)
```
Copy each printed line whole (they end with a redaction pipe). Several controller functions RETURN an error code: the simulation must print 0 (or true). Rollback if T1 breaks a host: `tools/bp-dlmm-ceremony.sh print-ledger-calls live rollback`.

## E. Stage 3: activation (only when GATE G5 holds)
G5: op1's first automatic poke has landed (about 62 minutes after the deployment time):
```
tools/bp-dlmm-poke.sh state                                  # `stored at` is LATER than the deployment time; usingFallback false
ssh -i $PILOT_SSH_KEY root@188.166.161.148 "journalctl -u pilot --since '3 hours ago' --no-pager" | grep '"poke"' | tail -3   # result "poked"
```
If no poke has landed: run it by hand: `tools/bp-dlmm-poke.sh send` (Ledger signs; refuses a false simulation; fails if the store did not happen).
```
tools/bp-dlmm-ceremony.sh print-ledger-calls live 4          # T9 mint unpause (opens SUPPLY to the public: your decision, skip it to stay supply-closed), T10 collateral factor 0.5
tools/bp-dlmm-ceremony.sh verify-listing live 4              # MUST pass: if it says "CF must be 0.5", T10 did nothing: resend the printed T10 line
```
Then turn on the share liquidation route (op1 and op2 only):
```
cd /Users/joshua/Peridot/.wt-bp-keepers/operator
python3 - <<'PY'
import json
for r in ("op1","op2"):
    p="config/hosts/%s.json"%r; d=json.load(open(p)); d["shareCollateral"]["liquidation"]["enabled"]=True
    json.dump(d,open(p,"w"),indent=2); open(p,"a").write("\n")
PY
for r in op1 op2; do OPERATOR_CONFIG=config/hosts/$r.json node dist/src/main.js validate-config 2>&1 | tail -1; done
SKIP_BUILD=1 deploy/stage-host.sh op1 188.166.161.148 && ssh -i $PILOT_SSH_KEY root@188.166.161.148 "systemctl restart pilot"
SKIP_BUILD=1 deploy/stage-host.sh op2 164.92.141.163  && ssh -i $PILOT_SSH_KEY root@164.92.141.163 "systemctl restart pilot"
```

## F. Stage 4: reopen vault deposits (Safe, after ALL read-backs)
```
cd /Users/joshua/Peridot/.wt-dlmm-int/contracts/vault-dlmm
tools/dlmm-safe-call.sh simulate $VAULT 'setDepositCap(uint256)' 200000000
tools/dlmm-safe-call.sh send     $VAULT 'setDepositCap(uint256)' 200000000
cast call $VAULT 'depositCap()(uint256)'                     # 200000000
```

## G. The final read-backs (the grant sentence is true only after these)
```
cd /Users/joshua/Peridot/.wt-bp-core2/contracts
tools/bp-dlmm-ceremony.sh verify-listing live 4
. ceremony/bp-dlmm-addresses.env
cast call $BP_MARKET 'totalSupply()(uint256)' ; cast call $BP_ORACLE 'getShareUsdPrice()(uint256)' ; tools/bp-dlmm-poke.sh state
cast call 0xbE938cD7C25E0E4d0604Fa3F9f0a8b5b67b3D51A 'oracle()(address)'      # = $BP_ORACLE
```
Emergency undo, in this order of preference: CF back to 0 (works at any price), `_setMintPaused(market,true)`, roll forward with a fixed wrapper; the oracle rollback freezes every account that entered the share market (B6 of run 4).
