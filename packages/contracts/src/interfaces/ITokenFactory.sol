// packages/contracts/src/interfaces/ITokenFactory.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {SafetyConstants} from "../libraries/SafetyConstants.sol";

/// @title ITokenFactory
/// @notice Interface for the immutable, zero-admin TokenFactory. Chain
///         parameters come strictly from ChainConfigLib (zero owner power to
///         admit chains). The factory retains zero administrative control over
///         any deployed suite after launch.
interface ITokenFactory {
    // ------------------------------------------------------------------
    // Events
    // ------------------------------------------------------------------

    /// @notice Emitted when a launch suite is deployed.
    /// @param launchId The deterministic launch identifier.
    /// @param deployer The launch deployer.
    /// @param token The SafeSuperToken address.
    event TokenLaunched(bytes32 indexed launchId, address indexed deployer, address token);

    /// @notice Emitted when a Burn-to-Claim v1-to-v1.1 migration suite is deployed.
    /// @param launchId The deterministic launch identifier.
    /// @param v1Token The legacy v1 token being migrated.
    /// @param v11Token The new SafeSuperToken address.
    /// @param migrationVault The BurnToClaimMigration vault address.
    /// @param migrationReserve The v1.1 tokens reserved for the vault.
    /// @param cutoffTimestamp The exclusive eligibility cutoff timestamp.
    event MigrationSuiteLaunched(
        bytes32 indexed launchId,
        address indexed v1Token,
        address indexed v11Token,
        address migrationVault,
        uint256 migrationReserve,
        uint256 cutoffTimestamp
    );

    // ------------------------------------------------------------------
    // Launching
    // ------------------------------------------------------------------

    /// @notice Launches a full immutable suite (token, curve, adapter, FDC,
    ///         treasury, boost vault, governor) via zero-argument CREATE2.
    /// @param params The validated launch parameters.
    function launchToken(SafetyConstants.LaunchParams calldata params) external payable;

    /// @notice Launches a Burn-to-Claim v1-to-v1.1 migration suite: a full
    ///         immutable suite plus a BurnToClaimMigration vault funded with
    ///         the v1 graduation burn reserve. Callable only by the current
    ///         CTO owner of the v1 token's governor, at most once per v1
    ///         token.
    /// @param params The validated launch parameters.
    /// @param v1Token The legacy v1 token being migrated.
    /// @return migrationVault The deployed BurnToClaimMigration vault address.
    function launchMigrationSuite(SafetyConstants.LaunchParams calldata params, address v1Token)
        external
        payable
        returns (address migrationVault);

    // ------------------------------------------------------------------
    // CREATE2 child-contract parameter passing
    // ------------------------------------------------------------------

    /// @notice Returns the DeployParams the factory staged in transient storage
    ///         for the child contract currently being constructed. Children read
    ///         this during their constructor to populate immutable fields,
    ///         keeping CREATE2 bytecode identical across chains.
    /// @return The staged deploy parameters.
    function getDeployParams() external view returns (SafetyConstants.DeployParams memory);

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @notice Returns the SiblingRegistry address.
    function siblingRegistry() external view returns (address);

    /// @notice Returns the SafeSuperHook singleton address.
    function hook() external view returns (address);

    /// @notice Returns the next deployer nonce for deterministic launchId
    ///         computation.
    /// @param deployer The deployer wallet.
    function deployerNonce(address deployer) external view returns (uint256);
}