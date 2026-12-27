// packages/contracts/src/core/BurnToClaimMigration.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";

import {SafetyConstants} from "../libraries/SafetyConstants.sol";

/// @title IV1MigrationToken
/// @notice Minimal view surface of the legacy v1 token read during migration:
///         the time-weighted average balance of a holder over an explicit
///         window. The v1 token reverts BeforeFirstAcquire for wallets whose
///         first acquisition falls inside the window, which the vault maps to
///         a zero eligible balance.
interface IV1MigrationToken {
    /// @notice Returns the TWAB of an account over an explicit window.
    /// @param account The wallet to query.
    /// @param startTs Window start (inclusive).
    /// @param endTs Window end (exclusive).
    /// @return The time-weighted average balance over the window.
    function twabAt(address account, uint256 startTs, uint256 endTs) external view returns (uint256);
}

/// @title BurnToClaimMigration
/// @notice Keyless, immutable, zero-admin, zero-pause, zero-withdraw,
///         zero-sweep, zero-deadline, zero-snapshot 1:1 burn-to-claim vault
///         for TheSafe.st v1-to-v1.1 migration (Step 1).
///
///         Holders call `migrate` (or `migrateTo`) with the amount of v1
///         tokens they hold. Their eligible balance is the v1 TWAB over the
///         single second immediately before `cutoffTimestamp`; for every
///         amount migrated, the vault pulls the v1 tokens from the holder,
///         transfers them to the immutable dead address, verifies the exact
///         on-chain burn delta, and releases the identical amount of v1.1
///         tokens from its immutable pre-funded reserve.
///
///         Rug-resistant by verifiable on-chain design:
///         - The vault holds no admin keys, pause switch, withdraw, sweep,
///           deadline, or snapshot function; the only state-changing surface
///           is `migrate` and `migrateTo`.
///         - Eligibility is derived from immutable v1 TWAB state, never from
///           a mutable ledger the vault controls.
///         - Every migration must burn exactly `amount` v1 tokens to the
///           canonical dead address in the same call, verified by an exact
///           before/after balance delta, before v1.1 tokens leave the vault.
///         - The v1.1 payout reserve is fixed at construction (minted by the
///           migration suite's SafeSuperToken constructor) and can never be
///           refilled, enlarged, or redirected.
contract BurnToClaimMigration is ReentrancyGuardTransient {
    // ------------------------------------------------------------------
    // Errors
    // ------------------------------------------------------------------

    /// @notice Thrown when a required address parameter is zero.
    error ZeroAddress();
    /// @notice Thrown when a migration amount is zero.
    error ZeroAmount();
    /// @notice Thrown when the cutoff timestamp is not a usable window boundary.
    error InvalidCutoff();
    /// @notice Thrown when the amount exceeds the holder's remaining eligible balance.
    error ExceedsEligibleBalance();
    /// @notice Thrown when the vault reserve cannot cover the payout.
    error InsufficientVaultBalance();
    /// @notice Thrown when the v1 token transferFrom to the dead address fails.
    error BurnTransferFailed();
    /// @notice Thrown when the observed burn delta is not exactly the claimed amount.
    error ExactBurnMismatch();
    /// @notice Thrown when the v1.1 payout transfer fails.
    error ClaimTransferFailed();

    // ------------------------------------------------------------------
    // Events
    // ------------------------------------------------------------------

    /// @notice Emitted for each completed 1:1 burn-to-claim migration.
    event Migrated(address indexed holder, address indexed recipient, uint256 amount);

    // ------------------------------------------------------------------
    // Constants & immutables
    // ------------------------------------------------------------------

    /// @notice Canonical dead address; the only destination for burned v1 tokens.
    address public constant BURN_ADDRESS = SafetyConstants.DEAD_ADDRESS;

    /// @notice The legacy v1 token whose holders migrate.
    address public immutable v1Token;
    /// @notice The v1.1 SafeSuperToken paid out 1:1 on each burn.
    address public immutable v11Token;
    /// @notice Exclusive cutoff: eligibility uses the TWAB window
    ///         [cutoffTimestamp - 1, cutoffTimestamp). Wallets whose first v1
    ///         acquisition is at or after this timestamp are ineligible.
    uint256 public immutable cutoffTimestamp;
    /// @notice The vault's immutable initial v1.1 payout reserve.
    uint256 public immutable initialAllocation;

    // ------------------------------------------------------------------
    // Mutable state (migration accounting only; never admin-controlled)
    // ------------------------------------------------------------------

    /// @notice Total v1.1 tokens already claimed per holder.
    mapping(address => uint256) public claimed;
    /// @notice Total v1.1 tokens claimed across all holders.
    uint256 public totalMigrated;

    // ------------------------------------------------------------------
    // Constructor
    // ------------------------------------------------------------------

    /// @param v1Token_ The legacy v1 token address.
    /// @param v11Token_ The v1.1 SafeSuperToken address.
    /// @param cutoffTimestamp_ Exclusive eligibility cutoff timestamp (> 1).
    /// @param initialAllocation_ The immutable initial v1.1 payout reserve (> 0).
    constructor(
        address v1Token_,
        address v11Token_,
        uint256 cutoffTimestamp_,
        uint256 initialAllocation_
    ) {
        if (v1Token_ == address(0)) revert ZeroAddress();
        if (v11Token_ == address(0)) revert ZeroAddress();
        if (cutoffTimestamp_ <= 1) revert InvalidCutoff();
        if (initialAllocation_ == 0) revert ZeroAmount();

        v1Token = v1Token_;
        v11Token = v11Token_;
        cutoffTimestamp = cutoffTimestamp_;
        initialAllocation = initialAllocation_;
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @notice Returns the holder's eligible migration balance: the v1 TWAB
    ///         over the single second immediately before the cutoff. Returns
    ///         0 when the v1 token reverts (e.g. BeforeFirstAcquire for any
    ///         wallet that first acquired v1 at or after the cutoff).
    /// @param holder The v1 holder to query.
    /// @return The eligible balance for migration.
    function eligibleBalanceOf(address holder) public view returns (uint256) {
        try IV1MigrationToken(v1Token).twabAt(holder, cutoffTimestamp - 1, cutoffTimestamp) returns (
            uint256 bal
        ) {
            return bal;
        } catch {
            return 0;
        }
    }

    /// @notice Returns how much of a holder's eligible balance is still
    ///         claimable, capped by the vault's current v1.1 reserve.
    /// @param holder The v1 holder to query.
    /// @return The remaining claimable v1.1 token amount.
    function remainingClaimableOf(address holder) public view returns (uint256) {
        uint256 eligible = eligibleBalanceOf(holder);
        uint256 alreadyClaimed = claimed[holder];
        if (alreadyClaimed >= eligible) return 0;
        uint256 unclaimed = eligible - alreadyClaimed;
        uint256 vaultBal = IERC20(v11Token).balanceOf(address(this));
        return unclaimed < vaultBal ? unclaimed : vaultBal;
    }

    /// @notice Returns the vault's current v1.1 token balance.
    /// @return The vault's v1.1 token balance.
    function vaultBalance() external view returns (uint256) {
        return IERC20(v11Token).balanceOf(address(this));
    }

    // ------------------------------------------------------------------
    // Migration (the only state-changing surface)
    // ------------------------------------------------------------------

    /// @notice Migrates `amount` v1 tokens 1:1 to the caller: burns exactly
    ///         `amount` v1 tokens to the dead address and releases `amount`
    ///         v1.1 tokens from the vault reserve to the caller.
    /// @param amount The v1 token amount to migrate.
    function migrate(uint256 amount) external nonReentrant {
        _migrate(msg.sender, msg.sender, amount);
    }

    /// @notice Migrates `amount` v1 tokens 1:1 from the caller and releases
    ///         `amount` v1.1 tokens to `recipient`.
    /// @param amount The v1 token amount to migrate.
    /// @param recipient The address receiving the v1.1 tokens.
    function migrateTo(uint256 amount, address recipient) external nonReentrant {
        _migrate(msg.sender, recipient, amount);
    }

    /// @dev Shared migration path. Checks eligibility and vault coverage,
    ///      applies effects first (CEI), then burns exactly `amount` v1
    ///      tokens to the dead address with an exact balance-delta
    ///      verification before paying out the v1.1 reserve.
    function _migrate(address holder, address recipient, uint256 amount) private {
        if (amount == 0) revert ZeroAmount();
        if (recipient == address(0)) revert ZeroAddress();

        uint256 eligible = eligibleBalanceOf(holder);
        if (claimed[holder] + amount > eligible) revert ExceedsEligibleBalance();
        uint256 vaultBal = IERC20(v11Token).balanceOf(address(this));
        if (amount > vaultBal) revert InsufficientVaultBalance();

        // Effects first (CEI): reserve the claim before any external call.
        claimed[holder] += amount;
        totalMigrated += amount;

        // Exact-burn verification: the v1 tokens must land on the dead
        // address in this same call, with an exact observed delta.
        uint256 burnBefore = IERC20(v1Token).balanceOf(BURN_ADDRESS);
        if (!IERC20(v1Token).transferFrom(holder, BURN_ADDRESS, amount)) revert BurnTransferFailed();
        uint256 burnAfter = IERC20(v1Token).balanceOf(BURN_ADDRESS);
        if (burnAfter - burnBefore != amount) revert ExactBurnMismatch();

        if (!IERC20(v11Token).transfer(recipient, amount)) revert ClaimTransferFailed();

        emit Migrated(holder, recipient, amount);
    }
}