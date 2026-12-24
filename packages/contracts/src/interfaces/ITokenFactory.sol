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

    // ------------------------------------------------------------------
    // Launching
    // ------------------------------------------------------------------

    /// @notice Launches a full immutable suite (token, curve, adapter, FDC,
    ///         treasury, boost vault, governor) via zero-argument CREATE2.
    /// @param params The validated launch parameters.
    function launchToken(SafetyConstants.LaunchParams calldata params) external payable;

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