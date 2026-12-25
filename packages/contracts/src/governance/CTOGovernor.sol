// packages/contracts/src/governance/CTOGovernor.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {SafetyConstants} from "../libraries/SafetyConstants.sol";
import {ICTOGovernor} from "../interfaces/ICTOGovernor.sol";
import {ISafeSuperToken} from "../interfaces/ISafeSuperToken.sol";
import {ITokenFactory} from "../interfaces/ITokenFactory.sol";

/// @title CTOGovernor
/// @notice Minimal Community Takeover (CTO) governance contract for TheSafe.st v1
///         (Whitepaper section 7.4, G1 to G6). The current owner's SOLE powers
///         are queuing creatorPayoutAddress updates behind a 48h timelock and
///         calling BoostVault.postUpdate. Zero authority over T1, FDC, LP
///         adapters, fees, or token supply. Successor handoffs use 14-day
///         minimum holding age and pre-snapshot TWAB voting weights (10%
///         circulating quorum, >50% approval, 7-day vote, 0.5% threshold).
contract CTOGovernor is ICTOGovernor {
    // ------------------------------------------------------------------
    // Errors
    // ------------------------------------------------------------------

    /// @notice Thrown when a non-owner attempts an owner-only action.
    error OnlyOwner();
    /// @notice Thrown when a zero or unchanged address is passed.
    error InvalidAddress();
    /// @notice Thrown when executing a payout update that is not pending or still timelocked.
    error TimelockNotReady();
    /// @notice Thrown when a proposer or voter fails the 14-day minimum holding age gate.
    error MinHoldingAgeNotMet();
    /// @notice Thrown when a proposer's TWAB falls below the 0.5% proposal threshold.
    error BelowProposalThreshold();
    /// @notice Thrown when querying or acting on a non-existent proposal.
    error ProposalNotFound();
    /// @notice Thrown when voting outside the active 7-day vote window.
    error VotingClosed();
    /// @notice Thrown when executing a proposal before its 7-day vote ends.
    error VotingStillActive();
    /// @notice Thrown when an account attempts to vote twice on the same proposal.
    error AlreadyVoted();
    /// @notice Thrown when a voter has zero TWAB weight over the snapshot window.
    error ZeroVotingWeight();
    /// @notice Thrown when executing an already-executed proposal.
    error AlreadyExecuted();
    /// @notice Thrown when a proposal fails the 10% circulating quorum requirement.
    error QuorumNotMet();
    /// @notice Thrown when a proposal fails the >50% approval requirement.
    error ProposalDefeated();
    /// @notice Thrown when executing a passed proposal after its 7-day execution window expired.
    error ProposalExpired();
    /// @notice Thrown when executing an older proposal superseded by a later CTO handoff.
    error ProposalSuperseded();

    // ------------------------------------------------------------------
    // Types
    // ------------------------------------------------------------------

    struct ProposalData {
        address candidate;
        uint256 snapshotTs;
        uint256 circulatingSnapshot;
        uint256 forVotes;
        uint256 againstVotes;
        bool executed;
    }

    // ------------------------------------------------------------------
    // Immutable suite wiring
    // ------------------------------------------------------------------

    address public immutable factory;
    address public immutable token;
    address public immutable curve;
    address public immutable poolManager;

    // ------------------------------------------------------------------
    // Ownership and payout timelock state
    // ------------------------------------------------------------------

    address public currentOwner;
    address public creatorPayoutAddress;
    address public pendingPayoutAddress;
    uint256 public pendingPayoutExecuteAfter;
    uint256 public lastTakeoverTimestamp;

    // ------------------------------------------------------------------
    // Proposal state
    // ------------------------------------------------------------------

    uint256 public proposalCount;
    mapping(uint256 => ProposalData) private _proposals;
    mapping(uint256 => mapping(address => bool)) public hasVoted;

    // ------------------------------------------------------------------
    // Constructor (zero arguments for cross-chain CREATE2 parity)
    // ------------------------------------------------------------------

    constructor() {
        SafetyConstants.DeployParams memory p = ITokenFactory(msg.sender).getDeployParams();
        factory = p.factory;
        token = p.token;
        curve = p.curve;
        poolManager = p.poolManager;

        currentOwner = p.deployer;
        creatorPayoutAddress = p.creatorPayoutAddress;
    }

    // ------------------------------------------------------------------
    // Timelocked creator payout address updates
    // ------------------------------------------------------------------

    /// @inheritdoc ICTOGovernor
    function queuePayoutAddress(address newAddress) external {
        if (msg.sender != currentOwner) revert OnlyOwner();
        if (newAddress == address(0)) revert InvalidAddress();

        uint256 executeAfter = block.timestamp + SafetyConstants.PAYOUT_TIMELOCK;
        pendingPayoutAddress = newAddress;
        pendingPayoutExecuteAfter = executeAfter;

        emit PayoutUpdateQueued(newAddress, executeAfter);
    }

    /// @inheritdoc ICTOGovernor
    function executePayoutAddress(address newAddress) external {
        if (newAddress == address(0) || newAddress != pendingPayoutAddress) {
            revert InvalidAddress();
        }
        if (block.timestamp < pendingPayoutExecuteAfter) revert TimelockNotReady();

        creatorPayoutAddress = newAddress;
        pendingPayoutAddress = address(0);
        pendingPayoutExecuteAfter = 0;

        emit PayoutUpdateExecuted(newAddress);
    }

    // ------------------------------------------------------------------
    // Successor handoff governance
    // ------------------------------------------------------------------

    /// @inheritdoc ICTOGovernor
    function proposeSuccessor(address candidate) external returns (uint256 proposalId) {
        if (candidate == address(0) || candidate == currentOwner) revert InvalidAddress();

        uint256 snapshotTs = block.timestamp;
        if (
            snapshotTs
                < ISafeSuperToken(token).launchTimestamp() + SafetyConstants.CTO_MIN_HOLDING_AGE
        ) {
            revert MinHoldingAgeNotMet();
        }
        if (!ISafeSuperToken(token).minAgeMet(msg.sender, snapshotTs)) {
            revert MinHoldingAgeNotMet();
        }

        uint256 startTs = snapshotTs - SafetyConstants.CTO_MIN_HOLDING_AGE;
        uint256 weight = ISafeSuperToken(token).twabAt(msg.sender, startTs, snapshotTs);
        uint256 circulating = _circulatingSupply();
        if (
            circulating == 0
                || weight * SafetyConstants.BPS_DENOMINATOR
                    < circulating * SafetyConstants.CTO_PROPOSAL_THRESHOLD_BPS
        ) {
            revert BelowProposalThreshold();
        }

        proposalId = ++proposalCount;
        _proposals[proposalId] = ProposalData({
            candidate: candidate,
            snapshotTs: snapshotTs,
            circulatingSnapshot: circulating,
            forVotes: 0,
            againstVotes: 0,
            executed: false
        });

        emit ProposalCreated(proposalId, candidate, snapshotTs);
    }

    /// @inheritdoc ICTOGovernor
    function castVote(uint256 proposalId, bool support) external {
        ProposalData storage p = _proposals[proposalId];
        if (p.snapshotTs == 0) revert ProposalNotFound();
        if (p.executed || block.timestamp >= p.snapshotTs + SafetyConstants.CTO_VOTE_DURATION) {
            revert VotingClosed();
        }
        if (hasVoted[proposalId][msg.sender]) revert AlreadyVoted();
        if (!ISafeSuperToken(token).minAgeMet(msg.sender, p.snapshotTs)) {
            revert MinHoldingAgeNotMet();
        }

        uint256 startTs = p.snapshotTs - SafetyConstants.CTO_MIN_HOLDING_AGE;
        uint256 weight = ISafeSuperToken(token).twabAt(msg.sender, startTs, p.snapshotTs);
        if (weight == 0) revert ZeroVotingWeight();

        hasVoted[proposalId][msg.sender] = true;
        if (support) {
            p.forVotes += weight;
        } else {
            p.againstVotes += weight;
        }

        emit VoteCast(proposalId, msg.sender, support, weight);
    }

    /// @inheritdoc ICTOGovernor
    function executeProposal(uint256 proposalId) external {
        ProposalData storage p = _proposals[proposalId];
        if (p.snapshotTs == 0) revert ProposalNotFound();
        if (p.executed) revert AlreadyExecuted();
        if (block.timestamp < p.snapshotTs + SafetyConstants.CTO_VOTE_DURATION) {
            revert VotingStillActive();
        }
        if (
            block.timestamp
                > p.snapshotTs + SafetyConstants.CTO_VOTE_DURATION
                    + SafetyConstants.CTO_EXECUTION_WINDOW
        ) {
            revert ProposalExpired();
        }
        if (lastTakeoverTimestamp != 0 && p.snapshotTs <= lastTakeoverTimestamp) {
            revert ProposalSuperseded();
        }

        uint256 totalVotes = p.forVotes + p.againstVotes;
        if (
            totalVotes * SafetyConstants.BPS_DENOMINATOR
                < p.circulatingSnapshot * SafetyConstants.CTO_QUORUM_BPS
        ) {
            revert QuorumNotMet();
        }
        if (p.forVotes <= p.againstVotes) revert ProposalDefeated();

        p.executed = true;
        currentOwner = p.candidate;
        lastTakeoverTimestamp = block.timestamp;

        // Cancel any pending unexecuted payout timelock from the outgoing owner.
        pendingPayoutAddress = address(0);
        pendingPayoutExecuteAfter = 0;

        emit ProposalExecuted(proposalId, p.candidate);
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @inheritdoc ICTOGovernor
    function proposal(uint256 proposalId)
        external
        view
        returns (
            address candidate,
            uint256 snapshotTs,
            uint256 forVotes,
            uint256 againstVotes,
            bool executed
        )
    {
        ProposalData storage p = _proposals[proposalId];
        return (p.candidate, p.snapshotTs, p.forVotes, p.againstVotes, p.executed);
    }

    /// @notice Returns the current circulating token supply (excluding curve, DEX pools, and dead).
    function circulatingSupply() external view returns (uint256) {
        return _circulatingSupply();
    }

    // ------------------------------------------------------------------
    // Internal helpers
    // ------------------------------------------------------------------

    function _circulatingSupply() private view returns (uint256) {
        ISafeSuperToken tok = ISafeSuperToken(token);
        uint256 total = tok.totalSupply();
        uint256 nonCirculating = tok.balanceOf(curve)
            + tok.balanceOf(SafetyConstants.DEAD_ADDRESS);
        if (poolManager != address(0)) {
            nonCirculating += tok.balanceOf(poolManager);
        }
        address pair = tok.v2Pair();
        if (pair != address(0)) {
            nonCirculating += tok.balanceOf(pair);
        }
        return total > nonCirculating ? total - nonCirculating : 0;
    }
}
