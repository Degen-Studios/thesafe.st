// packages/contracts/src/interfaces/ISafeSuperHook.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title ISafeSuperHook
/// @notice Interface for the chain-singleton SafeSuperHook: the immutable
///         Uniswap V4 hook performing native-ETH fee capture, direct token
///         burns, 3% impact enforcement, TWAP observation, and rolling
///         sell-volume tracking (Whitepaper sections 3.1, 4).
interface ISafeSuperHook {
    // ------------------------------------------------------------------
    // Events
    // ------------------------------------------------------------------

    /// @notice Emitted when a pool is registered for a launched token.
    /// @param poolId The V4 pool identifier.
    /// @param token The SafeSuperToken bound to the pool.
    event PoolRegistered(bytes32 indexed poolId, address indexed token);

    // ------------------------------------------------------------------
    // Pool registration (factory/curve-only, append-only)
    // ------------------------------------------------------------------

    /// @notice Registers a graduated pool. Callable ONLY by the TokenFactory
    ///         or its factory-deployed BondingCurve (verified via
    ///         SiblingRegistry). Append-only and immutable per poolId.
    /// @param poolId The V4 pool identifier.
    /// @param token The SafeSuperToken for the pool.
    function registerPool(bytes32 poolId, address token) external;

    // ------------------------------------------------------------------
    // Views for FDC and T1
    // ------------------------------------------------------------------

    /// @notice Consults the ring-buffer TWAP mean tick for a pool over a
    ///         trailing window (zero external oracle).
    /// @param poolId The V4 pool identifier.
    /// @param windowSeconds Trailing window length.
    /// @return The mean tick over the window.
    function consultTwap(bytes32 poolId, uint256 windowSeconds) external view returns (int256);

    /// @notice Returns rolling sell-volume statistics for a pool, used by the
    ///         T2 circuit breaker.
    /// @param poolId The V4 pool identifier.
    /// @return sellVolume1h Rolling 1h sell volume (wei).
    /// @return sellVolume24h Rolling 24h sell volume (wei).
    /// @return avgHourly24h Average hourly sell volume over 24h (wei).
    function getSellVolumeStats(bytes32 poolId)
        external
        view
        returns (uint256 sellVolume1h, uint256 sellVolume24h, uint256 avgHourly24h);

    /// @notice Returns the token bound to a registered pool.
    /// @param poolId The V4 pool identifier.
    /// @return The SafeSuperToken address (zero when unregistered).
    function poolToken(bytes32 poolId) external view returns (address);

    /// @notice Returns true when a pool is registered.
    /// @param poolId The V4 pool identifier.
    function isPoolRegistered(bytes32 poolId) external view returns (bool);

    /// @notice Returns the canonical SiblingRegistry address bound to this hook.
    function siblingRegistry() external view returns (address);
}