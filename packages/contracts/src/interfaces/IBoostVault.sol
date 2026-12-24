// packages/contracts/src/interfaces/IBoostVault.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title IBoostVault
/// @notice Interface for the immutable, keyless BoostVault separating Holder
///         Boost accounting (B1 to B6, B15) from Creator Quarterly Bonus
///         accounting (B7 to B13), per Whitepaper section 7.
interface IBoostVault {
    // ------------------------------------------------------------------
    // Events
    // ------------------------------------------------------------------

    /// @notice Emitted when a holder commit is recorded.
    /// @param holder The committing wallet.
    /// @param epochId The Boost epoch.
    /// @param commitHash keccak256(abi.encode(holder, epochId, salt)).
    event HolderBoostCommitted(address indexed holder, uint256 indexed epochId, bytes32 commitHash)
        ;

    /// @notice Emitted when a holder reveal pays out.
    /// @param holder The claiming wallet.
    /// @param epochId The Boost epoch.
    /// @param amount ETH paid to the holder.
    event HolderBoostRevealed(address indexed holder, uint256 indexed epochId, uint256 amount)
        ;

    /// @notice Emitted when a cohort is forfeited to T1 (sold during its open
    ///         48h claim window).
    /// @param holder The forfeiting wallet.
    /// @param epochId The forfeited epoch.
    /// @param amount ETH routed to T1.
    event CohortForfeited(address indexed holder, uint256 indexed epochId, uint256 amount)
        ;

    /// @notice Emitted when an expired epoch is swept to T1.
    /// @param epochId The swept epoch.
    /// @param amount ETH swept.
    event EpochSwept(uint256 indexed epochId, uint256 amount);

    /// @notice Emitted on a qualified creator on-chain update.
    /// @param creator The creator wallet.
    /// @param contentHash The posted update hash.
    event CreatorUpdatePosted(address indexed creator, bytes32 contentHash);

    /// @notice Emitted when a qualified quarterly bonus vests to the creator.
    /// @param quarterIndex The vested quarter.
    /// @param amount ETH sent to the creator payout address.
    event CreatorBonusVested(uint256 indexed quarterIndex, uint256 amount);

    // ------------------------------------------------------------------
    // Funding
    // ------------------------------------------------------------------

    /// @notice Funds the holder-boost ETH pool. Permissionless.
    function fundHolderBoost() external payable;

    /// @notice Funds the creator quarterly bonus ETH pool. Permissionless.
    function fundCreatorBonus() external payable;

    // ------------------------------------------------------------------
    // Holder Boost (commit-reveal)
    // ------------------------------------------------------------------

    /// @notice Commits a claim for an epoch during hours 0..42 of its 48h window.
    /// @param epochId The Boost epoch.
    /// @param commitHash keccak256(abi.encode(msg.sender, epochId, salt)).
    function commitHolderBoost(uint256 epochId, bytes32 commitHash) external;

    /// @notice Reveals a commit and claims the payout during hour 48, requiring
    ///         at least 2 blocks after the commit block and at most 1 claim per
    ///         block per wallet.
    /// @param epochId The Boost epoch.
    /// @param salt The commit salt.
    function revealHolderBoost(uint256 epochId, bytes32 salt) external;

    /// @notice Forfeits a holder cohort to T1 when the token detects a sell
    ///         from that cohort during its open claim window. Callable ONLY by
    ///         the SafeSuperToken in implementations.
    /// @param holder The forfeiting wallet.
    /// @param epochId The forfeited epoch.
    function forfeitCohort(address holder, uint256 epochId) external;

    /// @notice Sweeps unrevealed commits and forfeited reserves of an expired
    ///         epoch to T1. Permissionless after hour 48.
    /// @param epochId The expired epoch.
    function sweepExpiredEpoch(uint256 epochId) external;

    // ------------------------------------------------------------------
    // Creator quarterly bonus
    // ------------------------------------------------------------------

    /// @notice Returns the active creator boost in bps (5, 10, 15, or 18 during
    ///         an active 48h window when qualified, else 0).
    function activeCreatorBoostBps() external view returns (uint256);

    /// @notice Returns the current creator quarter index and its active boost
    ///         in bps (0 bps when no 48h boost window is open).
    /// @return quarterIndex The current creator quarter index.
    /// @return boostBps The active creator boost in bps.
    function activeCreatorBoostWindow() external view returns (uint256 quarterIndex, uint256 boostBps);

    /// @notice Posts a timestamped creator update; requires at least 7 days
    ///         since the prior update. Callable ONLY by the current CTO owner
    ///         (CTOGovernor) in implementations.
    /// @param contentHash The on-chain update content hash.
    function postUpdate(bytes32 contentHash) external;

    /// @notice Claims vested creator bonus ETH for finished quarters.
    function claimVestedCreatorBonus() external;

    /// @notice Forfeits a missed quarter's pending bonus to T1 and pauses
    ///         Veteran status until a later quarter re-qualifies. Permissionless
    ///         after the quarter window ends.
    /// @param quarterIndex The missed quarter.
    function forfeitUnqualifiedQuarter(uint256 quarterIndex) external;

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @notice Returns the holder-boost ETH pool balance.
    function holderBoostPool() external view returns (uint256);

    /// @notice Returns the open claim window for an epoch (start, end).
    /// @param epochId The Boost epoch.
    /// @return windowStart Window start timestamp.
    /// @return windowEnd Window end timestamp.
    function epochWindow(uint256 epochId) external view returns (uint256 windowStart, uint256 windowEnd);
}