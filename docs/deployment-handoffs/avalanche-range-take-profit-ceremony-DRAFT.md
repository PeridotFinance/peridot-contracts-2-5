# Range take-profit: mainnet upgrade ceremony (DRAFT, its own ceremony, after the tester window)

**STATUS: DRAFT. Nothing in this document has been run, signed, deployed or sent on any real network.** It is the ceremony that rehearsal 6 executes on a fork (`contracts/range-tp/test/RangeUpgradeScenarios.sol`, `RangeUpgradeMirrorFork.t.sol`, `RangeUpgradeRehearsal6.t.sol`). The exact commands, in order, with the signer of each, are in `avalanche-range-take-profit-ceremony-commands-DRAFT.md`. The product, the tests and the open risks are in `avalanche-range-take-profit.md`. Pin values that do not exist yet are marked **TO BE FILLED**; they come from a committed final source, never from the working tree.

**Decisions of the user, 1 Dec 2026 (final), built in:** (1) **preset 4 only at launch**: presets 1, 2, 3 are stored DISABLED by the custodian's initialiser (section 7); (2) a **stub custodian** is deployed in stage 0 as an emergency rollback target, NOT active (section 8.4); (3) the zero-open-positions and zero-open-orders **gate** right before T3 is a hard gate (G4, commands file section C0); (4) the order keeper's `gasPerExecution` goes to **3,500,000** (stage H); (5) the **range keeper runs on the order keeper's Droplet with its own new hot wallet** (stages H and I, section 9 funding); (6) the T3 to T4 window is accepted OUTSIDE the tester window, with the zero-open gate.

**Rehearsal 6 status:** the user re-ran it on the live chain on 1 Dec 2026: **17 of 17 passed** at fork block **101,908,648** (log `/Users/joshua/Peridot/.scratch/range-tp-run6/run6-20261201T145624Z.log` and `.summary.txt`; `createRangeOrder` with 3 rungs on the live stack used 1,861,354 gas). Tests added since (presets, gate, stub; the suite is now 20) have been run only offline, from that block's cached state (section 3, G2).

## 0. What the ceremony does, in plain words

It upgrades four of the live margin proxies to range-aware implementations and adds three new contracts. After it, an owner of a 2x WAVAX long can place the collateral into a ladder of Pharaoh bands above the market (preset 4: 70 %, 20 %, 10 % of the position at +1 %, +3 %, +5 %) and a keeper finalises the bands the market has traded through. Any close or liquidation of a position that still has bands first takes the remaining bands back into the position and then closes (decision 2). Margin keeps working exactly as before for every position without a band; the old positions, orders and balances are not touched (checked slot by slot, `avalanche-range-take-profit.md` section 4).

Not in this ceremony: the order keeper, the operators and the frontend need no change to keep working (section 9 lists what they must tolerate). The range keeper (`range-tp-keeper/`) is a separate, later host job.

## 1. The contracts (mainnet, chain 43114)

Live, upgraded in place (proxy address unchanged, owner of every ProxyAdmin is the Ledger `0x064eFE76812F5f18Bd1aA9708739Fb33C810B2dD`, read back from chain on 30 Nov 2026 at block 101,802,665):

| contract | proxy | ProxyAdmin | live implementation (rollback target) | `_initialized` now | the init call of this upgrade |
|---|---|---|---|---|---|
| executor | `0x445D51c8A684139e0Ec215C3Ed827D94Ee8b53af` | `0x5c82dDF8DbB64Fbd9b4D8f81848e34A829aeD514` | `0xc62dF326F43AAc75fDc2Bb5FC9658C8da17736f0` | 2 | `initializeRange(custodian, adapterV2)` (reinitializer 3) |
| risk engine | `0xE022c90DB98ea8B1615c5B422Cbf46878B76a470` | `0x632eFea26E42ae95f3a6b71E622cE3AbCb6a1E2e` | `0x98B5d2b3cFC88C2a9228d4036E7938F843F714E2` | 1 | `initializeRangeCustodian(custodian)` (reinitializer 2) |
| liquidator | `0xaB9B345A32a338B15C2Bde6EFB0B42CDDFee3578` | `0x95B32444D03262F0AEc106f3B74101Fe5Ac3Ff39` | `0xb819F206607D448b0768081Af60bF11F0cE61B37` | 1 | `initializeRangeCustodian(custodian)` (reinitializer 2) |
| order registry | `0x4676C8Cf50CEd18683d255faEC4DaA882cbef440` | `0xCd313165f45E47ef4124ab86A314DE9B78c5A068` | `0xA744A226C9C29586Dd949BE5d53f0D0dD503a7D3` | 1 | `initializeV2(adapterV2)` (reinitializer 2) |

Why the registry is in the list although the brief named three engine contracts and the close adapter: the registry stores its adapter in a plain variable that only `initialize` sets, and it has no setter (`MarginOrderRegistry.sol`, slot 0). The live close adapter `0x669715b4fcb5731554fF79C67931DC4f821A9de8` has an immutable and cannot be changed, so a range-aware adapter (adapter v2) cannot take its place unless the registry is re-pointed, and the registry can only be re-pointed by an upgrade with an init call. Adapter v2 is needed because adapter v1 computes the order's minimum output from the account's pWAVAX balance BEFORE the executor's unwind, which is near zero while the collateral sits in a band (measured: with the pre-unwind debt as the minimum, a stop-loss on a half-converted ladder reverts, `test_75`).

New, deployed by a throwaway deployer, wired by the Ledger:

| contract | what | constructor / init |
|---|---|---|
| range custodian implementation | `RangeTakeProfit` | none (initializers disabled) |
| range custodian proxy | `TransparentUpgradeableProxy`; creates its own ProxyAdmin, owner = the Ledger | `initialize(...)` in the constructor: executor, risk engine, Pharaoh position manager `0x0B4478e810D48B5882D4019D435A2f864Bab4F39`, pool `0xf01449C0bA930B6e2CaCA3DEF3CCBd7a3E589534`, **oracle `0x7BAB5406Cb4929f9b9492e1b2a43b65BF93AaFC0`**, config, registry, WAVAX, USDC, admin = the Ledger, reward tokens PHAR `0x13A466998Ce03Db73aBc2d4DF3bBD845Ed1f28E7` and xPHAR `0xE8164Ea89665DAb7a553e667F81F30CfDA736B9A` |
| executor, risk engine, liquidator, registry implementations | the range-aware copies in `contracts/range-tp/src/engine/` | none |
| **custodian stub** `RangeTakeProfitStub` | emergency rollback target of the custodian proxy; NOT active (the proxy keeps pointing at the custodian implementation); inherits the custodian, same storage by construction; can only return liquidity (section 8.4) | none (initializers disabled) |
| close adapter v2 | `AvalancheMarginCloseAdapter` with a custodian | executor, registry proxy, oracle `0x7BAB...`, quoter `0x066328FDCB526F57E69b2Ee2C196dE7a8465023E`, config `0x5d59C647CC4bD6C05b4E9205c23062d490699631`, custodian |

**The oracle.** The risk engine, the quoter and the live adapter all read `0x7BAB5406Cb4929f9b9492e1b2a43b65BF93AaFC0` directly (read from chain: `riskEngine.oracle()`, `quoter.oracle()`, `adapter.oracle()`, block 101,802,665). The lending controller's `oracle()` is the share-oracle wrapper `0x939520DC0e93b23AD82aB123c728beBfD2979b1B` (it forwards to `0x7BAB...` for pWAVAX and pUSDC). **Margin does not use the wrapper, and its pass-through does not matter to margin:** read from `Peridottroller.sol`, a margin account is an `isolatedMarginAccounts` entry, for which `borrowAllowed`, `redeemAllowed` and `transferAllowed` are decided by the risk-engine hook (lines 303 to 310, 416 to 422, 689 to 695) and `liquidateBorrowAllowed` and `seizeAllowed` refuse the account outright (lines 542 and 628), so the controller never prices a margin account with its own oracle. The custodian is initialised with `0x7BAB...`, the same oracle as the risk engine, so its valuation of a band equals the risk engine's. (The share-oracle ceremony's own rehearsals, "B1" and "B1m" of fork run 4, tested that margin keeps working after the swap; they were not re-read today.)

## 2. Pins (TO BE FILLED from a committed final source)

| pin | value |
|---|---|
| git commit of the final source | **TO BE FILLED** (`git rev-parse HEAD` after the lead commits `contracts/range-tp/src/` and the scripts) |
| sources sha256 | **TO BE FILLED** (command in the commands file, step B1) |
| runtime sizes (bytes, EIP-170 limit 24,576) | measured 30 Nov 2026 on the working tree, **TO BE CONFIRMED on the commit**: custodian 21,775; **stub 16,469**; executor 24,211; risk engine 17,979; liquidator 18,739; registry 6,957; adapter v2 5,089 |
| Foundry profile | `contracts/range-tp/foundry.toml` (solc 0.8.35, cancun, via-IR, optimizer runs 1, `bytecode_hash = none`) |
| rehearsal 6 | the log path and fork block of the user's run: **TO BE FILLED** |

The live implementations were built with the default metadata hash; the new ones with `bytecode_hash = none`. This is why a byte comparison of new against old must exclude the metadata trailer (the old five implementations were compared that way against a build of the committed originals on 30 Nov 2026: equal).

## 3. Gates (nothing in section 5 starts until all are true)

- **G0** The tester window is over. This ceremony is its own session, never during the window.
- **G1** The final source is committed; the pin step prints the commit, the sha256 and the sizes of section 2, and they equal what this document says.
- **G2** Rehearsal 6 passed on the user's own endpoint (done for the first 17 tests on 1 Dec, block 101,908,648; the 3 tests added after that, `test_15`, `test_16`, `test_42`, passed offline from that block's cache and must be in the run that is pinned: `./rehearsal6.sh` again) (`contracts/range-tp/rehearsal6.sh`, which logs to `/Users/joshua/Peridot/.scratch/range-tp-run6/` and exits 42 on a rate limit), and the log shows 0 failures. A rehearsal on a rate-limited endpoint is not a pass.
- **G3** The order keeper is running and idle-healthy (`grant-host-status.sh`), the operators op1 and op2 are healthy, and the keeper and the operators are told that margin contracts change (nothing to deploy for them, section 9).
- **G4 (HARD GATE, right before T3, read-only, with the number it printed written down)** zero open positions and zero open orders on them. The T3 to T4 window makes an order execution revert; the user accepts that only outside the tester window and only with this gate at zero. Exact commands: commands file section C0 (the script `gateZeroOpen()` and the plain `cast` loops). A position in OPENING, ACTIVE, CLOSING or LIQUIDATING state, or an OPEN order whose position is not over, fails it: wait, or close it, or cancel the order. OPEN orders on positions that are already over do not block (an execution only cancels them); they are reported as stale and the order keeper's sweep (or `executeOrder(id, 0x)` by anyone) cancels them. At the time of writing nothing is open (positions 1 and 2 CLOSED, orders 1 to 4 EXECUTED or CANCELLED, `nextPositionId` 3, `nextOrderId` 5, block 101,802,665).
- **G5** The deployer is funded; the Ledger has AVAX for the five ceremony transactions, the deployer transfer and the range keeper's funding (section 9).
- **G6** No fork job is running (the shared lock `/tmp/pilot-fork.lock`).

## 4. Stage 0: pin, rehearsal evidence, deploy (nothing is wired; nothing live changes)

1. Pin the source (commit, sha256, sizes). Stop on any difference from section 2.
2. Throwaway deployer keystore; fund it from the Ledger (a plain transfer).
3. Deploy (custodian proxy, adapter v2, four implementations and the stub) with `contracts/range-tp/script/DeployRangeStage1.s.sol` (compiled, **never executed**: its first run is rehearsal 6 `test_05`) under the deployer (its `broadcast/` folder is git-ignored and may hold the endpoint: never commit it): custodian implementation, custodian proxy (with `initialize`), four new implementations, adapter v2. The script prints every address as `RANGE_*=0x...` lines; they go into `contracts/ceremony/range-addresses.env` (a new file, not committed with keys).
4. Verify the deployment read-only (`DeployRangeStage1.s.sol` `verify()`): code sizes, the implementation slots, the ProxyAdmin owners, every constructor value, the presets, that the implementations' initializers are disabled, and that nothing live was touched (`nextPositionId`, `nextOrderId`, the four implementation slots still the old ones).

`verify()` also reads that the stub's bytecode equals this build, that its initializers are disabled, that it is within EIP-170, that **the custodian proxy does NOT point at it**, and that presets 1, 2 and 3 are disabled and preset 4 is the ladder.

State after stage 0: the new contracts exist and are unused. The live system is unchanged. The custodian refuses every order (the risk engine has no `rangeCustodian()` yet).

## 5. Stage 1: the Ledger transactions T1 to T5 (each: simulate, compare the calldata with the device, sign, read back)

The transactions are not atomic. The order is chosen so that every state between two transactions is safe, and the one transaction that makes an order possible comes last.

| # | transaction (signer: the Ledger) | why here | effect | read-back |
|---|---|---|---|---|
| T1 | custodian `setUnwinders(liquidator, adapterV2)` | the custodian is dormant: it holds nothing and no contract calls it yet | the liquidator and adapter v2 may call `unwind` | `custodian.liquidator()`, `custodian.orderAdapter()` |
| T2 | liquidator ProxyAdmin `upgradeAndCall(liquidator, newLiquidatorImpl, initializeRangeCustodian(custodian))` | from now on every liquidation calls `custodian.unwind(id)` first, which returns false when there is no order | liquidator range-aware | `cast implementation`, `rangeCustodian()`, `_initialized` slot = 2 |
| T3 | registry ProxyAdmin `upgradeAndCall(registry, newRegistryImpl, initializeV2(adapterV2))` | the registry now sends executions to adapter v2 | **WINDOW OPENS**: adapter v2 calls `executor.closePositionFor`, which still requires adapter v1 as the order executor, so an order execution REVERTS (measured: the order stays OPEN, nothing moves, `test_12`). Owner closes and liquidations are unaffected. | `registry.adapter()` = adapter v2 |
| T4 | executor ProxyAdmin `upgradeAndCall(executor, newExecutorImpl, initializeRange(custodian, adapterV2))` | sets the custodian and re-points the order executor to adapter v2 | **WINDOW CLOSES**: orders execute again; every close now calls `custodian.unwind(id)` first (about 14,000 gas when there is no order, measured) | `executor.rangeCustodian()`, `executor.orderExecutor()`, `_initialized` = 3 |
| T5 | risk engine ProxyAdmin `upgradeAndCall(riskEngine, newRiskImpl, initializeRangeCustodian(custodian))` | **the enabling transaction**: until it is mined `createRangeOrder` reverts (the old risk engine has no `rangeCustodian()`) | bands are valued at the oracle in every health read; `createRangeOrder` works | `riskEngine.rangeCustodian()`, `_initialized` = 2 |

**Before T3: run the gate (G4) and write the printed numbers down.** T3 and T4 should be signed back to back (a Ledger confirmation each, about a minute). If the order of T3 and T4 were reversed the window would be the same length with the same effect.

After T5: run the read-backs of the commands file (section G there). They are the same equalities that `RangeUpgradeScenarios._readBacks()` asserts on the fork.

## 6. What is safe between the transactions (rehearsed, `test_10`, `test_12`)

| state | owner close | liquidation | order execution | new range order |
|---|---|---|---|---|
| before T1 (stage 0 done) | works (old code) | works | works | impossible |
| after T1, T2 | works | works (the unwind probe returns false) | works | impossible |
| after T3 | works | works | **reverts, order stays OPEN** | impossible |
| after T4 | works (unwind probe) | works | works (adapter v2) | impossible (risk engine not wired) |
| after T5 | works | works | works | possible |

## 7. Presets: only the ladder at launch (decision of 1 Dec 2026)

The custodian's initialiser stores presets 1, 2 and 3 (the single bands at +1 %, +3 %, +5 %) **disabled** and preset 4 (the ladder 70 / 20 / 10 at +1 %, +3 %, +5 %) enabled. A disabled preset reverts `InvalidPreset` at `createRangeOrder` (test: `test_15`; on the live chain at the fork block, passed offline). No transaction of this ceremony is needed for it, and `verify()` reads it. **Why the code of presets 1 to 3 is kept** rather than removed: they are admin parameters of the same table (no code path is specific to them), the bytes are not needed (the custodian is 21,775 of 24,576 even with them), and a later decision to offer one is a single Ledger call, `setPreset(id, true, 1, [distance,0,0], [200,0,0], [10000,0,0])` with distance 100, 300 or 490, instead of a new implementation. The old test suites that exercise the single bands enable them in their fixture through that same call. The fee split was removed from the custodian; there is no `setFeeSplit`.

## 8. Rollback and emergency undo

**8.1 The brake (immediate, no code, no delay).** `setPreset(id, false, ...)` for 1 to 4 stops every NEW order. Existing orders are untouched: finalize, owner `unwind`, close and liquidation keep working. This is the first action in any doubt.

**8.2 Rolling the four implementations back** (`upgradeAndCall(proxy, oldImplementation, 0x)` through the same ProxyAdmins, order: risk engine, executor, liquidator, registry). Order: the brake (8.1), then read `activeOrders()`, then the rollback. Allowed only when `custodian.activeOrders() == 0`, because the old risk engine does not count bands: rolling back with a band in place would make that position look liquidatable and strand the band's NFTs. Rehearsed (`test_40`): after the rollback the old implementations work; a pre-upgrade stop-loss still executes (the registry and the executor keep pointing at adapter v2, which calls the dormant custodian's `unwind`, gets false, and calls the old executor); an owner closes normally. The initializers are used up, so a later re-upgrade takes empty init data and cannot change the custodian address stored in the executor or the liquidator (a new implementation would be needed). State left over, deliberately harmless: the new slots keep their values (the old code ignores them), the registry and the executor point at adapter v2, which depends on the custodian proxy being callable.

**8.3 With bands in place.** The Ledger cannot force-remove a band. Each owner can cancel with `unwind`; a liquidation unwinds; any close unwinds. Wait for `activeOrders() == 0`, or ask the owners, then 8.2. This is a limit of the design: there is no admin unwind.

**8.4 A broken or untrusted custodian: the stub (emergency step, documented and rehearsed, NOT active).** After this ceremony every close, every liquidation and every health read calls the custodian (the executor's unwind probe, the liquidator's unwind, the risk engine's `holdings`). A custodian that misbehaves would freeze margin or keep a bug alive. Stage 0 deploys `RangeTakeProfitStub`: it inherits the custodian (so its storage layout is the custodian's by construction; `tools/layout-compare.py` checks it too, flag `same` for all 20 slots, gap end 47) and replaces exactly three functions with reverts: `createRangeOrder`, `setPreset`, `setUnwinders`. Everything that gives value back to a position or its owner is the custodian's own code: `unwind` (owner, liquidator, order adapter, executor), `finalize` of a fully crossed rung (debt first through the executor's `rangeReturn`), `claimRewards`, and the views the engine reads. There is no fee path and no admin reach beyond the upgrade that every proxy has. **The emergency step (the Ledger, immediate, no delay):**
```
CPA=$(cast storage $RANGE_CUSTODIAN 0xb53127684a568b3173ae13b9f8a6016e243e63b6e8ee1178d6a717850b5d6103 | sed 's/0x000000000000000000000000/0x/')    # the custodian's own ProxyAdmin
cast call --from $LEDGER $CPA 'upgradeAndCall(address,address,bytes)' $RANGE_CUSTODIAN $RANGE_STUB 0x                          # simulate: 0x
cast send --ledger --from $LEDGER $CPA 'upgradeAndCall(address,address,bytes)' $RANGE_CUSTODIAN $RANGE_STUB 0x --gas-limit 300000
cast implementation $RANGE_CUSTODIAN                                      # = $RANGE_STUB
cast call $RANGE_CUSTODIAN 'activeOrders()(uint256)'                      # unchanged
cast call $RANGE_CUSTODIAN 'getOrder(uint256)' <positionId>               # unchanged: no slot moves
cast call --from 0x000000000000000000000000000000000000dEaD $RANGE_CUSTODIAN 'createRangeOrder(uint256,uint8,uint256)' 1 4 0     # must revert StubOnlyReturnsLiquidity()
```
Proven (`test_42`, live block, offline): with two ladders in place (rung 1 half converted, rungs 2 and 3 not crossed) the proxy was upgraded to the stub through its ProxyAdmin; no storage slot changed (the first 48 slots compared); `createRangeOrder`, `setPreset` and `setUnwinders` revert; the risk engine still values the bands; the owner's `unwind`, the owner's close through the executor, a funded liquidation and, in a branch, `finalize` of a fully crossed rung all worked. What the stub does NOT do: it cannot fix a bug in `unwind` or `finalize` (it is the same code); it is a fence against NEW exposure and against admin reach, not a repair. To repair, upgrade the proxy to a fixed implementation by the same command with the fixed address. The slow path (`riskEngine.queueRangeCustodian(0)`, 24 h, refused while orders are active) is not an emergency tool.

**8.5 Window abuse.** None needed: in the T3 to T4 window nothing can be lost; an order that would have executed reverts and waits.

## 9. What other hosts must tolerate

- **Order keeper** (`order-keeper/`): no code change needed (the host config change is stage H). `registry.executeOrder` keeps its signature. A stop-loss on a position with bands costs more gas (measured 2.53M to 2.68M with 3 bands against about 1.5M without); the keeper's limit is `maxGasLimit` 4,000,000 on estimate x 1.3, so 3.29M to 3.48M passes. Its runway alert uses `gasPerExecution` 2,200,000 (measured 2,140,607 on 11 Nov), which understates a banded execution by about 20 %: **the user set 3,500,000** (stage H). Not edited here (`order-keeper/` is outside this work).
- **Operators op1, op2** (`operator/`): no change needed. `liquidateFunded` has the same ABI. They plan from `riskEngine.getMetrics` (bands counted at the oracle) and the stored debt, then simulate and send with estimate x 1.3 and no fixed cap: a liquidation with 3 bands measured 1.59M to 1.81M gas. If the unwind repays the whole debt from a crossed band, the call reverts as a whole with `LiquidationError(10)` (nothing to liquidate; the bands stay) or, when the position is healthy after the unwind, with "RiskEngine: healthy"; the operator logs a failed simulation and applies its cooldown. That is correct behaviour, not a fault.
- **Frontend**: the margin ABIs gain functions (no function removed from the executor except `initializeOrderExecutor`, which was dead on the live proxy). New ABIs: custodian, and the executor, risk engine, liquidator and registry additions. Text for the product is in `avalanche-range-take-profit.md` section 12.

## 9b. Stages H and I: the hosts (their own steps; none of them starts anything by itself)

**Stage H, host config of the order keeper (before the gate; any time after the ceremony is scheduled).** File `order-keeper/config/host.json` (the config the order keeper host is staged from; the template is `order-keeper/config/order-keeper.example.json`, generated by `order-keeper/deploy/make-config.py`), key `limits.gasPerExecution`, value **3500000** (now 2200000). Who applies it: the user or the lead, in the order-keeper repo, then `order-keeper/deploy/orderkeeper-host.sh stage 104.248.42.205 order-keeper/config/host.json` (with `AVALANCHE_MAINNET_RPC_URL` in that shell) and one explicit `ssh root@104.248.42.205 systemctl restart pilot-order-keeper`. The change only moves the keeper's gas-runway alert (it does not raise `maxGasLimit`, 4,000,000, which a banded stop-loss at 3.29M to 3.48M passes). Do it before the gate, so that the restart is not inside the T3 to T4 window.

**Stage I, the range keeper on the same Droplet (104.248.42.205), with its OWN new hot wallet** (`range-tp-keeper/deploy/range-keeper-host.sh`, modelled on `orderkeeper-host.sh`; tested with a stub `ssh` and in plan mode, never against a Droplet):
1. Before it, once: create and attach the data volume `pilot-rangekeeper-data` to the Droplet (DigitalOcean; the script stops with a clear message if it is absent).
2. `bootstrap 104.248.42.205`: ships the sources, builds the image `pilot-range-keeper:local` ON the Droplet, mounts the volume at `/mnt/pilot_rangekeeper_data`, generates the keystore ON the Droplet if absent (password only in `/etc/pilot/rangekeeper.env`, root 600), prints ONLY the address and the funding command. **Independent of the custodian address; can be done before stage 0.**
3. Fund the new wallet (below), signed by the Ledger.
4. After stage 0 (the custodian proxy address exists): `stage 104.248.42.205 range-tp-keeper/config/host.json <custodian proxy>`: the custodian address is the ONLY placeholder of `config/host.json` (the zero address is refused); writes the config, puts the endpoint into `/etc/pilot/rangekeeper.env` through a pipe, installs the unit `pilot-range-keeper` WITHOUT enabling or starting it.
5. After T5 and the read-backs: `ssh root@104.248.42.205 systemctl enable --now pilot-range-keeper`, then the first read-only check from the Droplet's logs (`range-keeper-host.sh` documents the commands). The config has the alert prefix `[Avalanche]`, an explicit gas ceiling (`limits.maxGasLimit` 4,000,000 on estimate x 1.3), the fee cap 60 gwei, the 20 s backstop and the block wake-up (`wake.mode` "block", 2 s poll, 1.5 s minimum gap; `ws` is available through `AVALANCHE_MAINNET_WS_URL`).

**Funding of the new wallet: 1.6 AVAX.** Derivation. The keeper only sends `finalize` (simulated first; it never unwinds). Gas of one send: at most 1.85 million (3 rungs in one transaction, the highest measured: 1.63 million in forge, 1.85 million on the anvil run; a ladder finalised in stages is 0.69 million for rung 1 and about 0.8 million for the last). Assumed use over 30 days: 30 sends (pilot cap USD 200 per position: about 10 orders, up to 3 stage-sends each), every one at the maximum gas. Fee assumed: 25 gwei, three times the 7.5 gwei base fee at the fork block 101,908,648 (the same conservative figure the order keeper's runbook uses). Cost: 30 x 1.85 million x 25 gwei = **1.39 AVAX**. Plus the prefund floor the keeper enforces before every send, max(`minGasWei` 0.04 AVAX, gas limit x max fee) with gas limit 1.85 million x 1.3 = 2.405 million and the fee cap 60 gwei = **0.144 AVAX**, which must stay in the wallet and cannot be spent. Total 1.53 AVAX, rounded up to **1.6 AVAX**. At today's 7.5 gwei the same 30 sends cost 0.42 AVAX, so 1.6 AVAX is about four months of that use; the keeper raises a crit alert at the floor. The command (the address exists only after `bootstrap`):
```
cast send <ADDRESS> --value 1.6ether --ledger --from 0x064eFE76812F5f18Bd1aA9708739Fb33C810B2dD
```

## 10. The questions of the first draft, answered by the user on 1 Dec 2026 (final), and what is still open

1. Offer preset 4 only at launch? **Yes** (section 7).
2. A stub implementation for the custodian as a safety net? **Yes** (section 8.4; deployed in stage 0, not active).
3. Raise the order keeper's `gasPerExecution`? **Yes, to 3,500,000** (stage H).
4. Who runs the range keeper? **The order keeper's Droplet, with its own new hot wallet** (stage I; funding 1.6 AVAX). A tester-window question was also answered: the T3 to T4 window is acceptable **outside** the tester window, with the zero-open gate (G4).
5. Deployer gas: about 22 million gas for the deployments before the stub was added (the stub adds about 3.4 million), to be replaced by the figure the B1 simulation prints.

Still open: nothing blocks the ceremony except G1 (the commit), G2 (the pinned rehearsal run), the range keeper's volume and wallet (stage I) and the date.
