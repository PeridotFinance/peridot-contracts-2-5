// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {AggregatorV3Interface} from "@chainlink/contracts/src/v0.8/shared/interfaces/AggregatorV3Interface.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IsolatedMarginTypes} from "@peridot/margin/IsolatedMarginTypes.sol";
import {RangeFixture} from "./RangeFixture.sol";
import {RangeTakeProfit} from "../src/RangeTakeProfit.sol";
import {IsolatedMarginExecutorUpgradeable as RExecutor} from "../src/engine/IsolatedMarginExecutorUpgradeable.sol";

/// @notice DECISION 2 ("any close or liquidation first withdraws the remaining rungs, then closes") on the old-pin fixture (block 99,859,291):
/// the margin stack is deployed by the real script and upgraded in setUp. ORACLE: every test here MOCKS the Chainlink feeds (RangeFixture sets
/// the real value at the pin as the starting answer and re-writes it on each move; a fork cannot move a real feed and `vm.warp` makes real feeds
/// stale). Pool swaps are real. Rehearsal 6 (RangeUpgradeRehearsal6.t.sol, live stack at a recent block) uses the REAL feeds for the open,
/// the upgrade and the pre-upgrade closes.
contract RangeUnwindFirstForkTest is RangeFixture {
    uint256 internal constant MARGIN = 90e6;

    function _create(uint256 id, uint8 preset) internal returns (RangeTakeProfit.Order memory) {
        vm.prank(ALICE);
        rtp.createRangeOrder(id, preset, 0);
        return rtp.getOrder(id);
    }

    function _closeCall(address who, uint256 id, uint16 closeBps) internal returns (bool ok, bytes memory ret) {
        vm.prank(who);
        (ok, ret) = address(executor).call(
            abi.encodeWithSelector(RExecutor.closePosition.selector, RExecutor.CloseParams(id, closeBps, type(uint256).max, 0, 0, "", ""))
        );
    }

    function _equityOf(address who) internal returns (uint256) {
        return Math.mulDiv(mVault.freeBalance(who, PUSDC), pUsdc.exchangeRateCurrent(), 1e18);
    }

    function _custodianEmpty() internal view {
        assertEq(IERC20(WAVAX).balanceOf(address(rtp)), 0, "custodian WAVAX");
        assertEq(IERC20(USDC).balanceOf(address(rtp)), 0, "custodian USDC");
    }

    /// the mid tick of rung 0 (both edges are multiples of the spacing)
    function _midRung(RangeTakeProfit.Order memory o, uint8 i) internal pure returns (int24) {
        return (o.rungs[i].tickLower + o.rungs[i].tickUpper) / 2;
    }

    // ===================================================================== owner close
    /// Full close while rung 1 is HALF converted (the pool sits mid-band, the oracle follows the pool). The unwind repays the debt from the rung's
    /// USDC FIRST, then the close sells what is left. The owner's equity equals the same close on an identical position with no order (snapshot).
    function test_70_ownerClose_rung1HalfConverted_debtRepaidFromTheRungFirst() public {
        uint256 id = _open(ALICE, MARGIN);
        (, int24 tick0) = _slot0();
        uint256 snap = vm.snapshotState();
        int24 lower = tick0 + 100; // the near edge of rung 1 is snapped UP to the spacing (10); `%` keeps the sign of the dividend
        if (lower % 10 > 0) lower += 10 - (lower % 10);
        else if (lower % 10 < 0) lower -= lower % 10;
        int24 mid = lower + 100;
        // baseline: no order, same market move
        _market(mid);
        (bool ok0,) = _closeCall(ALICE, id, 10_000);
        assertTrue(ok0, "baseline close");
        uint256 baseline = _equityOf(ALICE);
        _revertTo(snap);

        RangeTakeProfit.Order memory o = _create(id, 4);
        assertEq(o.rungs[0].tickLower, lower);
        _market(mid);
        (uint256 a, uint256 r) = rtp.finalizable(id);
        assertEq(a, 3);
        assertEq(r, 0, "no rung fully crossed: finalize would wait");
        (uint256 hw, uint256 hu) = rtp.holdings(_pos(id).account);
        emit log_named_uint("band holdings at the oracle: WAVAX (1e18)", hw);
        emit log_named_uint("band holdings at the oracle: USDC (1e6)", hu);
        uint256 debt0 = _debt(id);
        uint256 gas0 = gasleft();
        (bool ok, bytes memory ret) = _closeCall(ALICE, id, 10_000);
        emit log_named_uint("gas owner close, ladder, rung 1 half converted", gas0 - gasleft());
        assertTrue(ok, string(abi.encodePacked("close: ", vm.toString(ret))));
        uint256 withOrder = _equityOf(ALICE);
        emit log_named_uint("debt before (USDC 1e6)", debt0);
        emit log_named_uint("equity with the order (USDC 1e6)", withOrder);
        emit log_named_uint("equity of the same close, no order (USDC 1e6)", baseline);
        assertEq(uint8(_pos(id).status), uint8(IsolatedMarginTypes.Status.CLOSED));
        assertEq(uint8(rtp.getOrder(id).status), uint8(RangeTakeProfit.Status.UNWOUND));
        assertEq(pUsdc.borrowBalanceCurrent(_pos(id).account), 0);
        // a band that was half converted sold WAVAX below the market price it now trades at: the owner is within about 1 % of the baseline
        assertApproxEqAbs(withOrder, baseline, baseline / 100, "equity within 1 % of the same close with no order");
        _custodianEmpty();
    }

    /// A PARTIAL close (closeBps below 10,000) also unwinds every rung (an order's rungs are all-or-nothing); half of the position then closes.
    function test_71_ownerPartialClose_unwindsAllRungs_positionStaysActive() public {
        uint256 id = _open(ALICE, MARGIN);
        RangeTakeProfit.Order memory o = _create(id, 4);
        (bool ok, bytes memory ret) = _closeCall(ALICE, id, 5_000);
        assertTrue(ok, string(abi.encodePacked("partial close: ", vm.toString(ret))));
        assertEq(uint8(_pos(id).status), uint8(IsolatedMarginTypes.Status.ACTIVE), "half is still open");
        assertEq(uint8(rtp.getOrder(id).status), uint8(RangeTakeProfit.Status.UNWOUND), "the whole order was unwound");
        for (uint256 i; i < 3; ++i) assertFalse(_nftExists(o.rungs[i].tokenId));
        assertGt(_collateral(id), 0, "the other half of the WAVAX is collateral again");
        assertFalse(riskEngine.isLiquidatable(_pos(id).account));
        _custodianEmpty();
        // a new order is possible on the remaining half
        vm.prank(ALICE);
        rtp.createRangeOrder(id, 1, 0);
        assertEq(uint8(rtp.getOrder(id).status), uint8(RangeTakeProfit.Status.ACTIVE));
    }

    /// Only the position's owner can start a close, so only the owner can cause the unwind through the executor: a stranger's close attempt
    /// reverts at the ownership check, before the unwind, and the bands are untouched.
    function test_72_strangerCloseAttempt_doesNotUnwind() public {
        uint256 id = _open(ALICE, MARGIN);
        RangeTakeProfit.Order memory o = _create(id, 4);
        (bool ok,) = _closeCall(STRANGER, id, 10_000);
        assertFalse(ok);
        assertEq(uint8(rtp.getOrder(id).status), uint8(RangeTakeProfit.Status.ACTIVE));
        assertTrue(_nftExists(o.rungs[0].tokenId));
        vm.prank(STRANGER);
        (ok,) = address(executor).call(abi.encodeWithSelector(RExecutor.exitDebtFreeToPTokens.selector, id, uint16(100)));
        assertFalse(ok);
        assertEq(uint8(rtp.getOrder(id).status), uint8(RangeTakeProfit.Status.ACTIVE));
        // nor can anyone but the owner, the liquidator, the adapter or the executor call unwind directly
        vm.prank(STRANGER);
        vm.expectRevert(RangeTakeProfit.NotAuthorized.selector);
        rtp.unwind(id);
    }

    /// The debt-free exit with rungs remaining AND debt remaining: the unwind runs, the debt is still not zero, the exit reverts as a whole
    /// (ExecutorError 55) and the rungs are still in place: a refused exit never costs the owner his band.
    function test_73_debtFreeExit_withDebtRemaining_revertsAtomically_bandsIntact() public {
        uint256 id = _open(ALICE, MARGIN);
        RangeTakeProfit.Order memory o = _create(id, 4);
        vm.prank(ALICE);
        (bool ok, bytes memory ret) = address(executor).call(abi.encodeWithSelector(RExecutor.exitDebtFreeToPTokens.selector, id, uint16(100)));
        assertFalse(ok, "unfilled rungs do not repay the debt: the exit is refused");
        assertEq(bytes4(ret), RExecutor.ExecutorError.selector);
        assertEq(uint8(rtp.getOrder(id).status), uint8(RangeTakeProfit.Status.ACTIVE), "the unwind was rolled back with the revert");
        assertTrue(_nftExists(o.rungs[0].tokenId));
        assertEq(uint8(_pos(id).status), uint8(IsolatedMarginTypes.Status.ACTIVE));
    }

    // ===================================================================== order close (TP / SL through the adapter)
    /// A stop-loss / take-profit order while rung 1 is half converted. The adapter (v2) unwinds BEFORE it computes the order's minimum output,
    /// so the minimum is derived from the post-unwind collateral and debt. Executed through the adapter exactly as the registry would.
    function test_74_orderClose_rung1HalfConverted_viaAdapter() public {
        uint256 id = _open(ALICE, MARGIN);
        RangeTakeProfit.Order memory o = _create(id, 4);
        _market(_midRung(o, 0));
        (uint256 price, bool ok) = adapter2.oraclePriceE18(id);
        assertTrue(ok);
        uint256 gas0 = gasleft();
        adapter2.closeFor(id, ALICE, 10_000, price, 100, "");
        emit log_named_uint("gas order close (adapter v2), ladder, rung 1 half converted", gas0 - gasleft());
        assertEq(uint8(_pos(id).status), uint8(IsolatedMarginTypes.Status.CLOSED));
        assertEq(uint8(rtp.getOrder(id).status), uint8(RangeTakeProfit.Status.UNWOUND));
        assertEq(pUsdc.borrowBalanceCurrent(_pos(id).account), 0);
        assertGt(_equityOf(ALICE), 80e6);
        _custodianEmpty();
    }

    /// Why the live adapter (v1) cannot stay: it computes `minDebt` BEFORE the executor's unwind, from the account's pWAVAX balance, which is
    /// ~0 while the collateral sits in a band, so the floor collapses to the whole stale debt. This reproduces that with the stale argument and
    /// logs what happens (the result is recorded, not assumed).
    function test_75_staleMinimum_ofTheV1Adapter_isLogged() public {
        uint256 id = _open(ALICE, MARGIN);
        RangeTakeProfit.Order memory o = _create(id, 4);
        _market(_midRung(o, 0));
        uint256 staleDebt = _debt(id);
        uint256 snap = vm.snapshotState();
        vm.prank(address(adapter2));
        (bool ok,) = address(executor).call(
            abi.encodeWithSelector(
                RExecutor.closePositionFor.selector, ALICE, RExecutor.CloseParams(id, 10_000, type(uint256).max, staleDebt, 0, "", "")
            )
        );
        emit log_named_uint("v1-style stale minimum (= the pre-unwind debt): close succeeded (1) or reverted (0)", ok ? 1 : 0);
        _revertTo(snap);
        // with a minimum of 0 (what the swap module's own bounds then apply to) it works
        vm.prank(address(adapter2));
        (ok,) = address(executor).call(
            abi.encodeWithSelector(RExecutor.closePositionFor.selector, ALICE, RExecutor.CloseParams(id, 10_000, type(uint256).max, 0, 0, "", ""))
        );
        assertTrue(ok);
    }

    // ===================================================================== liquidation
    /// A. Rung 1 half converted, then the oracle falls 36 % but the POOL does not follow (pool and oracle apart by far more than the 100 bp
    /// bound). `unwind` reads no price, so the liquidator unwinds anyway; the rung's USDC then repays most of the debt and the position is no
    /// longer liquidatable: `liquidateFunded` reverts AS A WHOLE ("RiskEngine: healthy") and the bands are back. The position was never
    /// insolvent, only valued pessimistically at the oracle while the market had in fact paid for rung 1.
    /// B. Rung 1 only about 10 % converted and a deeper oracle fall (-45 %): the position is still liquidatable AFTER the unwind and is liquidated;
    /// the rung's USDC repaid part of the debt first.
    function test_76_liquidation_partlyCrossedRungs() public {
        uint256 id = _open(ALICE, MARGIN);
        RangeTakeProfit.Order memory o = _create(id, 4);
        address acct = _pos(id).account;
        uint256 snap0 = vm.snapshotState();

        // ---- A
        _market(_midRung(o, 0));
        _setAvaxBps(6_400);
        assertTrue(riskEngine.isLiquidatable(acct), "bands counted at the oracle: liquidatable");
        _fundOperator(OP1, 200e6);
        uint256 gas0 = gasleft();
        (bool ok, bytes memory ret) = _fundedCall(id, OP1, 200e6, 0);
        emit log_named_uint("gas liquidateFunded, 3 rungs, rung 1 half converted (reverted as a whole)", gas0 - gasleft());
        assertFalse(ok, "healthy after the unwind: refused");
        assertEq(bytes4(ret), bytes4(keccak256("Error(string)")));
        assertEq(uint8(rtp.getOrder(id).status), uint8(RangeTakeProfit.Status.ACTIVE), "the unwind was rolled back with the revert");
        assertTrue(_nftExists(o.rungs[0].tokenId));
        _revertTo(snap0);

        // ---- B
        _market(o.rungs[0].tickLower + 20);
        _setAvaxBps(5_500);
        assertTrue(riskEngine.isLiquidatable(acct));
        uint256 debt0 = _debt(id);
        _fundOperator(OP1, 200e6);
        gas0 = gasleft();
        (ok, ret) = _fundedCall(id, OP1, 200e6, 0);
        emit log_named_uint("gas liquidateFunded, 3 rungs, rung 1 about 10 % converted", gas0 - gasleft());
        assertTrue(ok, string(abi.encodePacked("liquidation B: ", vm.toString(ret))));
        emit log_named_uint("debt before the liquidation (USDC 1e6)", debt0);
        emit log_named_uint("debt after (USDC 1e6)", _debt(id));
        assertEq(uint8(rtp.getOrder(id).status), uint8(RangeTakeProfit.Status.UNWOUND));
        for (uint256 i; i < 3; ++i) assertFalse(_nftExists(o.rungs[i].tokenId));
        _custodianEmpty();
        assertGt(pWavax.balanceOf(OP1), 0, "the operator seized collateral");
    }

    /// The pool pushed far ABOVE the oracle (rungs 1 and 2 fully crossed, the oracle did NOT follow): finalize is refused by the 100 bp bound,
    /// and the oracle then collapses 60 %. The unwind has no bound and returns the crossed rungs' USDC, which repays the debt in full: the
    /// position has nothing left to liquidate (LiquidationError 10) and the call reverts as a whole, bands intact. The pool-vs-oracle gap
    /// therefore never lets the liquidator take collateral from a position the market has in fact paid out.
    function test_77_liquidation_poolPushedUpAwayFromOracle() public {
        uint256 id = _open(ALICE, MARGIN);
        RangeTakeProfit.Order memory o = _create(id, 4);
        _moveTo(o.rungs[1].tickUpper + 5); // rungs 1 and 2 fully crossed; the oracle is NOT moved
        vm.prank(KEEPER);
        vm.expectRevert(); // PoolOracleDeviation
        rtp.finalize(id);
        _setAvaxBps(4_000);
        _fundOperator(OP1, 200e6);
        assertTrue(riskEngine.isLiquidatable(_pos(id).account), "valued at the oracle with the bands as WAVAX: liquidatable");
        (bool ok, bytes memory ret) = _fundedCall(id, OP1, 200e6, 0);
        assertFalse(ok);
        assertEq(bytes4(ret), bytes4(keccak256("LiquidationError(uint8)")));
        assertEq(uint8(uint256(bytes32(_tail(ret)))), 10, "LiquidationError(10): no debt after the unwind");
        assertEq(uint8(rtp.getOrder(id).status), uint8(RangeTakeProfit.Status.ACTIVE));
        assertTrue(_nftExists(o.rungs[0].tokenId));
    }

    function _tail(bytes memory ret) internal pure returns (bytes memory out) {
        out = new bytes(32);
        for (uint256 i; i < 32; ++i) out[i] = ret[4 + i];
    }

    /// The pool pushed far BELOW the oracle: the rungs are untouched WAVAX; the unwind returns all of it, no loss, no bound.
    function test_78_liquidation_poolPushedDownAwayFromOracle() public {
        uint256 id = _open(ALICE, MARGIN);
        RangeTakeProfit.Order memory o = _create(id, 4);
        (, int24 tick) = _slot0();
        _moveTo(tick - 600); // the pool about 6 % below the oracle; the oracle is not moved
        _setAvaxBps(4_000); // then the oracle collapses below even the pool
        _fundOperator(OP1, 200e6);
        (bool ok, bytes memory ret) = _fundedCall(id, OP1, 200e6, 0);
        assertTrue(ok, string(abi.encodePacked("liquidation: ", vm.toString(ret))));
        assertEq(uint8(rtp.getOrder(id).status), uint8(RangeTakeProfit.Status.UNWOUND));
        for (uint256 i; i < 3; ++i) assertFalse(_nftExists(o.rungs[i].tokenId));
        _custodianEmpty();
    }

    // ===================================================================== gas
    /// What the unwind itself costs, alone (the owner's cancel): 3 unfilled rungs, and 3 half converted.
    function test_79_gas_unwindThreeRungs() public {
        uint256 id = _open(ALICE, MARGIN);
        _create(id, 4);
        uint256 snap = vm.snapshotState();
        uint256 g0 = gasleft();
        vm.prank(ALICE);
        rtp.unwind(id);
        emit log_named_uint("gas unwind, 3 unfilled rungs", g0 - gasleft());
        _revertTo(snap);
        RangeTakeProfit.Order memory o = rtp.getOrder(id);
        _market(_midRung(o, 0));
        g0 = gasleft();
        vm.prank(ALICE);
        rtp.unwind(id);
        emit log_named_uint("gas unwind, 3 rungs, rung 1 half converted", g0 - gasleft());
    }

    // ===================================================================== the debt-free exit is the recovery path when the oracle is down
    function _mockStale(address feed, int256 answer) internal {
        vm.mockCall(
            feed,
            abi.encodeWithSelector(AggregatorV3Interface.latestRoundData.selector),
            abi.encode(uint80(1000), answer, block.timestamp - 3 days, block.timestamp - 3 days, uint80(1000))
        );
    }

    /// `exitDebtFreeToPTokens` exists to work WITHOUT prices (an oracle or router outage). Decision 2 put an unwind in front of it; the unwind and
    /// the custodian's `holdings` check of the exit read no price while no band is active, so the exit still works with BOTH feeds stale and rungs 2 and 3
    /// still in the pool. A band that is still active would need the oracle in `holdings`: after the unwind none is.
    function test_80_debtFreeExit_staleOracle_ladderRemaining_stillWorks() public {
        uint256 id = _open(ALICE, MARGIN);
        RangeTakeProfit.Order memory o = _create(id, 4);
        _market(o.rungs[0].tickUpper + 5);
        vm.prank(KEEPER);
        rtp.finalize(id); // rung 1 repays the debt; rungs 2 and 3 remain
        assertEq(_debt(id), 0);
        assertEq(uint8(rtp.getOrder(id).status), uint8(RangeTakeProfit.Status.ACTIVE));
        _mockStale(AVAX_FEED, avaxAnswer);
        _mockStale(USDC_FEED, usdcAnswer);
        vm.prank(ALICE);
        (bool ok, bytes memory ret) = address(executor).call(abi.encodeWithSelector(RExecutor.exitDebtFreeToPTokens.selector, id, uint16(100)));
        assertTrue(ok, string(abi.encodePacked("the exit with stale feeds: ", vm.toString(ret))));
        assertEq(uint8(_pos(id).status), uint8(IsolatedMarginTypes.Status.CLOSED));
        assertEq(uint8(rtp.getOrder(id).status), uint8(RangeTakeProfit.Status.UNWOUND));
        assertEq(IERC20(WAVAX).balanceOf(address(rtp)), 0);
    }
}
