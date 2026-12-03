# PHAR distributor A: the LIVE ceremony list (prepared 3 Dec 2026, nothing run on the live chain)

Purpose: depositors of the Peridot Pharaoh DLMM USDC/USDt vault receive 90 % of the PHAR the vault earns ("Depositors get their 90%"), and suppliers of the bpPHAR-USDC market are paid by pToken balance, through an off-chain computed Merkle distributor ("distributor A"). This file is the ordered list the user executes. It builds on the existing procedure `avalanche-dlmm-vault-rewards-ceremony.md` and the design `avalanche-dlmm-vault-rewards-distribution.md` (both only exist in the worktree `/Users/joshua/Peridot/.wt-bp-rewards`, branch `feat/dlmm-rewards-boosted`, tip `0ac79d95504c112403c8ae3141fc3892cbd71e4a`; they are not in this branch or in main). Where this file differs from them, this file is newer and says why.

Style as the other ceremony documents: every step names its signer. LEDGER = the Ledger `0x064eFE76812F5f18Bd1aA9708739Fb33C810B2dD`; SAFE = the vault owner Safe `0x80f4207e0810EA2C39B6C8387E5ffC6FF34dfB12` (1-of-1, signed by the Ledger, read today: one owner = the Ledger, threshold 1, nonce 22); DEPLOYER = a throwaway keystore that only pays gas; ANYONE = read-only, no key. Every terminal: `export ETH_RPC_URL="$AVALANCHE_MAINNET_RPC_URL"` (never type the URL into a command). Where a command shows `SIMULATION ... true`, read the decoded call and the Safe nonce; if the simulation fails or the decoded call is not what is written here, STOP.

Public values: `VAULT=0x278B1b625C74B1926C5F989ddE601f3C5Ba27f7D`, `PHAR=0x13A466998Ce03Db73aBc2d4DF3bBD845Ed1f28E7` (18 decimals), `MARKET=0x696Cd6f727cD3D35DB22044b12cD2ffB41c6a667` (the bpPHAR-USDC pToken, deployed in block 101,150,337), `REWARDER=0x32E68C4b8Edc6d1F16E99EbA826B292FDC18daDC`, vault deployment block `100483671`, openBand block `100488395` (tx `0x58e31159ad11de27e80ed6871f00e53923077c1c18a5e31b07722ae25e8634ab`, 16 Nov 2026 15:33:15 UTC), rebalancer (keeper wallet) `0xCf8387DE198413347BA4EEB2E7d3Bcc1fE3705d2`.

## 0. Where things stand (read before anything)

Decided (operator, 16 and 18 Nov 2026, and the user's rule of 3 Dec): design A (a separate distributor contract plus an off-chain root generator, the vault untouched); 90 % to depositors by default as a per-epoch generator argument (not an on-chain constant); the dead seed's slice returns to the Safe; epoch folders are committed to the repo and kept at least 180 days; the second recompute is done by a fresh agent from the published inputs; harvest daily, publish weekly; the first epoch starts at block 100488395; suppliers of the bpPHAR-USDC market are paid by pToken balance, time-weighted, and claim with the wallet they supplied from, contract suppliers (for example margin accounts) are excluded unless allowed, the permanent seed at the dead address is excluded.

Facts read today (public endpoint, read-only): the vault has NEVER been harvested (no `PharHarvested` event, the vault holds 0 PHAR); `0.10362402879542588 PHAR` is pending in the rewarder for the vault's band at head (`getPendingRewards(vault, [8388600, 8388601, 8388602])` = 103,624,028,795,425,880 wei); the Safe holds 0.0614 PHAR that did NOT come from this vault (no PHAR transfer from or to the vault exists), so it is not part of any epoch unless the operator adds it; the vault's total supply is 17,000,000 shares: 1,000,000 at the dead address, 15,000,000 at the Ledger, 1,000,000 in the market (the market's pTokens, 5e9, are all at the dead address, so no external supplier exists); no distributor is deployed (there is no entry in `avalanche-pilot-addresses.json`); no external depositor exists yet. The PHAR the band accrues is not linear (0.0214 PHAR pending on 17 Nov, flat at 0.0221 from 23 to 27 Nov, 0.0774 on 29 Nov, 0.0959 on 1 Dec, 0.1036 on 3 Dec): an epoch splits PHAR by holding time over its range, not by when the PHAR accrued.

Prepared and measured today (full evidence under `/Users/joshua/Peridot/.scratch/phar-distributor-a/`, outside git): a provisional epoch (section 10), the generator's 46 offline tests and 13 shell-tool tests pass (measured here), 69 Foundry tests of the distributor pass (measured here in a scratch copy), 13 tests of the epoch-1 pipeline pass, a fork of the live chain ran harvest, deploy, publish and claim end to end (section 11).

NOT decided, the user must answer (details in section 13): D1 how an epoch's end and PHAR are defined before the first harvest; D2 whether the first epoch is published while the only paid holder is the operator's own Ledger; D3 pay or exclude the Ledger; D4 the log scan path (the public endpoint cannot serve the scan in bulk); D5 who harvests and how often; D6 the hosting address of the epoch files; D7 the immutable windows (24 h and 180 days) and the audit status; D8 the disclosure text before the cap is raised.

## 1. Roles and owners: the Safe owns the distributor (decision made from the contract)

The distributor is `Ownable2Step`: the owner publishes epochs, cancels one inside the 24 h window, sweeps unclaimed PHAR after 180 days. `publishEpoch` pulls the epoch's PHAR with `transferFrom(owner, distributor, total)`, so the owner must be the address that holds the PHAR and has approved it. The vault forwards every harvest to its owner, the Safe, so the PHAR is already at the Safe: **the Safe is the owner.** Reasons: (a) no PHAR has to move to the Ledger and back; (b) the Safe records every step as a transaction with a nonce, and the Ledger still signs everything; (c) the constructor takes the owner as an argument, so the throwaway DEPLOYER never owns anything and there is no hand-over step to forget; (d) the same Safe already owns the vault. A Ledger-owned distributor would force an extra PHAR transfer from the Safe on every epoch. Consequence to accept: the Safe is 1-of-1, so the 24 h window and the second recompute are the only independent checks (D7). `renounceOwnership` always reverts; ownership moves only with `transferOwnership` plus `acceptOwnership`. Nobody else has any right: the DEPLOYER, the keeper wallet and the frontend have none; claims are open to anyone (the PHAR always goes to the account in the leaf).

Who can call `vault.harvestRewards()`: the rebalancer (keeper wallet) or the owner (Safe). For the first epoch the Safe does it, signed by the Ledger (`tools/dlmm-harvest.sh`).

## 2. Part A: pins (ANYONE, before the Ledger is touched)

| # | Check | Expected | Abort if |
|---|---|---|---|
| A1 | `cd /Users/joshua/Peridot/.wt-bp-rewards && git rev-parse HEAD && git status --short` | `0ac79d95504c112403c8ae3141fc3892cbd71e4a` (or the commit that contains it after the lead merges), clean | dirty tree, other commit without a re-review |
| A2 | `cd /Users/joshua/Peridot/.wt-bp-rewards/contracts/vault-dlmm && shasum -a 256 src/rewards/PharRewardsDistributor.sol tools/dlmm-rewards-root.mjs tools/dlmm-rewards-ceremony.sh tools/dlmm-rewards-safe-call.sh` | `3555894c...d9da`, `47fdf983...2f0b`, `7d67d61d...fda`, `98627182...9f8` (full values in `/Users/joshua/Peridot/.scratch/phar-distributor-a/epoch1/README.md`) | any other value |
| A3 | `forge test --match-path 'test/rewards/*'` in a clean copy of that commit (the worktree's `lib` is a symlink to `/Users/joshua/Peridot/peridot-contracts-2-5/contracts/lib`; the measured run used a scratch copy at `/Users/joshua/Peridot/.scratch/phar-distributor-a/forge-run/vault-dlmm` so that the worktree stayed untouched) | `69 tests passed, 0 failed` (measured 3 Dec) | any failure |
| A4 | `ETHERS_DIR=/Users/joshua/Peridot/.wt-dlmm-int/dlmm-keeper/node_modules/ethers node --test tools/rewards-test/dlmm-rewards-root.test.mjs tools/rewards-test/dlmm-rewards-root.rpc.test.mjs tools/rewards-test/dlmm-rewards-wrapper.test.mjs tools/rewards-test/dlmm-rewards-tools.test.mjs` | `tests 59`, `pass 59` (46 + 13, measured 3 Dec) | any failure |
| A5 | the harvest and Safe tools that are NOT committed: `/Users/joshua/Peridot/.wt-dlmm-int/contracts/vault-dlmm/tools/dlmm-harvest.sh` (untracked), `dlmm-safe-call.sh` (modified, uncommitted), `dlmm-close-deposits.sh` (untracked) | LEAD commits them first; sha256 today: `43d16639...704c` (harvest), `1d4430d0...9034` (safe-call), `111b20d3...4894` (ledger-step, committed) | the files are still uncommitted at ceremony time: commit and pin them, do not run from an unreviewed working tree |
| A6 | the keeper harvest code is on the UNMERGED branch `feat/dlmm-vault-keeper-harvest` (`cd47c1b0`); the deployed keeper image does not have it | only matters for D5 (daily automatic harvest) | |
| A7 | write down the expected runtime codehash of the distributor with the live constructor arguments: `0xaa09e9fa717df9015b999ba5a969060c52ad12fdb870c8437489b3f9bb1539ee` (measured on the fork from a scratch build of this commit with `PharRewardsDistributor(PHAR, SAFE, 86400, 15552000)`; the scratch build's creation and runtime bytecode are byte-identical to the worktree's own `out/PharRewardsDistributor.sol/PharRewardsDistributor.json` built on 18 Nov, and both use the same OpenZeppelin library; the old rehearsal prints the same codehash at its check P15) | the live deploy (B5) must give the same | different: STOP |

## 3. Part B: deploy the distributor (once). Throwaway deployer pattern as `avalanche-bp-dlmm-ceremony-commands-20261123.md`

Run from `/Users/joshua/Peridot/.wt-bp-rewards/contracts/vault-dlmm` unless stated. The deploy is ONE transaction (about 1.25 million gas, measured on a local anvil; about 0.01 AVAX at today's price).

| # | Signer | Command | Expected | Abort if |
|---|---|---|---|---|
| B1 | DEPLOYER (new key) | `cast wallet new ~/.foundry/keystores dlmm-rewards-deployer -p` (the password prompt is hidden; write the password down for the session) then `export DEPLOYER=0x<address printed>` | a new address | |
| B2 | ANYONE | `export DLMM_DEPLOYER_ACCOUNT=dlmm-rewards-deployer ; tools/dlmm-rewards-ceremony.sh check-env live` | `all inputs set; the deployer is neither the Ledger nor the Safe` | any UNSET |
| B3 | LEDGER | `DEPLOYER_AVAX=0.05 tools/dlmm-ledger-step.sh simulate fund-deployer` then `DEPLOYER_AVAX=0.05 tools/dlmm-ledger-step.sh send fund-deployer` | decoded plain transfer of 0.05 AVAX to the deployer, "an EOA", simulation passed, ONE Ledger confirmation | recipient shows `HAS CODE` |
| B4 | ANYONE | `cast chain-id ; cast call $SAFE 'getOwners()(address[])' ; cast call $SAFE 'getThreshold()(uint256)' ; cast call $VAULT 'owner()(address)' ; cast call $VAULT 'rewardToken()(address)' ; cast nonce $DEPLOYER` (with `SAFE=0x80f4...fB12`) | `43114`; `[0x064eFE76812F5f18Bd1aA9708739Fb33C810B2dD]`; `1`; the Safe; the PHAR address; `0` | any other value |
| B5 | DEPLOYER | `tools/dlmm-rewards-ceremony.sh deploy live` (forge asks the keystore password; its pre-flight checks chain, Safe 1-of-1 owned by the Ledger, vault owner = Safe, `vault.rewardToken() == PHAR`, PHAR 18 decimals, vault shares 6 decimals, deployer fresh; then `forge script` simulates before it broadcasts) | prints `PHAR_DISTRIBUTOR=0x...` and `PHAR_DISTRIBUTOR_CODEHASH=0x...`; writes `ceremony/dlmm-rewards-addresses.live.env` | a pre-flight revert (nothing was sent: fix and re-run) |
| B6 | ANYONE | `source ceremony/dlmm-rewards-addresses.live.env ; export DIST=$PHAR_DISTRIBUTOR DISTRIBUTOR=$PHAR_DISTRIBUTOR EXPECT_OWNER_SAFE=true EXPECT_DELAY=86400 EXPECT_DEADLINE=15552000 ; tools/dlmm-rewards-ceremony.sh verify live` | every row below | any mismatch: do NOT use the contract, nothing is funded yet, abandon the address |
| B7 | DEPLOYER | `DEPLOYER=$DEPLOYER DLMM_DEPLOYER_ACCOUNT=dlmm-rewards-deployer tools/dlmm-ledger-step.sh simulate sweep-deployer` then `send sweep-deployer` | leftover AVAX back to the Ledger | |
| B8 | the user | delete the `dlmm-rewards-deployer` keystore and its password, and `broadcast/DeployPharRewardsDistributor.s.sol/`, only after B6 and B7 passed (the lead may delete only after the user says delete) | | |
| B9 | the user (then the lead) | record `$DIST`, the codehash, the deploy tx hash and block in `avalanche-pilot-addresses.json` under `vault.dlmmVault.rewardsDistributor` and copy `/Users/joshua/Peridot/.scratch/phar-distributor-a/PharRewardsDistributor.abi.json` to `avalanche-pilot-abis/` | | |

**Read-backs after B5 (ANYONE, every row exact):**

| What | Command | Expected |
|---|---|---|
| owner is the Safe | `cast call $DIST 'owner()(address)'` | `0x80f4207e0810EA2C39B6C8387E5ffC6FF34dfB12` |
| no pending transfer | `cast call $DIST 'pendingOwner()(address)'` | `0x0000000000000000000000000000000000000000` |
| token | `cast call $DIST 'PHAR()(address)'` | `0x13A466998Ce03Db73aBc2d4DF3bBD845Ed1f28E7` |
| challenge window | `cast call $DIST 'CLAIM_DELAY()(uint256)'` | `86400` |
| claim deadline | `cast call $DIST 'CLAIM_DEADLINE()(uint256)'` | `15552000` |
| next epoch id | `cast call $DIST 'epochCount()(uint256)'` | `0` |
| balance | `cast call $PHAR 'balanceOf(address)(uint256)' $DIST` | `0` |
| deployer nonce | `cast nonce $DEPLOYER` | `1` |
| renounce disabled | `cast call $DIST 'renounceOwnership()' --from $SAFE` | reverts `RenounceDisabled()` |
| code | `cast codehash $DIST` | equals A7 |

## 4. Part C: the log scan (the public endpoint cannot do it in bulk) and the generator inputs

The generator reads the vault's and the pToken's `Transfer` logs from the vault's deployment block. The public endpoint allows 100 blocks per `eth_getLogs` call (about 16,000 calls for the vault and 9,400 for the pToken up to today) and a burst of about 30 requests per second got this machine's IP blocked by Cloudflare (HTTP 429, error 1015) for several minutes. So the step W3 of the old ceremony, run as written against the public endpoint, is unsafe. Two ways, decision D4: (1) your own endpoint: the scan tool `/Users/joshua/Peridot/.scratch/phar-distributor-a/tool/scan-logs.mjs` reads the URL from `AVALANCHE_MAINNET_RPC_URL` (never printed or written) and writes the generator's own resumable cache file, so the unchanged generator does not scan again; (2) the public endpoint serially with `--gap-ms 300` (an ESTIMATE of about 2 hours the first time, never run at that rate: only a few hundred calls were made at a gentle rate today; later weeks resume from the cache). The exact commands are in `/Users/joshua/Peridot/.scratch/phar-distributor-a/epoch1/README.md` section "The FINAL epoch". The generator then still uses the public endpoint for a few timestamp, `eth_getCode` and `underlying()` reads (a handful of calls).

The market must be in the config: `epochs/0/wrappers.json` = `{"schema":"peridot-dlmm-rewards-wrappers/1","wrappers":[{"pToken":"0x696Cd6f727cD3D35DB22044b12cD2ffB41c6a667","underlying":"0x278B1b625C74B1926C5F989ddE601f3C5Ba27f7D","fromBlock":101150337,"label":"bpPHAR-USDC"}]}` (a copy is at `/Users/joshua/Peridot/.scratch/phar-distributor-a/epoch1/inputs/wrappers.json`). Leaving it out silently returns the whole market's slice to the Safe; after generation check that `jq .inputs.wrappers epochs/0/epoch.json` lists the market.

## 5. Part D: funding the distributor with PHAR (how the vault's PHAR reaches it)

The path is three Safe transactions, nothing is automatic:

1. **Harvest** (the vault pays PHAR to its owner): `vault.harvestRewards()` claims the PHAR accrued on the current band from the rewarder and forwards the vault's whole PHAR balance to the Safe, then emits `PharHarvested(token, amount, totalSupplyShares, totalAssets)`. Called by the rebalancer (keeper) or the Safe. Read before: `cast call $REWARDER 'getPendingRewards(address,uint256[])(uint256)' $VAULT '[8388600,8388601,8388602]'` (today 103,624,028,795,425,880 wei) and `cast call $PHAR 'balanceOf(address)(uint256)' $SAFE`. Measured on the fork: the event amount equals the pending read exactly and the Safe's balance rises by exactly that; gas 318,187. The band ids come from the vault's `BandOpened` event (`lowerId 8388600`, `upperId 8388602`); they change only if the keeper re-centres.
2. **Approve** the exact publish total to the distributor (Safe).
3. **Publish**: `publishEpoch(root, total, fromBlock, toBlock, dataHash)` pulls exactly `total` from the Safe (it reverts unless the distributor received exactly `total`). `total` is the SUM OF THE LEAVES (not 90 % of the harvest): the 10 %, the excluded slices and the rounding stay in the Safe. PHAR sent straight to the distributor by any other path is lost.

An epoch's PHAR is the sum of the `PharHarvested.amount` of the harvests inside its range, never the Safe's balance. The Safe's 0.0614 PHAR from other sources is not distributed unless the operator passes it as `--extra-phar` (D5, shown separately in the file).

## 6. Part E: the gates before the first epoch (all must be true)

| # | Gate | How to check |
|---|---|---|
| G1 | the distributor is deployed and every row of the B6 read-back table holds | part B |
| G2 | the tools of A5 are committed and the pins A1 to A4 hold | part A |
| G3 | the first harvest happened and is read back: a `PharHarvested` log of the vault, the Safe's PHAR rose by its amount | step F1 |
| G4 | the generator ran on a clean checkout (`manifest.gitDirty` false, `manifest.rehearsalEndpoint` absent), the scan was complete (own endpoint or the serial public scan), `inputs.wrappers` lists the market | step F4 |
| G5 | a fresh independent recompute says MATCH, from the brief `/Users/joshua/Peridot/.scratch/phar-distributor-a/SECOND-RECOMPUTE-BRIEF.md` adapted to the final end block (it was written for the provisional epoch; copy it and change E and the PHAR rule to "the sum of the `PharHarvested.amount` of the harvests in the range") | step F6 |
| G6 | the epoch file has a public address and the frontend checks `keccak256(file bytes) == epochInfo(id).dataHash` before showing any proof (D6) | frontend |
| G7 | the deposit disclosure is live (D8) | frontend |
| G8 | D1, D2 and D3 are answered | section 13 |
| G9 | the user ran the fork rehearsal of the old ceremony part 0d (`tools/rewards-rehearsal/rehearsal.sh`) on his endpoint, or accepts the measured fork run of section 11 in its place (it did not exercise the Safe's `execTransaction` path) | |

## 7. Part F: the first epoch and then the weekly lifecycle

The epoch id inside every leaf is `epochCount()`: `0` for the first epoch of the fresh distributor ("epoch 1" in prose is id 0). A cancelled id is never reused, so the id of the next epoch is read again every time.

| # | Signer | Command | Expected | Abort if |
|---|---|---|---|---|
| F1 | LEDGER via the Safe (or the keeper, D5) | `cd /Users/joshua/Peridot/.wt-dlmm-int/contracts/vault-dlmm ; VAULT=$VAULT tools/dlmm-harvest.sh simulate` then `VAULT=$VAULT tools/dlmm-harvest.sh send` | prints the band, the pending PHAR, `SIMULATION ... true`, one Ledger confirmation, `received this harvest (wei) N`; read back `cast receipt $TX blockNumber status` (status 1) and the `PharHarvested(PHAR, N, supply, assets)` log; the Safe's PHAR rose by N; Safe nonce +1 | simulation not true; `N` = 0 (the weekly vote may give nothing: not a failure, wait) |
| F2 | ANYONE | `ID=$(cast call $DIST 'epochCount()(uint256)' \| awk '{print $1}')`; for epochs after the first, the previous LIVE epoch is the highest id whose `epochInfo` status is 1 or 3 | `$ID` | a cancelled id taken as previous |
| F3 | ANYONE | choose the END harvest: its transaction hash `$TX` (the newest `PharHarvested`; an epoch may span several harvests, all of them count) | `status 1` | the transaction is not a harvest of the vault |
| F4 | ANYONE | generate on a clean checkout: first epoch `node tools/dlmm-rewards-root.mjs --epoch-id $ID --scan-from 100483671 --first-epoch --to-harvest $TX --wrappers epochs/$ID/wrappers.json --cache-dir <the cache of part C> --out-dir epochs/$ID --uri '<URI>'`; every later epoch: replace `--first-epoch` by `--previous-manifest epochs/<prev>/manifest.json` | the printed summary: harvests, pool, `PUBLISH TOTAL`, what stays with the Safe, exclusions, `checks: ... all true` including `wrapperSplitSumsToPTokenHolding` and `seedExcluded`; then `jq -r '.gitCommit, .gitDirty, .rehearsalEndpoint' epochs/$ID/manifest.json` = `0ac79d95...`, `false`, `null` | any `check failed`, `negative balance` (scan-from too late), `no holder earned anything: nothing to publish` (see D2, D3) |
| F5 | the user (the lead commits) | commit `epochs/$ID/` (epoch.json, manifest.json, wrappers.json), host it at the URI; `cast keccak 0x$(xxd -p epochs/$ID/epoch.json \| tr -d '\n')` equals `manifest.dataHash` for the repo copy and for the hosted bytes | | a mismatch |
| F6 | a FRESH agent | the second recompute (G5). Only `MATCH` lets the Safe publish; `MISMATCH` and `COULD NOT RECOMPUTE` are never a match | `MATCH` | anything else |
| F7 | LEDGER via the Safe | `DIST=$DIST tools/dlmm-rewards-safe-call.sh simulate approve $TOTAL` then `send approve $TOTAL` (`$TOTAL` = `manifest.publishEpochArguments.total`, copied, not retyped) | decoded `PHAR.approve(DIST, TOTAL)`, `SIMULATION ... true`, one Ledger confirmation; read back `cast call $PHAR 'allowance(address,address)(uint256)' $SAFE $DIST` = `$TOTAL` | the Safe's PHAR is below `$TOTAL` |
| F8 | LEDGER via the Safe | `EXPECT_EPOCH_ID=$ID DIST=$DIST tools/dlmm-rewards-safe-call.sh simulate publish <root> <total> <fromBlock> <toBlock> <dataHash>` then `send` (the five arguments are `manifest.publishEpochArguments`) | `epochCount()` = `$ID + 1`; `epochInfo($ID)` status 1 with root, total, fromBlock, toBlock, dataHash equal to the manifest, `claimOpensAt = publishedAt + 86400`, `claimDeadline = publishedAt + 15552000`; the distributor's PHAR rose by exactly `$TOTAL`; the allowance is 0; the `EpochPublished` log | the tool refuses (`epochCount() is X but the root was generated for id Y`) |
| F9 | ANYONE | continuity read-back (nothing on chain enforces it): `epochInfo(<previous live id>).toBlock` equals this epoch's `fromBlock`, no overlap | | a gap or an overlap: cancel (F11) |
| F10 | the user | announce: epoch id, block range and times, root, `dataHash`, the committed file's address, the total in PHAR, `userBps`, "claims open at `claimOpensAt`" | | |
| F11 | LEDGER via the Safe | ONLY inside the 24 h window and only if something is wrong: `DIST=$DIST tools/dlmm-rewards-safe-call.sh simulate cancel $ID` then `send cancel $ID`; then regenerate for the NEW id with the SAME previous manifest | `epochInfo($ID)` status 2; the Safe's PHAR back to its value before F7 | `claimOpensAt <= now`: the epoch is immutable |
| F12 | ANYONE | claims open at `claimOpensAt`; watch `Claimed` events; `isClaimWindowOpen($ID)` true | | |
| F13 | LEDGER via the Safe | at or after `publishedAt + 180 days`: `DIST=$DIST tools/dlmm-rewards-safe-call.sh simulate sweep $ID` then `send sweep $ID` | status 3; the Safe's PHAR rose by `total - claimed` | `sweep is not possible yet` |

Weekly rhythm (decided: harvest daily, publish weekly): harvests as D5 decides; once a week the operator picks the newest harvest as the end, runs F2 to F10, claims open 24 h after F8. Because the Safe signs F7 and F8, each epoch costs two Ledger confirmations plus the harvest(s); gas is about 318,000 per harvest, 178,000 for the publish, 52,000 for approve and 87,000 to 99,000 per claim (paid by whoever claims; anyone may submit for the account).

## 8. Publishing the merkle root: who signs, with what

Only the owner, the Safe, can publish: the LEDGER signs the Safe transaction (default `SEND_MODE=ledger`, one confirmation on the device, Avalanche app open, blind signing ON, compare the printed calldata with the device). The root, total, range and data hash are copied from `manifest.publishEpochArguments`. The file itself is not on chain, only its keccak; publish the file BEFORE F8 so the 24 h window can be used by watchers. Nobody can change an epoch after publication except `cancelEpoch` (owner, only inside the 24 h window).

## 9. The claim path for users and the exact calls the frontend needs

Contract `DIST` = `<the address from B9>`, ABI file `/Users/joshua/Peridot/.scratch/phar-distributor-a/PharRewardsDistributor.abi.json` (copy it to `avalanche-pilot-abis/PharRewardsDistributor.json`), human-readable fragments:

```
function epochCount() view returns (uint256)
function epochInfo(uint256 epochId) view returns ((bytes32 root, uint256 total, uint256 claimed, uint256 publishedAt, uint256 claimOpensAt, uint256 claimDeadline, uint256 fromBlock, uint256 toBlock, bytes32 dataHash, uint8 status))
function isClaimed(uint256 epochId, address account) view returns (bool)
function isClaimWindowOpen(uint256 epochId) view returns (bool)
function verifyLeaf(uint256 epochId, address account, uint256 amount, bytes32[] proof) view returns (bool)
function claim(uint256 epochId, address account, uint256 amount, bytes32[] proof)
function claimMany((uint256 epochId, address account, uint256 amount, bytes32[] proof)[] claims)
event EpochPublished(uint256 indexed epochId, bytes32 root, uint256 total, uint64 fromBlock, uint64 toBlock, bytes32 dataHash, uint256 publishedAt, uint256 claimOpensAt, uint256 claimDeadline)
event EpochCancelled(uint256 indexed epochId, address indexed to, uint256 refunded)
event Claimed(uint256 indexed epochId, address indexed account, uint256 amount)
event EpochSwept(uint256 indexed epochId, address indexed to, uint256 amount)
errors: EpochNotOpen(uint8) ClaimsNotOpen(uint256) ClaimsClosed(uint256) AlreadyClaimed() InvalidProof() ZeroAmount() ExceedsEpochTotal(uint256,uint256) NoSuchEpoch()
```

Per connected account and per epoch id `0 .. epochCount()-1`: (1) read `epochInfo(id)`; status 1 Open, 2 Cancelled, 3 Swept; (2) fetch `epoch.json` from the announced address and check `keccak256(bytes) == epochInfo(id).dataHash` (a file that does not match is never used); (3) find the leaf with `leaves[]` where `account` equals the connected address lower-cased (`amount` is a decimal wei string, `proof` an array of bytes32); (4) states: no leaf (say why: contracts and the permanent seed are excluded), pending (`now < claimOpensAt`, "opens at ..., 24 h review"), claimable (`isClaimWindowOpen(id) && !isClaimed(id, account)`), claimed, closed (`now >= claimDeadline`), cancelled; (5) the button sends `claim(id, account, amount, proof)`; the PHAR goes to `account` even if another wallet submits and the signer pays the gas; (6) map reverts: `ClaimsNotOpen` pending, `AlreadyClaimed` claimed, `ClaimsClosed` closed, `EpochNotOpen(2)` cancelled, `EpochNotOpen(3)` swept, `InvalidProof` "this file has no leaf for this account and amount". Show amounts in PHAR (18 decimals) and the block range of the epoch; never show an APY, a rate or a future estimate.

Market suppliers (bpPHAR-USDC) claim with THE WALLET THEY SUPPLIED FROM: the leaf is for the address that holds the pTokens. The claim screen must say that; a user who moves pTokens to another wallet moves the entitlement from that block; a contract supplier (a margin account, a vault) has no leaf unless allowed. The market's permanent seed is excluded.

## 10. The provisional epoch computed today (NOT publishable, PROVISIONAL)

Files in `/Users/joshua/Peridot/.scratch/phar-distributor-a/epoch1/` (README with the SHA-256 manifest and how to re-run): window (100,488,395, 102,034,803] = 3 Dec 2026 00:00:00 UTC weekly boundary, 1,412,805 s; PHAR = the pending amount at the end block, 103,624,028,795,425,880 wei; 90 % pool 93,261,625,915,883,292 wei; depositors holding shares directly 85,220,273,814,106,227 wei; market suppliers 25,461,091,738,460 wei (the Ledger's own 1.8 hours as a supplier); ONE paid address, the Ledger, 85,245,734,905,844,688 wei (0.0852 PHAR); excluded dead seed 8,015,891,010,038,603 wei; the 10 % part 10,362,402,879,542,588 wei; 1 wei rounding; Merkle root `0x8dbf2668b050a83c40306bdcafd53bbee63af37b36be630d0fddb4b0434f4a6d` (one leaf, epoch id 0), dataHash `0x91acd511...39b5`. No external depositor exists yet, so every paid wei goes to the operator's own wallet. It is provisional because no harvest exists: the final epoch ends at the real harvest block and is regenerated.

## 11. What was verified today and what was not

Run: reads of the live chain (public endpoint, serial, a few hundred calls in all; one early burst of parallel scans got the IP blocked for several minutes); the Routescan event list cross-checked against the RPC in 5 windows and 16 state samples; the generator in offline mode, an independent per-second oracle with the same result; 13 tests of the pipeline; 69 Foundry tests of the contract; a local fork of the live chain: harvest paid exactly the pending amount, the distributor deployed there, the provisional epoch published and claimed (publish gas 178,256, claim 87,640).

Not run or not verifiable: nothing was signed or sent to a real network; the Safe's `execTransaction` and the Ledger path were not exercised (the Safe was impersonated on the fork); the complete `eth_getLogs` scan of 1.6 million blocks was NOT done (only Routescan plus state reads, so a holder that entered and left between sampled blocks is not excluded by the chain itself); the tools `dlmm-rewards-ceremony.sh`, `dlmm-rewards-safe-call.sh` and `dlmm-harvest.sh` were not run against the real Safe; the distributor is not audited; the fork rehearsal script `rewards-rehearsal/rehearsal.sh` was not run (it needs the user's endpoint).

## 12. Brakes, rollback, pause

The distributor has no pause and no rescue by design. Before any epoch is published there is nothing to lose: abandon the address. After publication: `cancelEpoch` by the Safe inside the first 24 h returns everything; after that the epoch is immutable, a short-paid holder can only be made whole by adding the missing amount to a later epoch (`--extra-phar`, shown separately). `sweepUnclaimed` returns what nobody claimed after 180 days. A wrong root is the one real trust assumption; its defences are the second recompute, the public data file and the 24 h window. The frontend can hide the claim button at any time without touching the contract. Ownership: `transferOwnership(new)` then `acceptOwnership()` from the new owner. If the keeper's daily harvest ever misbehaves, switch it off (remove the `harvest` block) and harvest by hand with F1.

## 13. What the user must answer

* **D1, the end of an epoch and its PHAR.** Design: an epoch ends at a harvest block and its PHAR is the sum of `PharHarvested.amount` in the range (recommended, it is a fact on chain). The alternative, "weekly boundary block plus the pending PHAR at that block" (what the provisional epoch uses), is not an on-chain fact until a harvest happens and is not implemented in the generator (only as a fixture). Confirm the first.
* **D2, the first epoch.** Until an external depositor exists the only paid address is the Ledger itself: publishing is a mainnet rehearsal of 0.085 PHAR that moves PHAR from the Safe to the Ledger. Publish it as the rehearsal, or wait for the first external depositor (the first epoch can still start at block 100488395).
* **D3, the Ledger's own shares.** Paid like any holder (default) or excluded with `--exclude`. If excluded and nobody else holds shares, the generator refuses (`nothing to publish`).
* **D4, the scan path.** Your own endpoint with `tools/scan-logs.mjs` (recommended), or the serial public scan (estimated about 2 hours the first time, unmeasured). The fresh recompute agent cannot use your endpoint: the brief lets it use Routescan plus RPC state reads with a budget; say if you accept that, or give it the same serial public scan.
* **D5, who harvests and how often.** The Safe by hand (Ledger) at the weekly rhythm, or the keeper daily (needs the keeper image rebuilt from the unmerged `feat/dlmm-vault-keeper-harvest` and a `harvest` block in the host config). And whether non-harvest PHAR in the Safe (0.0614 PHAR now) may be added (`--extra-phar`).
* **D6, where the epoch file is hosted** (the repo copy is the permanent one; the app must serve the same bytes) and whether the repo is public.
* **D7, the immutable choices:** 24 h review window and 180 days claim window are constructor arguments fixed at deployment; with a 1-of-1 Safe the window is the only independent check (longer, for example 48 h, means a different constructor argument before B5); and whether you accept an unaudited 294-line contract.
* **D8, the disclosure** ("90 % of the PHAR this vault harvests is passed to depositors in proportion to shares held and time held; rounds are published and wait 24 h; you claim yourself; contracts and the seed are excluded; market suppliers are paid by pToken balance with the wallet they supplied from; no APY, PHAR can be zero in a week") must be live before the cap is raised above 200 USDC.
