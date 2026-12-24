// packages/contracts/src/core/SiblingRegistry.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {EIP712} from "@openzeppelin/contracts/utils/cryptography/EIP712.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";

import {SafetyConstants} from "../libraries/SafetyConstants.sol";
import {ISiblingRegistry} from "../interfaces/ISiblingRegistry.sol";

/// @title SiblingRegistry
/// @notice Append-only, factory-only, zero-admin launch registry for TheSafe.st v1
///         (Whitepaper sections 8.2 and 8.7). Deployed by TokenFactory in its
///         constructor so `factory` is permanently immutable with zero admin
///         Surface. Records immutable launch suites for dashboard discovery,
///         hook authentication, and replay-protected EIP-712 cross-chain
///         (Solana) sibling links. Entries can never be overwritten or deleted.
contract SiblingRegistry is EIP712, ISiblingRegistry {
    // ------------------------------------------------------------------
    // Errors
    // ------------------------------------------------------------------

    /// @notice Thrown when a non-factory address calls registerLaunch.
    error OnlyFactory();
    /// @notice Thrown when attempting to register an already-registered launchId or token.
    error AlreadyRegistered();
    /// @notice Thrown when a required address or identifier is zero.
    error InvalidRecord();
    /// @notice Thrown when a launchId has not been registered.
    error LaunchNotFound();
    /// @notice Thrown when an external sibling link is already recorded for (launchId, chainId).
    error ExternalSiblingAlreadyRecorded();
    /// @notice Thrown when an EIP-712 signature deadline has passed.
    error SignatureExpired();
    /// @notice Thrown when the EIP-712 nonce does not match the expected deployer nonce.
    error InvalidNonce();
    /// @notice Thrown when the recovered EIP-712 signer is not the launch's original deployer.
    error InvalidDeployerSignature();

    // ------------------------------------------------------------------
    // Constants
    // ------------------------------------------------------------------

    /// @notice EIP-712 typehash for recording a cross-chain external sibling link.
    bytes32 public constant EXTERNAL_SIBLING_TYPEHASH = keccak256(
        "RecordExternalSibling(bytes32 launchId,uint256 externalChainId,bytes32 externalMint,bytes32 externalProgram,uint256 nonce,uint256 deadline)"
    );

    // ------------------------------------------------------------------
    // Types
    // ------------------------------------------------------------------

    struct ExternalSiblingSlot {
        bytes32 mint;
        bytes32 program;
        bool recorded;
    }

    // ------------------------------------------------------------------
    // Immutable state
    // ------------------------------------------------------------------

    /// @notice The sole TokenFactory permitted to register launches.
    address public immutable factory;

    // ------------------------------------------------------------------
    // Append-only storage
    // ------------------------------------------------------------------

    mapping(bytes32 => SafetyConstants.LaunchRecord) private _launches;
    mapping(address => bytes32) private _tokenToLaunchId;
    mapping(bytes32 => mapping(uint256 => ExternalSiblingSlot)) private _externalSiblings;
    mapping(address => uint256) public externalSiblingNonces;

    bytes32[] private _launchIds;

    // ------------------------------------------------------------------
    // Constructor (zero arguments; caller is TokenFactory)
    // ------------------------------------------------------------------

    constructor() EIP712("TheSafestSiblingRegistry", "1") {
        factory = msg.sender;
    }

    // ------------------------------------------------------------------
    // Registration (factory-only, append-only)
    // ------------------------------------------------------------------

    /// @inheritdoc ISiblingRegistry
    function registerLaunch(bytes32 launchId, SafetyConstants.LaunchRecord calldata rec) external {
        if (msg.sender != factory) revert OnlyFactory();
        if (launchId == bytes32(0) || rec.token == address(0) || rec.curve == address(0)) {
            revert InvalidRecord();
        }
        if (rec.deployer == address(0)) revert InvalidRecord();
        if (_launches[launchId].token != address(0)) revert AlreadyRegistered();
        if (_tokenToLaunchId[rec.token] != bytes32(0)) revert AlreadyRegistered();

        _launches[launchId] = rec;
        _tokenToLaunchId[rec.token] = launchId;
        _launchIds.push(launchId);

        emit LaunchRegistered(launchId, rec.token);
    }

    /// @inheritdoc ISiblingRegistry
    function recordExternalSibling(
        bytes32 launchId,
        uint256 externalChainId,
        bytes32 externalMint,
        bytes32 externalProgram,
        uint256 nonce,
        uint256 deadline,
        bytes calldata deployerSig
    ) external {
        SafetyConstants.LaunchRecord storage rec = _launches[launchId];
        if (rec.token == address(0)) revert LaunchNotFound();
        if (externalChainId == 0 || externalMint == bytes32(0) || externalProgram == bytes32(0)) {
            revert InvalidRecord();
        }
        if (block.timestamp > deadline) revert SignatureExpired();

        ExternalSiblingSlot storage slot = _externalSiblings[launchId][externalChainId];
        if (slot.recorded) revert ExternalSiblingAlreadyRecorded();

        address deployer = rec.deployer;
        uint256 expectedNonce = externalSiblingNonces[deployer];
        if (nonce != expectedNonce) revert InvalidNonce();

        bytes32 structHash = keccak256(
            abi.encode(
                EXTERNAL_SIBLING_TYPEHASH,
                launchId,
                externalChainId,
                externalMint,
                externalProgram,
                nonce,
                deadline
            )
        );
        bytes32 digest = _hashTypedDataV4(structHash);
        address recovered = ECDSA.recover(digest, deployerSig);
        if (recovered != deployer) revert InvalidDeployerSignature();

        externalSiblingNonces[deployer] = expectedNonce + 1;
        slot.mint = externalMint;
        slot.program = externalProgram;
        slot.recorded = true;

        emit ExternalSiblingRecorded(launchId, externalChainId, externalMint);
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @inheritdoc ISiblingRegistry
    function getLaunch(bytes32 launchId)
        external
        view
        returns (SafetyConstants.LaunchRecord memory)
    {
        return _launches[launchId];
    }

    /// @inheritdoc ISiblingRegistry
    function getLaunchByToken(address token)
        external
        view
        returns (SafetyConstants.LaunchRecord memory)
    {
        bytes32 launchId = _tokenToLaunchId[token];
        return _launches[launchId];
    }

    /// @inheritdoc ISiblingRegistry
    function isCurveForToken(address curve, address token) external view returns (bool) {
        if (curve == address(0) || token == address(0)) return false;
        bytes32 launchId = _tokenToLaunchId[token];
        if (launchId == bytes32(0)) return false;
        return _launches[launchId].curve == curve;
    }

    /// @inheritdoc ISiblingRegistry
    function isRegistered(bytes32 launchId) external view returns (bool) {
        return _launches[launchId].token != address(0);
    }

    /// @inheritdoc ISiblingRegistry
    function launchCount() external view returns (uint256) {
        return _launchIds.length;
    }

    /// @notice Returns the launchId at an append-only index for pagination/discovery.
    function launchIdAt(uint256 index) external view returns (bytes32) {
        return _launchIds[index];
    }

    /// @inheritdoc ISiblingRegistry
    function externalSibling(bytes32 launchId, uint256 externalChainId)
        external
        view
        returns (bytes32 mint, bytes32 program, bool recorded)
    {
        ExternalSiblingSlot storage slot = _externalSiblings[launchId][externalChainId];
        return (slot.mint, slot.program, slot.recorded);
    }

    /// @notice Exposes the EIP-712 domain separator for off-chain signature verification.
    function domainSeparator() external view returns (bytes32) {
        return _domainSeparatorV4();
    }
}
