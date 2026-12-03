# bpPHAR-USDC (DLMM vault-share market): frontend handoff (LIVE since 26 Nov 2026)

Status: **listed and live on Avalanche C-Chain mainnet.** Seeded and supply opened, collateral factor 0.5 (T10 tx `0xa04b3ed0247890e5aaac6ae61bf3425c65d751a462f3db5879938eed4978f724`, block 101,462,647), vault deposit cap reopened to 200 USDC (Safe tx `0x2bf996fa8f7d2770dbce54734781986070ca375d6998d48cdb55458f5d05c017`, block 101,462,715). Procedure and evidence: `avalanche-bp-dlmm-ceremony-20261119.md`. Machine-readable addresses: `avalanche-pilot-addresses.json` (`lending.markets["bpPHAR-USDC"]`, `lending.shareOracleWrapper`, `vault.dlmmVault`); ABI of the wrapper: `avalanche-pilot-abis/PharaohDlmmShareOracle.json` (the pToken and controller ABIs are the existing ones in `avalanche-pilot-abis/`).

## Addresses (chain 43114)
| Item | Address |
|---|---|
| Controller (Unitroller, controller ABI) | `0xbE938cD7C25E0E4d0604Fa3F9f0a8b5b67b3D51A` |
| **bpPHAR-USDC market (pToken, PErc20Delegator)** | `0x696Cd6f727cD3D35DB22044b12cD2ffB41c6a667` |
| Its underlying = **Pharaoh DLMM USDC/USDt vault (ERC-4626 share, 6 decimals, asset USDC)** | `0x278B1b625C74B1926C5F989ddE601f3C5Ba27f7D` |
| **Share-price oracle wrapper v3 (now the controller's `oracle()`)** | `0x939520DC0e93b23AD82aB123c728beBfD2979b1B` |
| pToken delegate | `0xE55bFCD921d1D810EEd73B0BFfD282B3090F87B5` |
| pUSDC (the market users borrow from) | `0x0f7849CD9E54ffb027aacaEec82007cca9470098` |
| Previous oracle (the wrapper's base oracle, rollback target) | `0x7BAB5406Cb4929f9b9492e1b2a43b65BF93AaFC0` |
| Vault owner Safe (1-of-1) | `0x80f4207e0810EA2C39B6C8387E5ffC6FF34dfB12` |

Live values at block 101,462,715 (26 Nov 2026): CF 0.5, `mintGuardianPaused` false (supply open), borrow cap 1 (the share market cannot be borrowed), share price 0.99943 USD (`convertToAssets(1e6)` 999,568 times the live USDC price), vault deposit cap 200 USDC with 16.99 USDC held, pUSDC cash 273.95 USDC, borrows 0, borrow cap 200 USDC, cash floor 50 USDC. These move: read them live, never hard-code.

## The user flow (show it as two steps)
1. **Deposit USDC into the DLMM vault** (approve USDC to the vault, `deposit`), which mints vault shares (6 decimals, about 1 USDC per share). The vault's deposit cap is **200 USDC in total** across all users: show `depositCap() - totalAssets()` as the room left and disable the button above it. The vault yield is mostly PHAR (see item 6).
2. **Supply the shares to the bpPHAR-USDC market**: approve the shares to the market, `mint(amount)`, then `enterMarkets([market])` (controller) so the shares count as collateral. Show the live `markets(market).collateralFactorMantissa` (0.5), not a constant.
3. **Borrow USDC from pUSDC** against them (`borrow` on pUSDC). Limits: the pilot borrow cap (200 USDC total, shared with the pWAVAX collateral route and with margin) and the cash floor (50 USDC must stay in the market): show `min(borrowCap - totalBorrows, getCash - 50)`.
Withdraw reverses it: repay, `redeem` on the market, vault `redeem`/`withdraw`. A vault exit costs a little (the vault's conservative valuation and swap costs): show the exit cost from the existing vault screen wording in `avalanche-pilot-frontend-notes.md`.

## Rules for the screens
1. **The share market cannot be borrowed.** Hide any borrow action on it (borrow cap 1, borrow paused).
2. **Entering the market is free and not gated by a balance.** An account that has entered the share market is affected by the share price in EVERY market (item 5b). Offer "enter" only together with a supply, and show the banner below whenever pricing is unavailable.
3. **Two pricing states (read `wrapper.shareState()` and `wrapper.getShareUsdPrice()`).**
   - **(a) FALLBACK** (`usingFallback` true): one of the vault's Chainlink feeds (USDC/USD or USDT/USD) is stale or bad. The share is priced at the last good value minus 3%, for up to 24 h (`fallbackSecondsLeft`) after the last `poke()`. Borrow power on share collateral is about 3% lower; liquidation keeps working. Show "share price in fallback mode (vault feed outage), borrow power reduced" and the hours left.
   - **(b) PRICE 0** (`getUnderlyingPrice(market) == 0`): after the 24 h window, at once for any other vault failure (failed pair read, empty NAV), or when the USDC feed is stale. An account that has entered the share market then cannot borrow, redeem, exit or be liquidated in ANY market (controller error code 13, PRICE_ERROR; repay still works). Show a banner "pricing unavailable for the DLMM share market" and disable borrow, withdraw and exit actions that would revert.
   - Normal case: the price comes live from the vault. The pilot's operator pokes the stored fallback value every 6 hours; nobody else needs to.
4. **Share price is a vault NAV** (oracle-marked), not the exit price: label it so. Show "about 1 USDC per share" from `convertToAssets`.
5. **Liquidation.** A liquidator who repays an underwater borrower's USDC seizes the share pTokens (close factor 50%, incentive 108%; about 97.2% of the seize after the 2.8% protocol share). Show the liquidation risk (health) from the controller's account liquidity as for the other markets.
6. **PHAR split (show before supplying).** PHAR emissions of the vault go to depositors by the off-chain distributor, 90% to depositors by default. Market suppliers are paid by pToken balance, time-weighted, and claim with the wallet they supplied from; a contract that supplied (e.g. a margin account) is excluded unless allowed; the permanent seed is excluded. Claim calls: `avalanche-dlmm-vault-frontend-handoff.md` (branch `feat/dlmm-rewards-boosted`).
7. **Revert handling.** User actions on the controller revert with a custom `…PeridottrollerRejection(code)`; map code 13 (price error) to the banner in 3b, and the borrow-cap and cash-floor rejections to "pilot limit reached". Gas: estimate normally for user actions (a price read that cannot be done reverts instead of succeeding). Do NOT use `eth_estimateGas` for `wrapper.poke()` if you ever call it: it returns a starved amount at which `poke()` silently stores nothing; the operator sends it with an explicit limit.
8. **Reading structs with ethers v5:** a field named `fill`, `map`, `filter` etc. in a returned struct collides with Array methods; read by index (this bit the range-tp lens, `rung[1]`).

## Pilot limits the screens must show (all read live)
Vault deposits 200 USDC in total (raised when the grant deposit arrives); USDC borrowing 200 USDC in total; share CF 0.5; pWAVAX CF 0.3 with WAVAX borrowing paused; pUSDC cash floor 50 USDC. About 10 to 12 testers at 10 to 20 USD each fit under these caps.

## Not done / follow-ups
Telegram alerts and per-host dead-man checks come after this handoff. The poke operator and both liquidators run the build that knows the wrapper; the share liquidation route is enabled on op1 and op2.
