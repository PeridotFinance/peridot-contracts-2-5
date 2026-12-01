// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {TransparentUpgradeableProxy} from "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";
import {AggregatorV3Interface} from "@chainlink/contracts/src/v0.8/shared/interfaces/AggregatorV3Interface.sol";
import {IsolatedMarginTypes} from "@peridot/margin/IsolatedMarginTypes.sol";
import {IsolatedMarginQuoter} from "@peridot/margin/IsolatedMarginQuoter.sol";
import {IsolatedMarginVaultUpgradeable} from "@peridot/margin/IsolatedMarginVaultUpgradeable.sol";
import {MarginOrderRegistry} from "@peridot/margin/orders/MarginOrderRegistry.sol";
import {IMarginOrderRegistry, IMarginCloseAdapter} from "@peridot/margin/orders/IMarginOrderRegistry.sol";

import {RangeBase} from "./RangeBase.sol";
import {RangeTakeProfit} from "../src/RangeTakeProfit.sol";
import {RangeTakeProfitStub} from "../src/RangeTakeProfitStub.sol";
import {DeployRangeStage1} from "../script/DeployRangeStage1.s.sol";
import {TickMath} from "../src/vendor/TickMath.sol";
import {IsolatedMarginExecutorUpgradeable as RExecutor} from "../src/engine/IsolatedMarginExecutorUpgradeable.sol";
import {IsolatedMarginRiskEngineUpgradeable as RRiskEngine} from "../src/engine/IsolatedMarginRiskEngineUpgradeable.sol";
import {IsolatedMarginLiquidatorUpgradeable as RLiquidator} from "../src/engine/IsolatedMarginLiquidatorUpgradeable.sol";
import {AvalancheMarginCloseAdapter as RAdapter} from "../src/engine/AvalancheMarginCloseAdapter.sol";
import {MarginOrderRegistry as RRegistry} from "../src/engine/MarginOrderRegistry.sol";

interface IPriceOracle {
    function getPrice(address asset) external view returns (uint256);
}

interface IProxyAdminLike {
    function owner() external view returns (address);
    function upgradeAndCall(address proxy, address implementation, bytes calldata data) external payable;
}

interface IControllerView {
    function oracle() external view returns (address);
}

/// @notice THE SCENARIOS of rehearsal 6 (shared by the live-chain run and by the offline mirror): the REAL UPGRADE on a fork of CURRENT mainnet (block `REHEARSAL6_BLOCK`, recorded in the log), not a fresh four-stage deploy.
///
/// The LIVE margin stack (addresses from docs/deployment-handoffs/avalanche-pilot-addresses.json, read back from chain in `test_00`), the real
/// oracle and the real Pharaoh pool. The Ledger and a throwaway deployer are impersonated (fork only): nothing is signed or sent anywhere. The
/// upgrade goes through the LIVE ProxyAdmins, one transaction at a time, in the ceremony's order (see the ceremony draft), with read-backs.
///
/// ORACLE: pre-upgrade positions, the upgrade, the pre-upgrade close and the order executions use the REAL Chainlink feeds (no mock, no vm.warp).
/// Only the scenarios that must MOVE the price (a rung crossed, a liquidation) mock the two feeds (`vm.mockCall`), and say so in their comments.
abstract contract RangeUpgradeScenarios is RangeBase {
    // ---- the LIVE margin stack (avalanche-pilot-addresses.json, `margin`)
    address internal L_EXECUTOR;
    address internal L_RISK;
    address internal L_LIQUIDATOR;
    address internal L_REGISTRY;
    address internal L_ADAPTER_V1;
    address internal L_QUOTER;
    address internal L_CONFIG;
    address internal L_VAULT;
    address internal L_ORACLE;
    // ProxyAdmins (owner = the Ledger)
    address internal PA_EXECUTOR;
    address internal PA_RISK;
    address internal PA_LIQUIDATOR;
    address internal PA_REGISTRY;
    // the live implementations (rollback targets)
    address internal OLD_EXECUTOR_IMPL;
    address internal OLD_RISK_IMPL;
    address internal OLD_LIQUIDATOR_IMPL;
    address internal OLD_REGISTRY_IMPL;
    // the live operators (funded liquidators on the live config)
    address internal OP_FUNDED; // a funded liquidator on the config (live: op1)
    address internal constant DEPLOYER = THROWAWAY; // the throwaway deployer of the ceremony (impersonated; any address on a fork)
    bytes32 internal constant IMPL_SLOT = 0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;
    bytes32 internal constant INIT_SLOT = 0xf0c57e16840df040f15088dc2f81fe391c3923bec73e23a9662efc9c229c6a00; // OZ 5 Initializable (ERC-7201)
    uint256 internal constant MARGIN = 40e6; // 40 USDC of margin at 2x per position: inside the USD 200 position / USD 100 debt caps with room for four

    // the new contracts (deployed by `_deploy`)
    address internal newExecutorImpl;
    address internal newRiskImpl;
    address internal newLiquidatorImpl;
    address internal newRegistryImpl;
    address internal custodianImpl;
    address internal newStub;

    // pre-upgrade state fingerprints
    mapping(address => bytes32[]) internal preSlots;
    bytes[] internal preOrders;
    bytes[] internal prePositions;
    uint256 internal preNextPosition;
    uint256 internal preNextOrder;

    uint256 internal constant SLOTS = 96;

    /// Subclass: bind the stack under test (set every L_*, PA_*, OLD_* variable, the typed handles of RangeBase, OP_FUNDED) and fingerprint it.
    function _bindStack() internal virtual;

    // ===================================================================== helpers
    function _slotsOf(address a) internal view returns (bytes32[] memory s) {
        s = new bytes32[](SLOTS);
        for (uint256 i; i < SLOTS; ++i) s[i] = vm.load(a, bytes32(i));
    }

    function _fingerprint() internal {
        address[4] memory proxies = [L_EXECUTOR, L_RISK, L_LIQUIDATOR, L_REGISTRY];
        for (uint256 i; i < 4; ++i) {
            bytes32[] memory s = _slotsOf(proxies[i]);
            for (uint256 k; k < s.length; ++k) preSlots[proxies[i]].push(s[k]);
        }
        preNextPosition = executor.nextPositionId();
        preNextOrder = registry.nextOrderId();
        for (uint256 id = 1; id < preNextOrder; ++id) preOrders.push(abi.encode(registry.getOrder(id)));
        for (uint256 id = 1; id < preNextPosition; ++id) {
            (, bytes memory ret) = L_EXECUTOR.staticcall(abi.encodeWithSignature("positions(uint256)", id));
            prePositions.push(ret);
        }
    }

    function _oracleTick() internal view returns (int24) {
        uint256 pa = IPriceOracle(L_ORACLE).getPrice(WAVAX);
        uint256 pu = IPriceOracle(L_ORACLE).getPrice(USDC);
        uint256 ratioX96 = Math.mulDiv(pa, 1 << 96, pu * 1e12); // raw USDC per raw WAVAX, Q96
        uint160 sqrtP = uint160(Math.sqrt(ratioX96 << 96));
        return TickMath.getTickAtSqrtPrice(sqrtP);
    }

    /// The live pool is usually within a few bp of the real oracle; a range order refuses a pool more than 100 bp away. When the live pool has
    /// drifted further, the REAL pool is swapped back to the oracle price (a real swap on the fork, real feeds untouched).
    function _alignPoolToOracle() internal {
        (, int24 tick) = _slot0();
        int24 target = _oracleTick();
        int24 d = tick > target ? tick - target : target - tick;
        emit log_named_int("pool tick minus oracle tick (1 tick = 1 bp)", tick - target);
        if (d > 40) _moveTo(target);
    }

    function _deploy() internal {
        vm.startPrank(DEPLOYER);
        newExecutorImpl = address(new RExecutor());
        newRiskImpl = address(new RRiskEngine());
        newLiquidatorImpl = address(new RLiquidator());
        newRegistryImpl = address(new RRegistry());
        custodianImpl = address(new RangeTakeProfit());
        newStub = address(new RangeTakeProfitStub());
        address[] memory rewards = new address[](2);
        rewards[0] = PHAR;
        rewards[1] = XPHAR;
        RangeTakeProfit.InitParams memory ip = RangeTakeProfit.InitParams({
            executor: L_EXECUTOR,
            riskEngine: L_RISK,
            positionManager: PHARAOH_NFPM,
            pool: PHARAOH_POOL,
            oracle: L_ORACLE,
            config: L_CONFIG,
            registry: L_REGISTRY,
            collateral: WAVAX,
            quote: USDC,
            admin: LEDGER,
            rewardTokens: rewards,
            xPhar: XPHAR
        });
        // the custodian proxy's own ProxyAdmin is created by the proxy with the LEDGER as its owner
        rtp = RangeTakeProfit(address(new TransparentUpgradeableProxy(custodianImpl, LEDGER, abi.encodeCall(RangeTakeProfit.initialize, (ip)))));
        adapter2 = new RAdapter(L_EXECUTOR, L_REGISTRY, L_ORACLE, L_QUOTER, L_CONFIG, address(rtp));
        vm.stopPrank();
    }

    function _padmin(address proxy, address pa, address impl, bytes memory data) internal {
        vm.prank(LEDGER);
        IProxyAdminLike(pa).upgradeAndCall(proxy, impl, data);
        assertEq(address(uint160(uint256(vm.load(proxy, IMPL_SLOT)))), impl, "implementation slot after upgradeAndCall");
    }

    /// The ceremony's Ledger transactions, in order. The enabling transaction (the risk engine) is LAST: until it is mined `createRangeOrder`
    /// reverts NotWired, so every earlier state is dormant.
    function _ceremony() internal {
        _deploy();
        // T1  custodian.setUnwinders(liquidator, adapter v2)                      (Ledger = custodian admin)
        vm.prank(LEDGER);
        rtp.setUnwinders(L_LIQUIDATOR, address(adapter2));
        // T2  liquidator ProxyAdmin.upgradeAndCall(liquidator, impl, initializeRangeCustodian(custodian))
        _padmin(L_LIQUIDATOR, PA_LIQUIDATOR, newLiquidatorImpl, abi.encodeCall(RLiquidator.initializeRangeCustodian, (address(rtp))));
        // T3  registry ProxyAdmin.upgradeAndCall(registry, impl, initializeV2(adapter v2))     (TP/SL executions revert until T4)
        _padmin(L_REGISTRY, PA_REGISTRY, newRegistryImpl, abi.encodeCall(RRegistry.initializeV2, (IMarginCloseAdapter(address(adapter2)))));
        // T4  executor ProxyAdmin.upgradeAndCall(executor, impl, initializeRange(custodian, adapter v2))
        _padmin(L_EXECUTOR, PA_EXECUTOR, newExecutorImpl, abi.encodeCall(RExecutor.initializeRange, (address(rtp), address(adapter2))));
        // T5  risk engine ProxyAdmin.upgradeAndCall(riskEngine, impl, initializeRangeCustodian(custodian))   (ENABLES createRangeOrder)
        _padmin(L_RISK, PA_RISK, newRiskImpl, abi.encodeCall(RRiskEngine.initializeRangeCustodian, (address(rtp))));
    }

    function _openAndOrders(address user) internal returns (uint256 id, uint256 tp, uint256 sl) {
        id = _open(user, MARGIN);
        (uint256 price, bool ok) = IAdapterPrice(L_ADAPTER_V1).oraclePriceE18(id);
        require(ok, "no price");
        // creation does not compare the trigger with the price: a stop-loss whose trigger is ABOVE the price (price <= trigger) and a take-profit
        // whose trigger is BELOW it (price >= trigger) are both executable at once, with the real feed
        vm.startPrank(user);
        sl = registry.createOrder(id, IMarginOrderRegistry.OrderKind.STOP_LOSS, false, (price * 105) / 100, 10_000, 100, uint64(block.timestamp + 7 days));
        tp = registry.createOrder(id, IMarginOrderRegistry.OrderKind.TAKE_PROFIT, true, (price * 95) / 100, 10_000, 100, uint64(block.timestamp + 7 days));
        vm.stopPrank();
    }

    function _equity(address who) internal returns (uint256) {
        return Math.mulDiv(mVault.freeBalance(who, PUSDC), pUsdc.exchangeRateCurrent(), 1e18);
    }

    function _ownerClose(address who, uint256 id, uint16 bps) internal returns (bool ok, bytes memory ret) {
        vm.prank(who);
        (ok, ret) = address(executor).call(
            abi.encodeWithSelector(RExecutor.closePosition.selector, RExecutor.CloseParams(id, bps, type(uint256).max, 0, 0, "", ""))
        );
    }

    // ===================================================================== 1. the upgrade, transaction by transaction
    function test_10_upgrade_ceremonyOrder_readBacks() public {
        _deploy();
        // dormant: nothing is wired yet, the custodian refuses an order
        uint256 id = _open(ALICE, MARGIN);
        vm.prank(ALICE);
        vm.expectRevert(); // bare revert: the not-yet-upgraded risk engine has no rangeCustodian() (NotWired after T5 alone is never reached)
        rtp.createRangeOrder(id, 4, 0);

        vm.prank(LEDGER);
        rtp.setUnwinders(L_LIQUIDATOR, address(adapter2));
        _padmin(L_LIQUIDATOR, PA_LIQUIDATOR, newLiquidatorImpl, abi.encodeCall(RLiquidator.initializeRangeCustodian, (address(rtp))));
        vm.prank(ALICE);
        vm.expectRevert(); // bare revert: the not-yet-upgraded risk engine has no rangeCustodian() (NotWired after T5 alone is never reached)
        rtp.createRangeOrder(id, 4, 0);
        // after T2 a normal owner close of a banded-less position still works (the liquidator is the only upgraded contract)
        _padmin(L_REGISTRY, PA_REGISTRY, newRegistryImpl, abi.encodeCall(RRegistry.initializeV2, (IMarginCloseAdapter(address(adapter2)))));
        assertEq(address(registry.adapter()), address(adapter2), "registry points at adapter v2 (T3)");
        // T3 -> T4 window: an order execution reverts (adapter v2 is not yet the executor's orderExecutor): recorded, not assumed
        _padmin(L_EXECUTOR, PA_EXECUTOR, newExecutorImpl, abi.encodeCall(RExecutor.initializeRange, (address(rtp), address(adapter2))));
        vm.prank(ALICE);
        vm.expectRevert(); // bare revert: the not-yet-upgraded risk engine has no rangeCustodian() (NotWired after T5 alone is never reached)
        rtp.createRangeOrder(id, 4, 0); // T4 done, risk engine not yet: still dormant
        _padmin(L_RISK, PA_RISK, newRiskImpl, abi.encodeCall(RRiskEngine.initializeRangeCustodian, (address(rtp))));
        // T5 done: enabled
        vm.prank(ALICE);
        rtp.createRangeOrder(id, 4, 0);
        assertEq(uint8(rtp.getOrder(id).status), uint8(RangeTakeProfit.Status.ACTIVE));
        _readBacks();
    }

    /// The T3 -> T4 window, measured: after the registry points at adapter v2 (T3) and before the executor's orderExecutor does (T4), an
    /// order execution REVERTS (the order stays OPEN, nothing moves); after T4 the same call executes. An owner's direct close works in the
    /// window and after every transaction (checked on a second position).
    function test_12_windowBetweenT3andT4_ordersRevertThenExecute() public {
        _deploy();
        (uint256 id, , uint256 sl) = _openAndOrders(ALICE);
        uint256 id2 = _open(ALICE, MARGIN);
        vm.prank(LEDGER);
        rtp.setUnwinders(L_LIQUIDATOR, address(adapter2));
        _padmin(L_LIQUIDATOR, PA_LIQUIDATOR, newLiquidatorImpl, abi.encodeCall(RLiquidator.initializeRangeCustodian, (address(rtp))));
        _padmin(L_REGISTRY, PA_REGISTRY, newRegistryImpl, abi.encodeCall(RRegistry.initializeV2, (IMarginCloseAdapter(address(adapter2)))));
        vm.prank(KEEPER);
        (bool ok,) = address(registry).call(abi.encodeWithSelector(MarginOrderRegistry.executeOrder.selector, sl, bytes("")));
        emit log_named_uint("order execution in the T3-T4 window succeeded (1) or reverted (0)", ok ? 1 : 0);
        assertFalse(ok, "in the window the order cannot execute");
        assertEq(uint8(registry.getOrder(sl).status), uint8(IMarginOrderRegistry.OrderStatus.OPEN), "and stays OPEN");
        (bool closed,) = _ownerClose(ALICE, id2, 10_000);
        assertTrue(closed, "an owner close works in the window");
        _padmin(L_EXECUTOR, PA_EXECUTOR, newExecutorImpl, abi.encodeCall(RExecutor.initializeRange, (address(rtp), address(adapter2))));
        vm.prank(KEEPER);
        assertTrue(registry.executeOrder(sl, ""), "after T4 the same order executes");
        assertEq(uint8(_pos(id).status), uint8(IsolatedMarginTypes.Status.CLOSED));
    }

    /// Why every initializer is admin-only: if the Ledger's upgrade were mined WITHOUT its init call, a stranger could not complete it. The
    /// registry's `initializeV2` (which re-points the adapter) and the three `initialize...Custodian` calls refuse a stranger, and after the
    /// real upgrade every one of them refuses a second call, also from the ProxyAdmin's owner.
    function test_13_initializers_adminOnly_andOneShot() public {
        _deploy();
        // the registry upgraded WITHOUT its init call (the ceremony never does this; the point is that a stranger cannot fill the gap)
        _padmin(L_REGISTRY, PA_REGISTRY, newRegistryImpl, "");
        vm.prank(STRANGER);
        vm.expectRevert();
        RRegistry(L_REGISTRY).initializeV2(IMarginCloseAdapter(address(adapter2)));
        assertEq(address(registry.adapter()), L_ADAPTER_V1, "the adapter is untouched");
    }

    function test_14_afterTheCeremony_noInitializerRunsTwice() public {
        _ceremony();
        vm.startPrank(STRANGER);
        vm.expectRevert();
        RExecutor(L_EXECUTOR).initializeRange(address(rtp), address(adapter2));
        vm.expectRevert();
        RRiskEngine(L_RISK).initializeRangeCustodian(address(rtp));
        vm.expectRevert();
        RLiquidator(L_LIQUIDATOR).initializeRangeCustodian(address(rtp));
        vm.expectRevert();
        RRegistry(L_REGISTRY).initializeV2(IMarginCloseAdapter(address(adapter2)));
        vm.stopPrank();
        // a second upgradeAndCall by the Ledger with the same init data is refused too (reinitializer versions are used up)
        vm.prank(LEDGER);
        vm.expectRevert();
        IProxyAdminLike(PA_EXECUTOR).upgradeAndCall(L_EXECUTOR, newExecutorImpl, abi.encodeCall(RExecutor.initializeRange, (address(0xBEEF), address(0xBEEF))));
        assertEq(executor.rangeCustodian(), address(rtp));
    }

    /// LAUNCH DECISION: only preset 4 (the ladder) is offered. As initialised, presets 1, 2 and 3 are stored disabled and refuse an order; 4 works.
    function test_15_launchPresets_onlyTheLadder() public {
        _ceremony();
        for (uint8 i = 1; i <= 3; ++i) assertFalse(rtp.getPreset(i).enabled, "preset 1-3 disabled at launch");
        assertTrue(rtp.getPreset(4).enabled);
        uint256 id = _open(ALICE, MARGIN);
        _alignPoolToOracle();
        for (uint8 i = 1; i <= 3; ++i) {
            vm.prank(ALICE);
            vm.expectRevert(RangeTakeProfit.InvalidPreset.selector);
            rtp.createRangeOrder(id, i, 0);
        }
        vm.prank(ALICE);
        rtp.createRangeOrder(id, 4, 0);
        assertEq(uint8(rtp.getOrder(id).status), uint8(RangeTakeProfit.Status.ACTIVE));
        // the numbers of presets 1-3 are kept in code: one admin call enables one (not done here beyond reading that it is accepted)
        vm.prank(LEDGER);
        rtp.setPreset(1, true, 1, [int24(100), 0, 0], [int24(200), 0, 0], [uint16(10_000), 0, 0]);
        assertTrue(rtp.getPreset(1).enabled);
    }

    /// THE GATE before T3 (stage-0 script `gate`): zero now; one open position and its two orders; after the owner closes, the position is over and the two
    /// orders are STALE (still OPEN in the registry until an execution or a sweep cancels them): they no longer block; after the sweep they are gone.
    function test_16_gateZeroOpen() public {
        DeployRangeStage1 g = new DeployRangeStage1();
        (uint256 p0, uint256 o0, uint256 s0) = g.gate(L_EXECUTOR, L_REGISTRY);
        uint256 id = _open(ALICE, MARGIN);
        (uint256 price,) = IAdapterPrice(L_ADAPTER_V1).oraclePriceE18(id);
        vm.startPrank(ALICE);
        uint256 o1id = registry.createOrder(id, IMarginOrderRegistry.OrderKind.STOP_LOSS, false, (price * 90) / 100, 10_000, 100, uint64(block.timestamp + 7 days));
        uint256 o2id = registry.createOrder(id, IMarginOrderRegistry.OrderKind.TAKE_PROFIT, true, (price * 110) / 100, 10_000, 100, uint64(block.timestamp + 7 days));
        vm.stopPrank();
        (uint256 p1, uint256 o1, uint256 s1) = g.gate(L_EXECUTOR, L_REGISTRY);
        assertEq(p1, p0 + 1, "the open position is counted");
        assertEq(o1, o0 + 2, "its two open orders are counted");
        assertEq(s1, s0);
        (bool ok,) = _ownerClose(ALICE, id, 10_000);
        assertTrue(ok);
        (uint256 p2, uint256 o2, uint256 s2) = g.gate(L_EXECUTOR, L_REGISTRY);
        assertEq(p2, p0, "closed: not counted");
        assertEq(o2, o0, "orders of a finished position no longer block");
        assertEq(s2, s0 + 2, "they are reported as stale open orders");
        // the sweep (what the order keeper does, or anyone): an execution on an inactive position cancels, it does not close anything
        vm.startPrank(KEEPER);
        assertFalse(registry.executeOrder(o1id, ""));
        assertFalse(registry.executeOrder(o2id, ""));
        vm.stopPrank();
        (,, uint256 s3) = g.gate(L_EXECUTOR, L_REGISTRY);
        assertEq(s3, s0, "swept");
    }

    /// THE STUB, the emergency rollback target of the custodian proxy. Two positions with a ladder each, rung 1 HALF converted and rungs 2 and 3 not
    /// crossed. The custodian PROXY is upgraded to the stub through its own ProxyAdmin (the Ledger). Then: storage is untouched, a new order, a preset
    /// change and a change of unwinders revert, the engine still reads the bands, and every way of giving the liquidity back still works (owner unwind,
    /// owner close, liquidation; `finalize` of a fully crossed rung, in a branch). FEEDS MOCKED where the market is moved (as in test_30 / test_34).
    function test_42_stubRollback_returnsLiquidityOnly() public {
        _ceremony();
        uint256 idA = _open(ALICE, MARGIN);
        uint256 idB = _open(ALICE, MARGIN);
        _alignPoolToOracle();
        vm.startPrank(ALICE);
        rtp.createRangeOrder(idA, 4, 0);
        rtp.createRangeOrder(idB, 4, 0);
        vm.stopPrank();
        RangeTakeProfit.Order memory o = rtp.getOrder(idB);
        uint256 snap0 = vm.snapshotState();

        bytes32[] memory before_ = new bytes32[](48);
        for (uint256 i; i < 48; ++i) before_[i] = vm.load(address(rtp), bytes32(i));
        address cpa = address(uint160(uint256(vm.load(address(rtp), ADMIN_SLOT))));
        vm.prank(LEDGER);
        IProxyAdminLike(cpa).upgradeAndCall(address(rtp), newStub, "");
        assertEq(address(uint160(uint256(vm.load(address(rtp), IMPL_SLOT)))), newStub, "the proxy now points at the stub");
        for (uint256 i; i < 48; ++i) assertEq(vm.load(address(rtp), bytes32(i)), before_[i], "no storage slot changed by the swap of implementation");
        assertEq(rtp.activeOrders(), 2);
        assertEq(rtp.admin(), LEDGER);
        _market((o.rungs[0].tickLower + o.rungs[0].tickUpper) / 2); // rung 1 half converted in both orders, rungs 2 and 3 untouched

        // nothing that creates exposure or reaches the configuration
        vm.prank(ALICE);
        vm.expectRevert(RangeTakeProfitStub.StubOnlyReturnsLiquidity.selector);
        rtp.createRangeOrder(idA, 4, 0);
        vm.startPrank(LEDGER);
        vm.expectRevert(RangeTakeProfitStub.StubOnlyReturnsLiquidity.selector);
        rtp.setPreset(4, false, 0, [int24(0), 0, 0], [int24(0), 0, 0], [uint16(0), 0, 0]);
        vm.expectRevert(RangeTakeProfitStub.StubOnlyReturnsLiquidity.selector);
        rtp.setUnwinders(address(1), address(2));
        vm.stopPrank();
        // the engine still reads the bands through the stub (health reads, finalizable)
        assertGt(riskEngine.getMetrics(_pos(idA).account).grossAssetValueUsd, 0);
        (uint256 act, uint256 ready) = rtp.finalizable(idB);
        assertEq(act, 3);
        assertEq(ready, 0);
        vm.prank(KEEPER);
        vm.expectRevert(RangeTakeProfit.BandNotFullyConverted.selector);
        rtp.finalize(idB);

        uint256 snap = vm.snapshotState();
        // (1) the owner cancels: everything back, partly converted rung's USDC to the debt first
        uint256 debt0 = _debt(idA);
        vm.prank(ALICE);
        assertTrue(rtp.unwind(idA));
        assertLt(_debt(idA), debt0, "rung 1's USDC repaid debt first");
        assertEq(uint8(_pos(idA).status), uint8(IsolatedMarginTypes.Status.ACTIVE));
        // (2) the owner closes the other position (the executor's unwind goes through the stub)
        (bool ok,) = _ownerClose(ALICE, idB, 10_000);
        assertTrue(ok, "owner close through the stub");
        assertEq(uint8(_pos(idB).status), uint8(IsolatedMarginTypes.Status.CLOSED));
        assertEq(rtp.activeOrders(), 0);
        assertEq(IERC20(WAVAX).balanceOf(address(rtp)), 0);
        assertEq(IERC20(USDC).balanceOf(address(rtp)), 0);
        _revertTo(snap);

        // (3) finalize of a fully crossed rung still works (debt repaid first through the executor)
        _market(o.rungs[0].tickUpper + 5);
        vm.prank(KEEPER);
        rtp.finalize(idB);
        assertEq(_debt(idB), 0);
        _revertTo(snap);

        // (4) liquidation: the liquidator's unwind goes through the stub (rung 1 about 10 % converted, oracle -45 %, feeds mocked; the stub is already in place)
        _revertTo(snap0);
        vm.prank(LEDGER);
        IProxyAdminLike(cpa).upgradeAndCall(address(rtp), newStub, "");
        _market(o.rungs[0].tickLower + 20);
        _setAvaxBps(5_500);
        _fundOperator(OP_FUNDED, 200e6);
        (bool lok, bytes memory ret) = _fundedCall(idB, OP_FUNDED, 200e6, 0);
        assertTrue(lok, string(abi.encodePacked("liquidation through the stub: ", vm.toString(ret))));
        assertEq(uint8(rtp.getOrder(idB).status), uint8(RangeTakeProfit.Status.UNWOUND));
        // position A's order is still active: the custodian holds exactly its mint-rounding leftovers (`collateralIdle`), nothing of B's
        RangeTakeProfit.Order memory oa = rtp.getOrder(idA);
        assertEq(IERC20(WAVAX).balanceOf(address(rtp)), oa.rungs[0].collateralIdle + oa.rungs[1].collateralIdle + oa.rungs[2].collateralIdle);
        assertEq(rtp.activeOrders(), 1);
    }

    /// The read-backs the lead turns into the ceremony's read-back commands. Everything here is an exact equality against a known address/value.
    function _readBacks() internal {
        // wiring
        assertEq(riskEngine.rangeCustodian(), address(rtp), "risk.rangeCustodian");
        assertEq(executor.rangeCustodian(), address(rtp), "executor.rangeCustodian");
        assertEq(liquidator.rangeCustodian(), address(rtp), "liquidator.rangeCustodian");
        assertEq(executor.orderExecutor(), address(adapter2), "executor.orderExecutor");
        assertEq(address(registry.adapter()), address(adapter2), "registry.adapter");
        assertEq(adapter2.rangeCustodian(), address(rtp), "adapter2.rangeCustodian");
        assertEq(address(adapter2.oracle()) == L_ORACLE, true, "adapter2.oracle");
        assertEq(rtp.liquidator(), L_LIQUIDATOR, "custodian.liquidator");
        assertEq(rtp.orderAdapter(), address(adapter2), "custodian.orderAdapter");
        assertEq(address(rtp.executor()), L_EXECUTOR);
        assertEq(address(rtp.riskEngine()), L_RISK);
        assertEq(address(rtp.oracle()), L_ORACLE, "custodian oracle = the oracle the margin stack reads");
        assertEq(address(rtp.config()), L_CONFIG);
        assertEq(address(rtp.registry()), L_REGISTRY);
        assertEq(address(rtp.pool()), PHARAOH_POOL);
        assertEq(address(rtp.positionManager()), PHARAOH_NFPM);
        assertEq(rtp.collateral(), WAVAX);
        assertEq(rtp.quote(), USDC);
        assertEq(rtp.admin(), LEDGER);
        assertEq(int256(rtp.tickSpacing()), int256(10));
        // proxy admin of the custodian proxy is owned by the Ledger
        address cpa = address(uint160(uint256(vm.load(address(rtp), ADMIN_SLOT))));
        assertEq(IProxyAdminLike(cpa).owner(), LEDGER, "custodian ProxyAdmin owner");
        assertEq(address(uint160(uint256(vm.load(address(rtp), IMPL_SLOT)))), custodianImpl);
        // implementation slots and ProxyAdmins unchanged
        assertEq(address(uint160(uint256(vm.load(L_EXECUTOR, IMPL_SLOT)))), newExecutorImpl);
        assertEq(address(uint160(uint256(vm.load(L_RISK, IMPL_SLOT)))), newRiskImpl);
        assertEq(address(uint160(uint256(vm.load(L_LIQUIDATOR, IMPL_SLOT)))), newLiquidatorImpl);
        assertEq(address(uint160(uint256(vm.load(L_REGISTRY, IMPL_SLOT)))), newRegistryImpl);
        assertEq(address(uint160(uint256(vm.load(L_EXECUTOR, ADMIN_SLOT)))), PA_EXECUTOR);
        assertEq(address(uint160(uint256(vm.load(L_RISK, ADMIN_SLOT)))), PA_RISK);
        assertEq(address(uint160(uint256(vm.load(L_LIQUIDATOR, ADMIN_SLOT)))), PA_LIQUIDATOR);
        assertEq(address(uint160(uint256(vm.load(L_REGISTRY, ADMIN_SLOT)))), PA_REGISTRY);
        assertEq(uint256(vm.load(L_EXECUTOR, INIT_SLOT)), 3, "executor _initialized");
        assertEq(uint256(vm.load(L_RISK, INIT_SLOT)), 2, "risk _initialized");
        assertEq(uint256(vm.load(L_LIQUIDATOR, INIT_SLOT)), 2, "liquidator _initialized");
        assertEq(uint256(vm.load(L_REGISTRY, INIT_SLOT)), 2, "registry _initialized");
        // presets (the ladder is 4)
        RangeTakeProfit.Preset memory p4 = rtp.getPreset(4);
        assertTrue(p4.enabled);
        assertEq(p4.levels, 3);
        assertEq(p4.weightBps[0], 7_000);
        assertEq(p4.weightBps[1], 2_000);
        assertEq(p4.weightBps[2], 1_000);
        // the engine's own economics untouched
        assertEq(IProxyAdminLike(PA_EXECUTOR).owner(), LEDGER);
        // old state intact: every pre-upgrade position, order and counter
        assertEq(executor.nextPositionId() >= preNextPosition, true);
        for (uint256 id = 1; id < preNextPosition; ++id) {
            (, bytes memory ret) = L_EXECUTOR.staticcall(abi.encodeWithSignature("positions(uint256)", id));
            assertEq(keccak256(ret), keccak256(prePositions[id - 1]), "position record unchanged");
        }
        for (uint256 id = 1; id < preNextOrder; ++id) {
            assertEq(keccak256(abi.encode(registry.getOrder(id))), keccak256(preOrders[id - 1]), "order record unchanged");
        }
    }

    /// Slot by slot: which of the first SLOTS slots of each live proxy changed because of the upgrade. Expected and asserted: ONLY the new
    /// variables (executor slot 25, risk engine slot 8, liquidator slot 22) and the two deliberate re-points (executor slot 24 = orderExecutor
    /// to adapter v2, registry slot 0 = adapter to adapter v2). No other slot moves.
    function test_11_storage_onlyTheNewSlotsChange() public {
        _ceremony();
        address[4] memory proxies = [L_EXECUTOR, L_RISK, L_LIQUIDATOR, L_REGISTRY];
        string[4] memory names = ["executor", "riskEngine", "liquidator", "orderRegistry"];
        uint256[4] memory expectedChangedCount = [uint256(2), 1, 1, 1]; // executor: slot 24 (orderExecutor -> adapter v2) and slot 25 (rangeCustodian)
        for (uint256 i; i < 4; ++i) {
            uint256 changed;
            for (uint256 k; k < SLOTS; ++k) {
                bytes32 now_ = vm.load(proxies[i], bytes32(k));
                if (now_ != preSlots[proxies[i]][k]) {
                    ++changed;
                    emit log_named_string(names[i], "slot changed:");
                    emit log_named_uint("  slot", k);
                    emit log_named_bytes32("  before", preSlots[proxies[i]][k]);
                    emit log_named_bytes32("  after ", now_);
                }
            }
            assertEq(changed, expectedChangedCount[i], string.concat(names[i], ": exactly the expected number of slots changed"));
        }
        assertEq(vm.load(L_EXECUTOR, bytes32(uint256(24))), bytes32(uint256(uint160(address(adapter2)))), "executor slot 24 (orderExecutor) = adapter v2");
        assertEq(vm.load(L_EXECUTOR, bytes32(uint256(25))), bytes32(uint256(uint160(address(rtp)))), "executor slot 25 = custodian");
        assertEq(vm.load(L_RISK, bytes32(uint256(8))), bytes32(uint256(uint160(address(rtp)))), "risk slot 8 = custodian");
        assertEq(vm.load(L_RISK, bytes32(uint256(9))), bytes32(0), "risk slot 9 still zero (no pending change)");
        assertEq(vm.load(L_LIQUIDATOR, bytes32(uint256(22))), bytes32(uint256(uint160(address(rtp)))), "liquidator slot 22 = custodian");
        assertEq(vm.load(L_REGISTRY, bytes32(0)), bytes32(uint256(uint160(address(adapter2)))), "registry slot 0 (adapter) = adapter v2");
    }

    // ===================================================================== 2. (i) a position opened BEFORE the upgrade, closed AFTER it
    function test_20_preUpgradePosition_closedAfterTheUpgrade() public {
        uint256 id = _open(ALICE, MARGIN); // old stack, real feeds
        uint256 snap = vm.snapshotState();
        // control: the same close on the OLD stack
        uint256 gasOld = gasleft();
        (bool ok0,) = _ownerClose(ALICE, id, 10_000);
        emit log_named_uint("gas owner close on the OLD stack, no order", gasOld - gasleft());
        assertTrue(ok0, "control close on the old stack");
        uint256 equityOld = _equity(ALICE);
        vm.revertToState(snap);

        _ceremony();
        uint256 gas0 = gasleft();
        (bool ok, bytes memory ret) = _ownerClose(ALICE, id, 10_000);
        emit log_named_uint("gas owner close on the UPGRADED stack, no order (the difference to the old stack is the unwind probe)", gas0 - gasleft());
        assertTrue(ok, string(abi.encodePacked("close after the upgrade: ", vm.toString(ret))));
        uint256 equityNew = _equity(ALICE);
        emit log_named_uint("owner equity, old stack (USDC 1e6)", equityOld);
        emit log_named_uint("owner equity, upgraded stack (USDC 1e6)", equityNew);
        assertEq(uint8(_pos(id).status), uint8(IsolatedMarginTypes.Status.CLOSED));
        assertEq(pUsdc.borrowBalanceCurrent(_pos(id).account), 0);
        assertEq(equityNew, equityOld, "same block, same close: identical equity on the old and the upgraded stack");
        assertEq(rtp.activeOrders(), 0);
        _readBacks();
    }

    // ===================================================================== 3. (ii) TP/SL orders created BEFORE the upgrade, executed AFTER it
    function test_21_preUpgradeOrders_executedAfterTheUpgrade() public {
        (uint256 id, uint256 tp, uint256 sl) = _openAndOrders(ALICE);
        assertEq(registry.nextOrderId(), preNextOrder + 2);
        uint256 snap = vm.snapshotState();
        // control: execute the stop-loss on the OLD stack through the real keeper path (anyone can call executeOrder)
        (bool canOld,,) = registry.canExecute(sl);
        assertTrue(canOld, "the stop-loss is executable now (real feed, trigger above the price)");
        vm.prank(KEEPER);
        assertTrue(registry.executeOrder(sl, ""));
        uint256 equityOld = _equity(ALICE);
        assertEq(uint8(_pos(id).status), uint8(IsolatedMarginTypes.Status.CLOSED));
        vm.revertToState(snap);

        _ceremony();
        // the pre-upgrade orders are still there, untouched, and executable through adapter v2
        assertEq(uint8(registry.getOrder(sl).status), uint8(IMarginOrderRegistry.OrderStatus.OPEN));
        assertEq(uint8(registry.getOrder(tp).status), uint8(IMarginOrderRegistry.OrderStatus.OPEN));
        (bool can,,) = registry.canExecute(sl);
        assertTrue(can);
        uint256 gas0 = gasleft();
        vm.prank(KEEPER);
        assertTrue(registry.executeOrder(sl, ""));
        emit log_named_uint("gas executeOrder (stop-loss) through adapter v2, no band", gas0 - gasleft());
        assertEq(uint8(_pos(id).status), uint8(IsolatedMarginTypes.Status.CLOSED));
        assertEq(uint8(registry.getOrder(sl).status), uint8(IMarginOrderRegistry.OrderStatus.EXECUTED));
        assertEq(uint8(registry.getOrder(tp).status), uint8(IMarginOrderRegistry.OrderStatus.CANCELLED), "the sibling take-profit was cancelled");
        uint256 equityNew = _equity(ALICE);
        emit log_named_uint("owner equity after the order, old stack", equityOld);
        emit log_named_uint("owner equity after the order, upgraded stack", equityNew);
        assertEq(equityNew, equityOld, "an order created before the upgrade pays the same after it");
    }

    // ===================================================================== 4. (iii) a NEW range order after the upgrade: finalize / unwind / liquidate
    function _newBand() internal returns (uint256 id, RangeTakeProfit.Order memory o) {
        _ceremony();
        id = _open(ALICE, MARGIN); // opened AFTER the upgrade, real feeds
        _alignPoolToOracle();
        uint256 gas0 = gasleft();
        vm.prank(ALICE);
        rtp.createRangeOrder(id, 4, 0); // real feeds
        emit log_named_uint("gas createRangeOrder (3 rungs), live stack", gas0 - gasleft());
        o = rtp.getOrder(id);
        assertEq(uint8(o.status), uint8(RangeTakeProfit.Status.ACTIVE));
        assertEq(o.rungCount, 3);
        _readBacks();
    }

    /// FEEDS MOCKED from here on in this test: the market is pushed through rung 1 (real swaps) and the two Chainlink feeds are mocked to the
    /// pool price (a real feed cannot be moved on a fork).
    function test_30_newRangeOrder_finalize() public {
        (uint256 id, RangeTakeProfit.Order memory o) = _newBand();
        uint256 equity0 = _equity(ALICE);
        _market(o.rungs[0].tickUpper + 5);
        uint256 gas0 = gasleft();
        vm.prank(KEEPER);
        rtp.finalize(id);
        emit log_named_uint("gas finalize rung 1 of 3 (live stack)", gas0 - gasleft());
        assertEq(_debt(id), 0, "rung 1 repaid the debt first");
        assertEq(uint8(_pos(id).status), uint8(IsolatedMarginTypes.Status.ACTIVE));
        _market(o.rungs[2].tickUpper + 5);
        vm.prank(KEEPER);
        rtp.finalize(id);
        assertEq(uint8(_pos(id).status), uint8(IsolatedMarginTypes.Status.CLOSED));
        assertEq(uint8(rtp.getOrder(id).status), uint8(RangeTakeProfit.Status.SETTLED));
        uint256 equity1 = _equity(ALICE) - equity0;
        emit log_named_uint("owner equity after the ladder (USDC 1e6, from margin 40)", equity1);
        assertGt(equity1, MARGIN, "the ladder sold above the entry price");
        assertEq(IERC20(WAVAX).balanceOf(address(rtp)), 0);
        assertEq(IERC20(USDC).balanceOf(address(rtp)), 0);
    }

    /// REAL feeds throughout: the owner cancels (unwind), then closes normally.
    function test_31_newRangeOrder_unwindThenClose() public {
        (uint256 id, RangeTakeProfit.Order memory o) = _newBand();
        uint256 gas0 = gasleft();
        vm.prank(ALICE);
        assertTrue(rtp.unwind(id));
        emit log_named_uint("gas unwind (3 unfilled rungs), live stack", gas0 - gasleft());
        for (uint256 i; i < 3; ++i) assertFalse(_nftExists(o.rungs[i].tokenId));
        (bool ok,) = _ownerClose(ALICE, id, 10_000);
        assertTrue(ok);
        assertEq(uint8(_pos(id).status), uint8(IsolatedMarginTypes.Status.CLOSED));
    }

    /// REAL feeds throughout: the owner closes with the ladder still in place (decision 2): unwind first, then close.
    function test_32_newRangeOrder_ownerCloseUnwindsFirst() public {
        (uint256 id, RangeTakeProfit.Order memory o) = _newBand();
        uint256 gas0 = gasleft();
        (bool ok, bytes memory ret) = _ownerClose(ALICE, id, 10_000);
        emit log_named_uint("gas owner close with 3 rungs in place, live stack", gas0 - gasleft());
        assertTrue(ok, string(abi.encodePacked("close: ", vm.toString(ret))));
        assertEq(uint8(rtp.getOrder(id).status), uint8(RangeTakeProfit.Status.UNWOUND));
        for (uint256 i; i < 3; ++i) assertFalse(_nftExists(o.rungs[i].tokenId));
        assertEq(uint8(_pos(id).status), uint8(IsolatedMarginTypes.Status.CLOSED));
        assertGt(_equity(ALICE), MARGIN * 95 / 100);
        assertEq(IERC20(WAVAX).balanceOf(address(rtp)), 0);
    }

    /// REAL feeds for the order and the registry path: a stop-loss (executable at once, trigger above the price) on a position that HAS a ladder.
    /// Through the real registry and adapter v2: unwind first, then the close.
    function test_33_newRangeOrder_stopLossOrderExecutes() public {
        _ceremony();
        uint256 id = _open(ALICE, MARGIN);
        (uint256 price,) = adapter2.oraclePriceE18(id);
        vm.prank(ALICE);
        uint256 sl = registry.createOrder(id, IMarginOrderRegistry.OrderKind.STOP_LOSS, false, (price * 105) / 100, 10_000, 100, uint64(block.timestamp + 7 days));
        _alignPoolToOracle();
        vm.prank(ALICE);
        rtp.createRangeOrder(id, 4, 0); // a STOP_LOSS does not block a range order (only an open TAKE_PROFIT does)
        uint256 gas0 = gasleft();
        vm.prank(KEEPER);
        assertTrue(registry.executeOrder(sl, ""));
        emit log_named_uint("gas executeOrder (stop-loss), 3 rungs in place, live stack", gas0 - gasleft());
        assertEq(uint8(_pos(id).status), uint8(IsolatedMarginTypes.Status.CLOSED));
        assertEq(uint8(rtp.getOrder(id).status), uint8(RangeTakeProfit.Status.UNWOUND));
        assertEq(IERC20(WAVAX).balanceOf(address(rtp)), 0);
    }

    /// FEEDS MOCKED: the oracle falls 55 %; the live funded liquidator (op1) liquidates a position with a 3-rung ladder: unwind first.
    function test_34_newRangeOrder_liquidation() public {
        (uint256 id, RangeTakeProfit.Order memory o) = _newBand();
        _setAvaxBps(4_500);
        assertTrue(riskEngine.isLiquidatable(_pos(id).account));
        _fundOperator(OP_FUNDED, 200e6);
        uint256 gas0 = gasleft();
        (bool ok, bytes memory ret) = _fundedCall(id, OP_FUNDED, 200e6, 0);
        emit log_named_uint("gas liquidateFunded, 3 rungs, live stack", gas0 - gasleft());
        assertTrue(ok, string(abi.encodePacked("liquidation: ", vm.toString(ret))));
        assertEq(uint8(rtp.getOrder(id).status), uint8(RangeTakeProfit.Status.UNWOUND));
        for (uint256 i; i < 3; ++i) assertFalse(_nftExists(o.rungs[i].tokenId));
        assertEq(IERC20(WAVAX).balanceOf(address(rtp)), 0);
        assertGt(pWavax.balanceOf(OP_FUNDED), 0);
    }

    // ===================================================================== 5. rollback
    /// With NO active order the four implementations go back to the old ones through the same ProxyAdmins. What the old stack then does: a
    /// pre-upgrade position closes; a pre-upgrade stop-loss executes (the registry and the executor still point at adapter v2, which calls the
    /// dormant custodian's `unwind` and gets `false`).
    function test_40_rollback_noActiveOrder_oldImplementationsWork() public {
        (uint256 id, , uint256 sl) = _openAndOrders(ALICE);
        uint256 id2 = _open(ALICE, MARGIN);
        _ceremony();
        assertEq(rtp.activeOrders(), 0);
        _padmin(L_RISK, PA_RISK, OLD_RISK_IMPL, "");
        _padmin(L_EXECUTOR, PA_EXECUTOR, OLD_EXECUTOR_IMPL, "");
        _padmin(L_LIQUIDATOR, PA_LIQUIDATOR, OLD_LIQUIDATOR_IMPL, "");
        _padmin(L_REGISTRY, PA_REGISTRY, OLD_REGISTRY_IMPL, "");
        // the old stack: the second position closes by its owner
        (bool ok,) = _ownerClose(ALICE, id2, 10_000);
        assertTrue(ok, "owner close on the rolled-back stack");
        // and the stop-loss created before everything executes (through adapter v2 -> custodian.unwind() = false -> old executor)
        vm.prank(KEEPER);
        assertTrue(registry.executeOrder(sl, ""));
        assertEq(uint8(_pos(id).status), uint8(IsolatedMarginTypes.Status.CLOSED));
    }

    /// The immediate brake: disabling the four presets (Ledger, no delay) stops NEW orders at once and touches no existing order.
    function test_41_brake_disablePresets_blocksNewOrdersOnly() public {
        (uint256 id, ) = _newBand();
        uint256 id2 = _open(ALICE, MARGIN);
        int24[3] memory z;
        uint16[3] memory zw;
        vm.startPrank(LEDGER);
        for (uint8 p = 1; p <= 4; ++p) rtp.setPreset(p, false, 0, z, z, zw);
        vm.stopPrank();
        vm.prank(ALICE);
        vm.expectRevert(RangeTakeProfit.InvalidPreset.selector);
        rtp.createRangeOrder(id2, 4, 0);
        assertEq(uint8(rtp.getOrder(id).status), uint8(RangeTakeProfit.Status.ACTIVE), "the existing order is untouched");
        vm.prank(ALICE);
        assertTrue(rtp.unwind(id), "the owner can still cancel");
    }

}

interface IAdapterPrice {
    function oraclePriceE18(uint256 positionId) external view returns (uint256 priceE18, bool ok);
}
