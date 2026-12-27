// packages/contracts/src/interfaces/ISafeSuperToken.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title ISafeSuperToken
/// @notice Minimal interface for the SafeSuperToken ERC-20 as consumed by the
///         rest of the suite (hook, curve, treasuries, boost, governor).
///
///         There is deliberately NO mint function anywhere on this surface:
///         v1 supply is fixed at 1,000,000,000e18, minted once in the
///         constructor, and can only shrink through burns.
interface ISafeSuperToken {
    // ------------------------------------------------------------------
    // ERC-20 core (subset consumed protocol-side)
    // ------------------------------------------------------------------

    /// @notice Returns the token balance of an account.
    function balanceOf(address account) external view returns (uint256);

    /// @notice Returns the current total supply (monotonically non-increasing).
    function totalSupply() external view returns (uint256);

    /// @notice Transfers tokens to a recipient.
    function transfer(address to, uint256 amount) external returns (bool);

    /// @notice Transfers tokens from sender to recipient.
    function transferFrom(address from, address to, uint256 amount) external returns (bool);

    // ------------------------------------------------------------------
    // Protocol burn (no public mint)
    // ------------------------------------------------------------------

    /// @notice Burns tokens from protocol callers (hook burn fee, curve buy
    ///         burn, T1 buyback burn, V2 escrow burn). Callable ONLY by
    ///         authorized protocol addresses; never by arbitrary users.
    /// @param amount Tokens to burn.
    function burnFromProtocol(uint256 amount) external;

    // ------------------------------------------------------------------
    // Launch configuration (immutable)
    // ------------------------------------------------------------------

    /// @notice The wallet hard lock duration selected at launch (3 to 14 days).
    function lockupPeriod() external view returns (uint256);

    /// @notice The timestamp anchoring the token launch (Boost epoch zero).
    function launchTimestamp() external view returns (uint256);

    /// @notice Buy-side creator fee in bps (0 to 200).
    function buyCreatorFeeBps() external view returns (uint256);

    /// @notice Sell-side creator fee in bps (0 to 200).
    function sellCreatorFeeBps() external view returns (uint256);

    /// @notice The graduation venue (UniswapV4 or UniswapV2).
    function venue() external view returns (uint8);

    /// @notice The bonding curve preset (Micro, Standard, Deep).
    function curvePreset() external view returns (uint8);

    /// @notice The BurnToClaimMigration vault for migration suites, or
    ///         address(0) for normal launches.
    function migrationVault() external view returns (address);

    /// @notice The v1.1 supply minted to the bonding curve at launch:
    ///         TOTAL_SUPPLY for normal launches, TOTAL_SUPPLY minus the
    ///         migration reserve for migration suites.
    function initialCurveSupply() external view returns (uint256);

    // ------------------------------------------------------------------
    // Opening phase (volume-based, never time-based)
    // ------------------------------------------------------------------

    /// @notice Returns true while the opening phase is active: the curve has
    ///         not yet sold openingCurveThreshold tokens and graduation has not
    ///         completed.
    function isOpeningPhase() external view returns (bool);

    /// @notice True once the opening phase has ended (threshold reached or
    ///         graduation notified), permanently.
    function openingCompleted() external view returns (bool);

    /// @notice Curve tokens sold that end the opening phase (25% of
    ///         curveSaleTokens for the launch preset).
    function openingCurveThreshold() external view returns (uint256);

    /// @notice Curve tokens sold so far: initialCurveSupply minus the curve's
    ///         current balance before graduation, curveSaleTokens once
    ///         graduated.
    function curveTokensSold() external view returns (uint256);

    // ------------------------------------------------------------------
    // Graduation
    // ------------------------------------------------------------------

    /// @notice Notifies the token that graduation has completed on the given
    ///         DEX venue, flipping the graduated flag and recording the V2
    ///         pair when the V2 fallback venue is used. Callable only by the
    ///         bonding curve at atomic graduation.
    /// @param dexVenue The DEX venue address the token graduated on.
    function notifyGraduation(address dexVenue) external;

    /// @notice Returns true once graduation has completed.
    function graduated() external view returns (bool);

    /// @notice The Uniswap V2 pair address created at graduation (zero when
    ///         the token graduated on the V4 primary venue).
    function v2Pair() external view returns (address);

    // ------------------------------------------------------------------
    // Lot ledger and TWAB queries
    // ------------------------------------------------------------------

    /// @notice Returns the fully unlocked (free) balance of an account.
    /// @param account The wallet to query.
    /// @return The O(1) coalesced free balance.
    function freeBalanceOf(address account) external view returns (uint256);

    /// @notice Previews the velocity-scaled effective lockup that a buy of the
    ///         given token amount would record, without mutating state.
    /// @param buyTokens Tokens that would be bought.
    /// @return The effective lockup in [MIN_LOCKUP, MAX_LOCKUP].
    function previewEffectiveLockup(uint256 buyTokens) external view returns (uint256);

    /// @notice Returns one raw daily lot bucket of an account without any
    ///         coalescing or ramp math.
    /// @param account The wallet to query.
    /// @param index The bucket index (oldest-first, bounded by bucketCountOf).
    /// @return startTs The bucket start timestamp.
    /// @return lockupDuration The bucket's hard lock duration.
    /// @return amount The bucket's locked token amount.
    function bucketAt(address account, uint256 index)
        external
        view
        returns (uint48 startTs, uint32 lockupDuration, uint176 amount);

    /// @notice Computes the sellable balance of an account right now,
    ///         coalescing matured lots and applying the linear ramp.
    /// @param account The wallet to query.
    /// @return The currently sellable token amount.
    function sellableBalanceOf(address account) external view returns (uint256);

    /// @notice Returns the TWAB of an account over an explicit window, used by
    ///         CTO governance snapshot voting.
    /// @param account The wallet to query.
    /// @param startTs Window start (inclusive).
    /// @param endTs Window end (exclusive).
    /// @return The time-weighted average balance over the window.
    function twabAt(address account, uint256 startTs, uint256 endTs)
        external
        view
        returns (uint256);

    /// @notice Checks the CTO 14-day minimum holding age gate for an account
    ///         at a governance snapshot timestamp.
    /// @param account The voter or proposer.
    /// @param snapshotTs The governance snapshot timestamp.
    /// @return True when the minimum holding age is met.
    function minAgeMet(address account, uint256 snapshotTs) external view returns (bool);

    /// @notice Returns the remaining amount of the account's Boost cohort for
    ///         a monotonic epoch id (zero when unused or forfeited).
    /// @param account The wallet to query.
    /// @param epochId The Boost cohort epoch id.
    /// @return The remaining cohort amount.
    function cohortAmountOf(address account, uint256 epochId) external view returns (uint256);

    /// @notice Returns the current chain block number using the correct source
    ///         for the executing chain (ArbSys on Robinhood Chain).
    /// @return The current block number.
    function currentBlock() external view returns (uint256);

    /// @notice Returns whether an address is on the immutable whale-wall
    ///         exemption list (curve, pool manager, hook, pair, adapters,
    ///         treasuries, dead address).
    /// @param account The address to check.
    /// @return True when exempt from the whale wall.
    function isExempt(address account) external view returns (bool);

    /// @notice Consumes and resets accumulated V2 transfer-fee escrow accounting.
    ///         Callable ONLY by the immutable lpAdapter during claimEscrowedFees.
    /// @return total Total escrowed tokens since last consumption.
    /// @return creator Creator fee portion of total escrowed tokens.
    function consumeV2Escrow() external returns (uint256 total, uint256 creator);
}