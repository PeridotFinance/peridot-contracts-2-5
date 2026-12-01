// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Script, console2} from "forge-std/Script.sol";
import {TransparentUpgradeableProxy} from "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";

import {RangeTakeProfit} from "../src/RangeTakeProfit.sol";
import {RangeTakeProfitStub} from "../src/RangeTakeProfitStub.sol";
import {IsolatedMarginExecutorUpgradeable} from "../src/engine/IsolatedMarginExecutorUpgradeable.sol";
import {IsolatedMarginRiskEngineUpgradeable} from "../src/engine/IsolatedMarginRiskEngineUpgradeable.sol";
import {IsolatedMarginLiquidatorUpgradeable} from "../src/engine/IsolatedMarginLiquidatorUpgradeable.sol";
import {MarginOrderRegistry} from "../src/engine/MarginOrderRegistry.sol";
import {AvalancheMarginCloseAdapter} from "../src/engine/AvalancheMarginCloseAdapter.sol";

interface IReadOracleWiring {
    function oracle() external view returns (address);
    function executor() external view returns (address);
    function liquidator() external view returns (address);
    function orderExecutor() external view returns (address);
    function adapter() external view returns (address);
    function nextPositionId() external view returns (uint256);
    function nextOrderId() external view returns (uint256);
    function owner() external view returns (address);
    function rangeCustodian() external view returns (address);
}

interface IPositionsView {
    function positions(uint256 id) external view returns (uint256, address, address, address, address, address, uint256, uint256, uint256, uint16, uint8, uint8);
}

interface IOrderView {
    struct Order {
        uint256 positionId;
        address owner;
        uint8 kind;
        bool triggerAbove;
        uint256 triggerPriceE18;
        uint16 closeBps;
        uint16 maxSlippageBps;
        uint64 expiry;
        uint64 createdAt;
        uint64 updatedAt;
        uint8 status;
    }

    function getOrder(uint256 id) external view returns (Order memory);
}

/// @notice STAGE 0 of the range take-profit ceremony (DRAFT; see docs/deployment-handoffs/avalanche-range-take-profit-ceremony-DRAFT.md).
/// `run()` deploys, from a throwaway deployer, everything that is NEW and wires nothing: the custodian implementation and proxy (initialised in the
/// proxy's constructor with the live addresses below, admin = the Ledger), the four range-aware implementations and the close adapter v2. It touches no
/// live contract. `verify()` is read-only: it re-reads everything from chain and prints OK or FAIL per line. Addresses are the ones of
/// avalanche-pilot-addresses.json (`margin`), each cross-checked against the chain by `run()` before anything is deployed.
///   forge script script/DeployRangeStage1.s.sol:DeployRangeStage1 --sender $RANGE_DEPLOYER                      # simulation
///   forge script script/DeployRangeStage1.s.sol:DeployRangeStage1 --sender $RANGE_DEPLOYER --account range-deployer --broadcast
///   RANGE_CUSTODIAN=... RANGE_*=... forge script script/DeployRangeStage1.s.sol:DeployRangeStage1 --sig 'verify()'  (after `. ceremony/range-addresses.env`)
contract DeployRangeStage1 is Script {
    address internal constant LEDGER = 0x064eFE76812F5f18Bd1aA9708739Fb33C810B2dD;
    address internal constant EXECUTOR = 0x445D51c8A684139e0Ec215C3Ed827D94Ee8b53af;
    address internal constant RISK_ENGINE = 0xE022c90DB98ea8B1615c5B422Cbf46878B76a470;
    address internal constant LIQUIDATOR = 0xaB9B345A32a338B15C2Bde6EFB0B42CDDFee3578;
    address internal constant REGISTRY = 0x4676C8Cf50CEd18683d255faEC4DaA882cbef440;
    address internal constant ADAPTER_V1 = 0x669715b4fcb5731554fF79C67931DC4f821A9de8;
    address internal constant QUOTER = 0x066328FDCB526F57E69b2Ee2C196dE7a8465023E;
    address internal constant CONFIG = 0x5d59C647CC4bD6C05b4E9205c23062d490699631;
    address internal constant ORACLE = 0x7BAB5406Cb4929f9b9492e1b2a43b65BF93AaFC0; // what the risk engine, quoter and adapter v1 read (NOT the controller's wrapper)
    address internal constant POSITION_MANAGER = 0x0B4478e810D48B5882D4019D435A2f864Bab4F39;
    address internal constant POOL = 0xf01449C0bA930B6e2CaCA3DEF3CCBd7a3E589534;
    address internal constant WAVAX = 0xB31f66AA3C1e785363F0875A1B74E27b85FD66c7;
    address internal constant USDC = 0xB97EF9Ef8734C71904D8002F8b6Bc66Dd9c48a6E;
    address internal constant PHAR = 0x13A466998Ce03Db73aBc2d4DF3bBD845Ed1f28E7;
    address internal constant XPHAR = 0xE8164Ea89665DAb7a553e667F81F30CfDA736B9A;
    address internal constant PA_EXECUTOR = 0x5c82dDF8DbB64Fbd9b4D8f81848e34A829aeD514;
    address internal constant PA_RISK = 0x632eFea26E42ae95f3a6b71E622cE3AbCb6a1E2e;
    address internal constant PA_LIQUIDATOR = 0x95B32444D03262F0AEc106f3B74101Fe5Ac3Ff39;
    address internal constant PA_REGISTRY = 0xCd313165f45E47ef4124ab86A314DE9B78c5A068;
    address internal constant OLD_EXECUTOR_IMPL = 0xc62dF326F43AAc75fDc2Bb5FC9658C8da17736f0;
    address internal constant OLD_RISK_IMPL = 0x98B5d2b3cFC88C2a9228d4036E7938F843F714E2;
    address internal constant OLD_LIQUIDATOR_IMPL = 0xb819F206607D448b0768081Af60bF11F0cE61B37;
    address internal constant OLD_REGISTRY_IMPL = 0xA744A226C9C29586Dd949BE5d53f0D0dD503a7D3;
    bytes32 internal constant IMPL_SLOT = 0x360894a13ba1a3210667c828492db98dca3e2076cc3735a920a3ca505d382bbc;
    bytes32 internal constant ADMIN_SLOT = 0xb53127684a568b3173ae13b9f8a6016e243e63b6e8ee1178d6a717850b5d6103;
    bytes32 internal constant INIT_SLOT = 0xf0c57e16840df040f15088dc2f81fe391c3923bec73e23a9662efc9c229c6a00;

    function _addr(bytes32 slot, address target) internal view returns (address) {
        return address(uint160(uint256(vm.load(target, slot))));
    }

    /// the live wiring this deployment is built against; a mismatch aborts before anything is deployed
    function _preflight() internal view {
        require(block.chainid == 43_114, "not Avalanche C-Chain");
        require(IReadOracleWiring(RISK_ENGINE).oracle() == ORACLE, "risk engine oracle differs");
        require(IReadOracleWiring(QUOTER).oracle() == ORACLE, "quoter oracle differs");
        require(IReadOracleWiring(ADAPTER_V1).oracle() == ORACLE, "adapter v1 oracle differs");
        require(IReadOracleWiring(RISK_ENGINE).executor() == EXECUTOR && IReadOracleWiring(RISK_ENGINE).liquidator() == LIQUIDATOR, "risk engine wiring differs");
        require(IReadOracleWiring(EXECUTOR).orderExecutor() == ADAPTER_V1 && IReadOracleWiring(REGISTRY).adapter() == ADAPTER_V1, "order wiring differs");
        require(_addr(IMPL_SLOT, EXECUTOR) == OLD_EXECUTOR_IMPL && _addr(IMPL_SLOT, RISK_ENGINE) == OLD_RISK_IMPL, "an implementation is not the expected live one");
        require(_addr(IMPL_SLOT, LIQUIDATOR) == OLD_LIQUIDATOR_IMPL && _addr(IMPL_SLOT, REGISTRY) == OLD_REGISTRY_IMPL, "an implementation is not the expected live one");
        require(IReadOracleWiring(PA_EXECUTOR).owner() == LEDGER && IReadOracleWiring(PA_RISK).owner() == LEDGER, "ProxyAdmin owner is not the Ledger");
        require(IReadOracleWiring(PA_LIQUIDATOR).owner() == LEDGER && IReadOracleWiring(PA_REGISTRY).owner() == LEDGER, "ProxyAdmin owner is not the Ledger");
        // nothing range-related is wired yet
        require(uint256(vm.load(EXECUTOR, bytes32(uint256(25)))) == 0 && uint256(vm.load(RISK_ENGINE, bytes32(uint256(8)))) == 0, "range slots already used");
    }

    struct Deployed {
        address custodianImpl;
        address custodian;
        address adapterV2;
        address execImpl;
        address riskImpl;
        address liqImpl;
        address regImpl;
        address stub;
    }

    function run() external returns (Deployed memory d) {
        _preflight();
        address[] memory rewards = new address[](2);
        rewards[0] = PHAR;
        rewards[1] = XPHAR;
        vm.startBroadcast();
        address custodianImpl = address(new RangeTakeProfit());
        RangeTakeProfit.InitParams memory ip = RangeTakeProfit.InitParams({
            executor: EXECUTOR,
            riskEngine: RISK_ENGINE,
            positionManager: POSITION_MANAGER,
            pool: POOL,
            oracle: ORACLE,
            config: CONFIG,
            registry: REGISTRY,
            collateral: WAVAX,
            quote: USDC,
            admin: LEDGER,
            rewardTokens: rewards,
            xPhar: XPHAR
        });
        // the proxy creates its own ProxyAdmin, owned by the Ledger
        address custodian = address(new TransparentUpgradeableProxy(custodianImpl, LEDGER, abi.encodeCall(RangeTakeProfit.initialize, (ip))));
        address adapterV2 = address(new AvalancheMarginCloseAdapter(EXECUTOR, REGISTRY, ORACLE, QUOTER, CONFIG, custodian));
        address execImpl = address(new IsolatedMarginExecutorUpgradeable());
        address riskImpl = address(new IsolatedMarginRiskEngineUpgradeable());
        address liqImpl = address(new IsolatedMarginLiquidatorUpgradeable());
        address regImpl = address(new MarginOrderRegistry());
        // the emergency rollback TARGET of the custodian proxy: deployed, verified, NOT active (the proxy keeps pointing at the custodian implementation)
        address stub = address(new RangeTakeProfitStub());
        vm.stopBroadcast();
        d = Deployed(custodianImpl, custodian, adapterV2, execImpl, riskImpl, liqImpl, regImpl, stub);
        console2.log("RANGE_CUSTODIAN_IMPL=%s", custodianImpl);
        console2.log("RANGE_CUSTODIAN=%s", custodian);
        console2.log("RANGE_ADAPTER_V2=%s", adapterV2);
        console2.log("RANGE_EXEC_IMPL=%s", execImpl);
        console2.log("RANGE_RISK_IMPL=%s", riskImpl);
        console2.log("RANGE_LIQ_IMPL=%s", liqImpl);
        console2.log("RANGE_REG_IMPL=%s", regImpl);
        console2.log("RANGE_STUB=%s", stub);
    }

    function _ok(bool c, string memory what) internal pure {
        console2.log(c ? "OK   %s" : "FAIL %s", what);
    }

    /// THE GATE before T3 (read-only). `openPositions`: positions in a state other than NONE / CLOSED / LIQUIDATED (OPENING, ACTIVE, CLOSING, LIQUIDATING).
    /// `openOrders`: registry orders with status OPEN whose position is one of those (these are the ones the T3 to T4 window would make revert).
    /// `staleOrders`: OPEN orders on a position that is already over: they execute nothing (an execution only cancels them), so they do not block the gate; the
    /// order keeper's sweep cancels them, or anyone can call `executeOrder(id, 0x)`. Reported so that nothing is hidden.
    function gate(address executor_, address registry_) public view returns (uint256 openPositions, uint256 openOrders, uint256 staleOrders) {
        uint256 np = IReadOracleWiring(executor_).nextPositionId();
        for (uint256 i = 1; i < np; ++i) {
            (,,,,,,,,,,, uint8 st) = IPositionsView(executor_).positions(i);
            if (st >= 1 && st <= 4) ++openPositions;
        }
        uint256 no = IReadOracleWiring(registry_).nextOrderId();
        for (uint256 i = 1; i < no; ++i) {
            IOrderView.Order memory o = IOrderView(registry_).getOrder(i);
            if (o.status != 1) continue;
            (,,,,,,,,,,, uint8 pst) = IPositionsView(executor_).positions(o.positionId);
            if (pst >= 1 && pst <= 4) ++openOrders;
            else ++staleOrders;
        }
    }

    /// `forge script ... --sig 'gateZeroOpen()'` on the live chain, immediately before T3: exits non-zero unless there is no open position and no open order.
    function gateZeroOpen() external view {
        (uint256 p, uint256 o, uint256 stale) = gate(EXECUTOR, REGISTRY);
        console2.log("open positions %s, open orders on them %s, stale open orders on finished positions %s (do not block)", p, o, stale);
        console2.log("scanned positions 1 to %s, orders 1 to %s", IReadOracleWiring(EXECUTOR).nextPositionId() - 1, IReadOracleWiring(REGISTRY).nextOrderId() - 1);
        require(p == 0 && o == 0, "GATE FAILED: an open position or an open order exists; the T3 to T4 window would revert its execution");
        console2.log("OK   gate: zero open positions and zero open orders");
    }

    /// Read-only. Needs RANGE_CUSTODIAN_IMPL, RANGE_CUSTODIAN, RANGE_ADAPTER_V2, RANGE_EXEC_IMPL, RANGE_RISK_IMPL, RANGE_LIQ_IMPL, RANGE_REG_IMPL, RANGE_STUB.
    function verify() external view {
        address cImpl = vm.envAddress("RANGE_CUSTODIAN_IMPL");
        address cust = vm.envAddress("RANGE_CUSTODIAN");
        address ad2 = vm.envAddress("RANGE_ADAPTER_V2");
        address eImpl = vm.envAddress("RANGE_EXEC_IMPL");
        address rImpl = vm.envAddress("RANGE_RISK_IMPL");
        address lImpl = vm.envAddress("RANGE_LIQ_IMPL");
        address gImpl = vm.envAddress("RANGE_REG_IMPL");
        address stub = vm.envAddress("RANGE_STUB");
        _preflight();
        _ok(true, "live wiring and implementations are the expected ones, nothing range-related wired (preflight)");
        // bytecode: the deployed runtime of each implementation equals the build of this commit
        _ok(keccak256(cImpl.code) == keccak256(vm.getDeployedCode("src/RangeTakeProfit.sol:RangeTakeProfit")), "custodian implementation bytecode = this build");
        _ok(keccak256(eImpl.code) == keccak256(vm.getDeployedCode("src/engine/IsolatedMarginExecutorUpgradeable.sol:IsolatedMarginExecutorUpgradeable")), "executor implementation bytecode = this build");
        _ok(keccak256(rImpl.code) == keccak256(vm.getDeployedCode("src/engine/IsolatedMarginRiskEngineUpgradeable.sol:IsolatedMarginRiskEngineUpgradeable")), "risk engine implementation bytecode = this build");
        _ok(keccak256(lImpl.code) == keccak256(vm.getDeployedCode("src/engine/IsolatedMarginLiquidatorUpgradeable.sol:IsolatedMarginLiquidatorUpgradeable")), "liquidator implementation bytecode = this build");
        _ok(keccak256(gImpl.code) == keccak256(vm.getDeployedCode("src/engine/MarginOrderRegistry.sol:MarginOrderRegistry")), "registry implementation bytecode = this build");
        _ok(keccak256(stub.code) == keccak256(vm.getDeployedCode("src/RangeTakeProfitStub.sol:RangeTakeProfitStub")), "stub bytecode = this build");
        _ok(cImpl.code.length <= 24_576 && eImpl.code.length <= 24_576 && stub.code.length <= 24_576, "custodian, executor and stub implementations are within EIP-170");
        _ok(uint256(vm.load(stub, INIT_SLOT)) == type(uint64).max, "stub initializers disabled");
        _ok(_addr(IMPL_SLOT, cust) != stub, "the custodian proxy does NOT point at the stub (it is a rollback target only)");
        // implementations cannot be initialised by anyone
        _ok(uint256(vm.load(cImpl, INIT_SLOT)) == type(uint64).max, "custodian implementation initializers disabled");
        _ok(uint256(vm.load(eImpl, INIT_SLOT)) == type(uint64).max, "executor implementation initializers disabled");
        _ok(uint256(vm.load(rImpl, INIT_SLOT)) == type(uint64).max, "risk engine implementation initializers disabled");
        _ok(uint256(vm.load(lImpl, INIT_SLOT)) == type(uint64).max, "liquidator implementation initializers disabled");
        _ok(uint256(vm.load(gImpl, INIT_SLOT)) == type(uint64).max, "registry implementation initializers disabled");
        // the custodian proxy
        RangeTakeProfit c = RangeTakeProfit(cust);
        _ok(_addr(IMPL_SLOT, cust) == cImpl, "custodian proxy implementation slot = the custodian implementation");
        address cpa = _addr(ADMIN_SLOT, cust);
        _ok(IReadOracleWiring(cpa).owner() == LEDGER, "custodian ProxyAdmin owner = the Ledger");
        _ok(c.admin() == LEDGER, "custodian admin = the Ledger");
        _ok(address(c.executor()) == EXECUTOR && address(c.riskEngine()) == RISK_ENGINE, "custodian executor and risk engine");
        _ok(address(c.oracle()) == ORACLE, "custodian oracle = the oracle the risk engine reads (0x7BAB...)");
        _ok(address(c.config()) == CONFIG && address(c.registry()) == REGISTRY, "custodian config and registry");
        _ok(address(c.pool()) == POOL && address(c.positionManager()) == POSITION_MANAGER, "custodian pool and position manager");
        _ok(c.collateral() == WAVAX && c.quote() == USDC && c.tickSpacing() == 10, "custodian WAVAX token0, USDC token1, tick spacing 10");
        _ok(c.activeOrders() == 0, "no active order");
        _ok(c.liquidator() == address(0) && c.orderAdapter() == address(0), "unwinders not set yet (T1)");
        for (uint8 i = 1; i <= 3; ++i) _ok(!c.getPreset(i).enabled, string.concat("preset ", vm.toString(uint256(i)), " disabled at launch (ladder only)"));
        RangeTakeProfit.Preset memory p4 = c.getPreset(4);
        _ok(p4.enabled && p4.levels == 3 && p4.weightBps[0] == 7_000 && p4.weightBps[1] == 2_000 && p4.weightBps[2] == 1_000, "preset 4 = the 70 / 20 / 10 ladder");
        _ok(p4.distanceTicks[0] == 100 && p4.distanceTicks[1] == 300 && p4.distanceTicks[2] == 490 && p4.widthTicks[0] == 200, "preset 4 distances 100 / 300 / 490, width 200");
        // adapter v2
        AvalancheMarginCloseAdapter a = AvalancheMarginCloseAdapter(ad2);
        _ok(a.rangeCustodian() == cust && a.registry() == REGISTRY && address(a.executor()) == EXECUTOR, "adapter v2 custodian, registry, executor");
        _ok(address(a.oracle()) == ORACLE && address(a.quoter()) == QUOTER && address(a.config()) == CONFIG, "adapter v2 oracle, quoter, config");
        // nothing live moved
        _ok(IReadOracleWiring(EXECUTOR).orderExecutor() == ADAPTER_V1 && IReadOracleWiring(REGISTRY).adapter() == ADAPTER_V1, "live order wiring still adapter v1");
        console2.log("executor.nextPositionId %s", IReadOracleWiring(EXECUTOR).nextPositionId());
        console2.log("registry.nextOrderId    %s", IReadOracleWiring(REGISTRY).nextOrderId());
    }
}
