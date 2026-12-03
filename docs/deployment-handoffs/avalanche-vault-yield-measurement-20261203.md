# Avalanche pilot: vault yield since launch, lending rates, and the daily public JSON (3 Dec 2026)

Status: **measured read-only on mainnet (block 102,090,319, 3 Dec 2026 about 13:30 UTC); nothing signed, sent or uploaded.** The daily job is built and tested locally; the Spaces upload and the CORS rule are the lead's to run once (section 8). Tool directory: `contracts/tools/avalanche-public-data/`. Every number below can be re-read with the commands in section 9.

The request: measure the DLMM vault and the sAVAX/WAVAX vault since launch, split into fees and PHAR (USD at today's price); publish APYs, TVLs and the USDC supply and borrow rates daily to a public JSON; PHAR counts as user yield only once the distributor is live.

## 1. Result in one table

| | DLMM USDC/USDt vault `0x278B...7f7D` | sAVAX/WAVAX vault `0xe9a5...90E8` |
|---|---|---|
| Launch (window start) | block 100,487,015, **16 Nov 2026 15:13 UTC** (first deposit, the 17 USDC team seed; proxy created at block 100,483,671) | block 99,856,067, **9 Nov 2026 14:07 UTC** (R3 code live, seed in; opening at 99,856,007) |
| Window | **16.9 days** | **24.0 days** |
| TVL now | **USD 16.98** (16.9786 USDC NAV, 17.000000 shares, no deposit since the seed) | **USD 17.83** (2.9810 WAVAX, 2.948443 shares, no deposit since the seed) |
| Deposit cap / room | 200 USDC / about USD 183 | 25.04 WAVAX (USD 149.8 at AVAX 5.98) / about USD 132 |
| Share price, start to now | 1.000000 to 0.998744 USDC per share (**-0.126 %**) | 1.009002 to 1.011034 WAVAX per share (**+0.2015 %**) |
| **Fees part, annualised** | **not published (null)**: the change is inside the vault's NAV noise band (+-0.20 %); the raw arithmetic gives -2.67 % a year, which is noise, not a loss | **3.11 % APY** on a 24-day window (see 4.3: about two thirds of it is sAVAX staking accretion, only about 0.5 % a year is swap fees) |
| PHAR earned in the window | **0.1036 PHAR** (pending in the Pharaoh DLMM rewarder, never harvested) | **0.3064 PHAR** (pending in the Pharaoh gauge, never harvested) |
| PHAR in USD at today's price (0.02884) | **USD 0.0030** | **USD 0.0088** |
| **PHAR APR** (USD of PHAR over the average TVL, annualised) | **0.38 %** | **0.76 %** |
| Split of the measurable income | PHAR is all of it (fees not distinguishable from zero) | fees 80 % / PHAR 20 % on the share-price definition; **PHAR about 61 % / swap fees about 39 %** if only real swap-fee income is counted (4.3) |
| `pharCountsAsUserYield` | **false** | **false** |
| `userApyPct` now | null (fees part is null) | **3.11 %** (= fees only); with the flag true it would be 3.11 + 0.9 x 0.76 = 3.79 % |

Read these with three warnings. (1) The vaults hold **about USD 17 each**: every percentage is a ratio of cents to dollars. (2) The windows are 17 and 24 days: annualised figures are extrapolations, not promises (`docs/deployment-handoffs/avalanche-dlmm-vault-frontend-handoff.md` on branch `feat/dlmm-rewards-boosted`, section 0 rule 1, forbids any annualised figure on a short window; the operator asked for APYs here, so the JSON carries them with `windowDays` and a note, and the lead decides what the frontend shows). (3) **The PHAR part is not user yield today**: the vaults forward PHAR to the Safe at harvest and the 90 % distributor is not live; nothing has been harvested yet, so no depositor has received any PHAR.

**The DLMM vault has been out of range most of the time and has never re-centred.** `bandState()` = band bins 8,388,600 to 8,388,602, pool active bin 8,388,592 now; `lastRebalanceAt()` = 0. Sampling the pool's active bin every 30,000 blocks (about 8 h, 54 samples) since launch, the active bin was inside the vault's band in **8 of 54 samples (15 %)**: first day, 26 to 29 Nov. While out of range the vault earns no fees and no PHAR. That is why its PHAR is 0.10 PHAR in 17 days. `rebalanceAllowed()` returns ok = true, so the keeper (or the rebalancer) has not triggered a re-centre; this is a finding for the DLMM keeper owner, not something this job changes.

## 2. Method

**What "launch" means here.** The sAVAX/WAVAX proxy itself is older: it was deployed at about block 92,070,793 (05 Aug 2026 07:59 UTC, proxy upgraded four times to 93,019,580, see `avalanche-vault-source-references.md`) and held 1.7236 shares (test deposits of about 1.74 WAVAX) from before the pilot opened. It was **opened to deposits on 9 Nov 2026 (cap set at block 99,856,007) and went to the R3 code at 99,856,067**, with the team seed (supply 1.7236 to 2.9484 shares) in. The window therefore starts at 99,856,067: that is when the pilot vault, its present pricing rule and its present supply began. PHAR accrued by the position before that block (0.947 PHAR, swept into the vault at the seed deposit) is outside the window. The DLMM vault was deployed and first funded within 3,400 blocks of each other (proxy 100,483,671, first deposit 100,487,015), so for it deploy and first deposit coincide.

**Windows.** "Launch" is the block from which the vault's current share ledger and code are in force: for the DLMM vault the first deposit (binary search on `totalSupply()` at historical blocks: 0 before 100,487,015, 17,000,000 at it); for the R3 sAVAX/WAVAX vault the block after the R3 upgrade at which the seed was already in (supply is 2.948443 shares from 99,856,067 to now: no later deposit or withdrawal). Block timestamps from `eth_getBlockByNumber`. All reads use the public endpoint `https://api.avax.network/ext/bc/C/rpc` (historical `eth_call` works on it).

**Fees part = change of the share price.** `convertToAssets(10^dec x 10^6) / 10^(dec+6)` at the start block and at the pinned head block, `APY = (end/start)^(365/windowDays) - 1`, compounded. DLMM vault: `totalAssets()` is the ownership NAV in USDC, with fees inside the bin reserves, the USDt leg valued with two Chainlink feeds, pending PHAR excluded. R3 vault: `totalAssets()` is the position value with a conservative haircut; **uncollected swap fees are excluded** (they are collected only on deposit or rebalance, and neither has happened). Both exclude PHAR, so the split is clean.

**PHAR earned = (vault PHAR balance now - at start) + (claimable now - at start) + PHAR forwarded to the Safe by harvests.** The real mechanisms, from the vault code and docs:
- *DLMM vault* (`PharaohDlmmVault.harvestRewards()`, `feat/dlmm-rewards-boosted`): claims from the Pharaoh DLMM rewarder `0x32E68C4b8Edc6d1F16E99EbA826B292FDC18daDC` for the band ids and **forwards the vault's whole PHAR balance to the owner (the Safe)**, emitting `PharHarvested`. Claimable PHAR is `rewarder.getPendingRewards(vault, [8388600, 8388601, 8388602])` = **0.103624 PHAR**. Vault balance 0. The Safe's PHAR balance is 0.061375 at launch and now: **no harvest has happened**. Start value 0 (the vault was empty before its first deposit).
- *R3 sAVAX/WAVAX vault* (position NFT 485416 in the Pharaoh CL gauge `0xCB348abA8D8CE40a45353955ad63ca72095E152d`, `voter.gaugeForPool(0x65B9...bBD)`): `gauge.earned(PHAR, 485416)` at the start block was 0 and is **0.306425 PHAR** now. The vault itself also holds **0.947350 PHAR**, but that balance is identical at the start block: the position manager auto-claims on a liquidity change and swept the PHAR accrued **before launch** into the vault at the seed deposit (block 99,856,007). It is **excluded** from the window (it belongs to the pre-launch period) but exists, sits in the vault, is not in the share price, and the Safe can forward it with `harvestRewards(false, 0)` (owner only, extension `PharaohRewardExtensionR3`). xPHAR: `voter.xRatio()` was 0 at the earlier pin; vault xPHAR 0 and `earned(xPHAR)` = 0 now, so nothing is missed. The gauge pays in weekly lumps (`earned` stepped +0.085 on 13 Nov, +0.044 on 24 Nov, +0.140 on 29 Nov).
- *If a harvest happens later* the vault's PHAR balance falls or the Safe's PHAR balance changes (both vaults use the Safe-balance trigger, so a harvest of the other pilot vaults also trips it: a false trip costs a null, never a wrong number). The job then sums `Transfer(vault -> Safe)` of PHAR from logs (`--scan-harvests`, needs an endpoint that allows big `eth_getLogs` ranges: the public one allows 100 blocks) and keeps a cumulative total and cursor in `--state`; with the scan off it publishes `pharAprPct = null` with a note instead of guessing.

**PHAR price.** Primary: DefiLlama `https://coins.llama.fi/prices/current/avax:0x13A466998Ce03Db73aBc2d4DF3bBD845Ed1f28E7` = **USD 0.028838** (confidence 0.99, 13:42 UTC). On-chain cross-check: the Pharaoh legacy vAMM PHAR/WAVAX `0x0afdee8162ccead9ac6a30c94f691e6e7d1af670` (the deepest PHAR market: 4.700M PHAR and 22,547 WAVAX) mid = 0.004797 WAVAX x AVAX USD 5.985 (the protocol oracle) = **USD 0.028708** (0.45 % below DefiLlama); selling 1,000 PHAR on it returns 4.748 WAVAX = USD 0.02841 per PHAR (-1.5 %, fee and impact). The two agree within 1 %; the job warns when they differ by more than 10 %. PHAR is falling: DefiLlama gives 0.0424 at the 9 Nov launch, 0.0397 at 16 Nov, 0.0288 now (**-32 % and -27 %**). Valuing the window's PHAR at today's price is what was asked; at launch-time prices the USD figures would be about 40 % higher.

**PHAR APR** = `PHAR earned x PHAR USD / average TVL USD x 365 / windowDays`, simple (not compounded); average TVL = mean of start and now `totalAssets` in the deposit asset times today's asset price. **Fees vs PHAR split** = each as a percent of fees + PHAR (only when both are known and the total is positive). **`userApyPct`** = fees APY, plus 90 % of the PHAR APR (`userBps` 9,000 default of the distributor design) only when `pharCountsAsUserYield` is true; if the flag is true and PHAR could not be measured it is null.

## 3. DLMM USDC/USDt vault: detail

| Item | Value |
|---|---|
| Shares / NAV at launch | 17.000000 / 17.000000 USDC (share price 1.000000) |
| Shares / NAV now | 17.000000 / 16.978645 USDC (block 102,088,792; the pinned-block read is 16.9754 USD after the 0.99981 USDC price) |
| NAV noise (no deposits, no withdrawals, sampled every 60,000 blocks) | 16.9761 to 17.0008 USDC: **0.14 % peak to peak** | 
| Share price change | -0.126 % over 16.9 days |
| Band | bins 8,388,600 to 8,388,602; active bin 8,388,592: out of range |
| In-band share of time | 15 % (8 of 54 samples) |
| PHAR pending | 0.103624 PHAR, accrual steps in the in-band spells (0.018 on 16-17 Nov, 0.05 on 28 Nov to 1 Dec) |
| Harvested so far | 0 |

The fee part cannot be told from the NAV noise: the vault's share price is marked with two Chainlink feeds and wanders by 0.1 to 0.2 % with no activity at all, which on 17 days is a +-3 % annualised swing. The job therefore publishes `feesApyPct = null` for the DLMM vault while the share-price change is inside a +-0.20 % band, and says why in `notes` (constant `NAV_NOISE_BAND_PCT`; **this is the lead's call**: set it to 0 to publish the raw -2.67 %, which I do not recommend). The earlier W6 and second-measurement documents already found the swap fees alone negative for this strategy and PHAR 90 to 94 % of its income; this measurement is consistent with that, at a tiny scale.

## 4. sAVAX/WAVAX vault: detail

### 4.1 Numbers

| Item | Value |
|---|---|
| Position | NFT 485416, ticks 1,854 to 3,054 (tick spacing 1), pool tick 2,576: **in range**; 0.9222 sAVAX + 1.7963 WAVAX (sAVAX 39.9 % of the value) |
| Share price | 1.009002 (block 99,856,067) to 1.011034 (block 102,090,319): +0.2015 % in 23.97 days |
| Fees APY on the share price | 3.11 % (compounded; window 24 days) |
| PHAR | 0.306425 PHAR claimable (0 at the start block); 0.947350 PHAR in the vault, excluded (pre-launch) |
| PHAR USD | 0.306425 x 0.028838 = USD 0.00884 on an average TVL of USD 17.8: 0.0496 % in 24 days = **0.76 % APR** |

### 4.2 Price history samples (WAVAX per share, every 100,000 blocks, about 1.1 days)

1.0090 (9 Nov), 1.0096 (11 Nov), 1.0094, 1.0095 (13 Nov), 1.0099, 1.0098, 1.0099, 1.0102 (17 Nov), 1.0101, 1.0102, 1.0103, 1.0104, 1.0104, 1.0108 (24 Nov), 1.0105, 1.0110, 1.0110 (28 Nov), 1.0115, 1.0116, 1.0116, 1.0118 (2 Dec), 1.0110 now. Drift up with noise of about 0.03 to 0.05 % between samples.

### 4.3 What the 3.11 % is made of (important for the wording on the frontend)

The share price is in WAVAX and the position is 40 % sAVAX (a liquid staking token that appreciates against AVAX at the staking rate). `sAVAX.getPooledAvaxByShares(1e18)` was 1.293840 at the start and 1.298330 now: **+0.348 %**, about 5.3 % a year. Forty percent of that is +0.139 % of the share price's +0.2015 %, so **about 69 % of the "fees" return is sAVAX staking accretion, not swap fees**; the rest (+0.06 %) is valuation drift (TWAP and haircut). **Swap fees are not in the share price at all**: simulating `positionManager.collect` from the vault address with `eth_call` (read-only, no state change) shows uncollected fees of 0.000364 sAVAX + 0.000466 WAVAX, about **0.00094 WAVAX = USD 0.0056 = 0.031 % of TVL in 24 days, about 0.48 % a year**, to be collected at the next deposit or rebalance (the share price will step up then). So, in annualised terms on this window:

| Component | % per year | in the JSON |
|---|---|---|
| sAVAX staking accretion (mark to market) | about 2.1 | inside `feesApyPct` |
| valuation drift / noise | about 1.0 | inside `feesApyPct` |
| swap fees accrued, not yet collected | about 0.48 | **not** in `feesApyPct` |
| PHAR (claimable, not user yield yet) | 0.76 | `pharAprPct` |

The job's `feesApyPct` follows the requested definition (share price), and its `notes` says that the sAVAX half appreciates with staking. A frontend that wants to show "trading fees" honestly should show about 0.5 %; a frontend that shows "vault APY" should show 3.1 % in WAVAX terms and say that it is mostly sAVAX staking (and that in USD it also moves with AVAX/USD, which fell: the WAVAX cap that was USD 200 at AVAX 7.99 is USD 150 at 5.98).

## 5. Lending rates now (block 102,090,319, read from chain, prices from the controller's oracle `0x9395...b1B`)

| | pUSDC | pWAVAX | bpPHAR-USDC |
|---|---|---|---|
| Underlying price | USD 0.999811 | USD 5.9802 | USD 0.998554 per share (DLMM vault share NAV x USDC) |
| Total supply | USD 273.90 (273.95 USDC) | USD 7.48 (1.2520 WAVAX) | USD 1.00 (the 1-share seed) |
| Total borrows | 0 | 0 | 0 |
| Cash | USD 273.90 | USD 7.48 | USD 1.00 |
| Utilisation | 0 % | 0 % | 0 % |
| **Supply APY** | **0.00 %** | 0.00 % | 0.00 % |
| **Borrow APY** | **2.02 %** (the model's floor at 0 % utilisation) | 2.02 % (borrowing paused) | 2.02 % (not borrowable) |
| Collateral factor | 0 % (not collateral) | 30 % | 50 % |
| Borrow cap | 200 USDC | 5.0082 WAVAX (borrowing paused) | 1 unit (not borrowable) |
| Cash floor | 50 USDC | 0 | 0 |
| Borrowable now | min(200 - 0, 273.95 - 50) = **USD 199.96** | 0 (paused) | 0 |
| Flags | borrow open, flash loans paused | `collateralOnly: true` (borrow paused) | `borrowable: false` (borrow paused, cap 1) |

`cashFloorUsd` is the controller's 50 USDC floor valued at the oracle price (USD 49.99), not a literal 50. Conventions: per-block rates from the market, compounded `((rate x blocksPerDay) + 1)^365 - 1` with the interest-rate model's `blocksPerYear` = 33,500,000 (0.941 s blocks); reserve factor 10 %. The model (`0xe5a8...6263`, jump-rate: base 2 %, slope 12.5 % up to the 80 % kink, jump slope 100 % above it) gives, for pUSDC as utilisation rises (APY; supply = borrow rate x utilisation x 90 %):

| Utilisation | 0 % | 20 % | 40 % | 60 % | 80 % | 90 % | 100 % |
|---|---|---|---|---|---|---|---|
| Borrow APY | 2.02 | 4.60 | 7.25 | 9.97 | 12.75 | 24.60 | 37.69 |
| Supply APY | 0.00 | 0.81 | 2.55 | 5.26 | 9.02 | 19.50 | 33.36 |

At the pilot's borrow cap (200 USDC against about 274 supplied) utilisation could reach about 73 %: supply APY about 7.7 %.

## 6. The JSON as produced (`build-public-json.py --out`, schemaVersion 1)

This is the output of the final code (run at 14:37 UTC, block 102,095,629, 82 read calls). Sections 1 to 5 were measured at about 13:30 UTC; in the hour between, AVAX rose from 5.98 to 6.23 and PHAR from 0.0288 to 0.0303, and the sAVAX vault's oracle-marked share price stepped from 1.01103 to 1.01168, so its fees APY reads **4.12 %** here against 3.11 % above (a 0.06 % move of the share price is 1 point of annualised APY on a 24-day window: another sign that these figures are noisy). PHAR APR 0.76 % and 0.40 %, DLMM fees null, are unchanged in substance. The public endpoint rate-limited the machine (HTTP 429, Retry-After 32 minutes) after the exploration, which is why this run is later; the job now fails fast on a long Retry-After instead of retrying inside the block window.

```json
{
  "schemaVersion": 1,
  "updatedAt": "2026-12-03T14:37:16Z",
  "chainId": 43114,
  "block": 102095629,
  "prices": {
    "pharUsd": 0.03027493,
    "avaxUsd": 6.23397,
    "usdcUsd": 0.999811
  },
  "markets": {
    "pUSDC": {
      "address": "0x0f7849CD9E54ffb027aacaEec82007cca9470098",
      "supplyApyPct": 0.0,
      "borrowApyPct": 2.0201,
      "totalSupplyUsd": 273.900663,
      "totalBorrowsUsd": 0.0,
      "cashUsd": 273.900749,
      "utilizationPct": 0.0,
      "borrowCapUsd": 199.962136,
      "cashFloorUsd": 49.990534,
      "borrowableNowUsd": 199.962136
    },
    "pWAVAX": {
      "address": "0x12f1F4Fc057a76f473B781ce2Fa88E55ef8581B1",
      "supplyApyPct": 0.0,
      "borrowApyPct": 2.0201,
      "totalSupplyUsd": 7.8052,
      "totalBorrowsUsd": 0.0,
      "cashUsd": 7.8052,
      "utilizationPct": 0.0,
      "borrowCapUsd": 31.220799,
      "cashFloorUsd": 0.0,
      "borrowableNowUsd": 0.0,
      "collateralOnly": true,
      "collateralFactorPct": 30.0
    },
    "bpPHAR-USDC": {
      "address": "0x696Cd6f727cD3D35DB22044b12cD2ffB41c6a667",
      "supplyApyPct": 0.0,
      "borrowApyPct": 2.0201,
      "totalSupplyUsd": 0.998554,
      "totalBorrowsUsd": 0.0,
      "cashUsd": 0.998554,
      "utilizationPct": 0.0,
      "borrowCapUsd": 1e-06,
      "cashFloorUsd": 0.0,
      "borrowableNowUsd": 0.0,
      "collateralFactorPct": 50.0,
      "borrowable": false,
      "underlyingVault": "0x278B1b625C74B1926C5F989ddE601f3C5Ba27f7D",
      "vaultTvlUsd": 16.975431
    }
  },
  "vaults": {
    "dlmmUsdcUsdt": {
      "address": "0x278B1b625C74B1926C5F989ddE601f3C5Ba27f7D",
      "tvlUsd": 16.975431,
      "depositCapUsd": 199.962136,
      "roomUsd": 182.986705,
      "sharePrice": 0.998743824,
      "feesApyPct": null,
      "pharAprPct": 0.3971,
      "pharCountsAsUserYield": false,
      "userApyPct": null,
      "windowDays": 16.9746,
      "notes": "window 17.0 days from the first deposit, 16 Nov 2026 15:13 UTC; short window (17.0 d < 30 d): annualised figures are extrapolations, not promises; share price changed -0.126 % since launch, inside the +-0.20 % NAV noise band: no fee income is distinguishable, fees APY not published; share price is an oracle-marked NAV (two Chainlink feeds) and moves by about 0.1 to 0.2 % between reads: over a short window it is noise, not income; the vault's price band is out of range now: no fees and no PHAR accrue until a re-centre; PHAR earned over the window 0.103624 (USD 0.0031 at 0.03027); claimed-or-pending, NOT yet user yield: the distributor is not live; pharCountsAsUserYield is false: userApyPct is the fees part only"
    },
    "savaxWavax": {
      "address": "0xe9a53f0077f9cf767a95Ce75Da483E906eE190E8",
      "tvlUsd": 18.595262,
      "depositCapUsd": 156.103997,
      "roomUsd": 137.508735,
      "sharePrice": 1.011683913,
      "feesApyPct": 4.1162,
      "pharAprPct": 0.7614,
      "pharCountsAsUserYield": false,
      "userApyPct": 4.1162,
      "windowDays": 24.0204,
      "notes": "window 24.0 days from the R3 live and seed deposited, 9 Nov 2026 14:07 UTC; short window (24.0 d < 30 d): annualised figures are extrapolations, not promises; share price is in WAVAX; the sAVAX half of the position appreciates with the staking rate, which is part of this figure and is not trading fee income; 0.947350 PHAR already sat in the vault at the anchor (accrued before launch) and is excluded; PHAR earned over the window 0.307342 (USD 0.0093 at 0.03027); claimed-or-pending, NOT yet user yield: the distributor is not live; pharCountsAsUserYield is false: userApyPct is the fees part only"
    }
  },
  "notes": [
    "PHAR price source: DefiLlama coins API (primary), PHAR/WAVAX legacy vAMM mid times the protocol AVAX price (cross-check)",
    "rates are per-block rates compounded daily over 365 days (Compound convention) with the interest rate model's blocksPerYear; supply APY is 0 while nothing is borrowed",
    "percentages are numbers (7.5 means 7.5 %); USD values are plain numbers; vault sharePrice is in units of the vault's deposit asset (USDC or WAVAX) per share",
    "pilot: caps and balances are tiny; yield figures are measured since launch on a few dollars and are not a forecast"
  ]
}
```

Schema (stable, version 1): top level `schemaVersion, updatedAt (ISO UTC), chainId, block, prices{pharUsd|null, avaxUsd, usdcUsd}, markets{pUSDC, pWAVAX, bpPHAR-USDC}, vaults{dlmmUsdcUsdt, savaxWavax}, notes[]`. Market keys: `address, supplyApyPct, borrowApyPct, totalSupplyUsd, totalBorrowsUsd, cashUsd, utilizationPct, borrowCapUsd (null when the controller cap is 0 = none), cashFloorUsd, borrowableNowUsd`; pWAVAX adds `collateralOnly, collateralFactorPct`; bpPHAR-USDC adds `collateralFactorPct, borrowable, underlyingVault, vaultTvlUsd`. Vault keys: `address, tvlUsd, depositCapUsd, roomUsd, sharePrice (deposit asset per share), feesApyPct|null, pharAprPct|null, pharCountsAsUserYield (bool), userApyPct|null, windowDays, notes (string)`. Percentages are plain numbers (7.5 = 7.5 %); USD plain numbers. Rules the writer enforces before it writes: all numbers finite; TVLs, caps and market USD fields not negative; prices avax and usdc positive; the flag boolean; `userApyPct == feesApyPct` while the flag is false; no missing key. On any failed required read (RPC, oracle price 0, a pToken or vault read) or failed validation the run exits 2 and **the existing file is left untouched** (the upload step does not run). Optional PHAR items degrade to `null` plus a note instead (PHAR price unavailable, harvest detected without log scan). Everything is read at one pinned block (head minus 2) so the numbers agree with each other.

`updatedAt` is the staleness signal for the frontend (show "data from ..." and hide APYs if older than about 36 hours).

## 7. Tests

`python3 -I -m unittest discover -s contracts/tools/avalanche-public-data/tests -v`: **31 tests, all pass** (offline; a canned-chain fake). They cover: annualisation (1 % over 365 d, half-year compounding, zero, negative, NaN and zero-window refusal), the APR formula, the per-block rate APY, the NAV noise band, the fees/PHAR split, the **flag logic** (false: fees only; true: fees + 90 % of PHAR; true with PHAR unmeasured: null), the oracle price scaling, the full build (markets, borrowable, vaults, PHAR excluding the pre-launch balance), the DefiLlama-down fallback to the on-chain vAMM price, min-window nulling, harvest detection with and without the log scan (and the negative bookkeeping refusal), a zero oracle price refusing, the address constants equal to `avalanche-pilot-addresses.json`, the validator rejecting NaN, negative TVL, a null price, a missing key, a non-boolean flag and a `userApyPct` that differs from fees while the flag is false, **the writer refusing a failed read and keeping the old file byte for byte (and leaving no temp file)**, an RPC error message that carries no URL, the SigV4 signer against AWS's documented example signature, and refusal of group-readable secret files.

## 8. Publishing: bucket facts, upload, CORS, schedule

**Bucket (found, not guessed).** The repo does not name one (only an `fra1` evidence-store plan in the Soroban research, which suggested `peridot-evidence-cash-2611`: that name returns 404). A signed `HEAD` with the credentials in `secrets/` shows **`peridot-evidence` in region `fra1`** (HTTP 200, listing works, objects under `stellar/...`; `avalanche/` is empty). Endpoint `https://fra1.digitaloceanspaces.com`; public URL after upload `https://peridot-evidence.fra1.digitaloceanspaces.com/avalanche/public-data.json`. The key is **bucket-limited** (account-wide `ListBuckets` and bucket-level `GetBucketCors` are AccessDenied). Settable by env (`SPACES_BUCKET`, `SPACES_REGION`) if you want another bucket. **Recommendation:** it is the evidence store (private, "restricted listing"). A public-read object in it works (the ACL is per object), but the daily job's key then has write and delete on the evidence too, and a CORS rule would be bucket-wide. A small dedicated public bucket (for example `peridot-public`, FRA1, CDN on, its own limited key) is cleaner; the scripts need only the two env values and the two key files changed.

**CORS: not there yet, almost certainly.** Anonymous `OPTIONS` with an Origin on the object URL returns 403 and no `access-control-allow-origin`; the bucket's CORS cannot be read with this key. Exact rule (also `cors.xml` and `cors.json` in the tool directory): origin `*`, methods `GET` and `HEAD`, allowed headers `*`, max age 3600. If the frontend origin is fixed, replace `*` by it. If the Spaces CDN is switched on, set the allowed origins in the CDN endpoint as well.

**Host.** Recommended: the **order-keeper Droplet 104.248.42.205**. Reasons: it is a systemd host with outbound HTTPS that already carries unattended services and is allowlisted by the existing host tools (`grant-deadman.sh` set), the job needs no chain key and no private RPC (about 80 read calls a day on the public endpoint; a private RPC only when the PHAR harvest scan is needed), and it adds no new machine. **Not verified:** that python3 (>= 3.8) and curl are present on that Droplet; the installer's read-only preflight checks both before it writes anything. The cost to weigh: it is a hot-key host (order keeper, DLMM keeper, later the range keeper), and the Spaces key there is **write and delete on the whole `peridot-evidence` bucket** (the key is bucket-limited, not prefix-limited). Use a dedicated public bucket with its own limited key and the exposure is the public file only; with the evidence bucket it is the evidence. The no-key alternative is a new 1 vCPU Droplet used only for this job.

**Schedule.** `peridot-public-data.timer`: `OnCalendar=*-*-* 00:15:00 UTC`, `Persistent=true`. The service builds, validates, and only then uploads; a failed read leaves yesterday's object in place. Credentials: `/etc/pilot/spaces-access-key` and `/etc/pilot/spaces-secret-key`, root, mode 600 (the installer pipes them from the two local files; the reader refuses group- or world-readable files). Unit hardening: `NoNewPrivileges`, `ProtectSystem=strict` with one writable directory, `ProtectHome`, `PrivateTmp`, address families limited to IP.

### Commands for the lead (run from the repo root, on the Mac, nothing here has been run for the write steps)

```bash
cd contracts/tools/avalanche-public-data
# 0. tests and a local dry run (no upload)
python3 -I -m unittest discover -s tests            # 31 tests
python3 -I build-public-json.py --out /tmp/public-data.json
# 1. review the file, then the one-time upload (typed word UPLOAD; validates the file first)
./upload-spaces.sh plan
./upload-spaces.sh check                            # read-only: bucket reachable, avalanche/ prefix listing
./upload-spaces.sh upload /tmp/public-data.json
./upload-spaces.sh verify                           # anonymous GET: 200, Cache-Control public, max-age=300, and whether CORS answers
# 2. CORS (bucket-wide; needs a key allowed to change bucket settings: with the bucket-limited key it will probably say AccessDenied, then use the panel)
./upload-spaces.sh cors-apply                       # typed word CORS; applies cors.xml
#    panel: Spaces > peridot-evidence > Settings > CORS Configurations > Add: Origin *, Methods GET, Allowed headers *, Max age 3600
#    aws cli (not installed on this Mac; with an account-wide key):
#    aws s3api put-bucket-cors --bucket peridot-evidence --endpoint-url https://fra1.digitaloceanspaces.com --cors-configuration file://cors.json
# 3. the daily timer on the order-keeper Droplet (typed word PUBLICDATA; never starts the service)
./install-daily-timer.sh plan
./install-daily-timer.sh apply
./install-daily-timer.sh status
./install-daily-timer.sh run-now                    # optional, typed RUNNOW: builds and uploads once on the host
```

**Flipping the PHAR flag is not a one-line change.** A live distributor means harvests (PHAR leaves the vaults for the Safe and then for the distributor), and after a harvest the PHAR figure can only be rebuilt from `Transfer(vault -> Safe)` logs. With the log scan off the job then publishes `pharAprPct = null` and therefore `userApyPct = null` (by design: no half answers). So the day the distributor is live and you accept that PHAR counts as user yield, in `/etc/pilot/public-data.env` on the host set **all three**: `PHAR_DISTRIBUTOR_LIVE=1`, `SCAN_HARVEST_CHUNK=10000`, and `AVALANCHE_MAINNET_RPC_URL=<your provider endpoint>` (the public endpoint allows only 100 blocks per `eth_getLogs`; make the file mode 600 once it holds the URL). The runner keeps `/var/lib/peridot-public/scan-state.json` (cumulative harvested PHAR per vault and a scan cursor) so each day scans only the new blocks; the cursor advances only after the JSON was written. Then `userApyPct` = fees + 90 % of PHAR and `pharCountsAsUserYield` is true. Untested against a real provider (not available here).

## 9. Reproduce the raw numbers

Public endpoint, read-only (`R=https://api.avax.network/ext/bc/C/rpc`): `cast call 0x278B...7f7D "totalSupply()(uint256)" --block 100487015`; `cast call 0xe9a5...90E8 "convertToAssets(uint256)(uint256)" 1000000000000000000 --block 99856067` (and without `--block`); `cast call 0x32E68C4b8Edc6d1F16E99EbA826B292FDC18daDC "getPendingRewards(address,uint256[])(uint256)" 0x278B...7f7D "[8388600,8388601,8388602]"`; `cast call 0xCB348abA8D8CE40a45353955ad63ca72095E152d "earned(address,uint256)(uint256)" 0x13A466998Ce03Db73aBc2d4DF3bBD845Ed1f28E7 485416 [--block 99856067]`; `cast call 0x13A4...28E7 "balanceOf(address)(uint256)" <vault or 0x80f4207e0810EA2C39B6C8387E5ffC6FF34dfB12>`; uncollected fees: `cast call 0x0B4478e810D48B5882D4019D435A2f864Bab4F39 "collect((uint256,address,uint128,uint128))(uint256,uint256)" "(485416,0xe9a5...90E8,340282366920938463463374607431768211455,340282366920938463463374607431768211455)" --from 0xe9a5...90E8` (a simulation: `eth_call` with a `from`, nothing is sent). The public endpoint rate-limits (HTTP 429) after a few hundred calls in a minute; the job backs off and retries.

## 10. Not verified / limits

- **The upload itself and the CORS write were not run** (instructed). The signer is verified against AWS's published example, and signed `HEAD`, `GET` list and `GET ?cors` calls against the real bucket worked (200, 200, 403); the signed `PUT` with `x-amz-acl: public-read` and `Cache-Control` is therefore untested against Spaces, and whether this bucket-limited key may set object ACLs is untested. `upload-spaces.sh verify` after the first upload answers both.
- **The timer was not installed** (instructed). The systemd unit syntax (`OnCalendar=... UTC`, hardening keys) was not run through `systemd-analyze` (no systemd on this Mac); the Droplet's python3 version and systemd version are checked by the installer's preflight.
- `--scan-harvests` (summing PHAR `Transfer(vault -> Safe)` logs) was exercised against a fake chain and one real 99-block `eth_getLogs` call on the public endpoint, not over a full window; it needs a provider endpoint for a month-long range.
- The sAVAX accretion split in 4.3 uses the position's token composition and the staking rate; the 0.06 % residual is not explained beyond "valuation".
- The windows are short and the pilot is USD 17 per vault: none of the percentages describes what a larger deposit would earn (the PHAR emissions are shared with the pools' other liquidity, and the DLMM vault earns only while in range).
- The DLMM `PharHarvested` ABI and the vault source were read from branch `feat/dlmm-rewards-boosted` (the deployed code is that branch's; the ABI JSON is not in `avalanche-pilot-abis/`). The selectors used are hard-coded in the script (the standard library has no keccak) and were produced with `cast sig`; the tool's tests and the live run exercise every one of them.
