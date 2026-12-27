// packages/contracts/src/libraries/SafetyConstants.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title SafetyConstants
/// @notice Frozen protocol constants and shared launch/deployment structs for
///         TheSafe.st SafeSuperToken v1.1. Launches are rug-resistant by design;
///         this file never claims tokens are risk-free or rug-proof.
library SafetyConstants {
    // ------------------------------------------------------------------
    // Supply & fixed-point
    // ------------------------------------------------------------------

    /// @notice Total fixed supply for a single-chain v1.1 launch: 1,000,000,000
    ///         tokens with 18 decimals.
    uint256 internal constant TOTAL_SUPPLY = 1_000_000_000e18;
    /// @notice Basis-point denominator used for all fee and cap math.
    uint256 internal constant BPS_DENOMINATOR = 10_000;
    /// @notice WAD fixed-point unit (1e18).
    uint256 internal constant WAD = 1e18;

    // ------------------------------------------------------------------
    // Fee configuration (frozen v1, Whitepaper section 3.1 + B15)
    // ------------------------------------------------------------------

    /// @notice Total platform fee slice in ETH (15 bps platform + 5 bps T1 normally).
    uint256 internal constant PLATFORM_FEE_BPS = 20;
    /// @notice T1 treasury base slice of the platform fee.
    uint256 internal constant T1_BASE_BPS = 5;
    /// @notice Permanent T1 floor slice (1-year / veteran windows).
    uint256 internal constant T1_FLOOR_BPS = 2;
    /// @notice POL (protocol-owned liquidity) ETH fee slice.
    uint256 internal constant LIQUIDITY_FEE_BPS = 30;
    /// @notice Dedicated Holder Boost ETH fee slice.
    uint256 internal constant HOLDER_BOOST_FEE_BPS = 10;
    /// @notice Direct token burn fee slice (F2, calm 0.30% token burn).
    uint256 internal constant BURN_FEE_BPS = 30;
    /// @notice Maximum creator ETH fee (F1), 0..200 bps.
    uint256 internal constant MAX_CREATOR_FEE_BPS = 200;
    /// @notice Default creator ETH fee at launch (100 bps).
    uint256 internal constant DEFAULT_CREATOR_FEE_BPS = 100;

    // ------------------------------------------------------------------
    // Lockup & continuous unlock ramp
    // ------------------------------------------------------------------

    /// @notice Minimum launcher-selected hard lock.
    uint256 internal constant MIN_LOCKUP = 3 days;
    /// @notice Maximum launcher-selected hard lock.
    uint256 internal constant MAX_LOCKUP = 14 days;
    /// @notice Default hard lock when unspecified.
    uint256 internal constant DEFAULT_LOCKUP = 7 days;

    // ------------------------------------------------------------------
    // Opening phase & caps (Whitepaper section 2.2, 2.5, 8.0)
    // ------------------------------------------------------------------

    /// @notice Share of curveSaleTokens (in bps) that ends the opening phase (25%):
    ///         the opening phase lasts until 25% of curveSaleTokens is sold.
    uint256 internal constant OPENING_CURVE_SHARE_BPS = 2500;
    /// @notice Tokens sold on the bonding curve (50% of supply) across all presets.
    uint256 internal constant CURVE_SALE_TOKENS = TOTAL_SUPPLY / 2;
    /// @notice Net curve tokens sold that end the opening phase (25% of CURVE_SALE_TOKENS).
    uint256 internal constant OPENING_CURVE_SOLD_THRESHOLD =
        (CURVE_SALE_TOKENS * OPENING_CURVE_SHARE_BPS) / BPS_DENOMINATOR;

    // ------------------------------------------------------------------
    // Burn-to-Claim v1-to-v1.1 migration (Step 1)
    // ------------------------------------------------------------------

    /// @notice Tokens reserved for the sealed LP allocation (25% of supply).
    ///         Migration suites never touch this reserve; it stays sealed.
    uint256 internal constant LP_MIGRATION_TOKENS = TOTAL_SUPPLY / 4;
    /// @notice Maximum v1.1 tokens a migration suite may reserve for its
    ///         BurnToClaimMigration vault: strictly bounded to the graduation
    ///         burn reserve (25% of supply, 250,000,000e18) so the 500M curve
    ///         sale and the 250M sealed LP reserve are never touched.
    uint256 internal constant MAX_MIGRATION_RESERVE = TOTAL_SUPPLY - CURVE_SALE_TOKENS - LP_MIGRATION_TOKENS;
    /// @notice Rolling linear-decay velocity window for buy-volume lockup scaling.
    uint256 internal constant VELOCITY_WINDOW = 15 minutes;
    /// @notice Buy volume saturating velocity lockup to MAX_LOCKUP: 5% of
    ///         curveSaleTokens (25,000,000e18, i.e. 2.5% of total supply).
    uint256 internal constant VELOCITY_MAX_VOLUME = 25_000_000e18;
    /// @notice Per-wallet buy cap during opening phase (0.5% of supply).
    uint256 internal constant OPENING_MAX_WALLET_BPS = 50;
    /// @notice Per-transaction buy cap during opening phase (0.25% of supply).
    uint256 internal constant OPENING_MAX_TX_BPS = 25;
    /// @notice Permanent whale wall max holding (1% of supply).
    uint256 internal constant WHALE_WALL_BPS = 100;

    // ------------------------------------------------------------------
    // Trading protections
    // ------------------------------------------------------------------

    /// @notice Maximum single-swap / single-trade spot price impact (3%).
    uint256 internal constant MAX_PRICE_IMPACT_BPS = 300;
    /// @notice Minimum trade size dust floor.
    uint256 internal constant MIN_TRADE_ETH = 0.0001 ether;

    // ------------------------------------------------------------------
    // Bounded lot storage & Boost cohorts
    // ------------------------------------------------------------------

    /// @notice Maximum daily lot buckets per wallet.
    uint256 internal constant MAX_DAILY_BUCKETS = 32;
    /// @notice Maximum buckets consumed per sell (oldest-first).
    uint256 internal constant MAX_BUCKETS_PER_SELL = 16;
    /// @notice Granularity of daily lot buckets.
    uint256 internal constant BUCKET_DURATION = 1 days;
    /// @notice Duration of one Boost purchase cohort.
    uint256 internal constant BOOST_COHORT_DURATION = 30 days;
    /// @notice Number of monthly Boost cohort slots in the wallet ring buffer.
    uint256 internal constant MAX_BOOST_COHORTS = 13;
    /// @notice Offset from cohort close to the Birthday Boost claim window.
    uint256 internal constant BOOST_ANNIVERSARY = 365 days;
    /// @notice Duration of the Birthday Boost claim window.
    uint256 internal constant BOOST_CLAIM_WINDOW = 48 hours;
    /// @notice Commit deadline inside the claim window (hours 0..42).
    uint256 internal constant BOOST_COMMIT_CUTOFF = 42 hours;
    /// @notice Minimum block delay between commit and reveal.
    uint256 internal constant BOOST_MIN_REVEAL_DELAY_BLOCKS = 2;

    // ------------------------------------------------------------------
    // Creator quarterly bonus & updates
    // ------------------------------------------------------------------

    /// @notice Duration of one creator quarter.
    uint256 internal constant QUARTER_DURATION = 91 days;
    /// @notice Minimum spacing between creator on-chain updates.
    uint256 internal constant CREATOR_UPDATE_MIN_SPACING = 7 days;
    /// @notice Number of spaced updates required to qualify a quarter.
    uint256 internal constant CREATOR_UPDATES_REQUIRED = 3;
    /// @notice Linear vest duration for a qualified quarterly creator bonus.
    uint256 internal constant CREATOR_VEST_DURATION = 30 days;

    // ------------------------------------------------------------------
    // T1 autonomous treasury (T2/T3) & FDC
    // ------------------------------------------------------------------

    /// @notice Minimum ETH balance required for a permissionless T3 action.
    uint256 internal constant T1_MIN_ACTION_ETH = 0.05 ether;
    /// @notice Cooldown between T3 treasury actions.
    uint256 internal constant T1_ACTION_COOLDOWN = 1 hours;
    /// @notice TWAP band within which T1/T3 actions may execute (5%).
    uint256 internal constant T1_TWAP_BAND_BPS = 500;
    /// @notice Duration of the T2 circuit breaker pause on T1 outflows.
    uint256 internal constant T2_BREAKER_DURATION = 1 hours;
    /// @notice T2 trigger: 1h sell volume must exceed this multiple of the 24h hourly average.
    uint256 internal constant T2_VOLUME_MULTIPLIER = 3;
    /// @notice T2 trigger floor: rolling 1h sell volume in ETH.
    uint256 internal constant T2_MIN_SELL_VOL_1H = 1 ether;

    /// @notice Minimum ETH balance for permissionless FDC sealed-liquidity passes.
    uint256 internal constant FDC_MIN_ACTION_ETH = 0.05 ether;
    /// @notice Creator Fee Window month length (6-month taper from graduation).
    uint256 internal constant CREATOR_WINDOW_MONTH = 30 days;

    // ------------------------------------------------------------------
    // CTO governance
    // ------------------------------------------------------------------

    /// @notice Minimum continuous holding age to propose or vote (14 days).
    uint256 internal constant CTO_MIN_HOLDING_AGE = 14 days;
    /// @notice CTO vote duration.
    uint256 internal constant CTO_VOTE_DURATION = 7 days;
    /// @notice Grace window to execute a passed CTO proposal after voting ends.
    uint256 internal constant CTO_EXECUTION_WINDOW = 7 days;
    /// @notice Circulating-supply quorum for CTO proposals (10%).
    uint256 internal constant CTO_QUORUM_BPS = 1000;
    /// @notice Minimum TWAB threshold to propose a successor (0.5%).
    uint256 internal constant CTO_PROPOSAL_THRESHOLD_BPS = 50;
    /// @notice Timelock on queued creator payout address updates.
    uint256 internal constant PAYOUT_TIMELOCK = 48 hours;

    // ------------------------------------------------------------------
    // Addresses & Uniswap V4 pool geometry
    // ------------------------------------------------------------------

    /// @notice Burn destination for direct token burns and burned V2 LP.
    address internal constant DEAD_ADDRESS = 0x000000000000000000000000000000000000dEaD;

    /// @notice Uniswap V4 pool fee tier for SafeSuperToken launches.
    uint24 internal constant V4_POOL_FEE = 3000;
    /// @notice Uniswap V4 tick spacing for the 3000 fee tier.
    int24 internal constant V4_TICK_SPACING = 60;
    /// @notice Full-range sealed position lower tick (0x30000 multiples of spacing).
    int24 internal constant V4_TICK_LOWER = -887220;
    /// @notice Full-range sealed position upper tick.
    int24 internal constant V4_TICK_UPPER = 887220;

    // ------------------------------------------------------------------
    // Enums
    // ------------------------------------------------------------------

    /// @notice Bonding curve preset: (virtualEth, graduationEthTarget) pairs.
    ///         Micro = 6/6 ETH, Standard = 12/12 ETH (default), Deep = 24/24 ETH
    ///         (50% curve sale, 25% sealed LP, 25% atomic graduation burn).
    enum CurvePreset {
        Micro,
        Standard,
        Deep
    }

    /// @notice DEX venue for graduation: Uniswap V4 primary, V2 fallback. No V3.
    enum VenueType {
        UniswapV4,
        UniswapV2
    }

    // ------------------------------------------------------------------
    // Shared structs
    // ------------------------------------------------------------------

    /// @notice User-supplied launch parameters validated by TokenFactory.
    struct LaunchParams {
        // Name of the launched token.
        string name;
        // Symbol of the launched token.
        string symbol;
        // Launcher-selected hard lock in [MIN_LOCKUP, MAX_LOCKUP].
        uint256 lockupPeriod;
        // Buy-side creator fee in [0, MAX_CREATOR_FEE_BPS].
        uint16 buyCreatorFeeBps;
        // Sell-side creator fee in [0, MAX_CREATOR_FEE_BPS].
        uint16 sellCreatorFeeBps;
        // Bonding curve preset.
        CurvePreset preset;
        // Graduation venue.
        VenueType venue;
        // Creator ETH payout address (later movable via CTO timelock).
        address creatorPayoutAddress;
    }

    /// @notice Full immutable deployment configuration read by each child contract
    ///         from TokenFactory transient storage during zero-argument CREATE2 construction.
    struct DeployParams {
        // Token metadata for the launched SafeSuperToken.
        string name;
        string symbol;
        // Canonical TokenFactory address (since zero-arg CREATE2 deployers invoke constructors).
        address factory;
        // Launch deployer (initial CTO owner).
        address deployer;
        // Predicted addresses of the deployed suite.
        address token;
        address curve;
        address lpAdapter;
        address feeDisbursement;
        address treasury;
        // Protocol-wide platform treasury (destination for platform fee slices).
        address platformTreasury;
        address boostVault;
        address governor;
        // Chain-admitted DEX infrastructure.
        address poolManager;
        address positionManager;
        address hook;
        address v2Factory;
        address v2Router;
        address v2Pair;
        address weth;
        // Chain the suite is deploying on.
        uint256 chainId;
        // Chain-tuned per-block opening-phase buy cap in bps of supply.
        uint16 openingPerBlockCapBps;
        // Frozen launch configuration.
        uint256 lockupPeriod;
        uint16 buyCreatorFeeBps;
        uint16 sellCreatorFeeBps;
        CurvePreset preset;
        VenueType venue;
        address creatorPayoutAddress;
        // Burn-to-Claim v1-to-v1.1 migration vault (address(0) for normal launches).
        address migrationVault;
        // v1.1 tokens reserved for the migration vault (0 for normal launches).
        uint256 migrationReserve;
    }

    /// @notice Immutable launch record stored in SiblingRegistry.
    struct LaunchRecord {
        // Core suite addresses.
        address token;
        address curve;
        address lpAdapter;
        address feeDisbursement;
        address treasury;
        address boostVault;
        address governor;
        // Launch metadata.
        address deployer;
        VenueType venue;
        CurvePreset preset;
        uint256 timestamp;
    }
}