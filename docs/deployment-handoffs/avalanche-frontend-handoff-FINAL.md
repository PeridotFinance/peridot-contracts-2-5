# Peridot Avalanche pilot: frontend handoff (FINAL, 3 Dec 2026)

Audience: the frontend developer and his AI agent. This file replaces, for the pilot frontend, the older handoffs: `avalanche-pilot-frontend-handoff.md`, `avalanche-bp-dlmm-market-frontend.md`, `avalanche-dlmm-vault-frontend-handoff.md` (a spec-stage file that lives on branch `feat/dlmm-rewards-boosted`), `avalanche-pilot-frontend-notes.md`, `avalanche-margin-frontend-handoff.md` and the frontend text in `avalanche-range-take-profit.md`. Where they disagree with this file, this file wins. Section 15 lists every statement of theirs that is outdated.

You need only three things besides this file: `avalanche-pilot-addresses.json` (the addresses), the ABI files in `avalanche-pilot-abis/` (listed in section 3), and a read-only RPC endpoint for chain 43114. No secret is needed to build or test the read side.

All "snapshot" numbers in this file were read from mainnet at **block 102,089,020 (3 Dec 2026, 13:11:18 UTC)** unless another block is named. They are for checking your own reads. They are not constants. Never hard-code a limit, a factor, a rate or a price: read it live (section 14 says which call).

## Table of contents

1. Status in one table, what is live and what is not
2. Config the app needs (addresses file, environment, placeholders)
3. ABI files and what each is for
4. The public daily JSON (schema v1, URL, cache, CORS, staleness, fallbacks)
5. Markets page, row by row (pUSDC, pWAVAX, bpPHAR-USDC, the two vaults)
6. Pricing states and the share-oracle wrapper
7. Lending flows (supply, collateral, borrow, repay, withdraw, the share market)
8. The DLMM vault screens (deposit, exits, guard, band)
9. The sAVAX/WAVAX vault screens
10. Margin 2x (open, add margin, repay, close, take-profit and stop-loss orders)
11. Range take-profit (preset 4 only): create, order card, cancel, finished, errors, interplay
12. PHAR claims
13. Pilot limits to show
14. Reference: every contract call, address key, decimals and error map
15. Corrections to the older handoffs
16. What changed since the last handoff
17. UI strings (exact)
18. Acceptance checklist (27 checks)
19. Do not do
20. Placeholders, open questions and the facts still to arrive

---

## 1. Status in one table

| Feature | State on 3 Dec 2026 | Frontend rule |
|---|---|---|
| Lending: pUSDC, pWAVAX | live | build |
| Lending: bpPHAR-USDC (Pharaoh DLMM USDC/USDt vault share, collateral only) | live since 26 Nov | build |
| Controller oracle is the share-oracle wrapper | live since 23 Nov | read prices from the controller's `oracle()` |
| Pharaoh DLMM USDC/USDt vault (ERC-4626, `pdUSDC`) | live, deposit cap 200 USDC | build |
| Pharaoh sAVAX/WAVAX vault (ERC-4626, `pPHAR-WAVAX`, R3 code) | live, deposit cap 25.04 WAVAX | build (new on the markets page) |
| Pharaoh CL USDC/USDt vault (`pPHAR-USDC`, R3 code) | **closed to deposits** (`depositCap()` is 1, `maxDeposit` 0); withdraw only | do not offer deposit (5.5) |
| Margin 2x long WAVAX | live since 11 Nov (block 100,015,218); positions 1 and 2 were opened and closed, `nextPositionId` is 3 | build |
| Order keeper (take-profit, stop-loss execution) | running since 11 Nov | say "best effort" |
| **Range take-profit (preset 4)** | **prepared, NOT deployed.** The ceremony runs before testing starts. No custodian address exists yet | build, hide while the config address is empty (section 11.1) |
| **Public daily JSON** | being produced by a parallel job; **URL not fixed yet** | build against the schema, hide APY while the URL is empty (section 4) |
| **PHAR distributor** | being prepared; **not live**; no address | build the claim screen behind a config address, hide while empty (section 12) |
| PHAR counts as user yield | false now (`pharCountsAsUserYield` in the JSON) | show the split, headline `userApyPct` |

Network: Avalanche C-Chain mainnet, chain id **43114**. A wallet on any other chain must be asked to switch before any read for that wallet or any write.

---

## 2. Config the app needs

Read every address from `avalanche-pilot-addresses.json`. Do not type an address into code. The keys used in this file:

| Config key | JSON path |
|---|---|
| controller | `lending.controller` |
| controller oracle (the wrapper) | `lending.oracle` (also `lending.shareOracleWrapper.address`); always confirm with `controller.oracle()` |
| pWAVAX, pUSDC, bpPHAR-USDC | `lending.markets["pWAVAX"].address`, `["pUSDC"]`, `["bpPHAR-USDC"]` |
| USDC, WAVAX | `lending.markets["pUSDC"].underlying`, `["pWAVAX"].underlying` |
| DLMM vault (underlying of bpPHAR-USDC) | `vault.dlmmVault.proxy` (equals `lending.markets["bpPHAR-USDC"].underlying`) |
| sAVAX/WAVAX vault | `vault.wavaxVault.proxy` |
| CL USDC/USDt vault (closed) | `vault.usdcVault.proxy` |
| margin executor, vault, quoter, risk engine, config, order registry, liquidator | `margin.executor`, `margin.vault`, `margin.quoter`, `margin.riskEngine`, `margin.config`, `margin.orderRegistry`, `margin.liquidator` |
| close adapter (v1 now; v2 after the ceremony) | `margin.closeAdapter` today. After the ceremony read `orderRegistry.adapter()` instead (section 11.9) |
| margin oracle (base oracle) | `margin.oracle` |

Everything that is not in the JSON (USDt, sAVAX, PHAR, xPHAR, the DLMM pool, the Pharaoh position manager, the WAVAX/USDC pool) must be read from the chain when needed: `dlmmVault.tokenX()`, `tokenY()`, `rewardToken()`, `pair()`; `rangeCustodian.xPhar()`, `.pool()`, `.positionManager()`. This file therefore contains no literal for them.

### 2.1 RANGE ADDRESSES (filled after the ceremony)

This is the single placeholder block for the range take-profit. **None of these addresses exists yet.** They are printed by stage 0 of the range ceremony and then written to `contracts/ceremony/range-addresses.env`. The ceremony owner will add the two that matter to `avalanche-pilot-addresses.json` under `margin.range` as `{"custodian": "0x...", "adapterV2": "0x..."}`. Until then the file has no `margin.range` key.

```
RANGE ADDRESSES (filled after the ceremony)
RANGE_CUSTODIAN        = (empty)   custodian proxy: the contract the app calls      -> margin.range.custodian
RANGE_ADAPTER_V2       = (empty)   close adapter v2 (registry points to it)          -> margin.range.adapterV2
RANGE_CUSTODIAN_IMPL   = (empty)   custodian implementation, do not call
RANGE_EXEC_IMPL        = (empty)   executor implementation, do not call
RANGE_RISK_IMPL        = (empty)   risk engine implementation, do not call
RANGE_LIQ_IMPL         = (empty)   liquidator implementation, do not call
RANGE_REG_IMPL         = (empty)   registry implementation, do not call
RANGE_STUB             = (empty)   emergency stub, never called by the app
```

The app reads `margin.range?.custodian ?? ""`. **If the value is empty, hide the whole range take-profit feature** (no button, no card, no text). Section 11.1 gives the second gate (a live read) that must also pass.

### 2.2 Other placeholders the app takes from config

| Key | Meaning | Empty means |
|---|---|---|
| `PUBLIC_DATA_URL` | URL of the public daily JSON (section 4) | skip the JSON, use live reads, show APY as "n/a" |
| `PHAR_DISTRIBUTOR` | PHAR distributor contract (section 12) | hide the claim screen, keep the deposit-screen disclosure with "distribution not live yet" |
| `DLMM_PROBE_HOLDER` | a wallet that holds at least 10 DLMM vault shares, for the exit probe (8.3) | skip the probe, show the hook caveat text permanently (open question 3) |

### 2.3 Minimal config object (TypeScript)

```ts
import addresses from "./avalanche-pilot-addresses.json";
const a: any = addresses;
export const cfg = {
  chainId: 43114,
  blocksPerYear: 33_500_000,                       // the rate model's constant, not 365*24*3600/2
  lending: a.lending, vault: a.vault, margin: a.margin,
  range: { custodian: a.margin?.range?.custodian ?? "", adapterV2: a.margin?.range?.adapterV2 ?? "" },
  publicDataUrl: process.env.NEXT_PUBLIC_PILOT_DATA_URL ?? "",
  pharDistributor: process.env.NEXT_PUBLIC_PHAR_DISTRIBUTOR ?? "",
  dlmmProbeHolder: process.env.NEXT_PUBLIC_DLMM_PROBE_HOLDER ?? "",
  rpcUrl: process.env.NEXT_PUBLIC_AVALANCHE_RPC_URL,   // never hard-code an endpoint or a key
};
```

---

## 3. ABI files (all in `avalanche-pilot-abis/`, bare JSON arrays)

| File | Use it on |
|---|---|
| `PeridottrollerAvalanche.json` | controller (the Unitroller proxy address) |
| `PErc20Delegator.json` | pWAVAX, pUSDC, bpPHAR-USDC. Pool-token custom errors are decoded with `PErc20Delegate.json` (not needed for calls) |
| `PharaohDlmmShareOracle.json` | the wrapper (`lending.oracle`) |
| `GuardedAvalanchePriceOracle.json` | `margin.oracle` (`getPrice(asset)`) |
| `PharaohLiquidityVaultR3.json` | the sAVAX/WAVAX vault and the closed CL USDC/USDt vault |
| **`PharaohDlmmVault.json` (NEW)** | the DLMM vault. Built from `contracts/vault-dlmm` on branch `feat/dlmm-rewards-boosted` (`out/PharaohDlmmVault.sol/PharaohDlmmVault.json`); the build's runtime bytecode equals the code of the live implementation (read through the proxy's implementation slot at block 102,089,020) byte for byte except the 4 constructor-set immutable slots, so the ABI is exact. Includes the custom errors |
| `IsolatedMarginExecutorUpgradeable.json`, `IsolatedMarginVaultUpgradeable.json`, `IsolatedMarginQuoter.json`, `IsolatedMarginRiskEngineUpgradeable.json`, `IsolatedMarginConfigUpgradeable.json`, `IsolatedMarginLiquidatorUpgradeable.json` | margin stack |
| `MarginOrderRegistry.json` | take-profit and stop-loss registry (current, unchanged for users) |
| **`MarginOrderRegistryV2.json` (NEW)** | the existing registry ABI plus `initializeV2(address)` and event `AdapterSet(address)` that the range ceremony adds. **Hand-merged from the source in `contracts/range-tp/src/engine/MarginOrderRegistry.sol`, not compiler output** (no build of that source exists in `out/`). Admin only; the app does not call them. Use the old file unless you decode ceremony transactions |
| `AvalancheMarginCloseAdapter.json` | close adapter (v1 and v2 share the user-facing functions) |
| **`RangeTakeProfit.json` (NEW)** | the range custodian |
| `SimpleFlashLoanVault.json`, `IsolatedMarginSwapModule.json` | not called by the app; errors only |

Provenance of `RangeTakeProfit.json`: the `abi` array of `contracts/range-tp/out/RangeTakeProfit.sol/RangeTakeProfit.json`, 58 entries. The source file `src/RangeTakeProfit.sol` equals the one on branch `feat/range-take-profit` at commit `2f9c073bcb544a29b9dba2beed404475810a50f4` (byte comparison), and the function, event and error lists of the ABI match the source. The ABI of the stub (`RangeTakeProfitStub`) is the same plus the error `StubOnlyReturnsLiquidity()`; add that fragment to your error decoder (11.8). **Re-copy the file from the final committed build after the ceremony if the ceremony owner says the source changed.**

Extra fragments you must add (ethers v5 accepts human-readable strings mixed with JSON). `rangeCustodian()` is the read behind gate 2 of section 11.1; the risk engine ABI file in this folder is the pre-ceremony one and does not contain it:

```
error BorrowPeridottrollerRejection(uint256 errorCode)
error MintPeridottrollerRejection(uint256 errorCode)
error RedeemPeridottrollerRejection(uint256 errorCode)
error RepayBorrowPeridottrollerRejection(uint256 errorCode)
error BorrowCashNotAvailable()
error RedeemTransferOutNotPossible()
error StubOnlyReturnsLiquidity()
function rangeCustodian() view returns (address)   // on the risk engine (and the executor) AFTER the range ceremony; NOT in the shipped risk engine ABI file; reverts before the ceremony
function slot0() view returns (uint160 sqrtPriceX96, int24 tick, uint16, uint16, uint16, uint24, bool)   // Pharaoh pool, for the range order card
function token0() view returns (address)
function token1() view returns (address)
```

Plain ERC-20 `approve`, `allowance`, `balanceOf`, `decimals`: use a generic ERC-20 ABI.

---

## 4. The public daily JSON

### 4.1 Where it is and when it updates

| Item | Value |
|---|---|
| Host | DigitalOcean Spaces bucket, folder `avalanche/` |
| URL | `https://peridot-evidence.fra1.digitaloceanspaces.com/avalanche/public-data.json` (bucket `peridot-evidence`, region `fra1`, file `avalanche/public-data.json`; found by the job on 3 Dec 2026). **The bucket may change** (the job recommends a dedicated public bucket, decision pending), so the URL is config: `PUBLIC_DATA_URL`, never hard-coded. Object ACL `public-read`, `Content-Type: application/json`, `Cache-Control: public, max-age=300`. **The file is not uploaded yet**: until the operator uploads it, the URL answers 404 and the app behaves exactly as in the "unavailable" state (4.5) |
| Cadence | written daily at **00:15 UTC** |
| `Content-Type` | `application/json` |
| Caching | The upload tool is set to send `Cache-Control: public, max-age=300` (5 minutes). The file changes once a day. Fetch it with the browser default cache plus revalidation (`fetch(url, { cache: "no-cache" })`, which sends `If-None-Match` and costs a 304 when nothing changed) on page load and then at most every 10 minutes. Do not add a cache-busting query string on every request. Keep the last good copy in memory (and optionally `localStorage`) and use it only while it passes the staleness rule (4.4) |
| CORS | The bucket must answer `GET` with `Access-Control-Allow-Origin` for the frontend origin(s). This is an operator task on the bucket (open question 6). The frontend treats a CORS error, a network error, a non-200 status, invalid JSON, `schemaVersion` other than 1, or `chainId` other than 43114 exactly like "unavailable". It never shows an error page for this |
| Auth | none, public read, no cookies. Do not send credentials (`credentials: "omit"`) |

### 4.2 Schema, version 1

Percentages are plain numbers: `7.5` means 7.5 percent. USD fields are numbers in US dollars. These can be `null`: `prices.pharUsd`, `feesApyPct`, `pharAprPct`, `userApyPct` and `borrowCapUsd` (null when the controller cap is 0, meaning no cap). Treat `null` as "n/a", never as 0. The generator (`contracts/tools/avalanche-public-data/build-public-json.py`, read 3 Dec 2026) refuses to write a file when a read fails or validation fails and leaves the previous file in place, so a broken day shows up as a growing `updatedAt` age (4.4), not as a bad file.

```json
{
  "schemaVersion": 1,
  "updatedAt": "<ISO 8601 UTC>",
  "chainId": 43114,
  "block": 0,
  "prices": { "pharUsd": null, "avaxUsd": 0, "usdcUsd": 0 },
  "markets": {
    "pUSDC": {
      "address": "0x..", "supplyApyPct": 0, "borrowApyPct": 0, "totalSupplyUsd": 0, "totalBorrowsUsd": 0,
      "cashUsd": 0, "utilizationPct": 0, "borrowCapUsd": 0, "cashFloorUsd": 50, "borrowableNowUsd": 0
    },
    "pWAVAX": {
      "address": "0x..", "supplyApyPct": 0, "borrowApyPct": 0, "totalSupplyUsd": 0, "totalBorrowsUsd": 0,
      "cashUsd": 0, "utilizationPct": 0, "borrowCapUsd": 0, "cashFloorUsd": 0, "borrowableNowUsd": 0,
      "collateralOnly": true, "collateralFactorPct": 30
    },
    "bpPHAR-USDC": {
      "address": "0x..", "supplyApyPct": 0, "borrowApyPct": 0, "totalSupplyUsd": 0, "totalBorrowsUsd": 0,
      "cashUsd": 0, "utilizationPct": 0, "borrowCapUsd": 0, "cashFloorUsd": 0, "borrowableNowUsd": 0,
      "collateralFactorPct": 50, "borrowable": false, "underlyingVault": "0x278B...", "vaultTvlUsd": 0
    }
  },
  "vaults": {
    "dlmmUsdcUsdt": {
      "address": "0x..", "tvlUsd": 0, "depositCapUsd": 0, "roomUsd": 0, "sharePrice": 0,
      "feesApyPct": 0, "pharAprPct": 0, "pharCountsAsUserYield": false, "userApyPct": 0,
      "windowDays": 0, "notes": ""
    },
    "savaxWavax": { "same keys as dlmmUsdcUsdt": "" }
  },
  "notes": []
}
```

Reading rules per field:

| Field | Meaning and how the app uses it |
|---|---|
| `updatedAt` | when the file was produced; drives the staleness rule (4.4). Show it as "Updated {relative time}" in the footer of the markets table |
| `block` | the chain block the numbers were read at; display only in a tooltip or the footer |
| `prices.*` | USD per token. `pharUsd` is `null` when no price source exists: then show no USD value for PHAR anywhere |
| `markets.*.address` | must equal the address from the addresses file. If it does not, ignore that market's block and use live reads (and log a warning) |
| `supplyApyPct`, `borrowApyPct` | the lending rates the table shows, **compounded daily** (Compound convention): `((ratePerBlock/1e18 * blocksPerYear/365) + 1)^365 - 1`, in percent, with `blocksPerYear` read from the interest rate model (33,500,000) |
| `utilizationPct` | 0 to 100 |
| `borrowCapUsd`, `cashFloorUsd`, `borrowableNowUsd` | the pilot limits and what can be borrowed now |
| `collateralOnly`, `collateralFactorPct`, `borrowable` | label inputs (5.2, 5.3). These can also be read live; if both disagree, trust the live read and refresh |
| `vaults.*.tvlUsd` | the vault's own TVL (all depositors) |
| `vaults.*.roomUsd` | cap minus assets, floored at 0 |
| `vaults.*.sharePrice` | asset units per share, expected to equal `convertToAssets(10^decimals) / 10^decimals` (confirm against the measurement document) |
| `feesApyPct` | the compounded annualised change of the vault share price from the launch block to the data block, `(priceNow/priceStart)^(365/windowDays) - 1`. **`null` when `windowDays` is below the job's minimum (14 days) or when the change is inside the vault's NAV noise band** (0.20 percent for the DLMM vault, whose share price is oracle-marked and moves by 0.1 to 0.2 percent between reads). At the snapshot the DLMM share price is 0.998743 against a launch NAV of 1.0, which is inside the band, so **`n/a` is the expected state for the DLMM fees APY today**, not an error |
| `pharAprPct` | simple (non-compounded) annualised rate of the PHAR the vault earned over the window, valued at `prices.pharUsd`, divided by the average TVL. It is **before** the depositors' share. `null` when no PHAR price exists or the window is below the minimum. Never present it as what the user earns |
| `pharCountsAsUserYield` | `false` until the PHAR distributor is live. When false, `userApyPct` does not include PHAR |
| `userApyPct` | **the headline number.** Equals `feesApyPct` while `pharCountsAsUserYield` is false (the job validates this); when the flag is true it is `feesApyPct + 0.90 * pharAprPct` (90 percent is the default depositor share). `null` whenever `feesApyPct` is null. The frontend never adds or recomputes it |
| `windowDays` | days **since launch** (the vault's first deposit: 16 Nov 2026 for the DLMM vault, 9 Nov 2026 for the sAVAX/WAVAX vault), not a trailing window. Always shown next to the APY |
| `notes` | **vault `notes` is one string** (the job joins its notes with `; `); **root `notes` is an array of strings**. Tolerate either shape on both. Show the vault string (split on `; ` into lines) in a collapsible "How this is measured" box, as plain text, escaped. Never render HTML |

The definitions were checked against the yield measurement document `avalanche-vault-yield-measurement-20261203.md` (method, raw numbers, caveats). `pharUsd` comes from the DefiLlama coins API with an on-chain PHAR/WAVAX pool cross-check (3 Dec: 0.0288 DefiLlama, 0.0287 on-chain; it can be `null`). **Measured values at 3 Dec 2026 (block 102,095,629), for layout and test data only, never hard-code them:** DLMM vault TVL USD 16.98, share price 0.998744, `feesApyPct` null, `pharAprPct` 0.40, `userApyPct` null, window 17.0 days, band out of range. sAVAX/WAVAX vault TVL USD 18.60, `feesApyPct` 4.12 (about two thirds of it is sAVAX staking accretion, swap fees only about 0.5 %/yr), `pharAprPct` 0.76, `userApyPct` 4.12, window 24.0 days. pUSDC supply 0.00 %, borrow 2.02 %, supplied USD 273.9, borrowable USD 199.96, `cashFloorUsd` 49.99 (not a literal 50; show it as returned). pWAVAX `collateralOnly` true, CF 30 %. bpPHAR-USDC CF 50 %, not borrowable, `vaultTvlUsd` 16.98. The app labels the numbers exactly as in section 17 and never derives or converts them. A real sample file: `docs/deployment-handoffs/avalanche-public-data-sample.json` (use it as a test fixture).

### 4.3 What each field feeds

| Screen element | Source |
|---|---|
| pUSDC supply APY and borrow APY | `markets.pUSDC.supplyApyPct`, `borrowApyPct` |
| pUSDC TVL, borrowed, cash, utilisation, borrow cap, cash floor, "borrowable now" | `totalSupplyUsd`, `totalBorrowsUsd`, `cashUsd`, `utilizationPct`, `borrowCapUsd`, `cashFloorUsd`, `borrowableNowUsd` |
| pWAVAX label | `markets.pWAVAX.collateralOnly`, `collateralFactorPct` |
| bpPHAR-USDC market TVL | `markets["bpPHAR-USDC"].totalSupplyUsd` |
| bpPHAR-USDC vault TVL | `markets["bpPHAR-USDC"].vaultTvlUsd` (also `vaults.dlmmUsdcUsdt.tvlUsd`; they must agree, the vault block wins) |
| DLMM measured APY, split, window | `vaults.dlmmUsdcUsdt.userApyPct`, `feesApyPct`, `pharAprPct`, `pharCountsAsUserYield`, `windowDays` |
| sAVAX/WAVAX vault TVL, cap, room, share price, APY | `vaults.savaxWavax.*` |
| USD conversions of WAVAX amounts | `prices.avaxUsd` (live fallback: oracle) |

### 4.4 Staleness rule

Let `age = now - Date.parse(updatedAt)`.

* `age <= 36 h`: use the file. Show nothing special.
* `age > 36 h`, or `updatedAt` missing, in the future by more than 10 minutes, or unparsable: show the badge **"Data delayed"** on every number that came from the file, **fall back to live chain reads for everything that has one** (4.5), and show "n/a" for the fields that have none (the three APY fields, `windowDays`, `pharUsd`).
* A cheap sanity check that is allowed but optional: compare the file's `block` with the chain head; if the file claims a block newer than the head, treat it as invalid.

The check runs on every render of the markets page, not only at fetch time (a tab that stays open for two days must flip to "Data delayed").

### 4.5 Fallback to chain reads, field by field

`unit` below: pUSDC raw is USDC with 6 decimals, pWAVAX underlying raw is WAVAX with 18 decimals. `price(M)` is `controller.oracle()` then `getUnderlyingPrice(M)`; USD per whole token is `price / 10^(36 - underlyingDecimals)`. A price of 0 means "unavailable" (never free): the dependent USD fields become "n/a".

| JSON field | Live equivalent |
|---|---|
| `prices.avaxUsd` | `getUnderlyingPrice(pWAVAX) / 1e18` |
| `prices.usdcUsd` | `getUnderlyingPrice(pUSDC) / 1e30` |
| `prices.pharUsd` | **no on-chain source.** "n/a" |
| `markets.X.supplyApyPct`, `borrowApyPct` | `((rate/1e18 * bpy/365) + 1)^365 - 1`, times 100, with `rate = X.supplyRatePerBlock()` (or `borrowRatePerBlock()`) and `bpy = 33,500,000` (confirm with `interestRateModel().blocksPerYear()`). This is the same compounded definition the generator uses. At the snapshot the borrow rate gives 2.02 percent (2.00 percent simple) |
| `totalSupplyUsd` | `X.totalSupply() * X.exchangeRateStored() / 1e18` (underlying raw) divided by `10^dec`, times the underlying USD price. For bpPHAR-USDC the underlying is a vault share worth `getUnderlyingPrice` as above |
| `totalBorrowsUsd`, `cashUsd` | `X.totalBorrows()`, `X.getCash()`, same conversion |
| `utilizationPct` | `borrows * 100 / (cash + borrows - reserves)`, 0 when the denominator is 0 (`reserves` is `X.totalReserves()`) |
| `borrowCapUsd` | `controller.borrowCaps(X) / 10^dec * price`; `null` when the cap is 0 (unlimited) |
| `cashFloorUsd` | `controller.borrowCashFloor(X) / 10^dec * price` |
| `borrowableNowUsd` | `max(0, min(cap - borrows, cash - floor)) / 10^dec * price` (the generator's formula; the controller's own test is strict `<`, so the real last unit is one raw unit lower, which you may subtract). 0 when `borrowGuardianPaused(X)` is true |
| `collateralOnly` (pWAVAX) | `controller.borrowGuardianPaused(pWAVAX)` |
| `collateralFactorPct` | `controller.markets(X).collateralFactorMantissa / 1e16` |
| `borrowable` (bpPHAR-USDC) | `!controller.borrowGuardianPaused(bp)` and the borrowable amount above is greater than 0 |
| `underlyingVault` | `bp.underlying()` |
| `vaultTvlUsd`, `vaults.*.tvlUsd` | `vault.totalAssets() / 10^dec` times the asset USD price (DLMM: USDC; sAVAX/WAVAX: WAVAX) |
| `depositCapUsd` | `vault.depositCap() / 10^dec` times the asset price. A cap of 0 in the R3 vault would mean no cap (not the case) |
| `roomUsd` | `max(0, depositCap - totalAssets) / 10^dec` times the asset price |
| `sharePrice` | `vault.convertToAssets(10^dec) / 10^dec` (for the DLMM vault it can revert when a feed is bad: show "price unavailable") |
| `feesApyPct`, `pharAprPct`, `userApyPct`, `windowDays`, `notes` | **no on-chain source for the app.** The job needs the launch block's share price and the PHAR harvest history. The state is "n/a" (string in section 17). Do **not** invent a formula, do not use `sharePrice` history you collected yourself as a replacement, do not show a forecast |
| `pharCountsAsUserYield` | no source: treat as `false` |

### 4.6 A test fixture (structure only; the numbers are FIXTURE values, not measurements)

Use it in unit tests and storybook. Addresses are filled from the addresses file at runtime.

```json
{
  "schemaVersion": 1, "updatedAt": "2026-12-03T00:15:07Z", "chainId": 43114, "block": 102070000,
  "prices": { "pharUsd": null, "avaxUsd": 5.99, "usdcUsd": 1.0 },
  "markets": {
    "pUSDC": { "address": "<pUSDC>", "supplyApyPct": 0, "borrowApyPct": 2.0, "totalSupplyUsd": 273.95, "totalBorrowsUsd": 0,
      "cashUsd": 273.95, "utilizationPct": 0, "borrowCapUsd": 200, "cashFloorUsd": 50, "borrowableNowUsd": 199.99 },
    "pWAVAX": { "address": "<pWAVAX>", "supplyApyPct": 0, "borrowApyPct": 2.0, "totalSupplyUsd": 7.5, "totalBorrowsUsd": 0,
      "cashUsd": 7.5, "utilizationPct": 0, "borrowCapUsd": 30, "cashFloorUsd": 0, "borrowableNowUsd": 0,
      "collateralOnly": true, "collateralFactorPct": 30 },
    "bpPHAR-USDC": { "address": "<bp>", "supplyApyPct": 0, "borrowApyPct": 2.0, "totalSupplyUsd": 1.0, "totalBorrowsUsd": 0,
      "cashUsd": 1.0, "utilizationPct": 0, "borrowCapUsd": 0, "cashFloorUsd": 0, "borrowableNowUsd": 0,
      "collateralFactorPct": 50, "borrowable": false, "underlyingVault": "<dlmm vault>", "vaultTvlUsd": 16.98 }
  },
  "vaults": {
    "dlmmUsdcUsdt": { "address": "<dlmm vault>", "tvlUsd": 16.98, "depositCapUsd": 200, "roomUsd": 183.02, "sharePrice": 0.998743,
      "feesApyPct": 1.2, "pharAprPct": 9.0, "pharCountsAsUserYield": false, "userApyPct": 1.2, "windowDays": 14, "notes": "FIXTURE" },
    "savaxWavax": { "address": "<wavax vault>", "tvlUsd": 17.86, "depositCapUsd": 150, "roomUsd": 132.2, "sharePrice": 1.011034,
      "feesApyPct": 3.1, "pharAprPct": 0, "pharCountsAsUserYield": false, "userApyPct": 3.1, "windowDays": 14, "notes": "FIXTURE" }
  },
  "notes": ["FIXTURE: invented APY and window values; the real values come from the measurement job"]
}
```

---

## 5. Markets page, row by row

The markets page is a table. Each row reads the JSON first, the chain second (4.5), and applies the rules below. Every string is in section 17 with its key.

### 5.1 pUSDC (supply and borrow USDC)

Columns: Supply APY, Borrow APY, TVL (supplied), Borrowed, Utilisation, Available to borrow.

**Supply APY.** Value `markets.pUSDC.supplyApyPct` (live: `supplyRatePerBlock * 33.5M / 1e18`). Format with two decimals and a percent sign.

* **When utilisation is 0 or the supply rate is 0** (`supplyRatePerBlock() == 0`, or `utilizationPct == 0`, or `totalBorrows == 0`): show exactly **`0.00%`** with the tooltip **`Rises as USDC is borrowed`** (key `usdc.supplyApy.zeroTip`). Show a small info icon next to the number that opens the tooltip on hover and on tap. This is the state today: `totalBorrows` is 0, `supplyRatePerBlock` is 0 (snapshot).
* When the rate is above 0 but the formatted value would round to `0.00%` (below 0.005 percent): show `<0.01%` and no tooltip.
* Otherwise show the number with no tooltip.
* Never show a stale or estimated rate to "make the market look alive". The borrow APY (2.02% compounded at the snapshot; the per-block rate 597,014,925 is 2.00% simple) is shown as the file gives it.

Why it is zero: lenders earn the borrowers' interest, and nobody has borrowed. Supplied snapshot: 273.95 USDC, cash 273.95 USDC, borrows 0.

Borrow side: "Available to borrow" is `markets.pUSDC.borrowableNowUsd` (live formula in 4.5). Snapshot: cap 200 USDC, cash floor 50 USDC, so market-wide about 199.99 USDC before the user's own collateral.

### 5.2 pWAVAX (collateral only)

Show **`Collateral only, CF 30%`** in the rate column and nothing in the APY column. Build it as `Collateral only, CF ${cf}%` with `cf` from `controller.markets(pWAVAX).collateralFactorMantissa / 1e16` (or `markets.pWAVAX.collateralFactorPct`), formatted without decimals when it is a whole number (30), one decimal otherwise. **Read both the collateral factor and the pause flag live; do not hard-code 30 or "collateral only".**

* Condition for the label: `controller.borrowGuardianPaused(pWAVAX) == true` (JSON `collateralOnly`). Snapshot: true, CF `3e17`.
* If the flag is false (WAVAX borrowing was opened): drop the label, show the normal supply APY and borrow APY of a market, and show a **warning banner on the margin screen** and disable opening new margin positions (margin is long-only only while WAVAX borrowing is paused; rule in 10.2). This is not expected.
* WAVAX deposits earn nothing while nobody can borrow WAVAX. The screen says "collateral", never "supply" or "earn".
* The "Borrow" action on pWAVAX is disabled and says `Borrowing WAVAX is paused`.

### 5.3 bpPHAR-USDC (the DLMM row)

This row is the pUSDC-style market whose underlying is the Pharaoh DLMM USDC/USDt vault share, plus the vault itself.

Label: **`Collateral only, CF 50%`** (same builder as 5.2, factor from `controller.markets(bp).collateralFactorMantissa`, snapshot `5e17`), sub-label `Pharaoh DLMM USDC/USDt vault share`. It cannot be borrowed (`borrowGuardianPaused(bp)` true, `borrowCaps(bp)` is 1): hide any borrow action.

**TVL, two numbers side by side (new).**

| Label | Value | Source |
|---|---|---|
| `Market TVL` | the vault shares supplied to this market, in USD | `markets["bpPHAR-USDC"].totalSupplyUsd`; live `bp.totalSupply() * bp.exchangeRateStored() / 1e18` shares raw (6 decimals) times `wrapper.getShareUsdPrice() / 1e18`. Snapshot: 1,000,000 raw = 1.0 share = about USD 1.00 (only the permanent seed) |
| `Vault TVL` | all USDC in the DLMM vault, including shares held outside the market | `vaults.dlmmUsdcUsdt.tvlUsd` or `markets["bpPHAR-USDC"].vaultTvlUsd`; live `vault.totalAssets() / 1e6` times the USDC price. Snapshot: 16.978645 USDC |

Add the one-line note `Market TVL is the part of the vault supplied as collateral here. Vault TVL is everything in the vault.` (key `dlmm.tvl.note`) under the two numbers. Also show the cap: `Vault cap 200 USDC, room {room}` from `depositCap()` and `totalAssets()` (snapshot room 183.02 USDC; `maxDeposit` 183.02).

**Measured APY, with the split (new).** Headline from `vaults.dlmmUsdcUsdt.userApyPct`:

```
{userApyPct}%   measured APY            <- headline, large
Trading fees {feesApyPct}%
PHAR rewards (distribution not live yet) {pharAprPct}%      <- when pharCountsAsUserYield is false
PHAR rewards {pharAprPct}%                                    <- when pharCountsAsUserYield is true
Measured over {windowDays} days since launch. Not a promise; it can change or be negative.
```

Rules:

1. **Headline always equals `userApyPct`.** Never add `feesApyPct + pharAprPct` yourself. When `pharCountsAsUserYield` is `false`, `userApyPct` is the part a depositor can count on today and PHAR is shown only as information, in the second style (muted colour, the full label `PHAR rewards (distribution not live yet)`). When it becomes `true` the file's `userApyPct` includes the depositor share of PHAR and the label changes to `PHAR rewards` (the exact strings are keys `apy.phar.notLive` and `apy.phar.live`).
2. Why: PHAR is harvested by the vault and forwarded to the protocol Safe. Depositors receive their share only through the separate PHAR distributor (section 12). Until it is live, PHAR is not yet income of the depositor.
3. A negative number is shown as it is with a minus sign (`-0.40%`). `null` is shown as `n/a` (key `apy.na`), **on the headline and on each split line separately**: a null `feesApyPct` (the expected state for the DLMM vault today, see 4.2) gives the headline `n/a` while a non-null `pharAprPct` is still shown on its own information line. Do not hide the split lines because the headline is `n/a`.
4. `windowDays` is always shown. If `windowDays < 30`, add the chip `short window` next to it (the generator's own note uses the same 30-day line: annualised figures over a short window are extrapolations).
5. If the vault is paused, the guard is unsafe or latched, or the band is out of range (section 8), keep the APY as the file gives it (it is a past measurement) and add the state banner of section 8 under it. Do not hide the number and do not rewrite it.
6. If the file is stale (4.4) or missing, show `n/a` plus `Data delayed` (when stale).
7. Do not present `pharAprPct` as what the user earns: depositors receive their share of PHAR (`userBps`, default 90 percent, set per distribution) only through the distributor. The headline is `userApyPct`.
8. **This supersedes the old rules** "no APY, APR or projected earnings of any kind" (`avalanche-pilot-frontend-handoff.md` 4b and 4d, `avalanche-dlmm-vault-frontend-handoff.md` rule 1). The only return number the app may show is the measured JSON value, with its window and the "not a promise" line. The app still never computes, extrapolates or forecasts one itself, and never shows a number for a window it does not have (open question 5).

### 5.4 The sAVAX/WAVAX vault row

A vault row, not a lending market. Columns: Vault name `Pharaoh sAVAX/WAVAX vault`, Measured APY (same block as 5.3 with the vault's own `vaults.savaxWavax` fields), TVL (`tvlUsd`, and in WAVAX from `totalAssets()`), Cap and room, Share price. The row opens the vault screen of section 9. Snapshot: `totalAssets` 2.980976 WAVAX, `depositCap` 25.040864 WAVAX, `maxDeposit` 22.059888 WAVAX, share price 1.011034 WAVAX per share, `paused` false.

### 5.5 The closed CL USDC/USDt vault (`pPHAR-USDC`)

This older vault (name `Peridot Pharaoh USDC/USDt Vault`, 6 decimals, ABI `PharaohLiquidityVaultR3.json`) was closed on 11 Nov 2026 by setting its deposit cap to 1 raw unit. Snapshot: `depositCap` 1, `totalAssets` 29.888255 USDC, `maxDeposit` 0, `paused` false.

* **Do not offer deposit.** Do not list it as a market.
* Show a card only when the connected wallet holds shares (`balanceOf(user) > 0`): title `Closed to new deposits`, the position (`previewRedeem(balance)` USDC) and a **Withdraw** button (`redeem(shares, user, user)` with gas limit 4,000,000, error map 9.4).
* Open question 1: hide it completely for wallets without shares (default above) or keep a closed row visible.

### 5.6 Column order and empty states

Order of rows: pUSDC, pWAVAX, bpPHAR-USDC (with the DLMM vault inside the same group), sAVAX/WAVAX vault. If a read fails for one row, show `n/a` in that row's cells and keep the others. Footer: `Updated {time}` from the file, or `Live data` when the page used chain reads only, plus `Pilot: limits are small on purpose.` (section 13).

---

## 6. Pricing states and the share-oracle wrapper

The controller's oracle is the wrapper `PharaohDlmmShareOracle` (address in `lending.oracle`). It forwards the WAVAX and USDC prices to the guarded oracle and prices the DLMM share market itself. Three states, read from `wrapper.shareState()` which returns `(liveAssetsPerShare, storedAssetsPerShare, storedAt, usingFallback, fallbackSecondsLeft)` and `wrapper.getUnderlyingPrice(market)`:

| State | Condition | UI |
|---|---|---|
| Normal | `usingFallback == false` and `getUnderlyingPrice(bp) > 0` | nothing |
| Fallback | `usingFallback == true` | banner `Share price in fallback mode (vault feed outage), borrow power reduced. About {h} hours left.` with `h = fallbackSecondsLeft / 3600`. Borrow power on share collateral is about 3 percent lower, liquidation keeps working |
| Price 0 | `getUnderlyingPrice(bp) == 0` | banner `Pricing unavailable for the DLMM share market.` Disable borrow, withdraw and exit actions of every account that has entered the share market (they revert with controller code 13, PRICE_ERROR). Repay still works |

Notes: `fallbackSecondsLeft` is only meaningful when `usingFallback` is true (snapshot: false, 76,150 left of the 24-hour window, `storedAt` 3 Dec 10:20:28 UTC). The share price is a vault NAV marked by the oracle, not the exit price; label it `Vault NAV`. The operator pokes the stored value every 6 hours; the app never needs to. **If the app ever sends `wrapper.poke()`, send it with an explicit gas limit of 400,000.** `eth_estimateGas` returns a starved amount at which `poke()` silently stores nothing (needs about 150,000 to 170,000). Normal user actions (mint, borrow, redeem) are simulated with `eth_call` before sending: a price that cannot be read makes them revert, not silently succeed.

An account that has entered the bpPHAR-USDC market is affected by the share price in every market. Offer "enter" only together with a supply, and keep the banner visible on every screen of such an account whenever the state is not Normal.

---

## 7. Lending flows (exact calls)

Let `P` be the pToken address. Pool-token calls use `PErc20Delegator.json`; custom reverts are decoded with the fragments in section 3. All amounts are raw integers in the underlying's decimals (USDC 6, WAVAX 18, DLMM share 6). `redeem` takes pToken raw (8 decimals). Native AVAX is not accepted: wrap with WAVAX `deposit()` first.

| Action | Transactions in order |
|---|---|
| Supply USDC | `USDC.approve(pUSDC, amount)` if `allowance < amount`; `pUSDC.mint(amount)` |
| Withdraw USDC | `pUSDC.redeemUnderlying(amount)` or `redeem(pTokens)`. Max redeemable `min(balanceUnderlying, getCash)`. "Withdraw all": `redeem(balanceOf(user))` |
| WAVAX as collateral | optional `WAVAX.deposit{value}`; `WAVAX.approve(pWAVAX, amount)`; `pWAVAX.mint(amount)`; `controller.enterMarkets([pWAVAX])` if `checkMembership(user, pWAVAX)` is false |
| Withdraw WAVAX | `pWAVAX.redeemUnderlying(amount)` or `redeem`. Reverts `RedeemPeridottrollerRejection(4)` when it would put a borrower in shortfall |
| Borrow USDC | `pUSDC.borrow(amount)` (borrow auto-enters pUSDC). Pre-check: min of the market headroom (5.1, `borrowableNowUsd`) and the user's liquidity (`getAccountLiquidity` USD 1e18 divided by the USDC price, shown about 1 to 2 percent lower) |
| Repay | `USDC.approve(pUSDC, amount)`; `pUSDC.repayBorrow(amount)` |
| Repay all | `pUSDC.repayBorrow(2^256-1)` after approving **more** than `borrowBalanceStored` (for example plus 0.1 percent). Never send the stored balance as "repay all": it leaves dust |
| Supply DLMM shares as collateral | (1) deposit USDC to the DLMM vault (8.2) to get shares; (2) `shares.approve(bp, amount)`; (3) `bp.mint(amount)`; (4) `controller.enterMarkets([bp])`. Borrow USDC against it: `pUSDC.borrow` |
| Withdraw from the share market | repay, `bp.redeem(pTokens)`, then vault `redeem` (8.2) |

Reads (all `view`): user supply `balanceOf * exchangeRateStored / 1e18`; borrow `borrowBalanceStored(user)`; liquidity `controller.getAccountLiquidity(user)` returns `(err, liquidity, shortfall)`, `err != 0` means "data unavailable": disable actions; `controller.markets(P)`, `borrowCaps`, `borrowCashFloor`, `borrowGuardianPaused`, `mintGuardianPaused`, `closeFactorMantissa` (5e17), `liquidationIncentiveMantissa` (1.08e18), `getAssetsIn(user)`. Interest accrues every block (about 0.94 s): refresh after every transaction and on a timer.

Share-market liquidation: a liquidator who repays an underwater borrower's USDC seizes the share pTokens (close factor 50 percent, incentive 108 percent). Show the health indicator from `getAccountLiquidity` as for the other markets. No PERIDOT reward token exists: no claim button for it, no rewards column (the controller's `claimPeridot` is not used).

---

## 8. The DLMM vault screens

Vault `V = vault.dlmmVault.proxy`, ABI `PharaohDlmmVault.json`, ERC-4626, asset USDC (6 decimals), shares 6 decimals, symbol `pdUSDC`, name `Peridot Pharaoh DLMM USDC/USDt`, owner = the Safe in `vault.safe`. Pool, tokens: read `V.pair()`, `V.tokenX()` (USDt), `V.tokenY()` (USDC), `V.rewardToken()` (PHAR). Snapshot: `totalAssets` 16.978645 USDC, `totalSupply` 17.000000 shares, share price 0.998743 USDC (`convertToAssets(1e6)` 998,743), `depositCap` 200 USDC and `DEPOSIT_CAP_CEILING` 200 USDC, `maxDeposit` 183.021355 USDC, `paused` false, `guardState` `(false, false, 0)`, `bandState` `(8388600, 8388602, 8388591, true, true)` (band exists and is **out of range**), `rebalanceAllowed` `(true, 0, 0)`, `guardParams` `(50, 93600, 60, 120, 48, 6000, 50)`.

The DLMM share price is an oracle-marked NAV that moves by about 0.1 to 0.2 percent between reads with no deposits (measured by the data job). Do not draw a price chart or a gain figure from it.

### 8.1 Reads for the screen (one multicall at one block)

`guardState()` returns `(bool unsafe, bool latched, uint256 reasons)` and never reverts. `bandState()` returns `(uint24 lowerId, uint24 upperId, uint24 activeId, bool hasBand, bool outOfRange)`. Also `depositCap()`, `totalAssets()`, `maxDeposit(user)`, `paused()`, `convertToAssets(1e6)`, `balanceOf(user)`, `maxRedeem(user)`, `rebalanceAllowed()` returns `(bool ok, uint256 reasonBits, uint256 readyAt)` (informational), `USDC.balanceOf(V)` for idle USDC.

| State | Deposit button | Banner |
|---|---|---|
| `!unsafe && !latched && !paused` and the exit check passes (8.3) | enabled, subject to the cap | none |
| `unsafe && !latched` | disabled | `Deposits are paused by the safety guard (price check). Withdrawals are not affected.` plus the reason text below |
| `latched` (whatever `unsafe` says) | disabled | `Deposits are paused by the safety guard until the Peridot team releases it. Withdrawals are not affected.` |
| `paused()` | disabled | `Vault paused. Withdrawals are not affected.` |
| any state | exits stay enabled | |

`reasons` bits: 1 USDC feed unavailable, 2 USDt feed unavailable (`A price feed is unavailable`); 4 USDC away from peg (`USDC is trading away from its peg`); 8 USDt away from peg (`USDt is trading away from its peg`); 16 pool price away from the market price (`The pool price is away from the market price`); 32 the pool's reward hook changed (`Pharaoh changed its reward contract; exits may be blocked`, and show the hook caveat 8.5 prominently).

Band states: no band (`hasBand` false): `Not invested in the pool yet.` In range: `Invested in 3 pool price bins.` Out of range: `The pool price has left the vault's range; the keeper re-centres it, usually within minutes. While out of range the vault earns no fees and no PHAR.` A deposit earns nothing until the keeper next builds or re-centres the band: say `Deposited; invested at the next re-centre`, never "your deposit is earning". The snapshot shows the band out of range with `rebalanceAllowed` true: see open question 7.

### 8.2 Deposit and exits

* **Deposit:** `USDC.approve(V, assets)` if needed; optional `V.previewDeposit(assets)` (a lower bound); `V.deposit(assets, user)`. Cap the input at `maxDeposit(user)` and leave 0.01 USDC of margin below it. **Gas:** send with an explicit limit of **1,000,000** (rehearsal on a fork measured an idle deposit at 234,000 to 239,000 gas; the limit is a ceiling, not a cost). Simulate first with the same limit. Do not offer `mint`.
* **Withdraw to USDC:** `V.redeem(shares, user, user)`, explicit gas limit **1,500,000** (rehearsal: 447,000). Preview with `previewRedeem(shares)`. It can revert when a price feed is bad or the pool cannot fill the USDt swap.
* **Withdraw in both tokens:** `V.redeemInKind(shares, user, user)` returns `(amountX, amountY)` = USDt and USDC. Gas limit **1,000,000** (rehearsal: 305,000 to 371,000). It reads no oracle, makes no swap, is not gated by pause, guard or latch, and has no minimum-out: simulate with `eth_call` from the user's address and show both amounts first. Copy: `You receive USDC and USDt in the proportion the vault holds them. You can swap the USDt yourself afterwards.`
* Always show both exit buttons. Default to the USDC exit when its simulation succeeds and `reasons & (1|2|4|8) == 0`; otherwise promote the in-kind exit and say why (`USDC withdrawal is unavailable right now; you can withdraw in both tokens`).
* **Dust:** 1 to 2 shares revert in both exits; the in-kind exit pays from 3 shares, the USDC exit from 6. Disable both buttons under 10 shares with `Amount too small to withdraw`. (Rehearsal figures, unverified on mainnet.)
* Gas numbers above are fork rehearsal figures (`avalanche-dlmm-vault-rehearsal-report.md` on branch `feat/dlmm-rewards-boosted`). Mainnet values are not yet measured by anyone: the limits are deliberately about 3 to 4 times the measurement.
* Errors (ABI `PharaohDlmmVault.json`): `CapExceeded(cap, totalAssetsAfter)` `The pilot cap is full. Room left: X.`; `GuardLatched()` and `GuardUnsafe(reasons)` the banners above; `EnforcedPause()` `Vault paused. Withdrawals are not affected.`; `ExitFailed()` `The vault could not complete the withdrawal right now. Try the in-kind withdrawal.`; `ZeroShares()`, `ZeroAmount()` disable the button at 0; `SwapTooLarge`, `NavLossTooLarge` `This amount is too large for the pool right now. Try a smaller amount.`; `ERC4626ExceededMaxRedeem` `You cannot withdraw more than you hold.`; ERC-20 allowance or balance errors `Not enough balance or approval.` Anything else: `The transaction would fail. Nothing was sent.` Never show raw hex.
* `totalAssets()` can exceed the cap (fees raise NAV): then room and `maxDeposit` are 0, show `Pilot cap reached`, not an error and not a clamped NAV.

### 8.3 The exit check (fail closed, when a probe holder is configured)

If the pool's reward hook fails, every exit on this vault, including the in-kind exit, reverts, while `guardState()` still reads clean. So before enabling the deposit button, and on every page load, when `DLMM_PROBE_HOLDER` is set and `bandState().hasBand`: `eth_call` `redeemInKind(10 shares, holder, holder)` from the holder address. If it reverts or cannot run, disable deposits and show the text of 8.5. If `DLMM_PROBE_HOLDER` is empty, skip the probe and show 8.5 permanently on the deposit screen (open question 3). The probe proves the exit only at one block.

### 8.4 Required disclosures on the deposit screen (before the button works)

Visible text, not a tooltip, not behind a link:

1. `Of the PHAR this vault harvests, 90% is passed to depositors in proportion to how many vault shares they held and for how long. The remaining 10% stays with the protocol Safe.` The 90 is `userBps` of the latest published distribution (default 90). While no distribution exists, show instead: `PHAR distribution is not live yet. PHAR is currently collected by the protocol Safe.` (key `phar.disclosure.notLive`)
2. `PHAR is distributed in rounds. Each round is published, then waits 24 hours before anyone can claim; you claim it yourself, it is not sent automatically. PHAR nobody claims returns to the Safe 180 days after publication.`
3. `Shares held by smart contracts (for example routers) and the 1 USDC launch seed are excluded; their part stays with the protocol Safe. If you hold your shares inside a contract you may not receive PHAR for them. Exception: shares you supply to the Peridot bpPHAR-USDC market are paid to you in proportion to your supply and the time it was supplied; claim with the same wallet you supplied from. The market's own 1 USDC permanent seed is excluded.`
4. `PHAR comes from a weekly vote and can be zero in any week. The measured APY above is a past measurement, not a promise. PHAR is paid in PHAR and its price is not guaranteed.`
5. Risks, always visible, collapsible: `Pilot, new contract, not audited. The owner (a 1-of-1 Safe controlled by the Peridot team) can pause deposits, change safety limits and upgrade the contract immediately, without a delay. The vault holds both USDC and USDt and its price depends on two price feeds. Fee and PHAR income can be zero and the share price can fall.`
6. Exit cost: `Entering and leaving the pool position costs a little (swaps, pool fee, price impact and the vault's conservative valuation). It is not a fee paid to Peridot.` Do not quote a percentage for this vault until it is measured on mainnet.

### 8.5 The hook caveat (required text)

`Withdrawals depend on Pharaoh's contracts. The pool calls a Pharaoh reward contract every time liquidity is withdrawn. If that contract fails or is changed by Pharaoh, all withdrawals from this vault, including withdrawing in both tokens, can be blocked until Pharaoh fixes it. Peridot cannot unblock them. Only deposit what you can leave there for an unknown time.` Error variant when the in-kind simulation fails with no vault custom error: `Withdrawals are currently blocked on Pharaoh's side. Your funds are still in the vault; try again later.`

---

## 9. The sAVAX/WAVAX vault screens

Vault `W = vault.wavaxVault.proxy`, ABI `PharaohLiquidityVaultR3.json`, ERC-4626 (a proxy to the R3 code), asset WAVAX (`lending.markets["pWAVAX"].underlying`, 18 decimals), shares 18 decimals, symbol `pPHAR-WAVAX`, name `Peridot Pharaoh sAVAX/WAVAX Vault`. It holds a concentrated-liquidity position in Pharaoh's sAVAX/WAVAX pool; the user deposits and withdraws only WAVAX. Wrap AVAX first.

### 9.1 Reads

| What | Call | Notes |
|---|---|---|
| Asset, decimals | `W.asset()`, `W.decimals()` | check asset equals the WAVAX address |
| TVL | `W.totalAssets()` | WAVAX raw; conservative (haircut) valuation. USD: times `prices.avaxUsd` |
| Shares | `W.totalSupply()`, `W.balanceOf(user)`, `W.maxRedeem(user)` | |
| Cap | `W.depositCap()` | 0 would mean no cap |
| Room | `max(0, depositCap - totalAssets)`; input maximum `room * 9999 / 10000` | `maxDeposit` is an upper cross-check only; it can overstate by a few units |
| Share price | `W.convertToAssets(10^18)` | WAVAX per share. Conservative. It includes the staking appreciation of the sAVAX half of the position, which is not trading fee income. Use the JSON for return, never your own history |
| Previews | `W.previewDeposit(assets)` (a lower bound, label `at least`), `W.previewRedeem(shares)` | do not compute the exit cost from them |
| Paused | `W.paused()` | true disables deposit only |
| Idle | `WAVAX.balanceOf(W)` | show `X WAVAX waiting to be deployed, earning nothing until it is deployed` only when above 0.1 WAVAX |

Snapshot: `totalAssets` 2.980976211233018608 WAVAX, `totalSupply` 2.948443108249258408, `depositCap` 25.04086428032229901 WAVAX, `maxDeposit` 22.059888069089280402 WAVAX, share price 1.011033993802606512, `paused` false, idle 0, `owner` the Safe, `rebalancer()` is the rebalancer wallet (no longer the Ledger).

### 9.2 Actions

* **Deposit:** `WAVAX.approve(W, assets)` (gas limit 120,000); `W.callStatic.deposit(assets, user, {gasLimit: 4_000_000})` as a pre-flight; then `W.deposit(assets, user)` with **gas limit 4,000,000**. Never send with the raw estimate (it is taken at one block and the transaction can run out of gas when mined a block later; reproduced on this vault family). ethers v5 and viem add no margin themselves.
* **Withdraw:** `W.redeem(shares, user, user)` with gas limit 4,000,000. "Withdraw all": `redeem(balanceOf(user), user, user)`. Never use `withdraw(assets, ...)` or `mint(...)`.
* **Advanced exit, secondary and only when `redeem` keeps failing with a price or swap error:** `W.redeemInKind(shares, user, user)` pays both pool tokens (WAVAX and sAVAX) without swaps. Warn that the user receives two tokens.

### 9.3 States and the rebalancing text

| State | UI |
|---|---|
| paused | deposit disabled, `Deposits are paused. You can still withdraw.`; redeem stays enabled |
| `maxDeposit == 0` or room 0 | `This vault is full for now. Room left: X.` |
| idle above 0.1 WAVAX | the waiting line above |
| deposit reverts `Vault__PositionNeedsRebalance` | `The vault is rebalancing its position. Try again shortly.` |

Rebalancing behaviour, as built (`avalanche-pilot-r3-upgrade.md` section 7): the vault's position is a concentrated-liquidity range. An automated rebalancer (a separate role with no power to move user funds out of the vault) deploys idle WAVAX when more than 0.1 WAVAX waits, and re-centres the position when the pool price is outside the range or within 5 ticks of its edge, at most once an hour. Show this text on the vault screen (key `vault.rebalance.text`): `The vault holds a position in Pharaoh's sAVAX/WAVAX pool. When the pool price leaves the position's range, or comes close to its edge, an automated rebalancer moves the position, at most once an hour. While the position is out of range the vault earns no fees and new deposits are refused until it is moved. Rebalancing costs swap fees; that cost is already inside the share price.`

Exit cost, labelled as a measurement and "about" (fork rehearsal, R3): an immediate deposit-and-withdraw returned about 98.7 percent of the WAVAX (cost about 1.2 to 1.3 percent). `Not a fee paid to Peridot: the cost of entering and leaving the Pharaoh liquidity position (swaps, pool fee, price impact) and the vault's conservative valuation. It is not earned back by waiting a short time.` Re-measure after real flows and update the text.

### 9.4 Errors (ABI `PharaohLiquidityVaultR3.json`, selectors in parentheses)

| Error | Show |
|---|---|
| `Vault__DepositCapExceeded(cap, attemptedTotal)` (`0xabd45647`) | `This vault is full for now. Room left: X. Try a smaller amount.` (recompute the room) |
| `Vault__PriceDeviation(spotTick, twapTick)` (`0x1848c1c0`) | `The market is moving fast. Deposits and withdrawals pause for a short while to protect you. Try again in a few minutes.` Hits deposit and redeem (limit 100 ticks, about 1 percent, on this vault) |
| `Vault__OracleDeviation(poolQuote, oracleQuote)` (`0x3bfe35e3`) | same message |
| `Vault__InvalidOracle()` (`0x618cf4df`) | `Price data is unavailable right now. Try again later.` |
| `EnforcedPause()` (`0xd93c0665`) | `Deposits are paused. You can still withdraw.` |
| `Vault__PositionNeedsRebalance()` (`0x192d4e0c`) | `The vault is rebalancing its position. Try again shortly.` |
| `Vault__InsufficientShares(actual, minimum)` (`0x944c71be`) | `The price moved while you confirmed. Please try again.` |
| `Vault__InsufficientAssets(available, required)` (`0x52223b3d`) | `The vault could not free this amount right now. Try a smaller amount or try again later.` |
| `Vault__ZeroAmount()` (`0x3a5cf6ab`) | disable the button at 0 |
| `ERC4626ExceededMaxRedeem(owner, shares, max)` (`0xb94abeec`) | `You cannot withdraw more than you hold.` |
| ERC-20 balance, allowance, `SafeERC20FailedOperation` | `Not enough balance or approval.` |
| string `"Too little received"` or any unrecognised deposit revert | `This amount is too large for the pool right now. Try a smaller amount.` |
| anything else | `The transaction would fail. Nothing was sent.` |

Not user-reachable (do not map): `Vault__NotRebalancer`, `Vault__ExcessiveLoss`, `OwnableUnauthorizedAccount`, `Vault__ZeroAddress`, `Vault__InvalidAsset`, `Vault__InvalidPool`, `Vault__InvalidConfiguration`, `InvalidInitialization`, `NotInitializing`, `ExpectedPause`, `LiquidityOverflow`, `TickOutOfBounds`, `ERC4626ExceededMaxDeposit`, `ERC4626ExceededMaxMint`.

---

## 10. Margin 2x (long WAVAX against USDC)

Live since 11 Nov 2026. One pair: margin = debt = USDC (as pUSDC shares), position = WAVAX (pWAVAX). Up to 2x, one isolated account per position, one pinned swap pool, open and close fees 0. No shorts, no other pair, no WAVAX margin, no cross margin. The open is one transaction through the executor. Nothing here is a yield product and the UI never forecasts a return.

### 10.1 Units

USDC 6 decimals; WAVAX 18; pUSDC and pWAVAX 8 decimals (`value = pTokens * exchangeRateStored / 1e18` underlying units; the pUSDC rate is about 2e14, so one USDC is about 50 pUSDC; always use the live rate); margin amounts in every call are **pUSDC shares**, not USDC; risk-engine USD values are 1e18; `leverageX100` 200 means 2.00x (accepted: above 100, at most 200); `healthFactorBps` 10,000 is 100 percent; order prices are USD per WAVAX in 1e18.

### 10.2 Pre-checks that disable "Open position"

`config.opensPaused()` true; `config.getPairRisk(pUSDC, pWAVAX, pUSDC).enabled` false; `controller.borrowGuardianPaused(pWAVAX)` false (long-only only while WAVAX borrowing is paused); pUSDC headroom too small (`min(borrowCaps(pUSDC) - 1 - totalBorrows, getCash - borrowCashFloor)` below what the quote needs; the flash vault lends at most 100 USDC in one transaction). Snapshot: `opensPaused` false, `openFeeBps` 0, `closeFeeBps` 0, pair risk `(true, 200, 5000, 2500, 12500, 5000, 5000, 500, 100, 100, 200e18, 100e18)`, flash vault fee 0 and 100 USDC balance.

### 10.3 Open

1. `USDC.approve(pUSDC, usdc)`; `pUSDC.mint(usdc)`. Read the pUSDC balance before and after for the shares.
2. `pUSDC.approve(vault, shares)`; `marginVault.deposit(pUSDC, shares)` (adds to `freeBalance(user, pUSDC)`).
3. `marginUnderlying = shares * pUSDC.exchangeRateCurrent() / 1e18` (`eth_call`; it is not a view). `quoter.quoteOpen(pUSDC, pWAVAX, pUSDC, marginUnderlying, 200)` returns `(flashAmount, minPositionUnderlying)`. Quote **immediately** before sending; the swap floor follows the oracle, so on `SwapError(5)` or `(7)` re-quote and resend.
4. `executor.openPosition((marginPToken=pUSDC, positionPToken=pWAVAX, debtPToken=pUSDC, marginPTokenAmount=shares, leverageX100=200, maxOpeningFeePToken=0, minPositionUnderlying, side=0, swapData=0x))` returns `positionId`. `swapData` must be empty. Simulate first and show the decoded revert. Explicit gas limit **4,000,000** (measured 2.4 to 2.6 million on a fork).
5. Read `PositionOpened` or `executor.positions(positionId)`.

Add margin: `marginVault.deposit(pUSDC, shares)` then `executor.addCollateral(positionId, shares)`. Repay: `USDC.approve(executor, amount)` then `executor.repayWithUnderlying(positionId, max)`, or `pUSDC.approve(executor, amt)` then `repayWithPToken(positionId, amt)`.

Close: `executor.closePosition((positionId, closeBps, maxClosingFeePToken = 2^256-1, minDebtUnderlying = 0, minMarginUnderlying = 0, positionToDebtSwapData = 0x, debtToMarginSwapData = 0x))`. `closeBps` 1 to 10,000. `minDebtUnderlying` 0 selects the protocol floor (1 percent under the oracle). Gas limit **3,000,000** (measured 1.3 to 1.4 million without a range order), **6,000,000 when the position has an active range order** (measured 2.45 to 2.68 million). **The proceeds do not go to the wallet:** they are credited to `marginVault.freeBalance(user, pUSDC)`. Then `marginVault.withdraw(pUSDC, amount)` and `pUSDC.redeem(...)` to get USDC (cash is shared with lending: a redeem can fail when cash is low). Recovery exit when the debt is 0: `executor.exitDebtFreeToPTokens(positionId, maxClosingFeeBps)` returns pTokens in kind (offer it only if a close fails with `PriceUnavailable` or a swap error after full repayment).

### 10.4 What to read

Position ids run `1 .. executor.nextPositionId() - 1` (snapshot: 3, so ids 1 and 2 exist, both closed). `executor.positions(id)` returns `(id, owner, account, marginPToken, positionPToken, debtPToken, lockedMarginPTokens, initialNotionalUsd, borrowedPrincipal, requestedLeverageX100, side, status)`; status 0 NONE, 1 OPENING, 2 ACTIVE, 3 CLOSING, 4 LIQUIDATING, 5 CLOSED, 6 LIQUIDATED; side 0 LONG. Filter by `owner`.

`riskEngine.getMetrics(account)` returns `(grossAssetValueUsd, debtValueUsd, equityUsd, initialRequirementUsd, maintenanceRequirementUsd, healthFactorBps, leverageX100)`, 1e18 USD. It reverts `RiskEngine: unknown account` for a non-margin address and `PriceUnavailable(asset)` on a stale price: show `Price unavailable`. **Gross value counts WAVAX held in range bands at the oracle price** (after the range ceremony).

| UI field | Source |
|---|---|
| Position size (WAVAX) | `pWAVAX.balanceOf(account) * exchangeRateStored / 1e36` **plus**, when a range order is active, `custodian.holdings(account).collateralAmount / 1e18` (the WAVAX in the bands). Without this addition the size reads 0 after an order is created |
| Position value, debt, equity, health, leverage | `getMetrics` fields; health shown as `healthFactorBps / 100` percent (above 150 green, 100 to 150 amber, below 100 red) |
| Debt (USDC) | `pUSDC.borrowBalanceStored(account) / 1e6` |
| Margin locked, free | `positions(id).lockedMarginPTokens`; `marginVault.freeBalance(user, pUSDC)`, `lockedBalance` |
| Liquidatable now | `riskEngine.isLiquidatable(account)` |
| Liquidation price | no on-chain view. With `N` WAVAX held, `D` debt in USD, `C` USD of pUSDC held by the account: liquidatable when `0.75 * (N*P + C) < D`, so `P_liq = (D / 0.75 - C) / N`; full liquidation at `P_full = (D / 0.875 - C) / N`; insolvent at `P_ins = (D - C) / N`. Recompute on every refresh (debt grows) |

Health and liquidation as the user sees them: health below 100 percent is liquidatable; partial liquidation (health 50 to 100 percent, debt above USD 10) repays 50 percent of the debt and gives the liquidator the repaid value plus a 5 percent bonus; full liquidation at health 50 percent or below or debt of USD 10 or less, surplus returned to the user (pWAVAX to the wallet, leftover margin to the vault balance). Insolvent positions (below about minus 50 percent) are declined by the two funded operators; say `Insolvent: the position can no longer be recovered by closing`. Liquidation timing is not guaranteed: `Manage your own health factor.` The funded operators are limited to 60 USDC per call and 100 USDC per 24 hours per operator.

### 10.5 Take-profit and stop-loss orders (`MarginOrderRegistry`)

Stored on chain by the position owner, executed by anyone (the pilot's order keeper). Never guaranteed: say `Take-profit and stop-loss orders are best effort. Fast moves, thin liquidity or a pool price far from the oracle can stop them from filling. Liquidation is the backstop.`

* `createOrder(positionId, kind, triggerAbove, triggerPriceE18, closeBps, maxSlippageBps, expiry)` returns `orderId`; `kind` 0 TAKE_PROFIT, 1 STOP_LOSS. **For a long, take-profit needs `triggerAbove = true`, stop-loss `false`** (else `InvalidOrder(1)`). `closeBps` 1 to 10,000; `maxSlippageBps` 1 to 300 on the contract but the close path clamps to 100, so offer 100 at most; `expiry` in the future and at most 30 days (`MAX_ORDER_LIFETIME`); at most 4 open orders per position (`MAX_ORDERS_PER_POSITION`).
* `modifyOrder(orderId, triggerPriceE18, closeBps, maxSlippageBps, expiry)`; `cancelOrder(orderId)` (always allowed for the owner, even after the position closed).
* Reads: `getOrder(orderId)` returns `(positionId, owner, kind, triggerAbove, triggerPriceE18, closeBps, maxSlippageBps, expiry, createdAt, updatedAt, status)`; status 0 NONE, 1 OPEN, 2 EXECUTED, 3 CANCELLED, 4 EXPIRED. `openOrdersOf(positionId)` returns ids. `canExecute(orderId)` returns `(executable, oraclePriceE18, reason)`; reasons 0 executable, 1 not open, 2 expired, 3 position inactive, 4 owner changed, 5 oracle unavailable, 6 trigger not reached, 7 execution paused. Order ids run `1 .. nextOrderId - 1` (snapshot: `nextOrderId` 5).
* Cancel reasons (event `OrderCancelled`): 0 by the owner, 1 sibling order executed, 2 position no longer active, 3 position owner changed. Show a cancelled order on an inactive position as `Position closed`.
* The keeper checks every 15 seconds and sends at most 3 transactions per cycle. A close that cannot meet its floor reverts and the order stays open and retries; it never executes at any price.
* Stop-loss wording next to the field: `A stop-loss is not guaranteed in fast moves. It closes through the pool within 1% of the oracle price; if the pool is thin or far from the oracle the order stays open and retries. Liquidation happens when your equity falls below 25% of the position (about -33% in AVAX for a 2x long).` Show the liquidation price (10.4). Do not say "protected down to X".
* **After the range ceremony the registry's adapter is v2.** Read `registry.adapter()` for the close path; do not use the JSON's `margin.closeAdapter` (section 11.9).

### 10.6 Margin errors

`ExecutorError(code)` (executor): 8 `New positions are paused`; 9 `Enter an amount`; 10 and 13 `Leverage must be between 1x and 2x`; 11 internal, re-quote; 12 `This market is not available`; 17, 25, 54 `Fee changed, refresh`; 18 `Amount too small`; 19 and 28 `Liquidity unavailable, try later`; 20 to 23 input error; 24 `closeBps` 0 or above 10,000; 26 and 27 `Position is empty`; 37 `Price moved against you, try again or add margin`; 46 `Not your position`; 47 `Position is closed or being liquidated`; 55 `Repay the debt first`; 56 re-quote; 57 retry; 60 not the order executor; 61 not the range custodian; 62 not a long; 63 range amount zero or above the balance; 14 to 16, 29 to 36, 45, 48 to 53, 58, 59 `Unexpected error` and report. `SwapError(code)`: 3 amount 0; 4 no adapter; 5 your minimum is below the protocol floor; 6 balance mismatch; 7 `Slippage too high: the pool moved`; 8 `Pool price differs from the oracle: try later`. Pool-token: `BorrowPeridottrollerRejection(4)` `Position too large for the pilot limits`; `(14)` rejection; strings `market borrow cap reached`, `borrow cash floor`, `borrow is paused` map to `Borrowing is currently full or paused`; `RedeemTransferOutNotPossible` `Not enough USDC liquidity in the market right now`. Risk engine: `InitialMarginTooLow`, `LeverageExceeded`, `PositionCapExceeded`, `DebtCapExceeded` (`Position too large for the pilot limits`), `PriceUnavailable(address)` (`Price feed unavailable`), strings `RiskEngine: not active`, `negative equity`, `close worsened health`, `healthy`. Vault strings `MarginVault: pToken disabled`, `zero amount`, `insufficient free balance` (`Deposit more margin first`), `exceeds free balance`, `undercollateralized`. Quoter strings `MarginQuoter: invalid opening leverage`, `no opening capacity`, `price unavailable`. Registry: `NotPositionOwner`, `PositionNotActive`, `InvalidOrder(1..6)` (1 wrong trigger side, 2 bad `closeBps`, 3 slippage outside 1 to 300, 4 expiry not in the next 30 days, 5 zero trigger, 6 four orders open), `OrderNotOpen`, `TriggerNotReached(price, trigger)`, `OracleUnavailable`, `ExecutionPaused`. Adapter: `InvalidClose(1..7)` (1 `closeBps`, 2 slippage, 3 owner, 4 inactive, 5 close fee above 1 percent, 6 price moved, 7 not a long), `AdapterDataNotSupported`. Liquidator (for the activity feed): `LiquidationError(code)` 27 not a funded liquidator, 28 repay above the operator limit, 32 below break-even. Revert data is expected to bubble up through the executor; keep a generic fallback for the cases not yet seen on mainnet.

---

## 11. Range take-profit (preset 4 only)

Called a **best-effort take-profit** in the UI. Prepared and fork-tested, **not deployed**; deployed by its own ceremony before testing starts (`avalanche-range-take-profit-ceremony-commands-20261203.md`). The code is pinned at commit `2f9c073bcb544a29b9dba2beed404475810a50f4`.

### 11.1 What it is, in the dev's terms

A 2x long can opt in. The owner calls `createRangeOrder(positionId, 4, positionPTokens)` on the custodian. The custodian takes the position's WAVAX out of the margin account and places it in **three single-sided Pharaoh liquidity bands above today's price**, split 70 percent, 20 percent and 10 percent. As the market trades up through a band, the WAVAX in it turns into USDC. Nothing is final until a keeper calls `finalize(positionId)`: it takes every band the pool price has fully crossed, repays the **loan first**, and, when no band remains, closes the position and credits the equity to the owner exactly as a normal close does. Whatever a band collects goes to the owner: **there is no fee split**.

Gating (all three must pass before any range UI is shown):

1. `cfg.range.custodian` is non-empty (section 2.1).
2. `riskEngine.rangeCustodian()` returns the same address. **Today this call reverts** (the live risk engine has no such function): treat a revert as "not live" and hide the feature. It becomes readable at the last ceremony transaction (T5), which is the enabling transaction.
3. `custodian.getPreset(4).enabled == true` (presets 1, 2, 3 are stored disabled and revert `InvalidPreset`; only 4 is offered). If it is false, hide create and keep the card for existing orders.

If gate 1 or 2 fails, the margin screens behave exactly as in section 10 and no range wording appears anywhere.

### 11.2 The ladder (what the user is told)

Preset 4: 70 percent of the position at about **+1 percent**, 20 percent at about **+3 percent**, 10 percent at about **+5 percent** above the market. Contract facts behind the words (`getPreset(4)`: distance ticks 100, 300, 490; width 200 ticks; weights 7,000 / 2,000 / 1,000 bps; tick spacing 10):

| Rung | Share | Band starts converting at about | Band is fully converted (and can be taken) at about |
|---|---|---|---|
| 1 | 70% | +1.0% | +3.0% |
| 2 | 20% | +3.0% | +5.1% |
| 3 | 10% | +5.0% | +7.1% |

The percentages are the price move from the pool price at the moment the order was created. Each band is about 2 percent wide. A band holds a mix of WAVAX and USDC while the price is inside it. **A rung is only taken (finalised) once the pool tick is at or above the band's upper tick**, so the user must be told both numbers: where a band starts and where it is complete (the table's last column). The near edge is snapped up to the tick spacing, so a band is never closer than the preset says.

### 11.3 The spike case (user words, required text)

`A band is only converted while the price is above it. If the price crosses a band and falls back before the keeper has finalised it, the WAVAX comes back to your position. You lose nothing, but the take-profit did not happen. A band is not a market order, and a very short spike can be missed.` (key `range.spike`)

Add in the info box (key `range.oracleBound`): `The keeper also waits while the pool price and the oracle price differ by more than 1%. It never takes profit at a price the oracle does not confirm.`

Close and liquidation (key `range.closeFirst`): `If you close the position, a stop-loss executes, or the position is liquidated while bands are active, the remaining bands are first taken back into the position and then the position is closed. You do not need to cancel first. If a band was partly converted, the USDC it holds repays your loan first.`

Health (key `range.health`): `While bands are active, the WAVAX in them still counts toward your health factor at the oracle price, so placing bands does not change your health.`

Not a promise (key `range.notPromise`): `Take-profit levels are targets, not guarantees. Fast moves, thin liquidity, oracle delays or network congestion can prevent a band from being finalised.`

### 11.4 Create screen

Shown on the position detail of an ACTIVE position owned by the connected wallet, only when the gates of 11.1 pass.

Enable the button only when all are true (otherwise show the reason in the right column):

| Check (reads) | Reason shown when it fails |
|---|---|
| `positions(id).owner == wallet`, `status == 2` (ACTIVE), `side == 0` | `Only the owner of an active long position can create a take-profit.` |
| `custodian.getOrder(id)` status (field index 2) is not 1 (ACTIVE) | `This position already has a take-profit. Cancel it first.` |
| no OPEN order of kind TAKE_PROFIT in the registry: loop `openOrdersOf(id)`, `getOrder(orderId)` kind (index 2) equals 0 | `Cancel your take-profit order first. A position cannot have both.` (contract code `PositionNotEligible(5)`) |
| `custodian.getPreset(4).enabled` | feature hidden |
| `riskEngine.isLiquidatable(account) == false` and health above 100 percent | `The position is too close to liquidation to place bands.` |
| oracle and pool agree (cannot be read directly; the simulation tells you: `PoolOracleDeviation`) | `The pool price and the oracle price differ by more than 1%. Try again later.` |

Content of the screen:

* The ladder table (11.2) with USD prices: `usdPerWavax(tick) = 1.0001^tick * 1e12` (WAVAX is token0 with 18 decimals, USDC token1 with 6). Show the preview from the live pool tick (`pool.slot0()`, the pool address is `custodian.pool()`): rung `i` lower tick is `ceil10(tick + distance[i])` (round up to a multiple of 10), upper tick is lower plus 200, with distance `100, 300, 490` from `getPreset(4)`. Mark the numbers `about` and `preview`.
* An amount control: default `All of the position` (`positionPTokens = 0`). Optional advanced: `Part of the position`, a slider from 1 to 100 percent sent as `pWAVAX.balanceOf(account) * pct / 100`. A value above the balance reverts `ExecutorError(63)`.
* The texts 11.3 (spike, oracle bound, close first, health, not a promise).
* The pilot cap: `Pilot: positions are capped at USD 200.` Dust works on chain (there is no minimum), but tell the user a tiny position yields tiny bands.
* Button `Create best-effort take-profit`.

Transaction: `custodian.createRangeOrder(positionId, 4, positionPTokens)` returns `collateralCommitted`. **Simulate first** (`callStatic`) with gas limit **4,000,000** and send with the same limit (measured 1.86 million gas for three rungs on the live stack fork at block 101,908,648). On success reload the order card. The contract also refuses (`WouldBeLiquidatable`) when committing the bands would make the position liquidatable.

### 11.5 The order card

Shown on the position detail whenever `custodian.getOrder(positionId)` has status other than 0, and in the position list as a badge (`Take-profit active`, `Take-profit complete`, `Take-profit cancelled`).

Reads (custodian = `RangeTakeProfit.json`):

| Call | Returns |
|---|---|
| `getOrder(positionId)` | `Order` tuple. **Read by index, not by name** (ethers v5 collides struct field names with Array methods; this has already bitten a range lens): `[0] owner, [1] account, [2] status, [3] preset, [4] rungCount, [5] createdAt, [6] entryPriceX96, [7] rungs[3]`. Each rung: `[0] status, [1] tickLower, [2] tickUpper, [3] liquidity, [4] tokenId, [5] collateralCommitted, [6] collateralIdle, [7] quoteExpected`. Order status: 0 NONE, 1 ACTIVE, 2 SETTLED, 3 UNWOUND. Rung status: same four values |
| `finalizable(positionId)` | `(activeRungs, readyRungs)`: how many rungs are active and how many the pool has fully crossed |
| `holdings(account)` | `(WAVAX, USDC)` of all active bands at the oracle price. **Reverts when the oracle has no price**: catch it and show `Price unavailable` |
| `custodian.pool()` then `slot0()` | the pool tick, for the progress of each band (derived, below) |
| `custodian.getPreset(id)` | the preset table |

Rung state shown to the user (the custodian gives only the stored status, the ticks and `finalizable`; **the "converting" and "crossed" states are derived by the app from the pool tick**):

| Rung status | Pool tick `t` | State label (key) | Meaning |
|---|---|---|---|
| ACTIVE | `t < tickLower` | `Waiting` (`range.rung.waiting`) | price below the band, still all WAVAX |
| ACTIVE | `tickLower <= t < tickUpper` | `Converting, about {pct}% crossed` (`range.rung.converting`) | partly converted, mix of WAVAX and USDC; `pct = (t - tickLower) / (tickUpper - tickLower)` by ticks, label `about` |
| ACTIVE | `t >= tickUpper` | `Crossed, waiting for the keeper to finalise` (`range.rung.crossed`) | the keeper will finalise it within seconds to a minute; it can still reverse if the price falls back first |
| SETTLED | any | `Taken: converted to USDC, loan repaid first` (`range.rung.settled`) | final |
| UNWOUND | any | `Returned to the position` (`range.rung.unwound`) | removed by cancel, close, stop-loss or liquidation |
| NONE | any | not shown | rung not used |

Order card header: `Best-effort take-profit` with the order status: ACTIVE `Active`, SETTLED `Complete`, UNWOUND `Cancelled` (see 11.7 for the reason). Show for each rung: share (`collateralCommitted` divided by the sum), the band from and to price (11.4 formula applied to `tickLower`, `tickUpper`), and the state. Also show `Committed: {sum of collateralCommitted} WAVAX`, `Current value of the bands: {holdings} at the oracle price`, the current pool price, the oracle price and the time since creation (`createdAt`).

Position after a ladder is partly taken: if rung 1 finalised and covered the debt, the position is ACTIVE and **debt-free**, the USDC sits as margin collateral in the position, rungs 2 and 3 are still in the pool. Say (key `range.partial`): `Part of your take-profit has been taken. Your loan is repaid from it first. The position stays open; you receive the rest when the last band is taken, or when you close.`

History (optional, from events on the custodian, paged in 100-block chunks on the public RPC): `RangeOrderCreated(positionId, owner, preset, rungCount, collateralCommitted)`, `RungPlaced`, `RungRemoved(positionId, rung, collateralOut, quoteOut, ...)`, `RangeOrderSettled(positionId, repaid, remainingDebt, positionClosed)`, `RangeOrderUnwound(positionId, by, repaid)`, `RewardForwarded`, `RewardClaimed`.

### 11.6 Cancel (unwind)

Button `Cancel take-profit` on an ACTIVE order. Call `custodian.unwind(positionId)` (the owner may call it; it reads no price and has no floor, so it cannot be blocked by a price problem). Simulate first, gas limit **3,000,000** (measured 1.08 to 1.23 million). Effect, say it before the confirm (key `range.cancel.text`): `All bands are removed. Your WAVAX goes back into the position. If a band was partly converted, the USDC it holds repays your loan first. Nothing is lost except the take-profit itself.` After the transaction the order reads UNWOUND and a new order can be created. `unwind` returns `false` (and does nothing) when no order is active; treat that as `There is no active take-profit.`

### 11.7 Finished states

| Order status | Card | Details |
|---|---|---|
| SETTLED | `Take-profit complete` | all rungs taken; position CLOSED; proceeds are in the margin vault balance: `Your USDC is in your margin balance. Withdraw it from the margin vault, then redeem pUSDC for USDC.` (the normal close path, 10.3) |
| UNWOUND, position still ACTIVE | `Take-profit cancelled` | by you (the event `RangeOrderUnwound(by)` names the caller) |
| UNWOUND, position CLOSED | `Take-profit ended: position closed` | by a close, a stop-loss or a take-profit order execution (caller was the executor or the order adapter) |
| UNWOUND, position LIQUIDATED | `Take-profit ended: position liquidated` | caller was the liquidator |

The reason is only visible in the `RangeOrderUnwound(positionId, by, repaid)` event (compare `by` with the executor, the order adapter and the liquidator addresses). If you do not index events, show the neutral `Take-profit ended` and use the position status. Rewards: PHAR earned by a band goes to the owner's wallet when the band is removed (event `RewardForwarded`). A share that cannot be sent (xPHAR is transfer-restricted) is recorded in `custodian.rewardClaimable(owner, token)` and claimed with `claimRewards(token, to)`; `to` must be a wallet that can receive it. Show a `Claim` button only when `rewardClaimable(user, token) > 0` for PHAR or `custodian.xPhar()`; error `NothingClaimable` when 0. The user exits xPHAR from his own wallet.

### 11.8 Errors (custodian, `RangeTakeProfit.json` plus `StubOnlyReturnsLiquidity()`)

| Error | Where | Show |
|---|---|---|
| `NotOwner()` | create | `Only the owner of this position can do this.` |
| `PositionNotEligible(1)` | create | `The position is not active.` |
| `PositionNotEligible(2)` | create | `Only long positions can use take-profit.` |
| `PositionNotEligible(3)` | create | `This position is not a WAVAX long.` |
| `PositionNotEligible(4)` | create | `This position already has a take-profit. Cancel it first.` |
| `PositionNotEligible(5)` | create | `Cancel your take-profit order first. A position cannot have both.` |
| `InvalidPreset()` | create | `This take-profit setting is not available.` |
| `NotWired()` | create | `Take-profit is not available yet.` (hide the feature and refresh the gates) |
| `OracleUnavailable()` | create | `Price data is unavailable right now. Try again later.` |
| `PoolOracleDeviation(poolPriceX96, oraclePriceX96)` | create | `The pool price and the oracle price differ by more than 1%. Try again later.` |
| `WouldBeLiquidatable()` | create | `The position is too close to liquidation to place bands.` |
| `RangeTooSmall(rung)` | create | `This amount is too small for a take-profit band.` |
| `ExecutorError(63)` | create | `You asked for more than the position holds.` |
| `ExecutorError(47)` or `46` | create or close | `Position is closed or being liquidated` / `Not your position` |
| `NotAuthorized()` | unwind | `Only the position owner can cancel.` |
| `NoActiveOrder()` | finalize (keeper) | not user-reachable |
| `BandNotFullyConverted()`, `SlippageFloor`, | finalize (keeper) | not user-reachable; the keeper waits |
| `NothingClaimable()` | claim | `Nothing to claim.` |
| `StubOnlyReturnsLiquidity()` | create, only after an emergency swap to the stub | `Take-profit is paused.` (hide the feature) |
| strings `RANGE_TICKS`, `RANGE_NOT_SINGLE_SIDED`, `RANGE_CONFIG` | create | `The take-profit could not be placed at the current price. Try again later.` |
| anything else | any | `The transaction would fail. Nothing was sent.` |

### 11.9 Interplay with stop-loss, take-profit orders and the other margin limits

* **Stop-loss orders** can be created and kept while a range order is active (a STOP_LOSS does not block create). When a stop-loss fires, the close adapter v2 first unwinds the bands, then closes. Say so on the stop-loss form: `A stop-loss also takes back any active take-profit bands before closing.` A stop-loss execution on a banded position uses more gas (measured 2.5 to 2.7 million on a fork); that is the keeper's cost, not the user's.
* **Take-profit orders (registry kind 0)** and the range order exclude each other. The custodian refuses create while a registry take-profit is open (`PositionNotEligible(5)`). The reverse is **not enforced by the contracts**: the registry would accept a new take-profit while a range order is active (it would unwind the range order and close). **The UI must block it:** on a position with an ACTIVE range order, disable `Add take-profit order` with `Cancel your best-effort take-profit first. A position cannot have both.` Stop-loss orders stay available.
* **Order limits** still apply to registry orders: 4 open per position, at most 30 days, slippage at most 300 bp (100 effective). The range order is not counted in them.
* **Close, partial close and the debt-free exit** unwind all bands first. A **partial close** unwinds all bands and the order becomes UNWOUND; the user can create a new order on what remains. A debt-free exit with debt remaining reverts as a whole and leaves the bands in place.
* **Liquidation** unwinds first, then seizes. If the unwind repays the debt or makes the position healthy, the liquidator's call reverts as a whole (`LiquidationError(10)` or `RiskEngine: healthy`) and the bands are back: correct behaviour, nothing for the user to do. The pool price, not the oracle, is used when bands are unwound.
* **Add collateral and repay** while an order is active: the contracts do not refuse them; they were not tested with an active range order (unverified). Allow them, and refresh the order card after.
* **Limits that apply unchanged:** position cap USD 200 and debt cap USD 100, checked at open only; leverage up to 2x; pUSDC borrow cap 200 USDC and cash floor 50 USDC shared with lending; 100 bp slippage and oracle deviation on every swap; open and close fees 0.
* **Close adapter v2.** After the ceremony the order registry points to a new adapter (`registry.adapter()`), and the executor's `orderExecutor()` equals it. Read the live value; do not use the JSON's `margin.closeAdapter` (it names the old v1). Any fixed gas limit you set for closing must cover about 2.7 million when bands are active (6,000,000 is the rule in 10.3).
* **What the owner receives at the end:** the same as a normal close: margin pTokens credited in the margin vault, the position's pWAVAX (if any) to the wallet.
* The T3 to T4 window of the ceremony makes order executions revert for about a minute (orders stay open). It runs before testers start.

### 11.10 Acceptance of the range feature (also in section 18)

With the custodian empty or `riskEngine.rangeCustodian()` reverting, no range UI exists. After the ceremony, a small test position (a few USDC at 2x): create preset 4, read the card (three rungs, Waiting), cancel, close. The ceremony owner does this once before anyone else is told the feature exists.

---

## 12. PHAR claims

**PHAR claims: coming after the distributor goes live.** The distributor is being prepared (`avalanche-phar-distributor-a-live-ceremony.md` is written in parallel and did not exist when this file was written). Until `PHAR_DISTRIBUTOR` is set, show no claim screen and show the not-live disclosure (8.4, item 1). When the address exists it will be added to the addresses file or announced with the ceremony; read it from config, never hard-code it.

Planned design (contract `PharRewardsDistributor`, from `contracts/vault-dlmm/src/rewards/PharRewardsDistributor.sol` on branch `feat/dlmm-rewards-boosted`; **re-check every signature against the distributor ceremony document and its ABI file when they arrive; a different final design wins**):

```
function epochCount() view returns (uint256)
function epochInfo(uint256 epochId) view returns (tuple(bytes32 root, uint256 total, uint256 claimed, uint256 publishedAt, uint256 claimOpensAt, uint256 claimDeadline, uint256 fromBlock, uint256 toBlock, bytes32 dataHash, uint8 status))   // status 0 None, 1 Open, 2 Cancelled, 3 Swept
function isClaimWindowOpen(uint256 epochId) view returns (bool)
function isClaimed(uint256 epochId, address account) view returns (bool)
function verifyLeaf(uint256 epochId, address account, uint256 amount, bytes32[] proof) view returns (bool)
function claim(uint256 epochId, address account, uint256 amount, bytes32[] proof)
function claimMany(tuple(uint256 epochId, address account, uint256 amount, bytes32[] proof)[] claims)
error ClaimsNotOpen(uint256 opensAt)   error ClaimsClosed(uint256 deadline)   error AlreadyClaimed()
error EpochNotOpen(uint8 status)       error InvalidProof()                   error NoSuchEpoch()
```

* Rounds are published, then wait 24 hours (`claimOpensAt = publishedAt + 86400`) and close after 180 days (`claimDeadline = publishedAt + 15552000`). `claim` may be sent by anyone but **the PHAR always goes to `account`**; one claim per (epoch, account). The connected wallet pays about 87,000 to 99,000 gas.
* The proof comes from the epoch file's `leaves[]` (`{account, amount, leaf, proof}`; index by lower-cased account; `amount` is a decimal wei string). **Before using any proof, check `keccak256(file bytes) == epochInfo(id).dataHash`**; a file that does not match is not shown. The URL pattern of the epoch files is an operator decision (open question): use the URL the operator announces.
* Per epoch and account the states are: no leaf (hide), `Pending` (now below `claimOpensAt`), `Claimable` (`isClaimWindowOpen && !isClaimed`), `Claimed`, `Closed` (now at or above `claimDeadline`), `Cancelled` (`EpochNotOpen(2)`), `Swept` (`EpochNotOpen(3)`).
* Show amounts in PHAR (18 decimals) with the epoch's block range, never a rate, never an estimate. Show a USD value only when `prices.pharUsd` is not null.
* Suppliers of the bpPHAR-USDC market are paid by pToken balance and time, and claim with the wallet they supplied from; a contract that supplied (for example a margin account) is excluded unless allowed; the permanent seed is excluded. The deposit screen disclosure (8.4) carries this.
* After the distributor is live, the JSON flag `pharCountsAsUserYield` turns true and the DLMM row label changes (5.3).

---

## 13. Pilot limits to show (all read live)

| Limit | Value at the snapshot | Read from |
|---|---|---|
| DLMM vault deposits, in total | 200 USDC | `V.depositCap()`; room `depositCap - totalAssets` |
| sAVAX/WAVAX vault deposits, in total | 25.0409 WAVAX | `W.depositCap()` |
| USDC borrowing, in total | 200 USDC (shared by lending, the share market and margin) | `controller.borrowCaps(pUSDC)`; used `totalBorrows` |
| Share collateral factor (bpPHAR-USDC) | 0.5 | `controller.markets(bp).collateralFactorMantissa` |
| pWAVAX collateral factor | 0.3, WAVAX borrowing paused | `controller.markets(pWAVAX)`, `borrowGuardianPaused(pWAVAX)` |
| pUSDC cash floor | 50 USDC must stay in the market after a borrow | `controller.borrowCashFloor(pUSDC)` |
| Margin position cap | USD 200 (per position, at open only) | `config.getPairRisk(...).maxPositionValueUsd / 1e18` |
| Margin debt cap | USD 100 (per position, at open only) | `maxDebtValueUsd / 1e18` |
| Margin leverage | up to 2x | `maxLeverageX100 / 100` |
| Orders | 4 open per position, 30 days, slippage 100 bp effective | registry constants |
| Flash vault (one open or close) | 100 USDC, fee 0 | flash vault `feeBps()` and USDC balance |

Show the cap and the room on every deposit screen and fail gracefully on `CapExceeded` and `Vault__DepositCapExceeded`. The front end is password-gated for the pilot but **the contracts are public**: anyone can call them directly, so the on-chain caps are the real limits and the screens only display them. The pilot rule in the UI: `Pilot: limits are small on purpose.` About 10 to 12 testers at 10 to 20 USD each fit under these caps. No guarantee wording anywhere: the vaults can lose value, margin positions can be liquidated, the contracts are not audited.

---

## 14. Reference: addresses, calls, decimals

### 14.0 Address table (copied from `avalanche-pilot-addresses.json`, code present at block 102,089,020)

The JSON is the source; this table is a convenience for reading and for the `cast` examples. If they ever differ, the JSON wins and this file is wrong. Identity reads at the same block: `controller.oracle()` is the wrapper; `controller.isolatedMarginRiskHook()` is the risk engine; `executor.orderExecutor()` and `registry.adapter()` both equal the close adapter v1; the margin vault's `executor()` is the executor; the risk engine's and the quoter's `oracle()` are the margin base oracle.

| Contract | JSON path | Address |
|---|---|---|
| Controller (Unitroller proxy) | `lending.controller` | `0xbE938cD7C25E0E4d0604Fa3F9f0a8b5b67b3D51A` |
| pWAVAX | `lending.markets["pWAVAX"].address` | `0x12f1F4Fc057a76f473B781ce2Fa88E55ef8581B1` |
| pUSDC | `lending.markets["pUSDC"].address` | `0x0f7849CD9E54ffb027aacaEec82007cca9470098` |
| bpPHAR-USDC | `lending.markets["bpPHAR-USDC"].address` | `0x696Cd6f727cD3D35DB22044b12cD2ffB41c6a667` |
| Wrapper oracle (controller's oracle) | `lending.oracle` | `0x939520DC0e93b23AD82aB123c728beBfD2979b1B` |
| USDC | `lending.markets["pUSDC"].underlying` | `0xB97EF9Ef8734C71904D8002F8b6Bc66Dd9c48a6E` |
| WAVAX | `lending.markets["pWAVAX"].underlying` | `0xB31f66AA3C1e785363F0875A1B74E27b85FD66c7` |
| DLMM vault (proxy) | `vault.dlmmVault.proxy` | `0x278B1b625C74B1926C5F989ddE601f3C5Ba27f7D` |
| sAVAX/WAVAX vault (proxy) | `vault.wavaxVault.proxy` | `0xe9a53f0077f9cf767a95Ce75Da483E906eE190E8` |
| CL USDC/USDt vault (proxy, closed) | `vault.usdcVault.proxy` | `0x855bF832f26a294d28500db59eE941dE3d654129` |
| Vault owner Safe | `vault.safe` | `0x80f4207e0810EA2C39B6C8387E5ffC6FF34dfB12` |
| Margin executor (proxy) | `margin.executor` | `0x445D51c8A684139e0Ec215C3Ed827D94Ee8b53af` |
| Margin vault (proxy) | `margin.vault` | `0x64DD15BD97aA41AAb46B963AFcBd2120f54fe0Ce` |
| Quoter | `margin.quoter` | `0x066328FDCB526F57E69b2Ee2C196dE7a8465023E` |
| Risk engine (proxy) | `margin.riskEngine` | `0xE022c90DB98ea8B1615c5B422Cbf46878B76a470` |
| Config (proxy) | `margin.config` | `0x5d59C647CC4bD6C05b4E9205c23062d490699631` |
| Order registry (proxy) | `margin.orderRegistry` | `0x4676C8Cf50CEd18683d255faEC4DaA882cbef440` |
| Close adapter v1 | `margin.closeAdapter` | `0x669715b4fcb5731554fF79C67931DC4f821A9de8` |
| Liquidator (proxy) | `margin.liquidator` | `0xaB9B345A32a338B15C2Bde6EFB0B42CDDFee3578` |
| Margin base oracle | `margin.oracle` | `0x7BAB5406Cb4929f9b9492e1b2a43b65BF93AaFC0` |
| Flash vault | `margin.flashLoanVault` | `0x73B06542582e650925461194183C4882f6C0475b` |
| RANGE custodian, adapter v2 | `margin.range.custodian`, `margin.range.adapterV2` | **placeholder, section 2.1** |
| PHAR distributor | not in the JSON yet | **placeholder, section 12** |

The DLMM vault's pool, USDt, PHAR, the sAVAX token and the Pharaoh position manager are live reads (section 2), not literals.

### 14.1 Contracts

| Contract | Address key (section 2) | ABI file | Key calls |
|---|---|---|---|
| Controller (Unitroller proxy) | `lending.controller` | `PeridottrollerAvalanche.json` | `markets(P)`, `borrowCaps(P)`, `borrowCashFloor(P)`, `borrowGuardianPaused(P)`, `mintGuardianPaused(P)`, `getAccountLiquidity(u)`, `getAssetsIn(u)`, `checkMembership(u,P)`, `enterMarkets(P[])`, `exitMarket(P)`, `getAllMarkets()`, `closeFactorMantissa()`, `liquidationIncentiveMantissa()`, `oracle()`, `isolatedMarginRiskHook()` |
| pUSDC (8 dec; underlying USDC 6 dec) | `lending.markets["pUSDC"]` | `PErc20Delegator.json` | `mint`, `redeem`, `redeemUnderlying`, `borrow`, `repayBorrow`, `balanceOf`, `exchangeRateStored`, `exchangeRateCurrent` (nonpayable, `eth_call`), `getCash`, `totalBorrows`, `totalReserves`, `supplyRatePerBlock`, `borrowRatePerBlock`, `borrowBalanceStored`, `getAccountSnapshot` |
| pWAVAX (8 dec; WAVAX 18 dec) | `lending.markets["pWAVAX"]` | same | same |
| bpPHAR-USDC (8 dec; underlying = DLMM vault share, 6 dec) | `lending.markets["bpPHAR-USDC"]` | same | same; `underlying()` |
| Wrapper oracle | `lending.oracle` | `PharaohDlmmShareOracle.json` | `getUnderlyingPrice(P)` (scale `10^(36-decimals)`), `getShareUsdPrice()` (1e18 per share), `shareState()`, `poke()` (never from the app) |
| Margin base oracle | `margin.oracle` | `GuardedAvalanchePriceOracle.json` | `getPrice(asset)` |
| DLMM vault | `vault.dlmmVault.proxy` | `PharaohDlmmVault.json` | section 8 |
| sAVAX/WAVAX vault | `vault.wavaxVault.proxy` | `PharaohLiquidityVaultR3.json` | section 9 |
| CL USDC/USDt vault (closed) | `vault.usdcVault.proxy` | `PharaohLiquidityVaultR3.json` | `balanceOf`, `previewRedeem`, `redeem` only |
| Margin executor | `margin.executor` | `IsolatedMarginExecutorUpgradeable.json` | `openPosition`, `addCollateral`, `repayWithUnderlying`, `repayWithPToken`, `closePosition`, `exitDebtFreeToPTokens`, `positions(id)`, `nextPositionId()`, `orderExecutor()` |
| Margin vault | `margin.vault` | `IsolatedMarginVaultUpgradeable.json` | `deposit(pToken, amount)`, `withdraw(pToken, amount)`, `freeBalance(user, pToken)`, `lockedBalance(user, pToken)` |
| Quoter | `margin.quoter` | `IsolatedMarginQuoter.json` | `quoteOpen(margin, position, debt, marginUnderlying, leverageX100)`, `expectedOut(tokenIn, tokenOut, amount)`, `price(asset)` |
| Risk engine | `margin.riskEngine` | `IsolatedMarginRiskEngineUpgradeable.json` | `getMetrics(account)`, `isLiquidatable(account)`, `rangeCustodian()` (reverts before the ceremony) |
| Config | `margin.config` | `IsolatedMarginConfigUpgradeable.json` | `getPairRisk(margin, position, debt)`, `opensPaused()`, `openFeeBps()`, `closeFeeBps()` |
| Order registry | `margin.orderRegistry` | `MarginOrderRegistry.json` | `createOrder`, `modifyOrder`, `cancelOrder`, `executeOrder`, `getOrder`, `openOrdersOf`, `canExecute`, `nextOrderId`, `adapter()`, `paused()`, `MAX_ORDERS_PER_POSITION`, `MAX_ORDER_LIFETIME`, `MAX_SLIPPAGE_BPS` |
| Close adapter | `margin.closeAdapter` (v1) then `registry.adapter()` (v2) | `AvalancheMarginCloseAdapter.json` | `oraclePriceE18(positionId)` returns `(priceE18, ok)`, `isActive`, `isLong`, `positionOwner` |
| Liquidator | `margin.liquidator` | `IsolatedMarginLiquidatorUpgradeable.json` | events and errors only (the two operators call it) |
| **Range custodian** | **RANGE_CUSTODIAN (placeholder, 2.1)** | `RangeTakeProfit.json` | `createRangeOrder(positionId, presetId, positionPTokens)`, `unwind(positionId)`, `getOrder(positionId)`, `getPreset(id)`, `finalizable(positionId)`, `holdings(account)`, `claimRewards(token, to)`, `rewardClaimable(owner, token)`, `pool()`, `xPhar()`, `activeOrders()`; `finalize` is the keeper's |
| **PHAR distributor** | **PHAR_DISTRIBUTOR (placeholder, 12)** | not yet | section 12 |

### 14.2 Decimals and formulas

USDC 6; WAVAX 18; pTokens 8; DLMM vault shares 6; sAVAX/WAVAX vault shares 18; PHAR 18. Simple rate (APR) = `ratePerBlock * 33,500,000 / 1e18`; the APY shown on the markets page is the compounded form of 4.5. Oracle price of a pToken's underlying = `getUnderlyingPrice(P) / 10^(36 - underlyingDecimals)` USD per whole underlying token (WAVAX scale 1e18, USDC 1e30). Utilisation = `borrows * 1e18 / (cash + borrows - reserves)`. Use `formatUnits` for 1e18 values; never `BigNumber.toNumber()` on them.

### 14.3 Controller rejection codes (`...PeridottrollerRejection(uint256 code)`)

0 NO_ERROR, 1 UNAUTHORIZED, 2 COMPTROLLER_MISMATCH, 3 INSUFFICIENT_SHORTFALL, **4 INSUFFICIENT_LIQUIDITY** (`You do not have enough collateral for this.` or, from margin, `Position too large for the pilot limits`), 5 INVALID_CLOSE_FACTOR, 6 INVALID_COLLATERAL_FACTOR, 7 INVALID_LIQUIDATION_INCENTIVE, 8 MARKET_NOT_ENTERED, **9 MARKET_NOT_LISTED**, 10 MARKET_ALREADY_LISTED, 11 MATH_ERROR, 12 NONZERO_BORROW_BALANCE, **13 PRICE_ERROR** (`Pricing unavailable. Repay still works.` and the banner of section 6), **14 REJECTION**, 15 SNAPSHOT_ERROR, 16 TOO_MANY_ASSETS, 17 TOO_MUCH_REPAY. String reverts: `mint is paused`, `borrow is paused` (`Borrowing is currently full or paused`), `market borrow cap reached` and `borrow cash floor` (`Pilot limit reached`). Custom: `BorrowCashNotAvailable()`, `RedeemTransferOutNotPossible()` (`Not enough USDC liquidity in the market right now`). The pToken reverts instead of returning codes; always simulate before the wallet prompt. Return values of `mint`, `redeem`, `borrow`, `repayBorrow` are not a success signal.

### 14.4 Vault errors

R3 vaults: section 9.4. DLMM vault: section 8.2. Margin and order errors: 10.6. Range custodian: 11.8.

### 14.5 ethers and viem rules

* ethers v5 prints a harmless `Duplicate definition of ActionPaused` warning when loading the controller ABI. Ignore it.
* **Struct field-name collisions in ethers v5:** a returned struct with a field named like an Array method (`fill`, `map`, `filter`, `entries`, `keys`, `values`...) is shadowed. Read tuples **by index** (`order[2]`, `rung[1]`). The custodian's `Order` and `Rung` structs are read by index (11.5); the registry's `getOrder` and the executor's `positions` return fields you can also read by index.
* Do not use `eth_estimateGas` as the gas limit for any vault transaction or for `wrapper.poke()`. Use the explicit limits in the sections above, in the pre-flight simulation too (`callStatic` / `simulateContract({ gas })`). Limits are ceilings: the user pays only the gas used.
* All write transactions: simulate first, decode the revert with the merged ABI, never show hex.

---

## 15. Corrections to the older handoffs and to the addresses file

Facts below were read from mainnet at block 102,089,020 unless stated. `avalanche-pilot-addresses.json` is NOT edited by this document; where its notes are stale the live value wins.

| # | Where | Outdated statement | Correct as of 3 Dec 2026 |
|---|---|---|---|
| 1 | `avalanche-pilot-frontend-handoff.md` header and 4c | "Margin 2x is not live", "all `margin.*` addresses are `null`" | Margin is live since 11 Nov 2026 (block 100,015,218); all `margin.*` addresses are set in the JSON; `nextPositionId` 3 |
| 2 | `avalanche-pilot-frontend-handoff.md` 4b and 4d, `avalanche-dlmm-vault-frontend-handoff.md` rule 1, 5.2, 6 | no APY, APR or projected earnings of any kind | Superseded: the measured JSON value is shown with its window (5.3) |
| 3 | `avalanche-pilot-frontend-handoff.md` section 1 and 2 | `controller.oracle()` is `0x7BAB...` and `getAllMarkets()` is `[pWAVAX, pUSDC]` | The oracle is the wrapper (`lending.oracle`); `getAllMarkets()` returns three markets. `0x7BAB...` is now `margin.oracle` and the wrapper's base oracle |
| 4 | `avalanche-pilot-frontend-handoff.md` 4.1 | the USDC vault `0x855b...` has a 200 USDC cap and is a product to list | `depositCap()` is 1, `maxDeposit` 0: closed (5.5). The JSON still says `usdcVault.depositCapUnits` 200000000: stale |
| 5 | `avalanche-pilot-frontend-handoff.md` 4.1 and the JSON `vault.status` | `rebalancer()` of both R3 vaults is still the Ledger; "idle assets earn nothing until the Ledger calls `deployIdle()`" | `rebalancer()` is the rebalancer wallet (the address the JSON calls `rebalancerWalletPlanned`) on both vaults; the module deploys idle and re-centres (9.3) |
| 6 | JSON `margin.statusNote` and `margin.orders` | keeper "built but not deployed"; `nextOrderId` 1; `nextPositionIdWhenRead` 1; "No position had been opened" | The order keeper runs since 11 Nov; positions 1 and 2 existed; `nextPositionId` 3, `nextOrderId` 5. The first live execution is recorded in the margin handoff |
| 7 | `avalanche-margin-frontend-handoff.md` header and 12 | "none of the flows has been run by a user on mainnet" | An open, a take-profit execution and closes were done on mainnet on 11 Nov and later; the range upgrade is the next change (section 11) |
| 8 | `avalanche-margin-frontend-handoff.md` 3 and 4.5 | the registry's close adapter is `0x6697...` | True today; after the range ceremony read `registry.adapter()` (adapter v2) |
| 9 | `avalanche-margin-frontend-handoff.md` 5 | position size is `pWAVAX.balanceOf(account) * rate` | With range bands, add `custodian.holdings(account).collateralAmount` (10.4) |
| 10 | `avalanche-bp-dlmm-market-frontend.md` item 6 and the JSON `vault.dlmmVault.rewards` | claim calls are in a handoff on another branch; PHAR "via the off-chain distributor" as if live | Claim calls are in section 12; the distributor is not live; the JSON flag `pharCountsAsUserYield` is false |
| 11 | `avalanche-dlmm-vault-frontend-handoff.md` header | "NOT DEPLOYED, addresses TBD, ABI TBD, gas TBD" | Deployed (`vault.dlmmVault.proxy`); ABI is `avalanche-pilot-abis/PharaohDlmmVault.json`; symbol `pdUSDC`, 6 decimals; gas figures in 8.2 are fork-rehearsal values |
| 12 | `avalanche-pilot-frontend-notes.md` 2, 3 | "USD CAP" placeholders (5,000, 2,500, 2,000), the cash floor "20 percent of supply" | Pilot values: borrow cap 200 USDC, cash floor 50 USDC, margin position cap USD 200, debt cap USD 100 |
| 13 | `avalanche-pilot-frontend-notes.md` 1 | exit cost 0.54 percent USDC and 1.23 percent WAVAX; gas "4,000,000 for the first deposit, 2,000,000 for others" | Use the R3 numbers (about 0.5 percent and 1.2 to 1.3 percent, labelled "about") and one 4,000,000 limit for every R3 vault transaction (9.2) |
| 14 | `avalanche-order-keeper.md` and the margin handoff | order keeper `gasPerExecution` 2,200,000 | Host setting becomes 3,500,000 at the ceremony (not a frontend matter) |
| 15 | `avalanche-range-take-profit.md` 12 | "bands at +1, +3, +5 percent" without the fully-converted levels | Section 11.2 tells the user both where a band starts and where it can be taken |

---

## 16. What changed since the last handoff

| Area | Before | Now |
|---|---|---|
| pUSDC supply APY | shown as a computed rate | `0.00%` with the tooltip `Rises as USDC is borrowed` while nothing is borrowed (5.1) |
| pWAVAX | "collateral" label | `Collateral only, CF 30%`, factor and pause flag read live (5.2) |
| bpPHAR-USDC | listed, TVL of the market only | market TVL and vault TVL side by side, measured APY with the fees and PHAR split, PHAR label `PHAR rewards (distribution not live yet)` (5.3) |
| Vault yield | never show a return | the measured value from the public JSON, with `windowDays` and a "not a promise" line (4, 5.3) |
| sAVAX/WAVAX vault | in the older handoff, not on the markets page | a row on the markets page and a full screen (5.4, 9) |
| CL USDC/USDt vault | open at 200 USDC | closed, withdraw only (5.5) |
| DLMM vault | spec stage, addresses TBD | live; ABI file added; screens specified (8) |
| Margin | not live (pilot handoff) / no position yet (margin handoff) | live and used; order keeper running |
| Range take-profit | prototype | preset 4 only, best effort; create, card, cancel, finished states, errors, interplay (11); hidden until the custodian address exists |
| Margin close gas and adapter | adapter v1 | adapter v2 after the ceremony; read `registry.adapter()`; higher gas with bands (10.3, 11.9) |
| Position size read | pWAVAX balance | plus `custodian.holdings(account)` when a range order is active (10.4) |
| Data feed | chain reads only | public daily JSON with staleness and fallback rules (4) |
| PHAR | not live | claim screen specified behind `PHAR_DISTRIBUTOR` (12) |
| New ABI files | none | `RangeTakeProfit.json`, `PharaohDlmmVault.json` (both compiler output), `MarginOrderRegistryV2.json` (hand-merged) (3) |
| Explicit gas limits for margin and range | none given | **new in this file, not from the older handoffs:** open 4,000,000, close 3,000,000 (6,000,000 with an active range order), range create 4,000,000, range cancel 3,000,000, DLMM deposit 1,000,000, redeem 1,500,000, in-kind 1,000,000. They are ceilings derived from fork measurements (3 to 4 times the measurement), not mainnet measurements. A wallet must hold `limit x max fee per gas` in AVAX at send time (4,000,000 gas at 25 gwei is 0.1 AVAX of headroom, not a charge), so show `Not enough AVAX for gas` when the balance is below that |

---

## 17. UI strings (exact)

`{x}` marks a value filled by the app. All strings are plain text. Do not add emoji. Use the straight apostrophe as written. **Casing:** the product owner's list wrote the tooltip as `rises as USDC is borrowed` and the stale badge as `data delayed`; this file uses sentence case (`Rises as USDC is borrowed`, `Data delayed`). Keep sentence case unless the owner asks for the lower-case form verbatim (open question 9).

| Key | String | When shown |
|---|---|---|
| `usdc.supplyApy.zero` | `0.00%` | pUSDC supply APY when utilisation is 0 or the supply rate is 0 |
| `usdc.supplyApy.zeroTip` | `Rises as USDC is borrowed` | tooltip on the line above (hover and tap) |
| `usdc.supplyApy.tiny` | `<0.01%` | supply rate above 0 but below 0.005 percent |
| `wavax.label` | `Collateral only, CF {cf}%` | pWAVAX when WAVAX borrowing is paused; `{cf}` live |
| `wavax.borrowDisabled` | `Borrowing WAVAX is paused` | disabled borrow button on pWAVAX |
| `wavax.borrowOpenWarning` | `WAVAX borrowing is open. Margin positions cannot be opened right now.` | margin screen if `borrowGuardianPaused(pWAVAX)` is false |
| `bp.label` | `Collateral only, CF {cf}%` | bpPHAR-USDC row |
| `bp.sub` | `Pharaoh DLMM USDC/USDt vault share` | under the label |
| `tvl.market` | `Market TVL` | bpPHAR-USDC row |
| `tvl.vault` | `Vault TVL` | bpPHAR-USDC row |
| `dlmm.tvl.note` | `Market TVL is the part of the vault supplied as collateral here. Vault TVL is everything in the vault.` | under the two TVL numbers |
| `apy.headline` | `{userApyPct}% measured APY` | DLMM and sAVAX/WAVAX rows and screens |
| `apy.fees` | `Trading fees {feesApyPct}%` | split line |
| `apy.phar.notLive` | `PHAR rewards (distribution not live yet) {pharAprPct}%` | split line while `pharCountsAsUserYield` is false |
| `apy.phar.live` | `PHAR rewards {pharAprPct}%` | split line while `pharCountsAsUserYield` is true |
| `apy.window` | `Measured over {windowDays} days since launch. Not a promise; it can change or be negative.` | under every APY |
| `apy.shortWindow` | `short window` | chip when `windowDays < 30` |
| `apy.na` | `n/a` | any null, missing or unavailable number |
| `data.delayed` | `Data delayed` | badge when the file is older than 36 hours |
| `data.updated` | `Updated {relative}` | footer, file in use |
| `data.live` | `Live data` | footer, chain reads only |
| `pilot.short` | `Pilot: limits are small on purpose.` | footer of the markets page |
| `price.fallback` | `Share price in fallback mode (vault feed outage), borrow power reduced. About {h} hours left.` | wrapper fallback |
| `price.unavailable` | `Pricing unavailable for the DLMM share market.` | wrapper price 0 |
| `price.nav` | `Vault NAV` | label of the share price |
| `vault.full` | `This vault is full for now. Room left: {room}.` | no room |
| `vault.capReached` | `Pilot cap reached` | `totalAssets` above the cap |
| `vault.closed` | `Closed to new deposits` | CL USDC/USDt vault card |
| `vault.paused` | `Deposits are paused. You can still withdraw.` | R3 vault paused |
| `vault.rebalance.text` | `The vault holds a position in Pharaoh's sAVAX/WAVAX pool. When the pool price leaves the position's range, or comes close to its edge, an automated rebalancer moves the position, at most once an hour. While the position is out of range the vault earns no fees and new deposits are refused until it is moved. Rebalancing costs swap fees; that cost is already inside the share price.` | sAVAX/WAVAX vault screen |
| `dlmm.guard.unsafe` | `Deposits are paused by the safety guard (price check). Withdrawals are not affected.` | DLMM unsafe |
| `dlmm.guard.latched` | `Deposits are paused by the safety guard until the Peridot team releases it. Withdrawals are not affected.` | DLMM latched |
| `dlmm.hook` | `Withdrawals depend on Pharaoh's contracts. The pool calls a Pharaoh reward contract every time liquidity is withdrawn. If that contract fails or is changed by Pharaoh, all withdrawals from this vault, including withdrawing in both tokens, can be blocked until Pharaoh fixes it. Peridot cannot unblock them. Only deposit what you can leave there for an unknown time.` | DLMM deposit and withdraw screens |
| `dlmm.band.out` | `The pool price has left the vault's range; the keeper re-centres it, usually within minutes. While out of range the vault earns no fees and no PHAR.` | band out of range |
| `phar.disclosure.notLive` | `PHAR distribution is not live yet. PHAR is currently collected by the protocol Safe.` | before the distributor |
| `range.name` | `Best-effort take-profit` | feature name |
| `range.short` | `Your WAVAX is placed in price bands above today's price. As the market trades up through a band, the WAVAX in it turns into USDC. A keeper then finalises the band: your loan is repaid first and you receive what is left. This is best effort, not a guaranteed sale.` | create screen |
| `range.ladder` | `70% of the position at about +1%, 20% at about +3% and 10% at about +5% above today's price. Each band is about 2% wide and is taken once the price is above the whole band.` | create screen |
| `range.spike` | `A band is only converted while the price is above it. If the price crosses a band and falls back before the keeper has finalised it, the WAVAX comes back to your position. You lose nothing, but the take-profit did not happen. A band is not a market order, and a very short spike can be missed.` | create screen and order card |
| `range.oracleBound` | `The keeper also waits while the pool price and the oracle price differ by more than 1%. It never takes profit at a price the oracle does not confirm.` | info box |
| `range.closeFirst` | `If you close the position, a stop-loss executes, or the position is liquidated while bands are active, the remaining bands are first taken back into the position and then the position is closed. You do not need to cancel first. If a band was partly converted, the USDC it holds repays your loan first.` | info box |
| `range.health` | `While bands are active, the WAVAX in them still counts toward your health factor at the oracle price, so placing bands does not change your health.` | info box |
| `range.notPromise` | `Take-profit levels are targets, not guarantees. Fast moves, thin liquidity, oracle delays or network congestion can prevent a band from being finalised.` | footer of the screen |
| `range.partial` | `Part of your take-profit has been taken. Your loan is repaid from it first. The position stays open; you receive the rest when the last band is taken, or when you close.` | after rung 1 is taken |
| `range.cancel.text` | `All bands are removed. Your WAVAX goes back into the position. If a band was partly converted, the USDC it holds repays your loan first. Nothing is lost except the take-profit itself.` | cancel confirm |
| `range.rung.waiting` | `Waiting` | rung ACTIVE, price below the band |
| `range.rung.converting` | `Converting, about {pct}% crossed` | rung ACTIVE, price inside the band |
| `range.rung.crossed` | `Crossed, waiting for the keeper to finalise` | rung ACTIVE, price above the band |
| `range.rung.settled` | `Taken: converted to USDC, loan repaid first` | rung SETTLED |
| `range.rung.unwound` | `Returned to the position` | rung UNWOUND |
| `range.create` | `Create best-effort take-profit` | create button |
| `range.cancel` | `Cancel take-profit` | cancel button |
| `range.blockedByTp` | `Cancel your take-profit order first. A position cannot have both.` | create blocked by a registry take-profit |
| `range.blockedByRange` | `Cancel your best-effort take-profit first. A position cannot have both.` | `Add take-profit order` blocked by an active range order |
| `range.stopLossNote` | `A stop-loss also takes back any active take-profit bands before closing.` | stop-loss form |
| `orders.bestEffort` | `Take-profit and stop-loss orders are best effort. Fast moves, thin liquidity or a pool price far from the oracle can stop them from filling. Liquidation is the backstop.` | order forms |
| `margin.insolvent` | `Insolvent: the position can no longer be recovered by closing` | insolvent position |
| `margin.liqTiming` | `Manage your own health factor.` | health panel |
| `range.status.*` | `Active` / `Complete` / `Cancelled` / `Take-profit ended: position closed` / `Take-profit ended: position liquidated` / `Take-profit ended` | order card header by status and reason (11.7) |
| `err.generic` | `The transaction would fail. Nothing was sent.` | any unmapped revert |
| `err.funds` | `Not enough balance or approval.` | allowance or balance errors |
| `err.cap` | `Pilot limit reached` | borrow cap or cash floor |
| `err.price` | `Price unavailable` | any price read that failed |

---

## 18. Acceptance checklist (27 checks)

Use a test wallet with a few USD of USDC, some AVAX for gas, and the app pointed at mainnet. Commands are read-only `cast` calls: `export ETH_RPC_URL=<your RPC>`; to read at a fixed block put `--block N` before the address. Variables used below are defined in the block that follows.

Paste-ready variables, generated from `avalanche-pilot-addresses.json`:

```
export ETH_RPC_URL=<your Avalanche C-Chain RPC>
export CTRL=0xbE938cD7C25E0E4d0604Fa3F9f0a8b5b67b3D51A
export ORACLE=0x939520DC0e93b23AD82aB123c728beBfD2979b1B
export PUSDC=0x0f7849CD9E54ffb027aacaEec82007cca9470098
export PWAVAX=0x12f1F4Fc057a76f473B781ce2Fa88E55ef8581B1
export BP=0x696Cd6f727cD3D35DB22044b12cD2ffB41c6a667
export USDC=0xB97EF9Ef8734C71904D8002F8b6Bc66Dd9c48a6E
export WAVAX=0xB31f66AA3C1e785363F0875A1B74E27b85FD66c7
export DLMM=0x278B1b625C74B1926C5F989ddE601f3C5Ba27f7D
export WVAULT=0xe9a53f0077f9cf767a95Ce75Da483E906eE190E8
export CLVAULT=0x855bF832f26a294d28500db59eE941dE3d654129
export EXEC=0x445D51c8A684139e0Ec215C3Ed827D94Ee8b53af
export MVAULT=0x64DD15BD97aA41AAb46B963AFcBd2120f54fe0Ce
export QUOTER=0x066328FDCB526F57E69b2Ee2C196dE7a8465023E
export RISK=0xE022c90DB98ea8B1615c5B422Cbf46878B76a470
export CONFIG=0x5d59C647CC4bD6C05b4E9205c23062d490699631
export REG=0x4676C8Cf50CEd18683d255faEC4DaA882cbef440
export TESTER=<your test wallet>
# after the range ceremony:
export RANGE_CUSTODIAN=<margin.range.custodian>
```

1. **pUSDC supply APY zero state.** With no borrows, the row shows `0.00%` and the tooltip `Rises as USDC is borrowed`. Check: `cast call $PUSDC "totalBorrows()(uint256)"` is 0 and `cast call $PUSDC "supplyRatePerBlock()(uint256)"` is 0.
2. **pUSDC rates.** Borrow APY equals `borrowRatePerBlock * 33.5M / 1e18` (2.00% at the snapshot): `cast call $PUSDC "borrowRatePerBlock()(uint256)"`.
3. **pWAVAX label.** Row shows `Collateral only, CF 30%`. Check: `cast call $CTRL "markets(address)(bool,uint256,bool)" $PWAVAX` returns CF `300000000000000000`, and `cast call $CTRL "borrowGuardianPaused(address)(bool)" $PWAVAX` is `true`. Change nothing; confirm the string is built from these reads (code review: no literal 30).
4. **WAVAX borrow disabled.** The borrow button on pWAVAX is disabled with `Borrowing WAVAX is paused`.
5. **bpPHAR-USDC label and no borrow.** Row shows `Collateral only, CF 50%`; no borrow button. Check: CF `500000000000000000`, `borrowGuardianPaused($BP)` true.
6. **Two TVLs.** The DLMM row shows `Market TVL` and `Vault TVL`; vault TVL equals `cast call $DLMM "totalAssets()(uint256)"` divided by 1e6 (16.978645 at the snapshot); market TVL equals `totalSupply * exchangeRateStored / 1e18` of `$BP` times the share price.
7. **Measured APY block.** With a valid JSON the DLMM row shows the headline `userApyPct`, `Trading fees`, `PHAR rewards (distribution not live yet)` (flag false) and `Measured over the last N days...`. Flip the fixture flag to true: the label becomes `PHAR rewards`. The headline never equals the sum you compute.
8. **JSON null and negative.** With `userApyPct: null` and `feesApyPct: null` (the expected state for the DLMM vault today) the headline shows `n/a`, the fees line shows `n/a`, and a non-null `pharAprPct` is still shown on its information line; with `-0.40` the headline shows `-0.40%`.
9. **JSON stale.** Set the fixture `updatedAt` to 40 hours ago: `Data delayed` appears, chain-read numbers are used, the APY shows `n/a`. At 35 hours it does not.
10. **JSON failure.** Block the URL (CORS error, 404, invalid JSON, `schemaVersion` 2): no error page, APY `n/a`, everything else from the chain.
11. **Share price states.** `cast call $ORACLE "shareState()(uint256,uint256,uint64,bool,uint256)"` returns `usingFallback` false: no banner. Force the fixture to `true` with 36,000 seconds left: banner `Share price in fallback mode ... About 10 hours left.` Force price 0: the `Pricing unavailable` banner and disabled borrow and withdraw.
12. **DLMM vault read.** The vault screen shows the cap 200 USDC and room: `cast call $DLMM "depositCap()(uint256)"` is 200000000; room equals `depositCap - totalAssets`.
13. **DLMM deposit.** Approve and deposit 2 USDC with an explicit gas limit (1,000,000). Shares appear: `cast call $DLMM "balanceOf(address)(uint256)" $TESTER`. The UI says `Deposited; invested at the next re-centre` when the band is out of range.
14. **DLMM exits.** Both exit buttons are visible. `redeemInKind` simulation shows two amounts (USDt and USDC) before sending. Withdraw all via the USDC exit succeeds or, if its simulation reverts, the in-kind button is promoted.
15. **DLMM cap error.** Try to deposit above the room: the UI blocks the input at the room; a direct `eth_call` of `deposit` above the cap decodes to `CapExceeded` and shows `The pilot cap is full. Room left: X.` Verified on 3 Dec 2026: `cast call $DLMM "deposit(uint256,address)" 999999999999 <any address>` reverts with `0xf480e285` (`CapExceeded`, cap `0x0bebc200` = 200,000,000); the ABI also has `ERC4626ExceededMaxDeposit` (not seen).
16. **Share market flow.** Deposit shares to `$BP`: `approve`, `mint`, `enterMarkets([$BP])`; liquidity rises by about 50% of the shares' value (`getAccountLiquidity`). Withdraw: `redeem`, vault `redeem`.
17. **sAVAX/WAVAX vault row and screen.** Row shows TVL (2.98 WAVAX at the snapshot), cap 25.0409 WAVAX, room 22.0599, share price 1.0110, the measured APY block, and the rebalancing text. Check `cast call $WVAULT "totalAssets()(uint256)"`.
18. **sAVAX/WAVAX deposit and redeem.** Wrap 0.2 AVAX, approve, deposit with gas limit 4,000,000, then `redeem` all with the same limit. Input is capped at 99.99% of the room. A paused-vault test (fixture) disables deposit and keeps redeem.
19. **CL vault closed.** `cast call $CLVAULT "maxDeposit(address)(uint256)" $TESTER` is 0 and `depositCap()` is 1: no deposit UI exists; a wallet with shares sees `Closed to new deposits` and a working withdraw.
20. **Margin open and close.** Open a 2x position with 5 USDC margin (explicit gas limit 4,000,000). The card shows size, debt, health, liquidation price. Close it (gas limit 3,000,000); the proceeds show in the margin vault balance; withdraw and redeem to USDC.
21. **Margin limits.** The open form shows position cap USD 200 and debt cap USD 100 read from `cast call $CONFIG "getPairRisk(address,address,address)" $PUSDC $PWAVAX $PUSDC`, and refuses nothing itself (the contract refuses).
22. **Orders.** Create a stop-loss and a take-profit on a position (`triggerAbove` true for take-profit), see `Take-profit and stop-loss orders are best effort...`, cancel both. `cast call $REG "openOrdersOf(uint256)(uint256[])" <positionId>` is empty afterwards.
23. **Range feature hidden before the ceremony.** With `margin.range` absent from the addresses file, and `cast call $RISK "rangeCustodian()(address)"` reverting, there is no range wording anywhere in the app (search the rendered DOM for `take-profit band`).
24. **Range gating after the ceremony.** With `margin.range.custodian` set, `cast call $RISK "rangeCustodian()(address)"` equals it, and `cast call $RANGE_CUSTODIAN "getPreset(uint8)((bool,uint8,int24[3],int24[3],uint16[3]))" 4` shows `enabled` true, the create button appears on an ACTIVE long; `getPreset(1)` shows disabled and the app offers only preset 4.
25. **Range create and card.** Create a preset 4 order on a small test position (gas limit 4,000,000). The card shows 3 rungs (70, 20, 10), `Waiting`, the bands' USD prices from the ticks, `Committed`, and `Current value of the bands`; the position size still reads the full WAVAX (pWAVAX balance plus `holdings`). `cast call $RANGE_CUSTODIAN "getOrder(uint256)" <positionId>` agrees (status 1, rungCount 3).
26. **Range interplay and cancel.** With the range order active, `Add take-profit order` is disabled with the blocked text; a stop-loss can still be created. Cancel the range order (`unwind`, gas limit 3,000,000): the card shows `Take-profit cancelled`, WAVAX is back in the position (`pWAVAX.balanceOf(account)`), and a take-profit order can be created. Then create a registry take-profit and try to create a range order: the UI blocks it, and a forced call decodes `PositionNotEligible(5)`.
27. **Range close-first and errors.** With a range order active, close the position (gas limit 6,000,000): the order reads `Take-profit ended: position closed`, the proceeds are in the margin balance. Decode a forced `PoolOracleDeviation` or `NotOwner` to the strings of 11.8. The ceremony owner does this once with a few USDC before anyone else is told the feature exists.

---

## 19. Do not do

* Do not hard-code any limit, factor, rate, price, cap, address or decimal that is read from the chain (CF 0.3, CF 0.5, caps 200, floor 50, position cap 200, debt cap 100). The only constant allowed is `33,500,000` blocks per year, which belongs to the rate model.
* Do not type an address into code; read the addresses file. Addresses not in the file are live reads (section 2).
* Do not compute, extrapolate, annualise or forecast any yield in the frontend. Show only `userApyPct`, `feesApyPct`, `pharAprPct` from the JSON with `windowDays`, and `n/a` when absent. Never add the PHAR part to the headline yourself.
* Do not call PHAR income of the depositor while `pharCountsAsUserYield` is false.
* Do not use `eth_estimateGas` as the gas limit for any vault transaction or for `wrapper.poke()`; use the explicit limits (8.2, 9.2, 10.3, 11.4, 11.6) and the same limit in the simulation. A `poke()` with an estimated limit silently stores nothing.
* Do not read tuples by field name in ethers v5 for structs such as the custodian `Order` and `Rung`, the registry `Order` or the executor `Position`; read by index. A field named `fill`, `map`, `filter` collides with an Array method.
* Do not use `BigNumber.toNumber()` on 1e18 values.
* Do not offer deposit on the closed CL USDC/USDt vault; do not offer `mint` or `withdraw(assets, ...)` on any vault; do not call owner or rebalancer functions (`pause`, `setDepositCap`, `deployIdle`, `rebalance`, `tripGuard`, `clearGuard`, `harvestRewards`).
* Do not offer borrow on pWAVAX or on bpPHAR-USDC.
* Do not show the range feature while the custodian address is empty or `riskEngine.rangeCustodian()` reverts. Do not offer presets 1, 2, 3.
* Do not offer `Add take-profit order` on a position with an active range order; do not offer range create while a registry take-profit is open.
* Do not describe take-profit, stop-loss or the range take-profit as guaranteed. Do not say "protected down to X" for a stop-loss.
* Do not show a USD value for PHAR when `prices.pharUsd` is null.
* Do not render JSON `notes` as HTML; do not send credentials to the JSON host; do not show an error page when the JSON fails.
* Do not use the JSON's `margin.closeAdapter` as the close path after the range ceremony; read `registry.adapter()`.
* Do not build "repay all" from `borrowBalanceStored`; approve more and use `2^256-1`.
* Do not send a vault or margin transaction without simulating it first and showing the decoded reason.
* Do not use `exitMarket` without checking the controller's return code (it returns an error code and does not revert).
* Do not show raw hex to the user, ever.

---

## 20. Placeholders, open questions and the facts still to arrive

Placeholders in this file (everything else is read from the chain or the addresses file):

| Placeholder | Filled by | When |
|---|---|---|
| RANGE ADDRESSES (2.1): custodian, adapter v2, implementations, stub | the range ceremony, then `margin.range` in the addresses file | at the ceremony, before testing |
| `RangeTakeProfit.json` re-copy | ceremony owner, only if the committed source differs from `2f9c073b` | at the ceremony |
| `PUBLIC_DATA_URL` bucket choice (4.1): URL above is the default | the operator (upload, CORS, daily timer) | before testing |
| `PHAR_DISTRIBUTOR`, the final claim ABI and the epoch file URL (12) | `avalanche-phar-distributor-a-live-ceremony.md` and the ceremony | when the distributor goes live |
| `DLMM_PROBE_HOLDER` (8.3) | the team | decision |

Open questions for the user:

1. The closed CL USDC/USDt vault: hide it for wallets without shares (default here) or keep a visible closed row?
2. Confirm that the measured JSON APY replaces the old "no APY ever" rule for the two vaults (5.3, item 8), including the `short window` chip below 30 days.
3. The DLMM exit check needs a wallet that holds at least 10 shares to run `redeemInKind` as a probe. Give one (`DLMM_PROBE_HOLDER`), or accept that deposits stay enabled with the hook caveat shown permanently.
4. Resolved: the lending APY is compounded daily (4.2, 4.5), confirmed by the yield measurement document.
5. The job publishes `feesApyPct` only from a 14-day window and outside the NAV noise band, otherwise `null`. The DLMM headline will therefore likely read `n/a` for now. Is `n/a` acceptable on the markets page, or should the row show something else?
6. CORS on the Spaces bucket is an operator task (the upload tool has `get-cors` and `put-cors` commands behind a typed confirmation); public-read and the `max-age=300` header are set by the upload. Who sets the CORS origins, and which origins (the frontend host names are not known to this file)?
7. At the snapshot the DLMM band reads out of range (`bandState().outOfRange` true) while `rebalanceAllowed()` is true and the guard is clean. If the keeper does not re-centre soon after the snapshot, the vault earns nothing; this is for the operator, not the frontend, but the band banner will be visible to testers.
8. The `usdcVault.depositCapUnits` in the addresses file is stale (cap is 1). Update the file or leave it?

9. Casing of the two strings quoted in the product owner's list (`rises as USDC is borrowed`, `data delayed`): sentence case is used here (section 17). Keep, or use the lower-case form verbatim?

Facts that arrived while this file was being written, and what is still missing (checked at 14:30 local time on 3 Dec 2026):

* **The public-data job exists and was tested** (`contracts/tools/avalanche-public-data/`, 31 tests, one real run at block 102,095,629). Bucket `peridot-evidence`, `fra1`, `avalanche/public-data.json`. **Not yet done by the operator:** first upload, CORS (almost certainly not set; anonymous preflight gave 403), daily timer. The CORS origins are still unknown.
* **The yield measurement document exists** (`avalanche-vault-yield-measurement-20261203.md`); section 4.2 was checked against it.
* **The PHAR distributor ceremony document exists** (`avalanche-phar-distributor-a-live-ceremony.md`) but the distributor is not live. A distributor ABI file is being prepared in the scratch area of that job; its function list equals the planned list of section 12 (`claim`, `claimMany`, `epochCount`, `epochInfo`, `isClaimWindowOpen`, `isClaimed`, `verifyLeaf`, `leafOf`, plus owner functions). No address, no epoch file URL.
* **The range ceremony has not run.** Nothing about it has an address.
