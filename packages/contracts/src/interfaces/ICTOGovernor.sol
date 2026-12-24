// packages/contracts/src/interfaces/ICTOGovernor.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title ICTOGovernor
/// @notice Interface for the CTOGovernor (Whitepaper section 7.4, G1 to G6).
///         The owner's SOLE powers are queuing creatorPayoutAddress updates
///         behind a 48h timelock and calling BoostVault.postUpdate. Zero
///         authority over T1, FDC, LP adapters, fees, or token supply.
interface ICTOGovernor {
    // ------------------------------------------------------------------
    // Events
    // ------------------------------------------------------------------

    /// @notice Emitted when a successor proposal opens.
    /// @param proposalId The proposal identifier.
    /// @param candidate The proposed successor.
    /// @param snapshotTs The TWAB snapshot timestamp.
    event ProposalCreated(
        uint256 proposalId,
        address candidate,
        uint256 snapshotTs
    );

    /// @notice Emitted on every vote.
    /// @param proposalId The proposal identifier.
    /// @param voter The voting wallet.
    /// @param support True for yes, false for no.
    /// @param weight The voter's TWAB snapshot weight.
    event VoteCast(uint256 indexed proposalId, address indexed voter, bool support, uint256 weight)
        ;

    /// @notice Emitted when a proposal executes and ownership hands off.
    /// @param proposalId The proposal identifier.
    /// @param newOwner The new CTO owner.
    event ProposalExecuted(uint256 indexed proposalId, address newOwner);

    /// @notice Emitted when a payout address update is queued.
    /// @param newAddress The queued payout address.
    /// @param executeAfter Timestamp when the update may execute.
    event PayoutUpdateQueued(address newAddress, uint256 executeAfter);

    /// @notice Emitted when a queued payout address update executes.
    /// @param newAddress The executed payout address.
    event PayoutUpdateExecuted(address newAddress);

    // ------------------------------------------------------------------
    // Ownership and timelocked payout updates
    // ------------------------------------------------------------------

    /// @notice Returns the current CTO owner (initialized to the launch
    ///         deployer; movable only through executed successor proposals).
    function currentOwner() external view returns (address);

    /// @notice Returns the current creator ETH payout address.
    function creatorPayoutAddress() external view returns (address);

    /// @notice Queues a creatorPayoutAddress update behind the 48h timelock.
    ///         Callable ONLY by currentOwner.
    /// @param newAddress The new creator payout address.
    function queuePayoutAddress(address newAddress) external;

    /// @notice Executes a queued payout address update after the timelock.
    /// @param newAddress The address previously queued.
    function executePayoutAddress(address newAddress) external;

    /// @notice Returns the queued payout address (zero when none pending).
    function pendingPayoutAddress() external view returns (address);

    /// @notice Returns the timestamp when the pending update may execute.
    function pendingPayoutExecuteAfter() external view returns (uint256);

    // ------------------------------------------------------------------
    // Successor handoff voting
    // ------------------------------------------------------------------

    /// @notice Proposes a successor. Callable by any holder meeting the 14-day
    ///         minimum holding age and the 0.5% TWAB proposal threshold.
    /// @param candidate The proposed successor address.
    /// @return proposalId The created proposal identifier.
    function proposeSuccessor(address candidate) external returns (uint256 proposalId);

    /// @notice Casts a vote weighted by TWAB over the 14-day pre-snapshot
    ///         window (blocks flash loans and last-minute buy-ins).
    /// @param proposalId The proposal identifier.
    /// @param support True for yes, false for no.
    function castVote(uint256 proposalId, bool support) external;

    /// @notice Executes a finished proposal requiring 10% circulating quorum
    ///         and majority approval, then transfers ownership and cancels any
    ///         pending unexecuted payout timelock from the outgoing owner.
    /// @param proposalId The proposal identifier.
    function executeProposal(uint256 proposalId) external;

    /// @notice Returns proposal state: candidate, snapshot, votes, and status.
    /// @param proposalId The proposal identifier.
    /// @return candidate The proposed successor.
    /// @return snapshotTs The TWAB snapshot timestamp.
    /// @return forVotes Votes in favor (TWAB-weighted).
    /// @return againstVotes Votes against (TWAB-weighted).
    /// @return executed True once executed.
    function proposal(uint256 proposalId)
        external
        view
        returns (address candidate, uint256 snapshotTs, uint256 forVotes, uint256 againstVotes, bool executed);
}