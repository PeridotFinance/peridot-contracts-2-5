// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {RangeTakeProfit} from "./RangeTakeProfit.sol";

/// @title Emergency rollback target for the range custodian PROXY (DRAFT ceremony, section 8.4). NOT ACTIVE: the proxy points at `RangeTakeProfit`;
/// the Ledger would upgrade the proxy's ProxyAdmin to this implementation only in an emergency (`upgradeAndCall(custodianProxy, stub, 0x)`).
///
/// It can ONLY return liquidity to positions. It INHERITS `RangeTakeProfit`, so its storage layout is the same by construction (no variable is
/// declared here; `forge inspect` against the parent is part of the layout tool), and every path that gives value back to a position or its owner
/// is exactly the parent's code: `unwind` (owner, liquidator, order adapter, executor), `finalize` of a rung the pool has fully crossed (debt repaid
/// first through the executor's `rangeReturn`), `claimRewards`, and the views the engine reads (`holdings`, `activeOrders`, `finalizable`,
/// `getOrder`, `getPreset`). The three functions that CREATE exposure or reach the configuration are replaced by reverts: no new order, no preset
/// change, no change of who may unwind. There is no fee path (the fee split no longer exists). The only admin reach left is the one every proxy has:
/// the ProxyAdmin's upgrade.
contract RangeTakeProfitStub is RangeTakeProfit {
    error StubOnlyReturnsLiquidity();

    function createRangeOrder(uint256, uint8, uint256) external pure override returns (uint256) {
        revert StubOnlyReturnsLiquidity();
    }

    function setPreset(uint8, bool, uint8, int24[3] calldata, int24[3] calldata, uint16[3] calldata) external pure override {
        revert StubOnlyReturnsLiquidity();
    }

    function setUnwinders(address, address) external pure override {
        revert StubOnlyReturnsLiquidity();
    }
}
