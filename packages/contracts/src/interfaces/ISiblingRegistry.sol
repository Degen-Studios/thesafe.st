// packages/contracts/src/interfaces/ISiblingRegistry.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {SafetyConstants} from "../libraries/SafetyConstants.sol";

/// @title ISiblingRegistry
/// @notice Interface for the append-only, factory-only, zero-admin SiblingRegistry
///         (Whitepaper sections 8.2 and 8.7). Records immutable launch metadata
///         for dashboard discovery and sibling verification, plus an EIP-712
///         deployer-signed replay-protected slot for future cross-chain (Solana)
///         sibling links. Entries can never be overwritten or deleted.
interface ISiblingRegistry {
    // ------------------------------------------------------------------
    // Events
    // ------------------------------------------------------------------

    /// @notice Emitted when a launch suite is registered.
    /// @param launchId The deterministic launch identifier.
    /// @param token The SafeSuperToken address.
    event LaunchRegistered(bytes32 indexed launchId, address indexed token);

    /// @notice Emitted when an external cross-chain sibling link is recorded.
    /// @param launchId The launch identifier.
    /// @param externalChainId The external chain identifier.
    /// @param externalMint The external mint address hash.
    event ExternalSiblingRecorded(
        bytes32 indexed launchId,
        uint256 externalChainId,
        bytes32 externalMint
    );

    // ------------------------------------------------------------------
    // Registration (factory-only, append-only)
    // ------------------------------------------------------------------

    /// @notice Registers an immutable launch record. Callable ONLY by the
    ///         TokenFactory; reverts if the launchId already exists.
    /// @param launchId The deterministic launch identifier.
    /// @param rec The immutable launch record.
    function registerLaunch(bytes32 launchId, SafetyConstants.LaunchRecord calldata rec) external;

    /// @notice Records a deployer-signed cross-chain sibling link. Submittable
    ///         by anyone; verifies an EIP-712 signature from the launch's
    ///         original deployer with cross-chain domain separation, nonce
    ///         replay protection, and deadline expiry. Append-only.
    /// @param launchId The launch identifier.
    /// @param externalChainId The external chain identifier.
    /// @param externalMint The external mint address (hashed).
    /// @param externalProgram The external program identifier (hashed).
    /// @param nonce The deployer nonce for replay protection.
    /// @param deadline Signature expiry timestamp.
    /// @param deployerSig The EIP-712 deployer signature.
    function recordExternalSibling(
        bytes32 launchId,
        uint256 externalChainId,
        bytes32 externalMint,
        bytes32 externalProgram,
        uint256 nonce,
        uint256 deadline,
        bytes calldata deployerSig
    ) external;

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @notice Returns the immutable launch record for a launchId.
    /// @param launchId The launch identifier.
    /// @return The stored record (zero addresses when unregistered).
    function getLaunch(bytes32 launchId) external view returns (SafetyConstants.LaunchRecord memory);

    /// @notice Returns the immutable launch record for a SafeSuperToken
    ///         address (zero addresses when the token has no registered launch).
    /// @param token The SafeSuperToken address.
    /// @return The stored launch record.
    function getLaunchByToken(address token) external view returns (SafetyConstants.LaunchRecord memory);

    /// @notice Returns true when a launch is registered on the given bonding
    ///         curve (dashboard and sibling verification helper).
    /// @param curve The bonding curve address.
    /// @param token The SafeSuperToken address.
    /// @return True when the token's launch record uses this curve.
    function isCurveForToken(address curve, address token) external view returns (bool);

    /// @notice Returns true when a launchId is registered.
    /// @param launchId The launch identifier.
    function isRegistered(bytes32 launchId) external view returns (bool);

    /// @notice Returns the total number of registered launches (monotonically
    ///         increasing, never decreasing).
    function launchCount() external view returns (uint256);

    /// @notice Returns the external sibling link for a launchId and chain.
    /// @param launchId The launch identifier.
    /// @param externalChainId The external chain identifier.
    /// @return mint The external mint hash.
    /// @return program The external program hash.
    /// @return recorded True once a link exists.
    function externalSibling(bytes32 launchId, uint256 externalChainId)
        external
        view
        returns (bytes32 mint, bytes32 program, bool recorded);
}