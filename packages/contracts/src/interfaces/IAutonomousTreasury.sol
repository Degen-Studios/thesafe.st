// packages/contracts/src/interfaces/IAutonomousTreasury.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title IAutonomousTreasury
/// @notice Interface for the per-token keyless Autonomous Treasury (T1):
///         Whitepaper sections 3.3, 3.4. Zero creator, CTO, or admin authority;
///         the single forfeit destination for Boost and qualifier balances.
///         The T2 circuit breaker pauses ONLY T1 outflows; buys, sells, and
///         transfers are never affected.
interface IAutonomousTreasury {
    // ------------------------------------------------------------------
    // Events
    // ------------------------------------------------------------------

    /// @notice Emitted when a T3 pre-coded action executes.
    /// @param ethSpent ETH spent by the action.
    /// @param tokensBurned Tokens bought back and burned.
    /// @param ethToLp ETH injected into sealed LP via FDC.
    event TreasuryActionExecuted(
        uint256 ethSpent,
        uint256 tokensBurned,
        uint256 ethToLp
    );

    /// @notice Emitted when the T2 circuit breaker latches.
    /// @param pausedUntil Timestamp until which T1 outflows stay paused.
    event CircuitBreakerLatched(uint256 pausedUntil);

    // ------------------------------------------------------------------
    // Actions
    // ------------------------------------------------------------------

    /// @notice Executes the T3 pre-coded action: 50% buyback-and-burn plus
    ///         50% sealed LP injection. Permissionless post-graduation, gated
    ///         by cooldown, balance floor, TWAP band, and impact cap. Never
    ///         executable while the T2 circuit breaker is active.
    /// @param minTokensBurned Minimum tokens that must be burned (must be > 0).
    function executeTreasuryAction(uint256 minTokensBurned) external;

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @notice Returns true while the T2 circuit breaker has T1 outflows
    ///         paused (math-triggered, zero human intervention).
    function isCircuitBreakerActive() external view returns (bool);

    /// @notice Returns the timestamp until which T1 outflows are paused.
    function pausedUntil() external view returns (uint256);

    /// @notice Returns the timestamp of the last executed T3 action.
    function lastActionTimestamp() external view returns (uint256);

    /// @notice Returns the ETH balance held by the treasury.
    function treasuryBalance() external view returns (uint256);
}