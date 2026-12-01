// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {TransparentUpgradeableProxy} from "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";
import {AggregatorV3Interface} from "@chainlink/contracts/src/v0.8/shared/interfaces/AggregatorV3Interface.sol";

import {PErc20} from "@peridot/PErc20.sol";
import {PErc20Delegator} from "@peridot/PErc20Delegator.sol";
import {IsolatedMarginTypes} from "@peridot/margin/IsolatedMarginTypes.sol";
import {IsolatedMarginConfigUpgradeable} from "@peridot/margin/IsolatedMarginConfigUpgradeable.sol";
import {IsolatedMarginQuoter} from "@peridot/margin/IsolatedMarginQuoter.sol";
import {IsolatedMarginVaultUpgradeable} from "@peridot/margin/IsolatedMarginVaultUpgradeable.sol";
import {MarginOrderRegistry} from "@peridot/margin/orders/MarginOrderRegistry.sol";
import {
    DeployAvalancheMarginMainnet,
    OperateAvalancheMarginMainnet,
    MarginParams,
    MarginDeployment
} from "@script/DeployAvalancheMarginMainnet.s.sol";

// the PATCHED engine copies (src/engine): PR #7's hooks applied to the Avalanche sources, under their own names here
import {IsolatedMarginExecutorUpgradeable as RExecutor} from "../src/engine/IsolatedMarginExecutorUpgradeable.sol";
import {IsolatedMarginRiskEngineUpgradeable as RRiskEngine} from "../src/engine/IsolatedMarginRiskEngineUpgradeable.sol";
import {IsolatedMarginLiquidatorUpgradeable as RLiquidator} from "../src/engine/IsolatedMarginLiquidatorUpgradeable.sol";
import {AvalancheMarginCloseAdapter as RAdapter} from "../src/engine/AvalancheMarginCloseAdapter.sol";
import {RangeTakeProfit} from "../src/RangeTakeProfit.sol";
import {TickMath} from "../src/vendor/TickMath.sol";

import {RangeBase, INfpView, IPoolView, IPharaohRouterLike} from "./RangeBase.sol";

/// @notice The shared fixture of the range take-profit fork tests, at ONE PINNED BLOCK (`RANGE_FORK_BLOCK`).
///
///  Live at the pin: the PW30 lending markets (pWAVAX, pUSDC, controller, guarded oracle), the Pharaoh WAVAX/USDC pool, router and
///  position manager, the real USDC and WAVAX. NOT live (the margin ceremony is not run): the margin stack. The fixture runs the real
///  four-stage margin script on the fork, then upgrades its executor, risk engine and liquidator proxies to the range-aware copies
///  (`src/engine/`) through their own ProxyAdmins as the Ledger (the timelock's role), and puts the custodian behind a transparent proxy.
///  Chainlink feeds are MOCKED (a fork cannot move them): pool swaps are real, the oracle follows them by `_syncOracleToPool`.
abstract contract RangeFixture is RangeBase {
    MarginParams internal mp;
    MarginDeployment internal md;
    DeployAvalancheMarginMainnet internal deployScript;
    OperateAvalancheMarginMainnet internal operate;
    IsolatedMarginConfigUpgradeable internal mConfig;
    // ===================================================================== set-up
    function setUp() public virtual {
        string memory rpc = vm.envOr("AVALANCHE_MAINNET_RPC_URL", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        uint256 pin = vm.envUint("RANGE_FORK_BLOCK"); // a pinned block is REQUIRED: the pool depth changes between heads
        vm.createSelectFork(rpc, pin);
        forkBlock = block.number;
        require(block.chainid == 43_114, "not Avalanche C-Chain");
        (, realAvax,,,) = AggregatorV3Interface(AVAX_FEED).latestRoundData();
        (, realUsdc,,,) = AggregatorV3Interface(USDC_FEED).latestRoundData();
        _setPrices(realAvax, realUsdc);

        // ---- the margin script, stages 1 and 2 (3 and 4 below), against the LIVE PW30 markets
        deal(USDC, LEDGER, FLASH_SEED + INS_SEED);
        vm.deal(LEDGER, 100 ether);
        vm.deal(THROWAWAY, 100 ether);
        mp.deployer = THROWAWAY;
        mp.ledger = LEDGER;
        mp.controller = CONTROLLER;
        mp.pWavax = PWAVAX;
        mp.pUsdc = PUSDC;
        mp.actionDelay = 24 hours;
        mp.capUsd = CAP_USD;
        mp.treasury = LEDGER;
        mp.flashSeedUsdc = FLASH_SEED;
        mp.insuranceSeedUsdc = INS_SEED;
        mp.funders = new address[](2);
        mp.funders[0] = OP1;
        mp.funders[1] = OP2;
        deployScript = new DeployAvalancheMarginMainnet();
        operate = new OperateAvalancheMarginMainnet();
        md = deployScript.deploy(mp);
        operate.wire(mp, md);
        vm.warp(block.timestamp + mp.actionDelay + 1);
        _refreshFeeds();
        operate.execute(mp, md);
        operate.enable(mp, md);

        mConfig = IsolatedMarginConfigUpgradeable(md.config);
        mVault = IsolatedMarginVaultUpgradeable(md.vault);
        quoter = IsolatedMarginQuoter(md.quoter);
        registry = MarginOrderRegistry(md.registry);

        // ---- the range upgrade: custodian behind a transparent proxy, then the three engine proxies and adapter v2
        _applyRangeUpgrade();
    }

    /// Default: the combined upgrade of the old-pin suites. The mirror of rehearsal 6 overrides this with a no-op and runs the ceremony itself.
    function _applyRangeUpgrade() internal virtual {
        _upgradeToRangeAware();
    }

    function _upgradeToRangeAware() internal {
        RangeTakeProfit impl = new RangeTakeProfit();
        address[] memory rewards = new address[](2);
        rewards[0] = PHAR;
        rewards[1] = XPHAR;
        RangeTakeProfit.InitParams memory ip = RangeTakeProfit.InitParams({
            executor: md.executor,
            riskEngine: md.riskEngine,
            positionManager: PHARAOH_NFPM,
            pool: PHARAOH_POOL,
            oracle: md.oracle,
            config: md.config,
            registry: md.registry,
            collateral: WAVAX,
            quote: USDC,
            admin: LEDGER,
            rewardTokens: rewards,
            xPhar: XPHAR
        });
        rtp = RangeTakeProfit(address(new TransparentUpgradeableProxy(address(impl), LEDGER, abi.encodeCall(RangeTakeProfit.initialize, (ip)))));
        adapter2 = new RAdapter(md.executor, address(this), md.oracle, md.quoter, md.config, address(rtp));
        // The custodian is deployed with ONLY preset 4 enabled (launch decision). The old suites exercise the single-band presets 1, 2 and 3 as well,
        // so the Ledger enables them here (the admin path); the as-deployed state is tested by RangeUpgradeScenarios.test_15.
        vm.startPrank(LEDGER);
        rtp.setPreset(1, true, 1, [int24(100), 0, 0], [int24(200), 0, 0], [uint16(10_000), 0, 0]);
        rtp.setPreset(2, true, 1, [int24(300), 0, 0], [int24(200), 0, 0], [uint16(10_000), 0, 0]);
        rtp.setPreset(3, true, 1, [int24(490), 0, 0], [int24(200), 0, 0], [uint16(10_000), 0, 0]);
        vm.stopPrank();

        _upgrade(md.executor, address(new RExecutor()), abi.encodeCall(RExecutor.initializeRange, (address(rtp), address(adapter2))));
        _upgrade(md.riskEngine, address(new RRiskEngine()), abi.encodeCall(RRiskEngine.initializeRangeCustodian, (address(rtp))));
        _upgrade(md.liquidator, address(new RLiquidator()), abi.encodeCall(RLiquidator.initializeRangeCustodian, (address(rtp))));
        executor = RExecutor(md.executor);
        riskEngine = RRiskEngine(md.riskEngine);
        liquidator = RLiquidator(md.liquidator);
        vm.startPrank(LEDGER);
        rtp.setUnwinders(md.liquidator, address(adapter2));
        vm.stopPrank();
    }

    function _upgrade(address proxy, address newImpl, bytes memory data) internal {
        address admin = address(uint160(uint256(vm.load(proxy, ADMIN_SLOT))));
        vm.prank(LEDGER);
        (bool ok, bytes memory ret) =
            admin.call(abi.encodeWithSignature("upgradeAndCall(address,address,bytes)", proxy, newImpl, data));
        require(ok, string(abi.encodePacked("upgrade failed: ", vm.toString(ret))));
    }
}
