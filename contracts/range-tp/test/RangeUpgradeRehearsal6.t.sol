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
import {RangeUpgradeScenarios} from "./RangeUpgradeScenarios.sol";
import {DeployRangeStage1} from "../script/DeployRangeStage1.s.sol";
import {RangeTakeProfit} from "../src/RangeTakeProfit.sol";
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


/// @notice REHEARSAL 6 on a fork of CURRENT mainnet (block `REHEARSAL6_BLOCK`, recorded in the log): the LIVE margin stack, the real oracle, the real
/// Pharaoh pool; the Ledger and a throwaway deployer are impersonated (fork only). The scenarios are in `RangeUpgradeScenarios`.
contract RangeUpgradeRehearsal6 is RangeUpgradeScenarios {
    address internal constant LIVE_SHARE_WRAPPER = 0x939520DC0e93b23AD82aB123c728beBfD2979b1B; // the lending controller's oracle()

    function setUp() public {
        string memory rpc = vm.envOr("AVALANCHE_MAINNET_RPC_URL", string(""));
        if (bytes(rpc).length == 0) {
            vm.skip(true);
            return;
        }
        uint256 blk = vm.envUint("REHEARSAL6_BLOCK"); // recorded by the wrapper (head minus a few); a pinned block keeps the run repeatable
        vm.createSelectFork(rpc, blk);
        require(block.chainid == 43_114, "not Avalanche C-Chain");
        forkBlock = block.number;
        emit log_named_uint("REHEARSAL 6 fork block", block.number);
        emit log_named_uint("REHEARSAL 6 fork block timestamp", block.timestamp);
        _bindStack();
        vm.deal(LEDGER, 100 ether);
        vm.deal(DEPLOYER, 100 ether);
        vm.deal(KEEPER, 10 ether);
        _fingerprint();
    }

    /// The addresses of avalanche-pilot-addresses.json (`margin`), hard-coded here and CHECKED against the chain in `test_00`.
    function _bindStack() internal override {
        L_EXECUTOR = 0x445D51c8A684139e0Ec215C3Ed827D94Ee8b53af;
        L_RISK = 0xE022c90DB98ea8B1615c5B422Cbf46878B76a470;
        L_LIQUIDATOR = 0xaB9B345A32a338B15C2Bde6EFB0B42CDDFee3578;
        L_REGISTRY = 0x4676C8Cf50CEd18683d255faEC4DaA882cbef440;
        L_ADAPTER_V1 = 0x669715b4fcb5731554fF79C67931DC4f821A9de8;
        L_QUOTER = 0x066328FDCB526F57E69b2Ee2C196dE7a8465023E;
        L_CONFIG = 0x5d59C647CC4bD6C05b4E9205c23062d490699631;
        L_VAULT = 0x64DD15BD97aA41AAb46B963AFcBd2120f54fe0Ce;
        L_ORACLE = 0x7BAB5406Cb4929f9b9492e1b2a43b65BF93AaFC0; // the oracle the margin stack reads (risk engine, quoter, adapter)
        PA_EXECUTOR = 0x5c82dDF8DbB64Fbd9b4D8f81848e34A829aeD514;
        PA_RISK = 0x632eFea26E42ae95f3a6b71E622cE3AbCb6a1E2e;
        PA_LIQUIDATOR = 0x95B32444D03262F0AEc106f3B74101Fe5Ac3Ff39;
        PA_REGISTRY = 0xCd313165f45E47ef4124ab86A314DE9B78c5A068;
        OLD_EXECUTOR_IMPL = 0xc62dF326F43AAc75fDc2Bb5FC9658C8da17736f0;
        OLD_RISK_IMPL = 0x98B5d2b3cFC88C2a9228d4036E7938F843F714E2;
        OLD_LIQUIDATOR_IMPL = 0xb819F206607D448b0768081Af60bF11F0cE61B37;
        OLD_REGISTRY_IMPL = 0xA744A226C9C29586Dd949BE5d53f0D0dD503a7D3;
        OP_FUNDED = 0xA7640fc537E2172eD6c4b4A809C9456AbD60fbF4; // the live funded liquidator op1
        executor = RExecutor(L_EXECUTOR);
        riskEngine = RRiskEngine(L_RISK);
        liquidator = RLiquidator(L_LIQUIDATOR);
        mVault = IsolatedMarginVaultUpgradeable(L_VAULT);
        quoter = IsolatedMarginQuoter(L_QUOTER);
        registry = MarginOrderRegistry(L_REGISTRY);
        // the REAL feeds: read, never mocked until a scenario says so
        (, realAvax,,,) = AggregatorV3Interface(AVAX_FEED).latestRoundData();
        (, realUsdc,,,) = AggregatorV3Interface(USDC_FEED).latestRoundData();
        avaxAnswer = realAvax;
        usdcAnswer = realUsdc;
    }

    function test_00_liveState_beforeTheUpgrade() public {
        emit log_named_address("margin riskEngine.oracle()", address(riskEngine.oracle()));
        emit log_named_address("margin quoter.oracle()", address(quoter.oracle()));
        emit log_named_address("close adapter v1 oracle()", address(RAdapter(L_ADAPTER_V1).oracle()));
        emit log_named_address("lending controller oracle() (the share-oracle wrapper)", IControllerView(CONTROLLER).oracle());
        assertEq(address(riskEngine.oracle()), L_ORACLE, "the risk engine reads the guarded oracle directly");
        assertEq(address(quoter.oracle()), L_ORACLE);
        assertEq(address(RAdapter(L_ADAPTER_V1).oracle()), L_ORACLE);
        assertEq(IControllerView(CONTROLLER).oracle(), LIVE_SHARE_WRAPPER, "the controller reads the wrapper");
        // wiring
        assertEq(riskEngine.executor(), L_EXECUTOR);
        assertEq(riskEngine.liquidator(), L_LIQUIDATOR);
        assertEq(address(liquidator.riskEngine()), L_RISK);
        assertEq(executor.orderExecutor(), L_ADAPTER_V1);
        assertEq(address(registry.adapter()), L_ADAPTER_V1);
        // implementations and ProxyAdmins
        assertEq(address(uint160(uint256(vm.load(L_EXECUTOR, IMPL_SLOT)))), OLD_EXECUTOR_IMPL);
        assertEq(address(uint160(uint256(vm.load(L_RISK, IMPL_SLOT)))), OLD_RISK_IMPL);
        assertEq(address(uint160(uint256(vm.load(L_LIQUIDATOR, IMPL_SLOT)))), OLD_LIQUIDATOR_IMPL);
        assertEq(address(uint160(uint256(vm.load(L_REGISTRY, IMPL_SLOT)))), OLD_REGISTRY_IMPL);
        assertEq(IProxyAdminLike(PA_EXECUTOR).owner(), LEDGER);
        assertEq(IProxyAdminLike(PA_RISK).owner(), LEDGER);
        assertEq(IProxyAdminLike(PA_LIQUIDATOR).owner(), LEDGER);
        assertEq(IProxyAdminLike(PA_REGISTRY).owner(), LEDGER);
        // Initializable versions (the reinitializer(N) of the upgrade must be above these)
        emit log_named_uint("executor _initialized", uint256(vm.load(L_EXECUTOR, INIT_SLOT)));
        emit log_named_uint("risk engine _initialized", uint256(vm.load(L_RISK, INIT_SLOT)));
        emit log_named_uint("liquidator _initialized", uint256(vm.load(L_LIQUIDATOR, INIT_SLOT)));
        emit log_named_uint("registry _initialized", uint256(vm.load(L_REGISTRY, INIT_SLOT)));
        assertEq(uint256(vm.load(L_EXECUTOR, INIT_SLOT)), 2);
        assertEq(uint256(vm.load(L_RISK, INIT_SLOT)), 1);
        assertEq(uint256(vm.load(L_LIQUIDATOR, INIT_SLOT)), 1);
        assertEq(uint256(vm.load(L_REGISTRY, INIT_SLOT)), 1);
        // the slots the upgrade will use are ZERO before it (the gap)
        assertEq(vm.load(L_EXECUTOR, bytes32(uint256(25))), bytes32(0), "executor slot 25 (rangeCustodian) is free");
        assertEq(vm.load(L_RISK, bytes32(uint256(8))), bytes32(0), "risk engine slot 8 (rangeCustodian) is free");
        assertEq(vm.load(L_RISK, bytes32(uint256(9))), bytes32(0), "risk engine slot 9 (pending custodian + eta) is free");
        assertEq(vm.load(L_LIQUIDATOR, bytes32(uint256(22))), bytes32(0), "liquidator slot 22 (rangeCustodian) is free");
        emit log_named_uint("executor.nextPositionId", preNextPosition);
        emit log_named_uint("registry.nextOrderId", preNextOrder);
        emit log_named_uint("pUSDC cash (1e6)", pUsdc.getCash());
        emit log_named_uint("pUSDC totalBorrows (1e6)", pUsdc.totalBorrows());
        (, int24 tick) = _slot0();
        emit log_named_int("pool tick", tick);
        emit log_named_int("oracle tick", _oracleTick());
    }

    function test_00b_liveWiringAgainstTheChain() public view {
        assertEq(IControllerView(CONTROLLER).oracle(), LIVE_SHARE_WRAPPER);
        assertEq(address(uint160(uint256(vm.load(L_EXECUTOR, IMPL_SLOT)))), OLD_EXECUTOR_IMPL);
    }

    /// Stage 0 of the ceremony as the SCRIPT does it: `run()` against the live chain deploys the new contracts (nothing wired), then `verify()` reads
    /// everything back (bytecode against this build, wiring, presets, that nothing live moved). Run from a deployer account, as the ceremony does.
    function test_05_stage1Script_runThenVerify() public {
        DeployRangeStage1 s = new DeployRangeStage1();
        // run() opens its own vm.startBroadcast(): a vm.prank before it is refused by Foundry ("active prank"). Under `forge test` the broadcast sender is the
        // default test sender, which is enough here (nothing in run() depends on who deploys; the ceremony passes --account for the real deployer).
        DeployRangeStage1.Deployed memory d = s.run();
        vm.setEnv("RANGE_CUSTODIAN_IMPL", vm.toString(d.custodianImpl));
        vm.setEnv("RANGE_CUSTODIAN", vm.toString(d.custodian));
        vm.setEnv("RANGE_ADAPTER_V2", vm.toString(d.adapterV2));
        vm.setEnv("RANGE_EXEC_IMPL", vm.toString(d.execImpl));
        vm.setEnv("RANGE_RISK_IMPL", vm.toString(d.riskImpl));
        vm.setEnv("RANGE_LIQ_IMPL", vm.toString(d.liqImpl));
        vm.setEnv("RANGE_REG_IMPL", vm.toString(d.regImpl));
        vm.setEnv("RANGE_STUB", vm.toString(d.stub));
        s.verify();
        assertEq(IProxyAdminLike(PA_EXECUTOR).owner(), LEDGER);
        assertEq(address(uint160(uint256(vm.load(L_EXECUTOR, IMPL_SLOT)))), OLD_EXECUTOR_IMPL, "nothing live moved");
    }
}
