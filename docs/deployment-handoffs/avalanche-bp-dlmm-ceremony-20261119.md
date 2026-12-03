# bpPHAR-USDC (DLMM vault-share market) listing: ceremony list, Monday 23 Nov 2026, stages 0 to 3 in ONE session (PREPARED, NOT RUN; gate G1 PASSED)

**STATUS 26 Nov 2026: EXECUTED. Stage 0 (deploy) 23 Nov 08:58 UTC; T1 oracle swap and T2 borrow cap 1, T3 list, T4 borrow pause, T5-T8 seed (verify-listing stage 3 OK) on 23 Nov; the stage-3 poke gate (G5) was delayed by op1 running out of poke funds (its 0.1 AVAX floor) and passed on 26 Nov 16:13 UTC; T9 (supply open) and T10 (CF 0.5, block 101,462,647, `verify-listing live 4` OK: 4) and the vault reopen to 200 USDC (Safe tx 0x2bf996fa…c017) on 26 Nov. Poke now every 6 h at gas limit 400,000 (measured: needs 150-170k). Frontend: `avalanche-bp-dlmm-market-frontend.md`.**

## Deployed addresses (mainnet, chain 43114)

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

(The file name keeps its original date 20261119. Rewritten 21 Nov 2026 for wrapper v3; updated 23 Nov after fork run 4 passed.)

Status 21 Nov 2026: nothing below has been run. Nothing is signed, deployed or sent by the assistant. The user runs every command; the Ledger signs every transaction. The signer of the lending transactions is the LEDGER EOA `0x064eFE76812F5f18Bd1aA9708739Fb33C810B2dD` (controller, pToken and oracle admin), NOT the Safe. The Safe (`0x80f4...fB12`) is only involved for vault changes (deposit cap, harvest). **Gate G1 (a full fork run on this exact build) PASSED on 23 Nov 2026: run 4, 196 checks, 0 failures (read by the integrator). Runs 1 to 3 were not evidence (run 1 hung, run 2 hit the group watchdog, run 3 failed from gas starvation in the harness).**

## 0. What is listed, and the decisions on record
- Market `bpPHAR-USDC`: underlying = the share token of the Peridot Pharaoh DLMM USDC/USDt vault `0x278B1b625C74B1926C5F989ddE601f3C5Ba27f7D` (6 dp). Oracle wrapper `PharaohDlmmShareOracle` **v3**: identical prices for every existing pToken and the margin surface; for the new market `convertToAssets(1 share) x live base USDC price`, with the fallback below.
- User decisions (18 Nov): audits do not gate launch; CF 0 at listing and 50% after the fork liquidation passes; the existing 200 USDC pUSDC borrow cap stays; permanent seed to the dead address in the listing ceremony; PHAR for market suppliers via the off-chain generator (no contract change).
- User decisions (21 Nov): borrowing against shares stays in the plan; wrapper change before stage 0: stale feed => last good price minus 3% for up to 24 h, then 0, and an entered WAVAX-collateral account must stay liquidatable (tested); roll-forward after listing (no clean rollback) accepted; keeper caps as proposed; close the vault deposits first (Safe tx `dlmm-close-deposits.sh send`) and reopen them in the ceremony session after the read-backs; stage 3 raises CF to 50% in the same session if the fork liquidation passed; push the branches (done: five `feat/bp-dlmm-*` and `feat/dlmm-rewards-boosted`, v2/v3 branches follow).

## 1. Wrapper v3 (what it does, what it does not)
Source `contracts/contracts/PharaohDlmmShareOracle.sol` on `feat/bp-dlmm-core-v2`, commit `cac947c9`, runtime 3,628 bytes. Ownerless; no setter; one stored value (last good vault leg = assets per whole share) moved only by the permissionless `poke()`.
- Normal: price = live `convertToAssets(1e6)` x live USDC price from the base oracle (the pUSDC price). Identity for every other pToken.
- **Fallback only on the vault's own `FeedInvalid(uint8)`** (one of its two Chainlink feeds, USDC/USD or USDT/USD, stale or bad): price = stored leg x 97% x live USDC price, valid exactly until 24 h after the last accepted poke (the constructor counts); one second later price 0 (PRICE_ERROR 13 for accounts that entered the share market). Any other vault failure (failed pair read `ExitFailed`, empty revert, zero NAV, `asset()` wrong) prices 0 at once, with no fallback. A stale USDC feed prices 0 (pUSDC is unpriced by the base oracle too).
- `poke()`: stores the live leg; lower values at once; higher values at most +2% per accepted poke and once per hour; after 24 h without an accepted poke the live value is stored whatever it is. `shareState()`, `lastGoodAssetsPerShare()`, `lastGoodTime()`, constants public. By hand: `tools/bp-dlmm-poke.sh <state|simulate|send>` (refuses to send a poke whose simulation is false).
- **Heartbeats (measured, repo evidence):** USDC/USD and USDT/USD on Avalanche: 86,400 s heartbeat, 0.1% deviation, worst observed age 86,495 s over 5.3 years. Limits: vault `maxFeedAge` 93,600 s (heartbeat + 2 h), base oracle USDC maxAge 90,000 s (heartbeat + 1 h), AVAX 1,200 s. All above heartbeat plus a margin; no change needed. (The primary Chainlink docs page was not read; the numbers are the repo's on-chain measurements.)
- **What this fixes and what it does not (two lines):** a vault-side feed outage no longer freezes accounts that entered the share market for about 24 h after the last poke (about 49 h after the feed's last update with an hourly keeper, worst phase). After that the freeze returns, and a stale USDC feed (over 25 h) freezes every pUSDC debtor regardless of the wrapper (pre-existing).
- **Residual risks (offline analysis, `feat/bp-dlmm-manip` 893e7860, 81 tests):** (1) poke walk during a held feed glitch: stored x 1.02^n per hour, fallback borrow power stays about 0.81 of true value after 26 pokes, no bad debt; (2) a BAD USDT answer (zero, reverting, incomplete round, future date) starts the fallback at once, using the last poked value; (3) cadence: with no accepted poke in the 24 h before an outage the price is 0; (4) depeg: the 3% haircut stops covering at (USDT fraction of NAV x USDT depeg) = 3%; bad debt is 0 up to a 46% NAV loss (debt taken before the outage; 47.6% for debt taken during), worst case 96.5 to 99.5 USDC, hard ceiling the 200 USDC pUSDC borrow cap; (5) an account that entered the share market with no pUSDC exposure (for example a pure WAVAX supplier) is frozen in every market while the BASE USDC feed is stale (listing a USDC-priced market does that; voluntary entry only); (6) the wrapper relies on the vault's error name (an upgrade that renames it fails closed to price 0).
- Constants (3% / 24 h / +2% / 1 h): the analysis recommends keeping all four.

## 2. GATES (nothing in section 4 starts until all are true)
- **G1 PASSED (23 Nov 2026)** Fork run 4 (`~/bp-rehearsal-4`, harness `feat/bp-dlmm-fork-v2` 780cda40, fork block 101148594, 313 s): 196 PASS, 0 FAIL, 35 notes. Read by the integrator: B0 (deploy through the real tool by a throwaway deployer, v3 wrapper facts), B1 (swap bit-identical for existing markets, margin untouched), B1m (margin open, take-profit and stop-loss after the swap), B2 (T1 to T8 and `verify-listing` stages 2/3), B3 (CF 0.5, borrow 2 USDC against shares, repay, redeem), B4 (stale USDT feed: fallback 0.97 x last good, account priced and not frozen; stale USDC feed: price 0 and fail closed), B5 (liquidation with seize-and-keep: pToken delta = event seize minus the 2.8% protocol share), B6 (rollback: clean before use, freezes entered accounts after use; roll-forward), B7 (donation and swap manipulation uneconomic), B8, B9, B10 (outage on the REAL vault: an entered WAVAX account is liquidated during the fallback, valid at exactly 24 h, frozen one second later, liquidatable again after restore and poke; a broken vault (pair code removed) prices 0 at once), B11 (PHAR split through the generator with this market as wrapper holder, a pure supplier claimed). Caveats of the run: feeds are mocks from B1 on (real feed lag is not rehearsed); the vault's guard is not read by the wrapper (by design).
- **G2** `tools/bp-dlmm-ceremony.sh pin live` (in `.wt-bp-core2/contracts`) prints: git commit `e89d6e08df264f24ecb3ad0431fe6665235a3309` (the wrapper itself is v3 `cac947c9`; e89d6e08 only adds explicit gas limits to the tools); sources sha256 `74d7bcb61194b48ced3e262ed411fb05dbb7daa03db23e765649b56013261176`; runtime delegate 19,379, delegator 6,251, wrapper 3,628, BorrowAccountingModule 2,752 bytes (all under 24,576) with keccak(immutables zeroed): delegate `0x4d81ebff...41c0`, delegator `0x2a28ebd2...a97d`, wrapper `0x334a3854...5303`, module `0x497bea2b...c9e4`. A different value means the tree changed: stop.
- **G3** Hosts (stage 1): the new operator build (accepts BOTH oracles, monitors the fallback, op1 pokes) staged and verified on op1, op2 and the treasury host BEFORE T1.
- **G4** Fork run for range-tp shares the lock: never two at once.
- **G5 (for T10 only)** op1's first automatic poke has landed (`tools/bp-dlmm-poke.sh state`: `stored at` later than the deployment time) and the three crit alerts are quiet. The fallback only exists while pokes land.
- **G6** `dlmm-close-deposits.sh send` signed before the session (Safe, vault deposit cap := totalAssets).

## 2b. GAS (found by fork run 3; applies to every send that prices the share market)
`eth_estimateGas` returns the LOWEST gas at which a tx does not revert. The wrapper swallows a failed vault read (price 0, `poke()` returns false) and `_setCollateralFactor` RETURNS an error code instead of reverting, so an ESTIMATED T10 can mine with status 1 and leave CF at 0 (measured on the fork: pokes used exactly 60,627 gas and stored nothing). Therefore: every printed Ledger `cast send` carries `--gas-limit 1500000` (override `BP_LEDGER_GAS`). NOTE: Avalanche C-Chain charges at least HALF the gas limit (observed 23 Nov on-chain: every tx sent with limit 1,500,000 was charged exactly 750,000 gas, about 0.006 AVAX at 8 gwei); tight limits are charged their real use, the by-hand poke uses `BP_POKE_GAS` (default 1,500,000, minimum 1,000,000) and fails when `lastGoodTime` did not move, the operator's poke must use an explicit gas limit and check the store event (keepers agent fixing it), and T10 is always followed by `verify-listing live 4` (a CF still 0 means the tx did nothing: resend with the explicit gas). User-facing functions (borrow, redeem, liquidate) revert on a price error, so wallets' estimates converge. MEASURED on the fork (run 4): a poke uses about 147,000 gas (147,181 stored; 142,938 when refused), T10 194,024, T6 228,410, T3 139,698; the explicit limit is headroom, BUT the chain charges at least half of it, so a poke sent with the 1.5M limit costs 750,000 gas (about 0.006 to 0.011 AVAX at 8 to 15 gwei, 0.14 to 0.27 AVAX a day); real use is 147k, so a limit of about 400k would cost about 200k gas: lower it after the ceremony (needs the operator's 1,000,000 minimum relaxed). The wallet must hold gasLimit x max fee up front. op1 holds 0.4 AVAX: enough for today, top it up after the ceremony.

## 3. Before the session (Saturday)
1. Stop fork run 1 (Ctrl-C in its terminal; it holds `/tmp/pilot-fork.lock`).
2. DONE 23 Nov (run 4 passed). To repeat: `cd /Users/joshua/Peridot/.wt-bp-fork2/contracts && tools/bp-dlmm-ceremony.sh pin rehearsal`, then from the repo root `AVALANCHE_RPC="$AVALANCHE_MAINNET_RPC_URL" REH_SCAN_FROM=100483671 contracts/bp-dlmm/tools/rehearsal/rehearsal.sh ~/bp-rehearsal-4; echo "exit=$?"` (`REH_SCAN_FROM` = the vault proxy's creation block, from the explorer). The harness writes its own log with a heartbeat every 60 s: a silent log means the process is dead. Tell me when it ends; I read `~/bp-rehearsal-4/rehearsal-run.log` and `results.json` myself.
3. Sign `VAULT=0x278B...7f7D tools/dlmm-close-deposits.sh simulate` then `send` (one Safe signature).

## 4. THE SESSION (Monday 23 Nov, the grant deadline day; G1 passed; start when you are ready, proposed 10:30 CET, about 4 h, reserve until 15:30)
| time | stage | what | Ledger/Safe signatures |
|---|---|---|---|
| 10:30 | 0 | pin live, check live, throwaway deployer keystore `bp-deployer`, fund 0.3 AVAX, deploy, verify-deployed | 1 (funding transfer) |
| 11:10 | 1 | hosts (wrapper address into the three host configs by hand, build, start, verify; op1 poke enabled, op2 and treasury monitor only; keep the old image tag) | 0 |
| about 12:30 | 2 | T1 to T8 (oracle swap, borrow cap, list, borrow pause, seed approve, seed mint, mint pause, seed to dead), read-backs | 8 |
| about 13:30 | 3 | G5, then T9 (supply open, your decision at the time) and T10 (CF 0.5), `verify-listing 4`, enable `shareCollateral.liquidation.enabled`, restart hosts | 2 |
| about 14:00 | 4 | after ALL read-backs: reopen the vault deposit cap (Safe) | 1 |

### Stage 0 (no live behaviour changes; the market is NOT listed)
Environment: `ETH_RPC_URL` set in your shell only (never an argument).
```
cd /Users/joshua/Peridot/.wt-bp-core2/contracts
tools/bp-dlmm-ceremony.sh pin live                      # compare with G2
tools/bp-dlmm-ceremony.sh check live                    # every line OK
```
Create the throwaway deployer keystore (same method as the range-tp deployer, name `bp-deployer`), fund its address with 0.3 AVAX from the Ledger (estimated deploy cost about 0.07 AVAX; the deployer keeps no role).
```
export BP_DEPLOYER=0x<public address of the deployer> BP_DEPLOYER_ACCOUNT=bp-deployer
tools/bp-dlmm-ceremony.sh deploy live                   # three contracts; writes ceremony/bp-dlmm-addresses.env; runs verify-deployed
tools/bp-dlmm-ceremony.sh verify-deployed live
tools/bp-dlmm-poke.sh state                             # live leg == stored leg, fallback not in use
```
Record the three addresses (market, wrapper, delegate) and the DEPLOYMENT TIME: the fallback window runs from it, and op1's first poke is due 3,700 s later. If `deploy` fails, do not re-run blindly: read the output.

### Stage 1 (hosts, BEFORE the oracle swap)
Per `/Users/joshua/Peridot/.wt-bp-keepers/operator/docs/bp-share-market-rollout.md` (branch `feat/bp-dlmm-keepers`): add the blocks of `operator/config/share-collateral.example.json` to `config/hosts/{op1,op2,keeper}.json` BY HAND (never rerun `make-host-configs.py`): the wrapper address, the market, op1 `poke.enabled: true`, op2 and keeper `false`; liquidation of share collateral stays disabled until stage 3. Fund op1 with about 0.3 AVAX on top of its liquidation float (a poke is about 147k gas per hour, measured on the fork; the prefund check needs gasLimit x max fee, 0.045 AVAX at 30 gwei). Build and start the new image on op1, op2 and the treasury host, verify with `contracts/tools/grant-host-status.sh` and the start-up line that prints the allow-list `{guarded oracle, wrapper}` and `pokeEnabled`. Alerts stay on channel `log` for now. Keep the old image tag (rollback by tag swap is unproven). Gate G3.

### Stage 2 (the Ledger transactions: listing, CF 0). Each one: simulate first, compare calldata on the Ledger screen, sign, read back
Print each stage with its simulation: `tools/bp-dlmm-ceremony.sh print-ledger-calls live <1|2|3|4|rollback>`. Several controller functions RETURN an error code (0 = success) instead of reverting, so read the simulation result.

| # | transaction | expected result / read-back |
|---|---|---|
| T1 | `controller._setPriceOracle(wrapper)` | returns 0; `oracle()` = wrapper; `verify-listing live 1`. Risk engine, quoter, liquidator and close adapter keep their own guarded-oracle pointers (do NOT repoint them). |
| T2 | `controller._setMarketBorrowCaps([market],[1])` | `borrowCaps(market)` = 1 (0 would mean UNLIMITED) |
| T3 | `controller._supportMarket(market)` | returns 0; listed; CF 0 |
| T4 | `controller._setBorrowPaused(market,true)` | returns true; `verify-listing live 2` |
| T5 | `vault.approve(market,1000000)` from the Ledger (shares) | exact seed amount, never unlimited |
| T6 | `market.mint(1000000)` | returns 0; Ledger pTokens 5,000,000,000; exchange rate 2e14 |
| T7 | `controller._setMintPaused(market,true)` | returns true |
| T8 | `market.transfer(0x...dEaD, 5000000000)` | whole seed to the dead address; `verify-listing live 3` |

After T8: listed, priced, CF 0, not borrowable (paused + cap 1 + flash loans paused), seeded, supply closed. Re-run `grant-host-status.sh`, `tools/bp-dlmm-ceremony.sh members live <from-block>`, `tools/bp-dlmm-poke.sh state`.

### Stage 3 (activation: only after G1, G3, G5 hold)
| # | transaction | expected result / read-back |
|---|---|---|
| T9 | `controller._setMintPaused(market,false)` | opens supply to the public (the vault deposit cap is separate). Your decision at the time; skip and the market stays supply-closed |
| T10 | `controller._setCollateralFactor(market, 0.5e18)` | returns 0 (the controller refuses a CF while the price is 0); `verify-listing live 4` |
Then enable `shareCollateral.liquidation.enabled` in the three host configs and restart. The PHAR generator needs `epochs/<id>/wrappers.json` with the market address and deployment block before the market's first epoch (`--wrappers`).

### Stage 4 (after every read-back)
Reopen the vault deposit cap with the Safe tool (the prior cap was the on-chain ceiling 200,000,000 = 200 USDC): `tools/dlmm-safe-call.sh send $VAULT 'setDepositCap(uint256)' 200000000` (simulate first; confirm the value with you on the day).

## 5. Alerts to add (off-chain; the operator build implements the first five)
Critical: share price served from the fallback; fallback time left under 6 h; wrapper price for the share market is 0 (the account-freeze condition). Warning: stored value older than 3 h while the vault answers (poke stalled); poke refused 3 rounds. Also (vault): `bandState().outOfRange` > 10 min; `totalAssets` drop > 1% in 1 h; `redeemInKind` reverting; `guardState` bits.

## 6. ROLLBACK (R1) and its preconditions (roll-forward accepted)
`tools/bp-dlmm-ceremony.sh members live <from-block>` first. If it lists accounts, a rollback freezes them (the old oracle prices the market 0); prefer rolling forward (re-install the wrapper or a fixed one). R1: `controller._setPriceOracle(0x7BAB5406Cb4929f9b9492e1b2a43b65BF93AaFC0)` (`print-ledger-calls live rollback`): every existing market priced exactly as before (tested offline and in B10 on the fork), the hosts keep working (the allow-list holds both). Clean before T3 or while nobody entered the market. Other undo steps: set CF back to 0 (works even at price 0); T7 mint pause; T4 stays on. Keeper rollback: old image tag (unproven) or `shareCollateral.liquidation.enabled=false`.

## 7. Other readers of `controller.oracle()` to check after T1
`script/DeployAvalancheMarginMainnet.s.sol` (asserts the controller oracle equals the guarded oracle; do not re-run); `grant-live-collector.sh` prints the controller oracle (cosmetic difference); the frontend and any subgraph: not checked.

## 8. Signature count
Before: 1 Safe (close deposits). Session: 1 funding + 8 (T1 to T8) + 2 (T9, T10) + 1 Safe (reopen) = 12. The by-hand harvest and poke are separate.
