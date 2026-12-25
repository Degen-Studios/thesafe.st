// packages/contracts/src/treasury/BoostVault.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";

import {SafetyConstants} from "../libraries/SafetyConstants.sol";
import {BlockNumberLib} from "../libraries/BlockNumberLib.sol";
import {IBoostVault} from "../interfaces/IBoostVault.sol";
import {ISafeSuperToken} from "../interfaces/ISafeSuperToken.sol";
import {IBondingCurve} from "../interfaces/IBondingCurve.sol";
import {ILiquidityAdapter} from "../interfaces/ILiquidityAdapter.sol";
import {ICTOGovernor} from "../interfaces/ICTOGovernor.sol";
import {ITokenFactory} from "../interfaces/ITokenFactory.sol";

/// @title BoostVault
/// @notice Immutable, keyless Birthday Boost vault strictly separating Holder
///         Boost accounting (Whitepaper B1 to B6, B15) from Creator Quarterly
///         Bonus accounting (B7 to B13). Zero admin withdrawal, zero pause.
///         All forfeitures and expired unclaimed epoch remainders route solely
///         to the per-token Autonomous Treasury (T1).
contract BoostVault is IBoostVault, ReentrancyGuardTransient {
    // ------------------------------------------------------------------
    // Errors
    // ------------------------------------------------------------------

    /// @notice Thrown when a caller lacks authorization for a restricted function.
    error Unauthorized();
    /// @notice Thrown when a required amount or hash is zero.
    error ZeroAmount();
    /// @notice Thrown when committing or revealing outside the permitted window.
    error OutsideClaimWindow();
    /// @notice Thrown when committing after hour 42 of the 48h window.
    error CommitWindowClosed();
    /// @notice Thrown when a holder attempts to commit twice or after forfeiture.
    error AlreadyCommittedOrForfeited();
    /// @notice Thrown when a wallet holds no eligible cohort tokens for the epoch.
    error NoEligibleCohort();
    /// @notice Thrown when revealing without an active valid commit.
    error NoValidCommit();
    /// @notice Thrown when revealing before the 2-block anti-MEV delay elapses.
    error RevealDelayNotMet();
    /// @notice Thrown when a wallet attempts more than 1 claim in the same block.
    error OneClaimPerBlock();
    /// @notice Thrown when the reveal salt does not match the stored commitHash.
    error InvalidReveal();
    /// @notice Thrown when sweeping an epoch whose 48h window has not expired or already swept.
    error EpochNotSweepable();
    /// @notice Thrown when creator posts an update sooner than 7 days after the previous one.
    error UpdateSpacingNotMet();
    /// @notice Thrown when claiming vested creator bonus with zero claimable balance.
    error NothingToClaim();
    /// @notice Thrown when forfeiting a quarter that has not ended, qualified, or already forfeited.
    error QuarterNotForfeitable();
    /// @notice Thrown when an ETH transfer fails.
    error EthTransferFailed();

    // ------------------------------------------------------------------
    // Types
    // ------------------------------------------------------------------

    struct EpochState {
        uint256 budget;
        uint256 remainingBudget;
        uint256 snapshotSupply;
        bool initialized;
        bool swept;
    }

    struct HolderCommit {
        bytes32 commitHash;
        uint256 commitBlock;
        uint256 snapshotCohortAmount;
        bool claimed;
        bool forfeited;
    }

    // ------------------------------------------------------------------
    // Immutable suite wiring
    // ------------------------------------------------------------------

    address public immutable factory;
    address public immutable token;
    address public immutable curve;
    address public immutable lpAdapter;
    address public immutable treasury;
    address public immutable governor;
    uint256 public immutable launchTimestamp;

    // ------------------------------------------------------------------
    // Holder Boost state (B1 to B6)
    // ------------------------------------------------------------------

    uint256 public holderBoostPool;
    mapping(uint256 => EpochState) public epochs;
    mapping(uint256 => mapping(address => HolderCommit)) public commits;
    mapping(address => uint256) public lastClaimBlock;

    // ------------------------------------------------------------------
    // Creator Quarterly Bonus state (B7 to B13)
    // ------------------------------------------------------------------

    uint256 public creatorBonusPool;
    uint256 public lastCreatorUpdateTs;
    bool public veteranPaused;
    bool public hasQualifiedQuarter;
    uint256 public highestQualifiedQuarter;
    uint256 public nextVestingQuarter;

    mapping(uint256 => uint256) public quarterUpdateCount;
    mapping(uint256 => uint256) public quarterBonusAllocated;
    mapping(uint256 => uint256) public quarterBonusClaimed;
    mapping(uint256 => bool) public quarterForfeited;

    // ------------------------------------------------------------------
    // Constructor (zero arguments for cross-chain CREATE2 parity)
    // ------------------------------------------------------------------

    constructor() {
        SafetyConstants.DeployParams memory p = ITokenFactory(msg.sender).getDeployParams();
        factory = p.factory;
        token = p.token;
        curve = p.curve;
        lpAdapter = p.lpAdapter;
        treasury = p.treasury;
        governor = p.governor;
        launchTimestamp = block.timestamp;
    }

    // ------------------------------------------------------------------
    // Funding (strictly separated pools)
    // ------------------------------------------------------------------

    /// @inheritdoc IBoostVault
    function fundHolderBoost() external payable {
        if (msg.value == 0) revert ZeroAmount();
        holderBoostPool += msg.value;
    }

    /// @inheritdoc IBoostVault
    function fundCreatorBonus() external payable {
        if (msg.value == 0) revert ZeroAmount();
        creatorBonusPool += msg.value;

        (uint256 qIdx, uint256 boostBps) = activeCreatorBoostWindow();
        if (boostBps > 0) {
            quarterBonusAllocated[qIdx] += msg.value;
        } else {
            // Unwindowed funding attributes to the active quarter; forfeits to T1 if unqualified.
            uint256 currentQ = (block.timestamp - launchTimestamp) / SafetyConstants.QUARTER_DURATION;
            quarterBonusAllocated[currentQ] += msg.value;
        }
    }

    // ------------------------------------------------------------------
    // Holder Boost commit-reveal (B1 to B6)
    // ------------------------------------------------------------------

    /// @inheritdoc IBoostVault
    function commitHolderBoost(uint256 epochId, bytes32 commitHash) external {
        if (commitHash == bytes32(0)) revert ZeroAmount();

        (uint256 winStart,) = epochWindow(epochId);
        if (block.timestamp < winStart) revert OutsideClaimWindow();
        if (block.timestamp >= winStart + SafetyConstants.BOOST_COMMIT_CUTOFF) {
            revert CommitWindowClosed();
        }

        HolderCommit storage c = commits[epochId][msg.sender];
        if (c.commitHash != bytes32(0) || c.forfeited || c.claimed) {
            revert AlreadyCommittedOrForfeited();
        }

        uint256 cohortAmt = ISafeSuperToken(token).cohortAmountOf(msg.sender, epochId);
        if (cohortAmt == 0) revert NoEligibleCohort();

        _ensureEpochInitialized(epochId);

        c.commitHash = commitHash;
        c.commitBlock = BlockNumberLib.currentBlock();
        c.snapshotCohortAmount = cohortAmt;

        emit HolderBoostCommitted(msg.sender, epochId, commitHash);
    }

    /// @inheritdoc IBoostVault
    function revealHolderBoost(uint256 epochId, bytes32 salt) external nonReentrant {
        (uint256 winStart, uint256 winEnd) = epochWindow(epochId);
        if (block.timestamp < winStart || block.timestamp >= winEnd) {
            revert OutsideClaimWindow();
        }

        HolderCommit storage c = commits[epochId][msg.sender];
        if (c.commitHash == bytes32(0) || c.claimed || c.forfeited) revert NoValidCommit();

        uint256 blk = BlockNumberLib.currentBlock();
        if (blk < c.commitBlock + SafetyConstants.BOOST_MIN_REVEAL_DELAY_BLOCKS) {
            revert RevealDelayNotMet();
        }
        if (lastClaimBlock[msg.sender] == blk) revert OneClaimPerBlock();
        lastClaimBlock[msg.sender] = blk;

        if (keccak256(abi.encode(msg.sender, epochId, salt)) != c.commitHash) {
            revert InvalidReveal();
        }

        uint256 liveAmt = ISafeSuperToken(token).cohortAmountOf(msg.sender, epochId);
        uint256 eligible =
            liveAmt < c.snapshotCohortAmount ? liveAmt : c.snapshotCohortAmount;
        if (eligible == 0) revert NoEligibleCohort();

        EpochState storage ep = epochs[epochId];
        uint256 payout = ep.snapshotSupply > 0
            ? Math.mulDiv(ep.budget, eligible, ep.snapshotSupply)
            : 0;
        if (payout > ep.remainingBudget) payout = ep.remainingBudget;

        c.claimed = true;
        ep.remainingBudget -= payout;

        emit HolderBoostRevealed(msg.sender, epochId, payout);

        if (payout > 0) {
            (bool ok,) = msg.sender.call{value: payout}("");
            if (!ok) revert EthTransferFailed();
        }
    }

    /// @inheritdoc IBoostVault
    function forfeitCohort(address holder, uint256 epochId) external nonReentrant {
        if (msg.sender != token) revert Unauthorized();

        HolderCommit storage c = commits[epochId][holder];
        if (c.forfeited || c.claimed) return;
        c.forfeited = true;

        uint256 forfeitAmt = 0;
        EpochState storage ep = epochs[epochId];
        if (ep.initialized && c.snapshotCohortAmount > 0 && ep.snapshotSupply > 0) {
            forfeitAmt = Math.mulDiv(ep.budget, c.snapshotCohortAmount, ep.snapshotSupply);
            if (forfeitAmt > ep.remainingBudget) forfeitAmt = ep.remainingBudget;
            ep.remainingBudget -= forfeitAmt;
        }

        emit CohortForfeited(holder, epochId, forfeitAmt);

        if (forfeitAmt > 0) {
            (bool ok,) = treasury.call{value: forfeitAmt}("");
            if (!ok) revert EthTransferFailed();
        }
    }

    /// @inheritdoc IBoostVault
    function sweepExpiredEpoch(uint256 epochId) external nonReentrant {
        (, uint256 winEnd) = epochWindow(epochId);
        if (block.timestamp < winEnd) revert EpochNotSweepable();

        EpochState storage ep = epochs[epochId];
        if (ep.swept) revert EpochNotSweepable();
        ep.swept = true;

        uint256 amount = ep.remainingBudget;
        ep.remainingBudget = 0;

        emit EpochSwept(epochId, amount);

        if (amount > 0) {
            (bool ok,) = treasury.call{value: amount}("");
            if (!ok) revert EthTransferFailed();
        }
    }

    // ------------------------------------------------------------------
    // Creator Quarterly Bonus (B7 to B13, B15)
    // ------------------------------------------------------------------

    /// @inheritdoc IBoostVault
    function postUpdate(bytes32 contentHash) external {
        if (msg.sender != ICTOGovernor(governor).currentOwner()) revert Unauthorized();
        if (contentHash == bytes32(0)) revert ZeroAmount();
        if (
            lastCreatorUpdateTs != 0
                && block.timestamp < lastCreatorUpdateTs + SafetyConstants.CREATOR_UPDATE_MIN_SPACING
        ) {
            revert UpdateSpacingNotMet();
        }

        uint256 qIdx = (block.timestamp - launchTimestamp) / SafetyConstants.QUARTER_DURATION;
        lastCreatorUpdateTs = block.timestamp;
        quarterUpdateCount[qIdx] += 1;

        // Track highest qualified quarter and restore Veteran eligibility if previously paused.
        if (quarterUpdateCount[qIdx] >= SafetyConstants.CREATOR_UPDATES_REQUIRED) {
            if (!hasQualifiedQuarter || qIdx >= highestQualifiedQuarter) {
                hasQualifiedQuarter = true;
                highestQualifiedQuarter = qIdx;
                veteranPaused = false;
            }
        }

        emit CreatorUpdatePosted(msg.sender, contentHash);
    }

    /// @inheritdoc IBoostVault
    function activeCreatorBoostWindow()
        public
        view
        returns (uint256 quarterIndex, uint256 boostBps)
    {
        if (block.timestamp < launchTimestamp + SafetyConstants.QUARTER_DURATION) {
            return (0, 0);
        }

        uint256 elapsed = block.timestamp - launchTimestamp;
        uint256 completedCount = elapsed / SafetyConstants.QUARTER_DURATION;
        uint256 qIdx = completedCount - 1;
        uint256 qEnd = launchTimestamp + (qIdx + 1) * SafetyConstants.QUARTER_DURATION;

        if (block.timestamp >= qEnd + SafetyConstants.BOOST_CLAIM_WINDOW) {
            return (qIdx, 0);
        }

        if (!_isQuarterQualified(qIdx)) {
            return (qIdx, 0);
        }

        if (qIdx == 0) return (qIdx, 5);
        if (qIdx == 1) return (qIdx, 10);
        if (qIdx == 2) return (qIdx, 15);
        return veteranPaused ? (qIdx, 0) : (qIdx, 18);
    }

    /// @inheritdoc IBoostVault
    function activeCreatorBoostBps() external view returns (uint256) {
        (, uint256 bps) = activeCreatorBoostWindow();
        return bps;
    }

    /// @inheritdoc IBoostVault
    function claimVestedCreatorBonus() external nonReentrant {
        address payoutAddr = ICTOGovernor(governor).creatorPayoutAddress();
        if (msg.sender != payoutAddr && msg.sender != ICTOGovernor(governor).currentOwner()) {
            revert Unauthorized();
        }

        uint256 currentQ = (block.timestamp - launchTimestamp) / SafetyConstants.QUARTER_DURATION;
        uint256 totalPayout = 0;

        uint256 q = nextVestingQuarter;
        uint256 maxLoop = q + 16;
        while (q < currentQ && q < maxLoop) {
            uint256 allocated = quarterBonusAllocated[q];
            uint256 claimed = quarterBonusClaimed[q];
            if (quarterForfeited[q] || !_isQuarterQualified(q)) {
                if (q == nextVestingQuarter && (quarterForfeited[q] || allocated == claimed)) {
                    nextVestingQuarter = q + 1;
                }
                q++;
                continue;
            }

            uint256 vestStart = launchTimestamp
                + (q + 1) * SafetyConstants.QUARTER_DURATION
                + SafetyConstants.BOOST_CLAIM_WINDOW;
            if (block.timestamp <= vestStart) break;

            uint256 elapsedVest = block.timestamp - vestStart;
            uint256 vestedTotal = elapsedVest >= SafetyConstants.CREATOR_VEST_DURATION
                ? allocated
                : Math.mulDiv(allocated, elapsedVest, SafetyConstants.CREATOR_VEST_DURATION);

            if (vestedTotal > claimed) {
                uint256 delta = vestedTotal - claimed;
                quarterBonusClaimed[q] = vestedTotal;
                if (creatorBonusPool >= delta) {
                    creatorBonusPool -= delta;
                } else {
                    creatorBonusPool = 0;
                }
                totalPayout += delta;
                emit CreatorBonusVested(q, delta);
            }

            if (
                elapsedVest >= SafetyConstants.CREATOR_VEST_DURATION
                    && quarterBonusClaimed[q] >= allocated
                    && q == nextVestingQuarter
            ) {
                nextVestingQuarter = q + 1;
            }
            q++;
        }

        if (totalPayout == 0) revert NothingToClaim();

        (bool ok,) = payoutAddr.call{value: totalPayout}("");
        if (!ok) revert EthTransferFailed();
    }

    /// @inheritdoc IBoostVault
    function forfeitUnqualifiedQuarter(uint256 quarterIndex) external nonReentrant {
        uint256 qEnd = launchTimestamp + (quarterIndex + 1) * SafetyConstants.QUARTER_DURATION;
        if (block.timestamp < qEnd) revert QuarterNotForfeitable();
        if (quarterForfeited[quarterIndex] || _isQuarterQualified(quarterIndex)) {
            revert QuarterNotForfeitable();
        }

        quarterForfeited[quarterIndex] = true;
        if (!hasQualifiedQuarter || quarterIndex >= highestQualifiedQuarter) {
            veteranPaused = true;
        }

        uint256 allocated = quarterBonusAllocated[quarterIndex];
        uint256 claimed = quarterBonusClaimed[quarterIndex];
        uint256 forfeitAmt = allocated > claimed ? allocated - claimed : 0;
        quarterBonusClaimed[quarterIndex] = allocated;

        if (forfeitAmt > 0) {
            if (creatorBonusPool >= forfeitAmt) {
                creatorBonusPool -= forfeitAmt;
            } else {
                creatorBonusPool = 0;
            }
            (bool ok,) = treasury.call{value: forfeitAmt}("");
            if (!ok) revert EthTransferFailed();
        }
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @inheritdoc IBoostVault
    function epochWindow(uint256 epochId)
        public
        view
        returns (uint256 windowStart, uint256 windowEnd)
    {
        windowStart = launchTimestamp
            + (epochId + 1) * SafetyConstants.BOOST_COHORT_DURATION
            + SafetyConstants.BOOST_ANNIVERSARY;
        windowEnd = windowStart + SafetyConstants.BOOST_CLAIM_WINDOW;
    }

    // ------------------------------------------------------------------
    // Internal helpers
    // ------------------------------------------------------------------

    function _ensureEpochInitialized(uint256 epochId) private {
        EpochState storage ep = epochs[epochId];
        if (ep.initialized) return;
        ep.initialized = true;
        ep.budget = holderBoostPool;
        ep.remainingBudget = holderBoostPool;
        holderBoostPool = 0;
        ep.snapshotSupply = ISafeSuperToken(token).totalSupply();
    }

    function _isQuarterQualified(uint256 quarterIndex) private view returns (bool) {
        if (quarterForfeited[quarterIndex]) return false;
        if (quarterUpdateCount[quarterIndex] < SafetyConstants.CREATOR_UPDATES_REQUIRED) {
            return false;
        }
        if (!IBondingCurve(curve).graduated()) return false;
        (,,,, uint128 liq,) = ILiquidityAdapter(lpAdapter).position();
        return liq > 0;
    }
}
