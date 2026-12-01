// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {RangeFixture} from "./RangeFixture.sol";
import {RangeUpgradeScenarios} from "./RangeUpgradeScenarios.sol";
import {IsolatedMarginExecutorUpgradeable as RExecutor} from "../src/engine/IsolatedMarginExecutorUpgradeable.sol";
import {IsolatedMarginRiskEngineUpgradeable as RRiskEngine} from "../src/engine/IsolatedMarginRiskEngineUpgradeable.sol";
import {IsolatedMarginLiquidatorUpgradeable as RLiquidator} from "../src/engine/IsolatedMarginLiquidatorUpgradeable.sol";

/// @notice THE OFFLINE MIRROR OF REHEARSAL 6. The same scenarios (`RangeUpgradeScenarios`: the ceremony's Ledger transactions through the ProxyAdmins in
/// order, a position opened and TP/SL orders created BEFORE the upgrade and closed / executed AFTER it, a new range order finalized / unwound /
/// liquidated, the storage-slot diff, the read-backs, the rollback) on the old-pin fork (block 99,859,291), where the margin stack is deployed by the
/// REAL four-stage script (the same sources the live stack was built from: runtime bytes compared with the live implementations, metadata trailer
/// excluded) and NOT yet upgraded. It differs from rehearsal 6 in what it cannot be: the addresses are fresh, the market is that of 9 Nov, and the
/// Chainlink feeds are mocked from the first call (the fixture's setUp mocks them to the real value at the pin).
contract RangeUpgradeMirrorFork is RangeFixture, RangeUpgradeScenarios {
    function setUp() public override {
        super.setUp(); // fork at the pin, the real script's stack, NO range upgrade (see `_applyRangeUpgrade`)
        _bindStack();
        _fingerprint();
    }

    function _applyRangeUpgrade() internal override {}

    function _bindStack() internal override {
        L_EXECUTOR = md.executor;
        L_RISK = md.riskEngine;
        L_LIQUIDATOR = md.liquidator;
        L_REGISTRY = md.registry;
        L_ADAPTER_V1 = md.closeAdapter;
        L_QUOTER = md.quoter;
        L_CONFIG = md.config;
        L_VAULT = md.vault;
        L_ORACLE = md.oracle;
        PA_EXECUTOR = address(uint160(uint256(vm.load(L_EXECUTOR, ADMIN_SLOT))));
        PA_RISK = address(uint160(uint256(vm.load(L_RISK, ADMIN_SLOT))));
        PA_LIQUIDATOR = address(uint160(uint256(vm.load(L_LIQUIDATOR, ADMIN_SLOT))));
        PA_REGISTRY = address(uint160(uint256(vm.load(L_REGISTRY, ADMIN_SLOT))));
        OLD_EXECUTOR_IMPL = address(uint160(uint256(vm.load(L_EXECUTOR, IMPL_SLOT))));
        OLD_RISK_IMPL = address(uint160(uint256(vm.load(L_RISK, IMPL_SLOT))));
        OLD_LIQUIDATOR_IMPL = address(uint160(uint256(vm.load(L_LIQUIDATOR, IMPL_SLOT))));
        OLD_REGISTRY_IMPL = address(uint160(uint256(vm.load(L_REGISTRY, IMPL_SLOT))));
        OP_FUNDED = OP1;
        // typed handles are already set by RangeFixture (executor / riskEngine / liquidator are the NOT-yet-upgraded proxies' addresses)
        executor = RExecutor(L_EXECUTOR);
        riskEngine = RRiskEngine(L_RISK);
        liquidator = RLiquidator(L_LIQUIDATOR);
    }
}
