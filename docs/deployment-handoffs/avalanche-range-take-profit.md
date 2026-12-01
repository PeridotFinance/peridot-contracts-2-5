# Range take-profit for the 2x WAVAX long on Pharaoh (port of PR #7), PROTOTYPE, upgrade prepared (not deployed)

**Nothing in this document is deployed, signed, sent or merged on any real network.** Status 1 Dec 2026 (first written 30 Nov). The margin stack **IS live** on Avalanche C-Chain since 11 Nov 2026 (`avalanche-pilot-addresses.json`, `margin.status` enabled; opens unpaused at block 100,015,218); the range take-profit is not: it is an UPGRADE of four live margin proxies plus four new contracts (custodian, adapter v2 and, since 1 Dec, the emergency stub; plus the new implementations), to be done as its own ceremony after the tester window (`avalanche-range-take-profit-ceremony-DRAFT.md` and `avalanche-range-take-profit-ceremony-commands-DRAFT.md`). No address in this document is a mainnet address of anything new.

How it was tested: the feature suites run on forks (Foundry `createSelectFork`) at one pinned block, **99,859,291** (9 Nov 2026), where the margin stack did not exist yet and is deployed by the real four-stage script; **rehearsal 6** (section 10) is the same upgrade on the LIVE stack at a recent block. On 30 Nov the only endpoint available to the assistant was the public one, which answered HTTP 429; **the user then ran rehearsal 6 on his own endpoint on 1 Dec 2026: 17 of 17 passed at fork block 101,908,648** (section 10). The tests added after that run (presets, gate, stub: the suite is now 20) have been run only offline, from that block's cached state.

New files only: `contracts/range-tp/` (Foundry project), `range-tp-keeper/` (TypeScript keeper), this document and the two ceremony drafts. `operator/`, `order-keeper/`, `contracts/contracts/`, `contracts/script/`, `contracts/tools/` and `contracts/vault-r3/` are untouched (read only). The engine changes the feature needs are delivered as copies and as patches (`contracts/range-tp/patches/`, `git apply --check` accepted against the current originals); they are the upgrade, not applied to the repository's contracts.


## 0. The user's decisions (30 Nov and 1 Dec 2026), as built

1. **"70/20/10" is the three-rung LADDER** (preset 4: 70 %, 20 %, 10 % of the position at +1 %, +3 %, +5 %), not a fee split. **The fee split was REMOVED from the custodian, not merely disabled**: `setFeeSplit`, the per-order fee snapshot, the recipients, `_payFeeShares`, `FeeShareKept` and the three fee fields of the order and of `RangeOrderCreated` are gone. Removal was not risky because the custodian is a new contract with no storage to preserve, and it freed 1,587 bytes (custodian 22,649 of 24,576, was 24,236; 21,775 since presets 1 to 3 are stored disabled, decision 6). Whatever a band collects (principal and any swap fee) goes to the owner's position. On the live pool this changes nothing: LPs earn no swap fees there (`feeProtocol` 100 % at the pin), measured. Tests: `test_11a`, `test_11` (fees stubbed: all of it reaches the owner, nothing a third party).
2. **Any close or liquidation first unwinds the remaining rungs, then closes.** This REVERSES the earlier rule "a close is refused while rungs remain" (the old `test_54` and the old section 8 defect). Sections 1, 4 and 8.
3. **Frontend wording: best-effort take-profit** with the spike case explained. Proposed text: section 12.
4. **Can the keeper react to pool events or per-block ticks instead of only its 20 s loop?** Yes. Implemented and tested, section 6.1. It shortens the latency; it does not remove the spike case or the 100 bp pool-versus-oracle bound.
5. **Deploy as its own ceremony right after the tester window**, not during it. Prepared, not signed: the two DRAFT documents.

Decisions of 1 Dec 2026 (final):

6. **Preset 4 only at launch.** The custodian's initialiser stores presets 1, 2, 3 DISABLED (a disabled preset reverts `InvalidPreset`, `test_15`). I kept their code (they are rows of the same admin table, no code is specific to them, and enabling one later is one Ledger call, not a new implementation); removing them would save no bytes that matter (the custodian is 21,775 of 24,576). The old suites that exercise single bands enable them in their fixture through the admin call.
7. **A stub custodian as an emergency rollback target** (`RangeTakeProfitStub`): deployed in stage 0, verified, NOT active. Section 1 (end) and the ceremony DRAFT 8.4.
8. **The ceremony checks zero open positions and zero open orders right before T3** (the T3 to T4 window reverts order executions; the user accepts it outside the tester window). `DeployRangeStage1.gateZeroOpen()` and plain `cast` loops, tested (`test_16`).
9. **Order keeper `gasPerExecution` 3,500,000** (host config, ceremony stage H) and the **range keeper on the order keeper's Droplet with its own new hot wallet, funded with 1.6 AVAX** (derivation in the DRAFT section 9b); deploy path `range-tp-keeper/deploy/range-keeper-host.sh` (section 6.2).


## 1. The product as built

A 2x long (collateral pWAVAX, debt USDC, from `DeployAvalancheMarginMainnet`) can opt in to a range take-profit. The owner calls `createRangeOrder(positionId, presetId, positionPTokens)` (0 = all the collateral). The custodian then:

1. takes the position's WAVAX out of the margin account (executor hook `rangeRelease`);
2. splits it by the preset's weights (the last rung takes the rounding remainder);
3. mints one Pharaoh NFT per rung, **single-sided WAVAX, entirely above the current tick** (WAVAX is token0 of the pool, so a band above the tick holds only token0). Near edge = current tick + the level's distance, snapped **up** to the tick spacing (10), so it is never closer than the preset says; upper edge = near edge + width;
4. refuses the order if the position would be liquidatable once the bands are valued (the risk engine counts the bands at the **oracle** price, never the pool's).

As the market trades up through a rung its WAVAX becomes USDC; a fall back reverses that. Nothing is final until a keeper calls `finalize(positionId)`:

* it handles **every rung the pool tick has fully crossed** (tick >= the rung's upper tick), removes its liquidity, collects, applies the slippage floor, sends the proceeds to the margin account, and **calls the executor's `rangeReturn`, which repays the current debt (accrued interest first) from that USDC before anything else**;
* when **no rung remains active**, `rangeReturn(settle = true)` also exits the debt-free position: the equity goes to the owner exactly as the normal close path does (margin pTokens credited in the margin vault, position pTokens to the wallet);
* when rungs remain (a ladder crossed in stages), the position stays open, **debt-free if rung 1 covered it**, with the surplus USDC held as margin collateral and the other rungs still in the pool; the owner receives the equity when the last rung is finalised, or by closing. **A close while rungs remain is allowed: it takes the remaining rungs back into the position first** (decision 2, below).
* the order is SETTLED only after the executor's repay returned; a failing repay reverts the whole finalisation and the order stays ACTIVE (tested).

The owner cancels with `unwind(positionId)`: every active rung is removed, WAVAX goes back to collateral, any USDC from partial fills goes to the debt first. Cancel reads no price and has no floor (a risk path must never be blockable). `unwind` is callable only by the owner, the liquidator contract, the order adapter and the executor.


### Close and liquidation unwind first (decision 2)

| path | who calls the unwind | where it sits |
|---|---|---|
| owner `executor.closePosition` (full or partial) | the executor, at the start of `_close`, after its own owner check and before any debt or balance is read | executor |
| owner `executor.exitDebtFreeToPTokens` (the debt-free exit) | the executor, after the owner check, before the debt-free test (so rung proceeds that repay the debt count) | executor |
| stop-loss or take-profit order (registry, `closeFor`) | adapter v2 first (before it computes the order's minimum output), then the executor again as a no-op | adapter v2 and executor |
| liquidation, funded route and flash route | the liquidator, first statement | liquidator (already in the earlier version) |
| the custodian's own final settlement | none needed: no rung is active | custodian |

A partial close (`closeBps` below 10,000) also unwinds every rung (an order's rungs are all-or-nothing). The unwind is idempotent: with no active order it returns false after one storage read (measured cost of the probe on every close of a position without an order: about 13,700 gas). The unwind itself reads no price and has no floor.

What the unwind-first closes: the owner ends with the equity (test: the same close on an identical position with no order, by snapshot, gives the same equity to the unit when the rungs are unfilled, within 0.2 % when rung 1 is half converted: 92.70 versus 92.90 USDC from 90 margin), the WAVAX is never stranded, and a refused step reverts the whole transaction including the unwind (a debt-free exit with debt remaining leaves the bands in place, `test_73`).

**Why the executor's reentrancy guard on `rangeReturn` had to go.** `closePosition` holds the executor's lock; the unwind re-enters the executor through `custodian.unwind` then `rangeReturn`. `rangeReturn` is callable only by the custodian (`ExecutorError(61)` for anyone else, `test_40`), and the custodian holds its own lock; the only external calls inside `rangeReturn` are to the margin account and the pTokens. Removing the guard also saved bytes. This is the one place where decision 2 weakens a defence in depth, and it is stated in section 8.

**The risk engine's old guard stays as an assertion.** `_requireNoRangeBands` (refuse `beginDebtFreeClose` and a full `finishClose` while a band holds the account's collateral) no longer blocks any normal path, because every path unwinds first. It remains so that a path which forgot the unwind reverts instead of closing a position whose collateral sits in a band (`test_55` calls it as the executor with a band in place and sees the revert).


### The emergency stub (decision 7)

`RangeTakeProfitStub` (16,469 bytes) inherits `RangeTakeProfit`: no variable is declared in it, so its storage layout is the custodian's by construction (and `tools/layout-compare.py` compares them: all 19 variables `same`, gap end slot 47 in both). It replaces three functions with a revert (`createRangeOrder`, `setPreset`, `setUnwinders`); every path that returns liquidity is the custodian's own code. The custodian proxy is upgraded to it through its own ProxyAdmin only in an emergency. It is a fence against new exposure and against admin reach, not a repair: a bug in `unwind` or `finalize` is in the stub too. Test `test_42` (shared scenarios, on the live block offline): two ladders with rung 1 half converted and rungs 2 and 3 not crossed; the proxy upgraded to the stub; the first 48 storage slots unchanged; the three functions revert; the engine still values the bands; owner `unwind`, owner close through the executor, a funded liquidation, and in a branch `finalize` of a fully crossed rung all work.

## 2. Files and how to run

```
contracts/range-tp/
  foundry.toml                    profile = the margin engine's `debt_accounting` (solc 0.8.35, cancun, via-IR, runs 1); lib -> ../lib (as vault-r3)
  run-fork.sh                     takes the shared fork lock, pins RANGE_FORK_BLOCK (default 99,859,291), exits 42 on any 429 / rate-limit text
  src/RangeTakeProfit.sol         the custodian (22,649 B of 24,576; the fee split was removed)
  src/vendor/*                    Uniswap v4 TickMath, FullMath, ... copied unmodified from PR #7
  src/engine/*                    range-aware copies of executor, risk engine, liquidator, close adapter (PR #7's hooks on the Avalanche sources) and the registry (`initializeV2`)
  patches/*.patch                 the same as diffs against the originals (five files, regenerated 30 Nov); `git apply --check` passes (tools/make-patches.sh regenerates them)
  src/RangeTakeProfitStub.sol     the emergency rollback target of the custodian proxy (inherits the custodian; 16,469 B)
  script/DeployRangeStage1.s.sol  the stage-0 deployment (custodian, adapter v2, four implementations, stub), a read-only `verify()` and the read-only gate `gate()` / `gateZeroOpen()`
  tools/layout-compare.py         storage layout of the four proxies, old against new, flags same / NEW / GAP SHIFTED / CHANGED; exits 1 on a changed slot; `--live` also proves old source = live code; tools/layout-compare-selftest.py proves it fails when it must
  rehearsal6.sh                   rehearsal 6 wrapper: runs the layout check first (fails with exit 44 on a changed slot), then the fork tests; lock, fork block = head minus 3, URL-redacted log and summary in /Users/joshua/Peridot/.scratch/range-tp-run6/
  test/RangeBase.sol              constants, Chainlink mocks, pool movers and margin helpers shared by every suite
  test/RangeFixture.sol           old-pin fixture (live PW30 + Pharaoh at 99,859,291, real margin script, range upgrade, mocked Chainlink)
  test/RangeLifecycleFork.t.sol   18 tests: presets, ladder, lifecycle, partial fill, reversal, cancel, stubbed fees
  test/RangeRiskFork.t.sol        25 tests: rules, price conditions, floors, hooks, liquidation, stop-loss, owner close and debt-free exit unwind first, the assertion, rewards
  test/RangeUnwindFirstFork.t.sol 11 tests of decision 2: owner close, partial close, stranger, debt-free exit (also with stale feeds), order close, liquidation (partly crossed, pool away from the oracle), gas
  test/RangeUpgradeScenarios.sol  the scenarios of rehearsal 6 (ceremony order, pre-upgrade position and orders, new range order, storage diff, read-backs, rollback)
  test/RangeUpgradeRehearsal6.t.sol  the scenarios on the LIVE stack at a recent block (needs REHEARSAL6_BLOCK; 20 tests)
  test/RangeUpgradeMirrorFork.t.sol  the same scenarios on the old-pin fixture, NOT upgraded at start (17 tests)
  test/KeeperFixtureDump.t.sol    builds and dumps the state the keeper's anvil test replays (1 test; STALE, see 3.2)
  tools/mutation-check.py         18 mutants, one fork job at a time, always restores the file
range-tp-keeper/                  TypeScript keeper (ethers 5.8.0), 44 unit tests with fakes and a fake clock + 2 local WebSocket tests (a real local anvil, and a closed port) + 1 anvil fork test (stale)
```

```
# compile (no network): sizes
cd contracts/range-tp && forge build --sizes

# fork tests (ONE fork job at a time; the script takes /tmp/pilot-fork.lock and releases it)
export AVALANCHE_MAINNET_RPC_URL=...        # environment only, never printed or written
cd contracts/range-tp && ./run-fork.sh --match-contract "Range(Lifecycle|Risk)ForkTest" -vv
./run-fork.sh --match-contract KeeperFixtureDump -vv     # writes fixtures/ (gitignored) for the keeper's fork test

# keeper
cd range-tp-keeper && npm install && npm test             # 44 unit tests + 2 WebSocket tests against a local anvil / a closed local port (127.0.0.1, no network)
./run-fork-test.sh                                        # the anvil fork test (lock, fixture, MockFeed artifact required)
```


## 3. Results

### 3.0 What ran after the decision-2 change (30 Nov 2026) and how

All fork suites at the old pin 99,859,291 were re-run after the engine and custodian changes, **offline**: from Foundry's RPC cache (`~/.foundry/cache/rpc/avalanche/99859291`, filled by the earlier runs and by four online runs through the public endpoint on 30 Nov before it rate-limited) through a local mock JSON-RPC on 127.0.0.1 that serves only the chain id and the block header and fails every other call, so no request left the machine and a cache miss fails loudly. Exception, stated exactly: the mock answered account and storage lookups as empty when the cache lacked them: 22 in the first full mirror run, and Foundry then wrote those answers into its cache file for block 99,859,291 (so a later run shows 0 and cannot show them again). By my reading each was a balance, allowance, position or account entry of an address or token id created inside the test, whose true value is zero (the slots were on WAVAX, USDC, pUSDC, the Pharaoh position manager, PHAR and xPHAR, and the account lookups were for new contracts); I did not verify the slot keys, so treat this as unverified. **Consequence: the shared Foundry cache file `~/.foundry/cache/rpc/avalanche/99859291` now holds those assumed-zero entries; delete it (the user decides) before an online run at that block is used as evidence.** This is not the same as a run against a live node and is weaker for the new scenarios than for the old suites (whose 52 tests had zero misses of any kind).

| suite | tests | result |
|---|---|---|
| `RangeLifecycleForkTest` | 18 | all pass (was 20: the two fee-split tests were removed, one test rewritten) |
| `RangeRiskForkTest` | 25 | all pass (old `test_53` and `test_54` replaced, `test_54b` and `test_55` new) |
| `RangeUnwindFirstForkTest` | 11 | all pass (new) |
| `RangeUpgradeMirrorFork` (the ceremony scenarios on a not-yet-upgraded fresh stack) | 14 on 30 Nov, 17 now | the 14 passed on 30 Nov; the 3 added on 1 Dec (`test_15`, `test_16`, `test_42`) ran only inside `RangeUpgradeRehearsal6` (below) |
| `RangeUpgradeRehearsal6` (LIVE stack, recent block) | 17 on 1 Dec by the user, 20 now | **user, live endpoint, 1 Dec: 17 of 17 at block 101,908,648.** **Offline, 1 Dec, from that block's cached state (copy of the cache, local mock RPC): 20 of 20**, including the 3 new tests, the stage-0 script (`test_05`, now with the stub) and the stub rollback (`test_42`); 0 mock misses; 102 account/storage lookups answered empty, all for contracts and accounts created inside the tests (fresh addresses) |
| `KeeperFixtureDump` | 1 | passed on 30 Nov (see 3.2) |
| **old-pin suites on 1 Dec** | 54 + 17 | **NOT re-run after the 1 Dec changes**: the Foundry cache for block 99,859,291 was reset (the polluted file of 30 Nov was removed) and the assistant had no endpoint. Last full result, 30 Nov: 69 passed, 0 failed (18 + 1 + 25 + 11 + 14). What changed since that can affect them: presets 1 to 3 disabled at init (their fixture re-enables them through `setPreset`), three functions marked `virtual`, a new inherited contract, the script. **The user runs them:** `cd contracts/range-tp && RANGE_FORK_BLOCK=99859291 ./run-fork.sh --match-contract "Range(Lifecycle|Risk|UnwindFirst)ForkTest|RangeUpgradeMirrorFork|KeeperFixtureDump"` with `AVALANCHE_MAINNET_RPC_URL` set (about 70 tests; the same wrapper rules: exit 42 on a rate limit) |

**Which tests mock the Chainlink feed and which use the real one.** Every test of the four old-pin suites mocks the two feeds (`vm.mockCall`): the fixture's `setUp` writes the real value read at the pin as the mocked answer, and every price move rewrites it (a fork cannot move a feed, and `vm.warp` would make a real feed stale). The pool swaps are real. The mirror inherits this. In rehearsal 6 (live, not run) the pre-upgrade open, the upgrade, the pre-upgrade closes and order executions, the new order's creation, `test_31`, `test_32` and `test_33` use the REAL feeds; only `test_30` (the market is pushed through the rungs and the feeds mocked to the pool) and `test_34` (the oracle is dropped for a liquidation) mock them.

### 3.1 Foundry fork tests at the first run (9 Nov, before decision 2): 44 of 44 pass

Position: 90 USDC margin at 2x = 20.1005 WAVAX collateral, 88.218 USDC debt, pool tick -254,520 (WAVAX about 8.87 USDC). The rows below are the original results; rows changed by decision 2 are marked and replaced in 3.1b.

| scenario | result |
| --- | --- |
| create, presets 1 / 2 / 3 | bands [-254,420, -254,220], [-254,220, -254,020], [-254,030, -253,830]; all 20.1005 WAVAX committed; NFT held by the custodian; health unchanged (20,152 bps before and after); nothing left in the account |
| create from an off-spacing tick (-254,513) | near edge snapped away: -254,410 (not -254,420, which would be 93 ticks away) |
| create, ladder | 3 rungs, 70.00 / 20.00 / 10.00 % of the committed collateral (last rung takes the remainder), summing exactly; rungs 1 and 2 touch, 2 and 3 overlap by one spacing |
| lifecycle, each preset | not reached: finalise refuses (`BandNotFullyConverted`); market through the band: `finalize` by a stranger: debt repaid to 0, position CLOSED, custodian holds nothing, **owner equity 93.24 / 96.91 / 100.46 USDC from 90 margin** (presets 1 / 2 / 3) |
| ladder staged | rung 1 (70 %) crossed: finalise **repays the debt first**, position stays ACTIVE, debt-free, nothing paid out, order ACTIVE (rungs 2, 3 active); rung 2, then rung 3: the last finalisation closes the position, **equity 94.70 USDC** |
| ladder in one move | one `finalize` takes all three rungs, position CLOSED |
| partial fill, then reversal | mid-band: 10.03 WAVAX + 90.50 USDC at the oracle; finalise refused; price back: WAVAX back; owner cancel restores the collateral |
| price returns inside the range after crossing | not final; refused; converts again when the market returns |
| half the collateral committed | band's USDC repays the debt; order SETTLED; position closed (the proceeds covered the debt) |
| owner cancel | all collateral back, debt untouched, NFTs burned, idempotent, a stranger refused, a new order is possible |
| cancel after a partial fill | the partial fill's USDC repays debt first, WAVAX back to collateral |
| fee split (REMOVED, decision 1) | was: stubbed fees, 20 % and 10 % of 10 USDC to protocol and reserve. Now `test_11`: all stubbed fees go to the owner. Live pool: **no swap fees at all** (`feeProtocol` 100 %) |
| rules | not owner, disabled preset, too much collateral, second order, open TAKE_PROFIT in the registry (code 5; a STOP_LOSS does not block), custodian not wired, wrong pool token order, preset validation, fee-split validation |
| price conditions | stale oracle refuses create and finalise (`OracleUnavailable`), cancel still works; pool 3 % from the oracle refuses create, and refuses finalise until the oracle follows; the band is valued at the **oracle**, so pushing the pool through a band changes no health figure; a position already 36 % down (liquidatable) cannot place bands |
| floors and failures | a principal 2 % short of the liquidity maths: `SlippageFloor`, nothing moves; repay failing (stubbed): whole finalisation reverts, order, rung and NFT unchanged, then finalises when the repay works; finalise with nothing active refuses; dust (1 pWAVAX wei) mints in every rung and cancels |
| hooks | executor hooks custodian-only (`ExecutorError(61)`), risk-engine release executor-only, wiring one-shot, custodian change refused while bands are active |
| **liquidation with a 3-rung band** | after a 36 % oracle fall the position is liquidatable (bands count at the oracle); the funded operator's call **unwinds first** (all NFTs burned, order UNWOUND), then seizes; a healthy position's band survives a liquidator's attempt; a stranger cannot call `unwind` |
| **stop-loss through the adapter** | adapter v2 unwinds first, then the normal close: position CLOSED, debt 0, order UNWOUND; the old counterfactual (an owner close fails while the collateral sits in a band) is REVERSED by decision 2 |
| **orphan defect** (section 8) | SUPERSEDED by decision 2: the exit and the full close now unwind rungs 2 and 3 first and proceed (3.1b) |
| rewards | 3 days half-filled then cancelled: about 349 PHAR forwarded to the owner (logged, not asserted); xPHAR and a failing PHAR transfer recorded in `rewardClaimable`, a reverting claim leaves the record intact (stubbed balances); a reverting `getReward` does not block the removal |


(The gas line of the first run is replaced by the figures in 3.1b.)

### 3.1b Decision 2 and the ceremony, the new tests and their numbers (offline mirror, section 3.0)

| scenario | result |
|---|---|
| owner full close, 3 unfilled rungs (`test_53`) | same equity as the same close with no order (snapshot): 89,323,418 USDC units both; order UNWOUND, NFTs burned, custodian empty |
| owner full close, rung 1 half converted (`test_70`) | the unwind repays the debt from the rung's USDC first (band holdings at the oracle: 13.05 WAVAX and 63.35 USDC against a debt of 88.22), then the close sells the rest; equity 92.70 USDC against 92.90 for the same close with no order (within 1 %: the rung sold WAVAX at its band prices, a little below the market it now trades at) |
| partial close (50 %) with a ladder (`test_71`) | all three rungs unwound, half the position still open, order UNWOUND, a new order can be placed on the rest |
| stranger closes or exits someone else's position (`test_72`) | reverts at the ownership check, before any unwind; the bands are untouched; a stranger's `unwind` reverts `NotAuthorized` |
| debt-free exit with debt remaining and rungs in place (`test_73`) | unwind runs, debt is still not zero, the exit reverts as a whole (`ExecutorError`), **the bands are still in place** |
| ladder after rung 1, debt-free exit (`test_54`) and full close (`test_54b`) | rungs 2 and 3 unwound first, the exit proceeds, pWAVAX to the owner's wallet, the surplus USDC in his margin balance, nothing in the custodian |
| stop-loss through adapter v2, rung 1 half converted (`test_74`) | unwind, then the close with a minimum derived after the unwind: CLOSED, debt 0, equity above 80 USDC |
| the same with the stale minimum of the live adapter (v1 style, the pre-unwind debt as the minimum) (`test_75`) | the close REVERTS (logged: 0). This is why adapter v2 and the registry's `initializeV2` are in the ceremony |
| liquidation, rung 1 half converted, oracle -36 %, pool not following (`test_76` A) | the unwind runs (it reads no price), the rung's USDC repays most of the debt, the position is no longer liquidatable: `liquidateFunded` reverts as a whole ("RiskEngine: healthy") and the bands are back. The position was not insolvent; it was valued pessimistically at the oracle |
| liquidation, rung 1 about 10 % converted, oracle -45 % (`test_76` B) | still liquidatable after the unwind: liquidated; debt 88.22 to 37.79 USDC before the seizure (the rung's USDC repaid first), order UNWOUND, NFTs burned, custodian empty, the operator seized pWAVAX |
| pool pushed 5 %+ above the oracle through rungs 1 and 2, oracle not moved (`test_77`) | `finalize` refused by the 100 bp bound; after an oracle collapse the unwind returns the crossed rungs' USDC, which repays the debt in full: `LiquidationError(10)`, reverts as a whole, bands intact. The pool-oracle gap never lets the liquidator take collateral from a position the market has in fact paid out |
| pool pushed 6 % below the oracle, then an oracle collapse (`test_78`) | rungs are untouched WAVAX; liquidated; all of it back, no bound involved |
| `rangeReturn`, the custodian-only hooks, one-shot initializers | custodian-only (`ExecutorError(61)`); `test_13`, `test_14`: a stranger cannot complete an upgrade whose init call was left out; no initializer runs twice, not even by the Ledger |
| debt-free exit with BOTH Chainlink feeds stale and rungs 2 and 3 still in the pool (`test_80`) | works: the exit is the user's recovery path when the oracle is down, and the unwind in front of it reads no price; the custodian's `holdings` check of the exit finds no active band after the unwind and returns without reading the oracle |

Gas (forge, warm; the old suites at the pin and the mirror): `createRangeOrder` **0.95M** (1 rung) / **1.89M** (3); `finalize` **1.01M** (1 rung, closes) / **0.70M** (rung 1 of a ladder) / **0.81M** (last rung, closes) / **1.63M** (3 rungs at once); `unwind` **1.08M** (3 unfilled rungs) / **1.23M** (rung 1 half converted); `liquidateFunded` with 3 rungs **1.67M** (unfilled) / **1.81M** (about 10 % converted) / 1.34M (reverted as a whole, half converted); owner close with 3 unfilled rungs about 2.45M; owner close, rung 1 half converted **2.61M**; stop-loss close through adapter v2 with 3 rungs **2.53M** (unfilled) / **2.68M** (half converted); executor `exitDebtFreeToPTokens` with rungs 2 and 3 **1.28M**. Control: an owner close with no order costs 1,380,600 gas on the old stack and 1,394,297 on the upgraded one (the probe, +13,697).

**Against the gas limits the hosts use** (read from `order-keeper/config/host.json`, `order-keeper/src/keeper.ts`, `operator/src/executor.ts`; Avalanche's block gas limit read from chain: 80,000,000):

| host | limit | measured need | fits? |
|---|---|---|---|
| order keeper, stop-loss / take-profit | `maxGasLimit` 4,000,000 applied to estimate x 1.3 (so estimate up to 3.07M) | 2.53M to 2.68M with 3 rungs (x 1.3 = 3.29M to 3.48M); about 1.5M with none | yes. Its runway alert uses `gasPerExecution` 2,200,000 (measured 2,140,607 on 11 Nov), which understates a banded execution by about 20 %: raise it to 3,000,000 |
| operator, `liquidateFunded` | none fixed: `provider.estimateGas` x 1.3, no cap in the config | 1.34M to 1.81M with 3 rungs (x 1.3 = 1.7M to 2.4M) | yes; nothing to configure. There is no separate "liquidator gas budget" in the repository's configs; the contract itself has no gas bound |
| range keeper `finalize` | estimate x 1.3 (`gasMarginPct`) | 1.63M for 3 rungs at once (1.85M on the anvil run) | yes |


### 3.2 Keeper

* **47 unit tests and 2 WebSocket tests (49 in all), all pass** (`npm test`, 1 Dec; the first WebSocket test ran 3 times in a row on 30 Nov): the 28 of the first version (waits, simulate-then-send, pending marker persisted before the send, the three wait errors, refusal with cooldown, halt on a mined revert, halt keeping the marker on an unknown error, halt on a read-back mismatch, halt on a marker found at start-up, halted does nothing, fee cap, gas floor, send budget, removal recorded once, cursor, a failing read does not stop the others, no `unwind` in the ABI or the source, no import from `operator/`, state file atomic and mode 600, secret masking, config validation, log pacing and 429 back-off, wait-timer cleared) 16 for the wake-up (section 6.1) and, on 1 Dec, 3 for the explicit gas ceiling (`limits.maxGasLimit`), the prefund floor max(`minGasWei`, gas limit x max fee) and the alert prefix. The ABI was updated for the removed fee fields. Host script: `range-tp-keeper/deploy/test-host-script.sh` (18 checks with a stub `ssh`; section 6.2).
* **The anvil fork test (`npm run test:fork`) is STALE and was not re-run.** It replays a Foundry `dumpState` of the OLD custodian (with the fee fields) on an anvil fork of the pin through an RPC endpoint; both the dump and the endpoint are unavailable now. It passed 5 times on 9 Nov (one `finalize`, 1,854,827 gas, the debt 88.218 USDC to 0, the owner's 94.70 USDC of equity). Before it is used again: run `KeeperFixtureDump` and then `./run-fork-test.sh` with a working endpoint.


### 3.3 Mutation check (`contracts/range-tp/tools/mutation-check.py`)

18 mutants, one at a time (a source edit, a compile, the four fork suites and the mirror, the source restored byte-identical afterwards: checked by sha256 against the state before the run). Run 30 Nov 2026 offline (section 3.0), about 55 minutes. **18 killed, 0 survived, 0 inconclusive** (the tool counts a compile failure as inconclusive, never as a kill). The run happened before `test_80` and `test_05` were added.

| id | mutation | tests that failed |
|---|---|---|
| M1 | finalise without the pool-vs-oracle check | 2 |
| M2 | finalise without the slippage floor | 1 |
| M3 | finalise never settles the position | 10 |
| M4 | a partly filled rung is finalised (tick >= lower) | 5 |
| M5 | `unwind` open to anyone | 3 |
| M6 | `liquidateFunded` does not unwind | 5 |
| M7 | band snapped toward the market (floor instead of ceil) | 1 |
| M8 | last rung does not take the rounding remainder | 17 |
| M9 | no liquidatable check after the bands are placed | 1 |
| M10 | the risk engine's no-band-at-close assertion removed | 1 (`test_55`) |
| M11 | a second order on the same position accepted | 1 |
| M12 | readiness gate uses the lower tick | 3 |
| M13 | **decision 2: the executor's close does not unwind first** | 6 |
| M14 | **decision 2: the debt-free exit does not unwind first** | 1 |
| M15 | the custodian does not admit the executor as an unwind caller | 8 |
| M16 | `rangeReturn` reentrancy-guarded again (the unwind inside a locked close reverts) | 8 |
| M17 | adapter v2 does not unwind before it computes the minimum | 3 |
| M18 | registry `initializeV2` open to anyone | 1 |

**Re-run on 1 Dec 2026 (after decisions 6 to 9), with the only suite available to the assistant, `RangeUpgradeRehearsal6` on the cached live block (offline, a copy of the cache): 7 of the 7 mutants run were killed** (M6 `liquidateFunded` without the unwind, 2 failing tests; M13 executor close without the unwind, 2; M15 custodian does not admit the executor, 2; M16 `rangeReturn` guarded again, 2; M18 registry `initializeV2` open, 1; and two new ones: **M19 the stub accepts `createRangeOrder`, 1; M20 preset 1 enabled at launch, 1**). Sources restored byte-identical (sha256 compared). **M1 to M5, M7 to M12, M14, M17 were NOT re-run** on 1 Dec: their killing tests are in the old-pin suites, which could not be run (section 3.0); their 30 Nov result stands for the code of 30 Nov, and none of them touches what changed on 1 Dec. The user's command in section 3.0 also runs them: `MUT_CONTRACTS` unset, `python3 tools/mutation-check.py` with the endpoint set.

M1 to M9, M11 and M12 are the first run's mutants re-run on the changed code (their kill counts moved because there are more tests). The mutation check is evidence about these tests, not about the design.

## 4. The engine changes the feature needs (and why nothing can be done without them)

PR #7's custodian cannot work on its own: the collateral cannot leave the margin account without an executor hook, the position would be liquidatable the moment it left without a risk-engine valuation of the band, and a liquidation, stop-loss, close or exit would find no collateral without an unwind hook. The brief forbids touching `contracts/contracts`, so the hooks are **copies in `contracts/range-tp/src/engine/`** with patches in `contracts/range-tp/patches/` (regenerated 30 Nov into that folder, not into `contracts/tools/patches/`). Each is the diff against the committed original, which was verified to be what runs on chain: the runtime bytes of the five live contracts equal a build of the committed originals (metadata trailer excluded: the live ones carry the default 51-byte trailer, the local profile `bytecode_hash = none` a 10-byte one), read from chain at block 101,802,665.

| contract | change | runtime size (profile `debt_accounting`) |
|---|---|---|
| executor | `rangeRelease`, `rangeReturn(id, settle)` (custodian only; **no reentrancy guard**, see section 1), `initializeRange` (reinitializer 3, proxy admin only), `rangeCustodian` takes slot 25 from the gap (39 to 38); **decision 2: `_unwindRange(positionId)` at the start of `_close` and in `exitDebtFreeToPTokens`**; **`initializeOrderExecutor` removed**: it is a `reinitializer(2)` and the live proxy reads `_initialized` = 2, so it can never run again (dead code on the live proxy; removing it recovered the bytes) | **24,211 B, 365 B spare** (original 21,885). Steps: the earlier version 24,471 (105 spare); with the unwind and the guard removed 24,567 (9 spare); with `initializeOrderExecutor` removed 24,211 |
| risk engine | `_metrics` counts the bands at the oracle; `authorizeRangeRelease`; `initializeRangeCustodian`; queue / apply / cancel for later changes, apply refused while any band is active; 2 slots from the gap. `_requireNoRangeBands` in `beginDebtFreeClose` and a full `finishClose` stays as a never-firing assertion (section 1) | 17,979 B (6,597 spare; original 15,504) |
| liquidator | `unwind` before seizure in `liquidate` AND `liquidateFunded` (Avalanche's route); `initializeRangeCustodian`; 1 slot from the gap | 18,739 B (5,837 spare; original 18,121) |
| close adapter v2 | immutable `rangeCustodian`; `closeFor` unwinds an active order BEFORE it computes the minimum output | 5,089 B (original 4,848) |
| **order registry (new in this list)** | `initializeV2(adapter)`, reinitializer 2, proxy admin only: the live registry has no adapter setter and adapter v1's immutables cannot change; storage untouched | 6,957 B (original 6,604) |
| custodian (new contract) | the product; fee split removed; presets 1 to 3 stored disabled; `unwind` admits the executor | **21,775 B, 2,801 B spare** (22,649 before presets 1 to 3 were stored disabled; 24,236 with the fee split) |
| custodian stub (new contract) | inherits the custodian; `createRangeOrder`, `setPreset`, `setUnwinders` revert | **16,469 B, 8,107 B spare** |

**Storage layout comparison (`tools/layout-compare.py`, run offline 1 Dec; full table with every slot, offset and type in `/Users/joshua/Peridot/.scratch/range-tp-run6/layout-compare-offline.txt`; `rehearsal6.sh` prints it in the user's log and summary and FAILS with exit 44 on a changed slot; its `--live` mode also proves old source = live code with `cast code`, which the offline run could not do).** Result, per proxy:

| proxy | existing variables | new variables (inside the old gap) | gap | verdict |
|---|---|---|---|---|
| executor | 11 `same` (slots 0 to 9 and 24 `orderExecutor`) | slot 25 `rangeCustodian` | 25 + 39 to 26 + 38, end 64 both: GAP SHIFTED | pass |
| risk engine | 8 `same` (slots 0 to 7) | slot 8 `rangeCustodian`, slot 9 `pendingRangeCustodian`, slot 9 offset 20 `pendingRangeCustodianEta` | 8 + 40 to 10 + 38, end 48 both: GAP SHIFTED | pass |
| liquidator | 8 `same` (slots 0 to 7) | slot 22 `rangeCustodian` | 22 + 40 to 23 + 39, end 62 both: GAP SHIFTED | pass |
| order registry | 7 `same` (slots 0 to 5; admin and paused share slot 1) | none | 6 + 44 both, end 50: same | pass |
| custodian against its stub | 19 `same` (slots 0 to 18) | none | 19 + 28 both, end 47: same | pass |

`CHANGED` or `REMOVED` rows: none anywhere. The self-test (`tools/layout-compare-selftest.py`) proves the tool exits non-zero for a moved slot, a changed type, a removed variable, a new variable outside the gap and a moved gap end.

**Storage layout diff, old against new, per live proxy (the first version of this comparison, 30 Nov)** (compiled with `--extra-output storageLayout`, old = the committed originals, new = the copies; output saved in `/Users/joshua/Peridot/.scratch/range-tp-run6/storage-layout-diff.txt`): no variable moved or changed type. The only entries that differ are the `__gap` array (its start slot moves up and its length shrinks by the same amount, so its end slot is unchanged) and the new variables inside it: executor slot 25 `rangeCustodian` (gap 25+39 to 26+38, end 64); risk engine slot 8 `rangeCustodian`, slot 9 `pendingRangeCustodian` (20 bytes) with `pendingRangeCustodianEta` (offset 20) (gap 8+40 to 10+38, end 48); liquidator slot 22 `rangeCustodian` (gap 22+40 to 23+39, end 62); registry: identical. On the live proxies those slots must be zero before the upgrade (asserted by `RangeUpgradeRehearsal6.test_00` on the live state, not run; on the mirror they read zero).

**The real-flow slot diff** (`test_11`, on the mirror): after the five ceremony transactions, of the first 96 slots of each proxy exactly these changed: executor slot 24 (`orderExecutor`, adapter v1 to adapter v2, deliberate) and slot 25 (`rangeCustodian`); risk engine slot 8; liquidator slot 22; registry slot 0 (`adapter`, deliberate). Nothing else, and every pre-upgrade position and order record was byte-identical afterwards (`_readBacks`).

Things the engine change implies that are not in these files: PR #7's registry V2 behaviour (a take-profit order refused while a range order is active) is still NOT ported; the custodian refuses a range order while the registry holds an open TAKE_PROFIT (code 5, tested) but a take-profit created after a range order is not refused (it would unwind the range order and close, a safe outcome, but confusing: P8).


## 5. What is different from PR #7 (every difference, with the cause)

Caused by Pharaoh vs Ramses (or Avalanche vs Robinhood):

| # | PR #7 (Ramses, NVDA/USDG, Robinhood) | this port (Pharaoh, WAVAX/USDC, Avalanche) |
| --- | --- | --- |
| P1 | the stock can be token0 or token1; both branches (NVDA is token1, SPY token0) | **WAVAX must be token0**; `initialize` refuses any other pool. One branch, fewer untested paths. Band is always above the tick, holds only token0 |
| P2 | LPs earn swap fees; the 70/20/10 fee split pays protocol and reserve (157 / 78 USDG raw in PR #7's run) | **the live WAVAX/USDC pool has `feeProtocol` = 1,000,000 (100 %) at the pin: LPs earn no swap fees.** Measured: a fully crossed rung returned exactly the principal (`quoteFees` 0). **The fee split was removed** (decision 1): everything a band collects goes to the owner |
| P3 | gauge rewards are RAM, forwarded whole to the owner at finalisation | rewards are **PHAR and xPHAR**. PHAR transfers; **xPHAR is transfer-restricted** (a transfer to an ordinary address reverts: checked on the fork). The reward step never reverts the removal: PHAR goes to the owner, any share that cannot be sent is recorded in `rewardClaimable[owner][token]` and the owner can claim it with `claimRewards`; a reverting `getReward` is swallowed (tested). The `exitXPhar` helper I wrote was removed to stay under the size limit; the owner exits xPHAR from his own wallet |
| P4 | removal minimums are 0 and the pool-vs-oracle check is the only guard | **finalisation applies a slippage floor at the pair's own `maxSlippageBps` (100)**, two anchors, the larger wins: (a) the USDC principal must be at least the liquidity maths of a fully converted rung times (1 - 100 bp); (b) at least the committed WAVAX times the **oracle price at creation** times (1 - 100 bp). The risk path (`unwind`) still has no floor and reads no price |
| P5 | the liquidator hook is in `liquidate` | also in `liquidateFunded` (Avalanche's primary liquidation route). Tested with a 3-rung band: the liquidator unwinds first, the operator seizes the collateral, the NFTs are burned |
| P6 | fee-share transfers and the reserve `deposit` | removed with the fee split: no third-party transfer exists in the finalisation, so none can block a risk path |
| P7 | the position's price source is Robinhood's NVDA feed; USDG 6 decimals | the margin oracle's WAVAX and USDC prices, both USD at 18 decimals (`GuardedAvalanchePriceOracle.getPrice`), decimals corrected in `_oracleSqrtPriceX96` (18 vs 6). Checked on the fork: pool and oracle agree to rounding after `_syncOracleToPool` |
| P8 | `MarginOrderRegistryV2` (a take-profit order is refused while a range order is active) | **not ported** (it is a change to `contracts/contracts`). The custodian refuses a range order while the registry holds an open TAKE_PROFIT (tested, code 5), but a take-profit created AFTER a range order is not refused. Both would then try to take profit: the registry's order cannot execute (the adapter unwinds the range order first, which is a safe outcome), but the product is confusing. Needs the registry change |
| P9 | the pair's `oracleDeviationBps` for NVDA | for the Avalanche pair it is **100 bp**: a pool more than 1 % from the oracle refuses creation and finalisation. A fast pump that outruns the Chainlink update makes the keeper wait (`PoolOracleDeviation` is a wait) |

Caused by the brief, not by Pharaoh:

| # | PR #7 | this port |
| --- | --- | --- |
| B1 | one band per order | up to three rungs per order; `finalize` handles every fully crossed rung; the position closes only when no rung is active. PR #7's "half the collateral committed" semantics (the band repays what it can, the position stays open) generalises to this |
| B2 | one NFT per order, one status | per-rung status (`ACTIVE`, `SETTLED`, `UNWOUND`); order status ends SETTLED (last rung finalised) or UNWOUND (cancel / liquidator / adapter) |
| B3 | keeper reads the journal's custodian and executor | the keeper enumerates positions through `executor.nextPositionId` and the custodian's `finalizable(id)` view: no event logs needed (see section 6) |
| B4 | admin changes presets with one level | `setPreset(id, enabled, levels, distance[3], width[3], weight[3])` |
| B5 | a single band always settles with `settle = true`, so the position is closed by the custodian itself | with a ladder the position can be debt-free and ACTIVE while rungs remain; the **orphan defect** (section 8) is resolved by decision 2: any close or exit unwinds the remaining rungs first |

Kept as PR #7 had it, **no new trust assumption**: a custodian behind a transparent proxy whose admin is the timelock (presets, unwinders); `finalize` permissionless and paying the caller nothing; the engine hooks, each custodian-only or admin-only and one-shot; the oracle valuation of the bands.


## 6. The finalisation keeper (`range-tp-keeper/`)

A gas-only wallet with **no role**. It cannot cancel or remove a band: the ABI it carries has no `unwind` (a test asserts that, and that no source file encodes one). Semantics carried over from PR #7's range phase, per rung:

* per position with an ACTIVE order it reads `finalizable(id)` = (active rungs, rungs the pool has fully crossed). Nothing crossed: **wait** (not reached, partly filled, or reversed), no simulation;
* some rung crossed: **simulate `finalize`**; send only if the simulation passes. `BandNotFullyConverted`, `OracleUnavailable` and `PoolOracleDeviation` are **waits** (no alert, no cooldown). Anything else (e.g. `SlippageFloor`) is not sent, warned, and put on a 300 s cooldown;
* gas-price cap (`maxFeeGwei`), AVAX floor, per-step send budget (`maxSendsPerStep`);
* a band that disappears without the keeper (owner cancel, liquidation, stop-loss: `UNWOUND`; or finalised by another caller: `SETTLED`) is **recorded once**, never acted on.

Disciplines copied from `operator/src` (no runtime import from `operator/`; a test enforces it): `mask.ts` (the RPC URL and the keystore password never leave the process), `logpace.ts` (paced `eth_getLogs`, 60 s doubling to 900 s back-off after a 429; used only by the optional `EthersPort.createdSince` discovery, the default discovery uses no logs), `signer.ts` (keystore signer, password from an environment variable), `txkit.ts` (fee cap, send-and-wait, `TxReverted`; one change: the 180 s wait timer is cleared when the wait ends, otherwise it kept the process alive for three minutes after a send). **Halt and pending marker**: the state file is written atomically **before** a send (`pending`), cleared when the send ends; a `pending` found at start-up is an interrupted send and **halts**; a mined revert after a passing simulation, a read-back mismatch (the rungs that were ready are not SETTLED, no `RangeOrderSettled` event) or an unknown error **halt**; a halted keeper does nothing until a human clears `halted` in the state file. Commands: `check` (read-only), `once`, `run`. Config: `config/keeper.example.json` (public values; the endpoint and the password are environment variable NAMES).

The keeper is not provisioned anywhere. It would go on a host with its own gas-only wallet; no Droplet exists for it yet.


### 6.1 Can the keeper react to pool events or a tick per block instead of only its 20 s loop? (decision 4)

**Answer from the code: yes, and it is built.** Before, `main.ts` slept `pollSeconds` (20) after each step: the worst-case time between "the pool crossed the rung" and "the keeper looked" was 20 s, plus the simulate, the send and the mining. The custodian already exposes the exact cheap check a per-block tick read needs: `finalizable(id)` returns (active rungs, rungs the pool tick has fully crossed) from the pool's `slot0`. What was missing was only the trigger.

What is implemented (`range-tp-keeper/src/wake.ts`, `config.wake`, `main.ts`; 16 new tests including one against a real local anvil over WebSocket):

* **Two cheap feeds.** `mode: "block"` (the default): `eth_blockNumber` every `blockPollMs` (2,000 ms, 500 to 60,000); a higher number is one wake-up; works over plain HTTP. `mode: "ws"`: a WebSocket (`wsRpcEnv` names the environment variable; a URL in the config file is refused) subscribed to new heads AND to any log of the pool (the pool address is read from the custodian); when the socket drops the block poll takes over until it is back (reconnect every 60 s). `mode: "timer"` is the old behaviour. Any log of the pool is used, not only `Swap`, so no event signature is assumed (the extra wake-ups from mints, burns and collects, including the keeper's own, are harmless).
* **The 20 s loop stays as the backstop** and runs the FULL step (discovery of new orders, bookkeeping) whatever the feeds do; if a feed dies or an event is missed, the keeper is exactly as slow as before, never slower. A wake-up runs only a cheap WATCH step: it reads the positions already seen with an active order (`state.watching`) and nothing else (no `nextPositionId`, no sweep).
* **Safety.** Steps are single-flight (the pending marker depends on it): the loop awaits a step before it asks for the next wake-up, wake-ups arriving during a step are coalesced into one, two steps are never closer than `minGapMs` (1,500), and nothing is polled or acted on while nothing is watched (so an idle keeper makes no extra RPC calls). A failing feed read is swallowed, never a halt. Halt, pending marker, fee cap and the other disciplines are unchanged and tested with the new loop.
* **RPC budget (state it before choosing a mode).** While at least one order is watched, `block` mode costs one `eth_blockNumber` per 2 s (about 43,000 a day) plus one `finalizable` call per watched position per step, at most one step per 1.5 s; `ws` mode costs one subscription and one `finalizable` per watched position per pool event (a handful per minute on a busy pool, more in a move). Over plain HTTP, ethers' own block and log events are polling too, so `ws` is the economical mode for a long-lived order book; `block` is the zero-setup one. A free-tier endpoint that rate-limits (it will, at this volume) turns the feed errors into silence, and the backstop carries on.

**What this does NOT change, honestly.**

* **The spike case.** If the price crosses a band and falls back before `finalize` is MINED, the band converts back (the WAVAX returns, no loss, the take-profit did not happen: `test_07`). A faster wake-up shortens the window (from up to 20 s plus the mining time to about 2 to 4 s in `block` mode and under a second in `ws` mode, before the simulate and the mining; these are design figures, not measured on a network) but cannot close it: an Avalanche block is one to two seconds and the keeper's own transaction needs at least one.
* **The pool-versus-oracle bound.** `finalize` refuses while the pool is more than the pair's `oracleDeviationBps` (100 bp) from the oracle (`PoolOracleDeviation` is a wait). A fast move that outruns the Chainlink update makes the keeper wait however fast it wakes. How often this binds in a real move is unknown (the feeds are mocked in every test).
* **MEV and ordering.** Nothing here orders the keeper's transaction ahead of anyone else's.


### 6.2 The host: the order keeper's Droplet, its own wallet (decision 9, 1 Dec 2026)

* **Files.** `range-tp-keeper/deploy/range-keeper-host.sh` (modelled on `order-keeper/deploy/orderkeeper-host.sh`: `bootstrap <ip>` builds the image on the Droplet, mounts the volume, generates the keystore ON the Droplet if absent with the password only in `/etc/pilot/rangekeeper.env` (root 600), prints ONLY the address and the funding command template; `stage <ip> <host.json> <custodian>` writes the config with the custodian filled in, puts the endpoint into the env file through a pipe, installs the unit WITHOUT enabling or starting it; `plan` prints what would run), `deploy/pilot-range-keeper.service.example` (the unit `pilot-range-keeper`, its own volume `/mnt/pilot_rangekeeper_data`, env file `/etc/pilot/rangekeeper.env`), `Dockerfile`, `tsconfig.build.json` (`npm run build:prod`), `config/host.json` (the custodian address is the ONLY placeholder; the zero address is refused).
* **Config values.** `alerts.prefix` `[Avalanche]` (new key; the console sink writes it before every line), explicit gas ceiling `limits.maxGasLimit` 4,000,000 on estimate x 1.3 (new: above it nothing is sent, a warning is raised, the position cools down), fee cap 60 gwei, 20 s backstop, wake-up `block` (2 s poll, 1.5 s gap; `ws` through `AVALANCHE_MAINNET_WS_URL`), the finalisation sends at most 3 per step.
* **Prefund floor (new in the keeper).** Before every send the keeper requires a balance of at least max(`minGasWei` 0.04 AVAX, gas limit x the max fee it will pay): a node refuses a transaction whose gas limit times max fee the account cannot cover. With a 2.4 million gas limit at the 60 gwei cap that is 0.144 AVAX. Below it: nothing is sent, a crit alert.
* **Tested** with a stub `ssh` (no Droplet, no network): `bash -n` under bash 3.2.57, plan mode makes no `ssh` call, the zero-address or malformed custodian is refused, the endpoint never appears in an `ssh` argument or in the script's output and travels on stdin, the pushed config has the custodian and no placeholder, nothing is enabled or started (18 checks, `deploy/test-host-script.sh`). **Never run against the Droplet;** the data volume `pilot-rangekeeper-data` must be created and attached first.
* **Funding: 1.6 AVAX.** Gas per send at most 1.85 million (3 rungs in one transaction; highest measured), 30 sends in 30 days (about 10 orders of the USD 200 cap, up to 3 stage-sends each), fee 25 gwei (three times the 7.5 gwei base fee at block 101,908,648): 30 x 1.85M x 25 gwei = 1.39 AVAX; plus the 0.144 AVAX prefund floor that must stay in the wallet; 1.53, rounded up to 1.6. At 7.5 gwei the same use costs 0.42 AVAX. Template: `cast send <ADDRESS> --value 1.6ether --ledger --from 0x064eFE76812F5f18Bd1aA9708739Fb33C810B2dD`.

## 7. What the fork tests prove, and what they do not

**What they prove**

* The **real Pharaoh position manager** takes single-sided WAVAX mints above the tick at spacing 10, and burns, collects and removes them; band geometry, tick alignment and the 70/20/10 split of the collateral are exactly as stated. The first `createRangeOrder` of every old-suite test runs against the real pool and a mocked feed equal to the real Chainlink round at the pin, and passes the 100 bp deviation check: that validates the 18-vs-6 decimal scaling of `_oracleSqrtPriceX96`.
* **Real swaps** through the real router move the real pool through the bands, and a fully crossed band returns exactly its liquidity-maths USDC.
* The **real margin script's stack** (the same sources as the live stack, byte-compared) with the hook upgrades: a 2x long can commit its collateral, be finalised (debt repaid first, in full), and closed with the equity to the owner; cancelled; closed, exited, stopped out and liquidated with a band active; and the **whole upgrade as the ceremony does it** (five Ledger transactions through the ProxyAdmins in order, dormant states, the T3 to T4 window, one-shot initializers, rollback) on a stack that starts un-upgraded, with a position and orders that exist BEFORE the upgrade and keep working after it.
* Every failure mode in sections 3.1 and 3.1b behaves as stated, including that a failing step reverts the whole transaction and leaves the order ACTIVE.
* The keeper's decision logic and wake-up loop, with fakes and a fake clock; the WebSocket feed against a real local node.

**What they do NOT prove**

* **Rehearsal 6 on the live state has not run.** The scenarios exist and compile against the live addresses, but the only endpoint available returned HTTP 429. Everything above that touches "the live stack" was proven on a fresh stack deployed by the same script from the same sources, not on the live contracts' own storage. The residual differences: addresses, the market of 9 Nov, and any state the live contracts accumulated since 11 Nov (read from chain: two closed positions and four finished orders; their records are compared byte for byte in the live scenarios).
* **The oracle is mocked in every old-suite test.** Real feed lag, heartbeat and deviation thresholds against a fast move are not tested, so how often `PoolOracleDeviation` would make the keeper wait in a real pump is unknown.
* **No LP swap fees exist on the live pool.** xPHAR and the failed-transfer ledger are proven only with stubbed balances; no real xPHAR emission was observed. The 349 PHAR figure of 9 Nov is one probe on one day's emissions.
* **Depth and market behaviour:** the tests cross a band with a 20M USDC swap; pool depth changed by 60 to 70 % between two heads two days apart. Nothing shows that a real market will trade through a band, or that a keeper catches a short spike before it reverses.
* Only the **funded** liquidation route is tested (the `liquidate` flash route has the same hook, untested). Gauge anti-sybil forfeits, MEV around `finalize`, gas-price spikes, reorgs, large positions (the pilot cap is USD 200), concurrency: not tested; no fuzzing.
* The offline runs of 30 Nov used the RPC cache and a mock that answered some lookups for accounts created during a test as empty (section 3.0).
* **The anvil keeper test is stale** (3.2); the keeper has not run against mainnet, with a keystore signer, with the log discovery live, or over time.


## 8. Risks

* **Keeper latency is a product risk, not only a technical one.** A rung is converted only while the price is above it. If the market crosses the band and falls back before the keeper finalises, the WAVAX comes back (tested: `test_07`): no loss, but the take-profit did not happen. A range order is not a market sell. Section 6.1 shortens the window; it does not remove it. The pool-vs-oracle bound (100 bp) can also make the keeper wait through a fast move.
* **Every close, liquidation and health read now depends on the custodian.** The executor's unwind probe, the liquidator's unwind and the risk engine's `holdings` call the custodian for EVERY position, banded or not. A custodian that reverts would freeze margin until the Ledger upgrades the custodian proxy (immediate, no delay; ceremony DRAFT section 8.4). This is inherent to PR #7's design; decision 2 adds two more call sites. The executor's reentrancy guard on `rangeReturn` is removed because of it (section 1); the function stays custodian-only.
* **Unwinding uses the pool's price, not the oracle's.** A rung the pool has partly crossed returns a mix of WAVAX and USDC at the pool's tick; `unwind` has no floor and no deviation bound (a risk path must never be blockable). Pushing the pool up through a band converts the owner's WAVAX at band prices above the market (no loss against the oracle); pushing it down leaves WAVAX. Tested both ways (`test_77`, `test_78`). The 100 bp bound protects `finalize`, which takes profit, not `unwind`.
* **A liquidator's call can revert after it has unwound** when the unwind repays the debt or makes the position healthy (`LiquidationError(10)`, "RiskEngine: healthy"): the whole call reverts and the bands are back (tested). The operator logs a failed simulation and cools down; no action is needed. A position that really is insolvent after the unwind is liquidated as before.
* **Thin liquidity above the price helps the band and the rewards:** the band is the only liquidity in its range, so it takes the whole in-range share of the gauge emission (about 349 PHAR forwarded to the owner for a 90 USDC position left half-filled for 3 days at the pin; logged, not asserted). The same fact means that anyone can push the pool through the band with little capital; the oracle bound is what stops a pushed pool from finalising.
* **Gauge anti-sybil:** a removal within 111 s of the last liquidity change forfeits that window's rewards; cancelling right after creating loses the first minutes' PHAR. Not a principal risk.
* **Position cap USD 200 (pilot).** A rung with weight 10 % of a USD 180 position is about USD 18 of WAVAX. Dust works (even 1 pWAVAX wei mints liquidity in all three rungs) and there is no minimum.
* **Executor size:** 365 bytes spare after the unwind-first change and the removal of the dead `initializeOrderExecutor` (it was 105 before). Any further executor change must move code out.
* **Risk-engine cost:** `holdings` is an external call in every health read; it reverts when the oracle has no price while an order is active, as the risk engine's own valuation does. A stale feed therefore also blocks the liquidator from valuing a banded account (as for any margin account).
* **The T3 to T4 window of the ceremony:** order executions revert (the order stays open) for about the time of one Ledger confirmation. Nothing can be lost; a stop-loss that triggers inside the window executes after it.
* **Resolved by decision 2: the ladder's orphan defect.** After rung 1 of a ladder repays the debt the position is ACTIVE and debt-free while rungs 2 and 3 still hold its WAVAX. In the first version a risk-engine guard refused the owner's exit and close while rungs remained and the owner had to cancel first. Now every close and exit unwinds first; the guard remains as the assertion of section 1.
* **Fee recipients, reserve deposits and the fee split no longer exist** (decision 1).
* **The stub is a fence, not a repair** (section 1, decision 7): it stops new orders and admin reach; a bug in `unwind` or `finalize` stays. And it makes no promise about the custodian's availability: if the custodian proxy itself reverted for a reason outside its code (a broken position manager), the stub reverts too.
* **Custodian size now 21,775 B**; stub 16,469 B; executor unchanged 24,211 B (365 spare).
* **Oracle mocked in every old-suite test.** See section 7.


## 9. The questions of the first version, as answered (30 Nov and 1 Dec 2026) and what is still open

1. **70/20/10:** the ladder (preset 4). The fee split is removed. Answered.
2. **Engine changes in the production ceremony:** yes, as its own ceremony after the tester window, prepared not signed. The list grew by one contract: the order registry (it has no adapter setter), section 4. Answered.
3. **Surplus after rung 1:** unchanged: it stays as margin collateral until the last rung, or until the owner closes (which now unwinds the rest first). Not revisited by the user; the executor now has 365 bytes spare, still not enough for a pay-out entry point. Open only if the user wants rung 1's equity paid out at once.
4. **Presets:** unchanged (100 / 300 / 490 ticks; rungs 2 and 3 overlap by one spacing; an admin parameter, one line to change). Open.
5. **Fee split on Pharaoh:** moot; removed. The owner keeps PHAR (xPHAR claimable). Whether a share of the PHAR should go to protocol or reserve is not decided and is not built (a code change).
6. **Recipients:** moot with the fee split gone.
7. **Keeper host and wallet**, fee cap (60 gwei default), poll interval (20 s backstop, wake-up mode `block` or `ws`): still open; nothing is provisioned. Without the keeper nothing is finalised.
8. **Registry V2** (a take-profit order refused while a range order is active): not ported; the registry upgrade of the ceremony only carries `initializeV2` (the adapter re-point). Open.
9. **xPHAR:** unchanged: the owner exits it from his own wallet. Open.
10. **The four questions of 30 Nov, answered by the user on 1 Dec 2026 (final):** (a) **preset 4 only at launch: yes** (decision 6); (b) **a stub custodian: yes** (decision 7); (c) **the range keeper runs on the order keeper's Droplet with its own new hot wallet** (decision 9, section 6.2), and the order keeper's `gasPerExecution` becomes **3,500,000**; (d) **the T3 to T4 window (order executions revert) is acceptable outside the tester window, with the zero-open-positions-and-orders gate right before T3** (decision 8).

Still open: rung 1's equity paid out at once (item 3), registry V2 (item 8), the percentage of PHAR (item 5), the date, the final commit and a pinned rehearsal 6 run (ceremony DRAFT section 3).


## 10. Rehearsal 6: the real upgrade on a fork of current mainnet

**Status: RUN ON LIVE STATE by the user on 1 Dec 2026: 17 of 17 passed.** Fork block **101,908,648** (timestamp 1,796,136,980; head minus 3), logs `/Users/joshua/Peridot/.scratch/range-tp-run6/run6-20261201T145624Z.log` and `.summary.txt` (an earlier log of the same day, `run6-20261201T080005Z`, is also there). One number from it: `createRangeOrder` with 3 rungs on the live stack used **1,861,354 gas** (offline mirror: 1,841,197 at the old pin; the live stack at the same block, re-run offline: 1,859,519). The upgrade, the pre-upgrade position and orders, the new range-order flows, the storage-slot diff, the read-backs and the rollback passed on the live contracts' own storage at that block.

History: on 30 Nov the assistant, without a keyed endpoint, tried one latest-block fork through the public endpoint at block 101,804,375: `test_00` failed with `HTTP error 429 ... error code: 1015` (Cloudflare), forking was stopped, and the offline mirror below was built instead (log `run6-20261130T123536Z.log`).

**After that run, 3 tests and a stage-0 change were added (the suite is now 20):** `test_15` (only the ladder is offered), `test_16` (the gate), `test_42` (the stub rollback), and `test_05` now also deploys and verifies the stub. They passed **offline from that same block's cached state** (a copy of the cache, a local mock RPC: 20 of 20); the user's next run of the command below is the live confirmation, and it now also prints and enforces the storage-layout table.

**The one-line command for the user, in his own terminal** (where the variable is set; one fork job at a time):

```
cd /Users/joshua/Peridot/peridot-contracts-2-5/contracts/range-tp && ./rehearsal6.sh; echo "exit=$?"
```

It picks the block itself (head minus 3), records it in the log, takes `/tmp/pilot-fork.lock`, redacts every URL and provider host before anything reaches the log, writes `/Users/joshua/Peridot/.scratch/range-tp-run6/run6-<UTC>.log` and `.summary.txt`, and exits 42 on a rate limit. To choose a block: `REHEARSAL6_BLOCK=<n> ./rehearsal6.sh`. To run one test: `REHEARSAL6_MATCH=test_20 ./rehearsal6.sh`. Expected: 20 tests, 0 failed (preceded by the storage-layout table; exit 44 and `STORAGE LAYOUT CHECK FAILED` if an existing slot changed). The first run on a new block fills Foundry's RPC cache and makes many requests; use an endpoint that allows it.

**What it executes** (`RangeUpgradeScenarios.sol` through `RangeUpgradeRehearsal6.t.sol`): on the LIVE stack (addresses of `avalanche-pilot-addresses.json`, checked against the chain in `test_00`: `riskEngine.oracle()` = `quoter.oracle()` = `adapter.oracle()` = `0x7BAB...`, the controller's `oracle()` = the wrapper `0x9395...`, the four implementations, the ProxyAdmin owners, `_initialized` 2 / 1 / 1 / 1, the new slots zero), the Ledger and a throwaway deployer impersonated (fork only):

| test | what |
|---|---|
| `test_05` | stage 0 as the SCRIPT does it: `DeployRangeStage1.run()` against the live chain, then `verify()` (bytecode, wiring, presets, nothing live moved). This is the only place the script is executed; it has never been run |
| `test_00`, `test_00b` | live state before: wiring, implementations, ProxyAdmin owners, `_initialized`, the new slots are zero, `nextPositionId`, `nextOrderId`, pUSDC cash and borrows, pool tick against oracle tick |
| `test_10` | the ceremony in order T1 to T5 with the dormant checks between (the custodian refuses an order until T5) and the read-backs |
| `test_11` | slot by slot: exactly the expected slots changed in each proxy |
| `test_12` | the T3 to T4 window: an order execution reverts and stays OPEN; an owner close works; after T4 the order executes |
| `test_13`, `test_14` | initializers: a stranger cannot complete an upgrade that left out its init call; none runs twice |
| `test_20` | (i) a position opened BEFORE the upgrade with the real feeds, closed AFTER it: identical equity to the same close on the old stack at the same block |
| `test_21` | (ii) a stop-loss and a take-profit created BEFORE the upgrade (with triggers already crossed, executable at once with the real feed): executed AFTER it through the real registry and adapter v2; the sibling cancelled; same equity as on the old stack |
| `test_30` to `test_34` | (iii) a new position and preset 4 order after the upgrade: finalize (feeds mocked to the pool), unwind then close, owner close with the ladder in place, a stop-loss order with the ladder in place, a liquidation by the live funded operator op1 (feeds mocked) |
| `test_15` | only preset 4 is offered: presets 1 to 3 are stored disabled and refuse an order |
| `test_16` | the zero-open gate: counts open positions and open orders, reports stale orders, passes after the sweep |
| `test_40` to `test_42` | rollback of the four implementations with no active order; the preset brake; the stub rollback of the custodian proxy |
| `_readBacks` | (iv) the equalities the lead turns into the ceremony's read-back commands (commands file section D) |

**What was run instead (offline mirror, section 3.0):** the same scenario code (`RangeUpgradeMirrorFork`, 14 tests) on the old-pin fixture with an un-upgraded stack deployed by the real script: all 14 pass. They differ from the live run in the addresses, the 9 Nov market and the feeds (mocked from the start to the real value). They prove the sequence, the dormant states, the window, the slot diff, the one-shot initializers, that a position and orders created before the upgrade close and execute after it with identical equity, the new range-order flows on top of an upgraded stack, and the rollback.

**Fork block recorded for the one live attempt: 101,804,375 (429 at `test_00`). The mirror's block is 99,859,291.**


## 11. Contract size table (runtime bytes, EIP-170 limit 24,576; profile `debt_accounting`; measured 30 Nov and 1 Dec 2026)

| contract | original (committed, = live code) | new | spare | note |
|---|---|---|---|---|
| executor | 21,885 | **24,211** | 365 | was 24,471 / 105 before decision 2; 24,567 / 9 with the unwind before `initializeOrderExecutor` was removed |
| risk engine | 15,504 | 17,979 | 6,597 | |
| liquidator | 18,121 | 18,739 | 5,837 | |
| order registry | 6,604 | 6,957 | 17,619 | `initializeV2` |
| close adapter | 4,848 | 5,089 | 19,487 | adapter v2 |
| custodian | none | **21,775** | 2,801 | was 24,236 / 340 with the fee split; 22,649 / 1,927 before presets 1 to 3 were stored disabled |
| custodian stub | none | **16,469** | 8,107 | rollback target, not active |


## 12. Proposed frontend text (best-effort take-profit)

**Name:** Range take-profit (best effort)

**Short text:** Your WAVAX is placed in price bands above today's price. As the market trades up through a band, the WAVAX in it turns into USDC. A keeper then finalises the band: your loan is repaid first and you receive what is left. This is best effort, not a guaranteed sale.

**The ladder (the only setting offered at launch; presets 1 to 3, single bands, are disabled):** 70 % of the position is placed at about +1 % above today's price, 20 % at about +3 % and 10 % at about +5 %. Each band is about 2 % wide. A band that the market has only partly crossed holds a mix of WAVAX and USDC.

**What can happen, said plainly:**
- *The market crosses a band and stays above it.* The keeper finalises it within seconds to a minute. Your loan is repaid from the USDC first. When every band is finalised the position closes and the rest comes to you; while bands remain the position stays open and the part already sold is kept as collateral.
- *The market spikes through a band and falls back before the keeper has finalised it.* The band turns back into WAVAX. You lose nothing, but the take-profit did not happen. A band is not a market order, and a very short spike can be missed.
- *The pool price and the oracle price differ by more than 1 %.* The keeper waits until they agree; it never takes profit at a price the oracle does not confirm.
- *You close the position, a stop-loss or take-profit order executes, or the position is liquidated while bands are active.* The bands are taken back into the position first, then the position is closed. You do not need to cancel first. If a band was partly converted when this happens, the USDC it holds repays your loan first.
- *You cancel the range order.* Everything is returned to the position: WAVAX back to collateral, any USDC from a partly crossed band to your loan.

**While bands are active:** the collateral in the bands is still counted in your health factor, at the oracle price, so placing bands does not change your health. PHAR rewards earned by a band go to your wallet when it is removed; xPHAR is claimable in the app and must be exited from your own wallet. There is no fee split: whatever a band earns is yours.

**Not a promise:** "Take-profit levels are targets, not guarantees. Fast moves, thin liquidity, oracle delays or network congestion can prevent a band from being finalised."


