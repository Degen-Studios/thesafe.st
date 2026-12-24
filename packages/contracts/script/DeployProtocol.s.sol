// packages/contracts/script/DeployProtocol.s.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {Create2} from "@openzeppelin/contracts/utils/Create2.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";

import {ChainConfigLib} from "../src/libraries/ChainConfigLib.sol";
import {
    TokenDeployer,
    CurveDeployer,
    AdapterDeployer,
    TreasuryDeployer,
    GovernanceDeployer
} from "../src/core/SuiteDeployers.sol";
import {TokenFactory} from "../src/core/TokenFactory.sol";
import {SafeSuperHook} from "../src/dex/SafeSuperHook.sol";

/// @title DeployProtocol
/// @notice Deterministic cross-chain deployment script for TheSafe.st SafeSuperToken v1.
///         Uses the canonical Arachnid CREATE2 factory so all 5 stateless deployers,
///         TokenFactory, SiblingRegistry, and the mined SafeSuperHook singleton land on
///         identical addresses across Base (8453), Robinhood Chain (4663), and Base Sepolia.
contract DeployProtocol is Script {
    /// @notice Canonical Arachnid deterministic deployment proxy.
    address internal constant ARACHNID_CREATE2 = 0x4e59b44847b379578588920cA78FbF26c0B4956C;

    /// @notice Exact Uniswap V4 hook permission flags for SafeSuperHook (0x30CC).
    uint160 internal constant HOOK_FLAGS = uint160(
        Hooks.BEFORE_INITIALIZE_FLAG | Hooks.AFTER_INITIALIZE_FLAG | Hooks.BEFORE_SWAP_FLAG
            | Hooks.AFTER_SWAP_FLAG | Hooks.BEFORE_SWAP_RETURNS_DELTA_FLAG
            | Hooks.AFTER_SWAP_RETURNS_DELTA_FLAG
    );

    bytes32 internal constant SALT_TOKEN_DEPLOYER = keccak256("safest.v1.token-deployer");
    bytes32 internal constant SALT_CURVE_DEPLOYER = keccak256("safest.v1.curve-deployer");
    bytes32 internal constant SALT_ADAPTER_DEPLOYER = keccak256("safest.v1.adapter-deployer");
    bytes32 internal constant SALT_TREASURY_DEPLOYER = keccak256("safest.v1.treasury-deployer");
    bytes32 internal constant SALT_GOVERNANCE_DEPLOYER = keccak256("safest.v1.governance-deployer");
    bytes32 internal constant SALT_TOKEN_FACTORY = keccak256("safest.v1.token-factory");

    error Create2DeployFailed();
    error HookSaltNotFound();

    struct DeploymentManifest {
        address tokenDeployer;
        address curveDeployer;
        address adapterDeployer;
        address treasuryDeployer;
        address governanceDeployer;
        address tokenFactory;
        address siblingRegistry;
        address safeSuperHook;
        bytes32 hookSalt;
    }

    function run() external returns (DeploymentManifest memory m) {
        address platformTreasury = vm.envAddress("PLATFORM_TREASURY");
        address bootstrapper = vm.envOr("BOOTSTRAPPER", msg.sender);

        // Fail early if running on an unadmitted chain (zero silent misconfiguration).
        ChainConfigLib.ChainConfig memory cfg = ChainConfigLib.current();
        console2.log("Deploying TheSafe.st v1 on chainId:", block.chainid);
        console2.log("Admitted PoolManager:", cfg.poolManager);

        vm.startBroadcast();
        m = deployAll(platformTreasury, bootstrapper, address(0));
        vm.stopBroadcast();

        console2.log("--- Deployment Manifest ---");
        console2.log("TokenDeployer:      ", m.tokenDeployer);
        console2.log("CurveDeployer:      ", m.curveDeployer);
        console2.log("AdapterDeployer:    ", m.adapterDeployer);
        console2.log("TreasuryDeployer:   ", m.treasuryDeployer);
        console2.log("GovernanceDeployer: ", m.governanceDeployer);
        console2.log("TokenFactory:       ", m.tokenFactory);
        console2.log("SiblingRegistry:    ", m.siblingRegistry);
        console2.log("SafeSuperHook:      ", m.safeSuperHook);
        console2.logBytes32(m.hookSalt);
    }

    /// @notice Deploys the complete protocol suite via Arachnid CREATE2 and binds the
    ///         mined SafeSuperHook singleton. Reusable in tests and live scripts.
    /// @param platformTreasury Protocol-wide platform fee recipient.
    /// @param bootstrapper Address authorized to perform the one-time bindHook call.
    /// @param poolManagerOverride Must be address(0) on live chains; test PoolManager on Anvil.
    function deployAll(
        address platformTreasury,
        address bootstrapper,
        address poolManagerOverride
    ) public returns (DeploymentManifest memory m) {
        m.tokenDeployer = _deployCreate2(SALT_TOKEN_DEPLOYER, type(TokenDeployer).creationCode);
        m.curveDeployer = _deployCreate2(SALT_CURVE_DEPLOYER, type(CurveDeployer).creationCode);
        m.adapterDeployer =
            _deployCreate2(SALT_ADAPTER_DEPLOYER, type(AdapterDeployer).creationCode);
        m.treasuryDeployer =
            _deployCreate2(SALT_TREASURY_DEPLOYER, type(TreasuryDeployer).creationCode);
        m.governanceDeployer =
            _deployCreate2(SALT_GOVERNANCE_DEPLOYER, type(GovernanceDeployer).creationCode);

        bytes memory factoryInitCode = abi.encodePacked(
            type(TokenFactory).creationCode,
            abi.encode(
                platformTreasury,
                m.tokenDeployer,
                m.curveDeployer,
                m.adapterDeployer,
                m.treasuryDeployer,
                m.governanceDeployer,
                bootstrapper
            )
        );
        m.tokenFactory = _deployCreate2(SALT_TOKEN_FACTORY, factoryInitCode);
        m.siblingRegistry = TokenFactory(m.tokenFactory).siblingRegistry();

        bytes memory hookInitCode = abi.encodePacked(
            type(SafeSuperHook).creationCode,
            abi.encode(m.siblingRegistry, platformTreasury, poolManagerOverride)
        );
        (m.hookSalt,) = mineHookSalt(ARACHNID_CREATE2, keccak256(hookInitCode));
        m.safeSuperHook = _deployCreate2(m.hookSalt, hookInitCode);

        if (TokenFactory(m.tokenFactory).hook() == address(0)) {
            TokenFactory(m.tokenFactory).bindHook(m.safeSuperHook);
        }
    }

    /// @notice Deterministically mines the first CREATE2 salt whose address matches the
    ///         exact 14-bit Uniswap V4 permission mask 0x30CC.
    function mineHookSalt(address deployer, bytes32 initCodeHash)
        public
        pure
        returns (bytes32 salt, address predicted)
    {
        for (uint256 i = 0; i < 500_000; i++) {
            salt = bytes32(i);
            predicted = Create2.computeAddress(salt, initCodeHash, deployer);
            if ((uint160(predicted) & Hooks.ALL_HOOK_MASK) == HOOK_FLAGS) {
                return (salt, predicted);
            }
        }
        revert HookSaltNotFound();
    }

    /// @dev Idempotently deploys a contract through the canonical Arachnid CREATE2 proxy.
    function _deployCreate2(bytes32 salt, bytes memory initCode)
        internal
        returns (address deployed)
    {
        deployed = Create2.computeAddress(salt, keccak256(initCode), ARACHNID_CREATE2);
        if (deployed.code.length > 0) return deployed;

        (bool ok,) = ARACHNID_CREATE2.call(abi.encodePacked(salt, initCode));
        if (!ok || deployed.code.length == 0) revert Create2DeployFailed();
    }
}
