// packages/contracts/src/libraries/TwapOracleLib.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title TwapOracleLib
/// @notice Minimal fixed-size ring-buffer tick-cumulative TWAP oracle plus
///         hourly sell-volume rolling buckets, used inside SafeSuperHook to
///         provide zero-external-oracle TWAP for FDC/T1 and volume inputs for
///         the T2 circuit breaker.
///
///         Geometry:
///         - 64 slots of { uint32 blockTimestamp; int56 tickCumulative;
///           int24 tick; bool initialized } storing observed pool state (one
///           observation per recorded block).
///         - 24 hourly slots of { uint32 hourIndex; uint224 sellVolumeEth }
///           rolling sell-volume buckets for the 1h vs 24h-average T2 check.
///
///         TWAP math: consultTwap computes (cumNow - cumTarget) / actualWindow
///         where cumNow extrapolates the running tick cumulative to now_ using
///         the last observed tick, and cumTarget linearly interpolates between
///         the two ring samples bracketing now_ - windowSeconds. When the pool
///         is younger than the window the oldest available sample anchors the
///         window instead.
///
///         All functions are internal and operate on caller-owned storage, so
///         each pool (or the hook singleton keyed by pool) gets bounded state.
library TwapOracleLib {
    // ------------------------------------------------------------------
    // Errors
    // ------------------------------------------------------------------

    /// @notice Thrown when a TWAP window is too long for the ring buffer.
    error WindowTooLong();
    /// @notice Thrown when no observation covers the requested window.
    error NoObservations();
    /// @notice Thrown when observing a pool that was never initialized.
    error NotInitialized();

    // ------------------------------------------------------------------
    // Constants
    // ------------------------------------------------------------------

    /// @notice Number of TWAP ring slots.
    uint256 internal constant TWAP_SLOTS = 64;
    /// @notice Number of hourly sell-volume buckets (24h rolling window).
    uint256 internal constant VOLUME_SLOTS = 24;
    /// @notice Length of one hourly bucket in seconds.
    uint256 internal constant HOUR = 3600;

    // ------------------------------------------------------------------
    // Types
    // ------------------------------------------------------------------

    /// @notice One TWAP observation slot.
    struct TickSample {
        // Block timestamp of the observation.
        uint32 blockTimestamp;
        // Pool tick cumulative at the observation.
        int56 tickCumulative;
        // Pool tick observed at the observation.
        int24 tick;
        // True once the slot has been written at least once.
        bool initialized;
    }

    /// @notice One hourly sell-volume bucket.
    struct VolumeBucket {
        // Absolute hour index (block.timestamp / 3600) stored in this slot.
        uint32 hourIndex;
        // Sell volume in wei recorded for this hour.
        uint224 sellVolumeEth;
    }

    /// @notice Full oracle state for one pool.
    struct OracleState {
        // TWAP ring buffer (fixed 64 slots; literal required for storage
        // array sizing; equals TWAP_SLOTS).
        TickSample[64] samples;
        // Next write index into the TWAP ring.
        uint256 nextSampleIndex;
        // Total number of samples ever written (saturating counter).
        uint256 sampleCount;
        // Hourly sell-volume ring (fixed 24 slots; equals VOLUME_SLOTS).
        VolumeBucket[24] volume;
        // Timestamp of the last observation (0 until initialize is called).
        uint32 lastTimestamp;
        // Tick held since the last observation.
        int24 lastTick;
        // Running tick cumulative: sum(lastTick * dt) over observed time.
        int56 lastTickCumulative;
    }

    /// @notice Sell-volume statistics for T2 and dashboards.
    struct VolumeStats {
        // Rolling 1h sell volume (wei).
        uint256 sellVolume1h;
        // Rolling 24h sell volume (wei).
        uint256 sellVolume24h;
        // Average hourly sell volume over 24h (wei).
        uint256 avgHourly24h;
    }

    // ------------------------------------------------------------------
    // TWAP writes
    // ------------------------------------------------------------------

    /// @notice Initializes the oracle anchors for a pool. Call exactly once at
    ///         pool creation (or first registration), before any observe.
    /// @param state The pool oracle state (storage).
    /// @param now_ Current timestamp.
    /// @param initialTick The pool's tick at initialization.
    function initialize(OracleState storage state, uint256 now_, int24 initialTick) internal {
        uint32 ts = _toU32(now_);
        state.lastTimestamp = ts;
        state.lastTick = initialTick;
        state.lastTickCumulative = 0;
        state.nextSampleIndex = 0;
        state.sampleCount = 0;
        _appendSample(state, ts, 0, initialTick);
    }

    /// @notice Advances the running tick cumulative and appends a ring sample
    ///         when now_ is newer than the last observation. Same-block calls
    ///         are no-ops.
    /// @param state The pool oracle state (storage).
    /// @param now_ Current timestamp.
    /// @param currentTick The pool's current tick.
    function observe(OracleState storage state, uint256 now_, int24 currentTick) internal {
        if (state.lastTimestamp == 0) revert NotInitialized();
        uint32 ts = _toU32(now_);
        if (ts <= state.lastTimestamp) return;

        // Both timestamps fit in uint32 and ts > lastTimestamp, so the elapsed
        // seconds fit in uint32; the uint56/int56 casts widen without loss.
        uint32 elapsed = ts - state.lastTimestamp;
        state.lastTickCumulative += int56(state.lastTick) * int56(uint56(elapsed));

        state.lastTimestamp = ts;
        state.lastTick = currentTick;
        _appendSample(state, ts, state.lastTickCumulative, currentTick);
    }

    /// @dev Appends one initialized sample to the 64-slot ring.
    function _appendSample(
        OracleState storage state,
        uint32 ts,
        int56 tickCumulative,
        int24 tick
    ) private {
        uint256 idx = state.nextSampleIndex;
        state.samples[idx] = TickSample({
            blockTimestamp: ts,
            tickCumulative: tickCumulative,
            tick: tick,
            initialized: true
        });
        state.nextSampleIndex = (idx + 1) % TWAP_SLOTS;
        if (state.sampleCount < type(uint256).max) state.sampleCount++;
    }

    // ------------------------------------------------------------------
    // TWAP reads
    // ------------------------------------------------------------------

    /// @notice Consults the mean tick over the trailing `windowSeconds` using
    ///         the ring buffer: (cumNow - cumTarget) / actualWindow, where
    ///         cumNow extrapolates to now_ with the last observed tick and
    ///         cumTarget interpolates between the two samples bracketing
    ///         now_ - windowSeconds. When the pool is younger than the window
    ///         the oldest available sample anchors the window.
    /// @param state The pool oracle state (storage).
    /// @param now_ Current timestamp.
    /// @param windowSeconds Trailing window length.
    /// @return tick The mean tick over the window.
    function consultTwap(OracleState storage state, uint256 now_, uint256 windowSeconds)
        internal
        view
        returns (int256 tick)
    {
        if (windowSeconds == 0) revert NoObservations();
        uint256 count = state.sampleCount < TWAP_SLOTS ? state.sampleCount : TWAP_SLOTS;
        if (count == 0) revert NoObservations();

        // cumNow: extrapolate the running cumulative to now_ with lastTick.
        uint32 nowU32 = _toU32(now_);
        uint32 elapsedNow = nowU32 > state.lastTimestamp ? nowU32 - state.lastTimestamp : 0;
        int56 cumNow = state.lastTickCumulative + int56(state.lastTick) * int56(uint56(elapsedNow));

        // cumTarget: interpolate at now_ - windowSeconds (clamped at 0 when the
        // pool is younger than the window, in which case the oldest sample
        // anchors the window).
        uint256 target = now_ > windowSeconds ? now_ - windowSeconds : 0;
        int56 cumTarget;
        uint256 targetTs;
        (cumTarget, targetTs) = _cumulativeAt(state, target, count);

        uint256 actualWindow = now_ > targetTs ? now_ - targetTs : 0;
        if (actualWindow == 0) revert NoObservations();

        // casting to 'int256' is safe because actualWindow is a timestamp
        // delta far below 2^255.
        // forge-lint: disable-next-line(unsafe-typecast)
        tick = int256(cumNow - cumTarget) / int256(actualWindow);
    }

    /// @dev Returns the tick cumulative and timestamp at `target`, found by
    ///      linear interpolation between the two ring samples bracketing
    ///      target. Falls back to the oldest sample when target precedes it
    ///      and to the newest sample when target follows it.
    function _cumulativeAt(
        OracleState storage state,
        uint256 target,
        uint256 count
    ) private view returns (int56 cum, uint256 ts) {
        TickSample storage first = _sampleAt(state, 0, count);
        // Oldest sample precedes target: anchor the window there (pool age is
        // shorter than the requested window).
        if (target <= uint256(first.blockTimestamp)) {
            return (first.tickCumulative, uint256(first.blockTimestamp));
        }

        TickSample storage prevSample = first;
        uint256 prevTs = uint256(first.blockTimestamp);
        int56 prevCum = first.tickCumulative;

        for (uint256 j = 1; j < count; j++) {
            TickSample storage nextSample = _sampleAt(state, j, count);
            uint256 nextTs = uint256(nextSample.blockTimestamp);
            if (target <= nextTs) {
                // Interpolate between prevSample and nextSample.
                // cumDiff is the int56 difference of two int56 cumulative
                // values, so |interpolated| < |cumDiff| fits int56; target -
                // prevTs and nextTs - prevTs are small timestamp deltas.
                int56 cumDiff = nextSample.tickCumulative - prevCum;
                // casting to 'int256' is safe because target - prevTs and
                // nextTs - prevTs are timestamp deltas far below 2^255.
                // forge-lint: disable-next-line(unsafe-typecast)
                int256 interpolated = (int256(cumDiff) * int256(target - prevTs))
                    // casting to 'int256' is safe because nextTs - prevTs is a
                    // timestamp delta far below 2^255.
                    // forge-lint: disable-next-line(unsafe-typecast)
                    / int256(nextTs - prevTs);
                // casting to 'int56' is safe because |interpolated| is bounded
                // by |cumDiff|, an int56 value, since target - prevTs is
                // smaller than nextTs - prevTs.
                // forge-lint: disable-next-line(unsafe-typecast)
                return (prevCum + int56(interpolated), target);
            }
            prevSample = nextSample;
            prevTs = nextTs;
            prevCum = nextSample.tickCumulative;
        }

        // Target follows the newest sample (no observations inside the tail):
        // anchor the window at the newest sample.
        return (prevCum, prevTs);
    }

    /// @dev Returns the ring sample at chronological position j (0 = oldest).
    function _sampleAt(
        OracleState storage state,
        uint256 j,
        uint256 count
    ) private view returns (TickSample storage) {
        uint256 start = (state.nextSampleIndex + TWAP_SLOTS - count) % TWAP_SLOTS;
        return state.samples[(start + j) % TWAP_SLOTS];
    }

    /// @dev Narrows a timestamp into the 32-bit field.
    function _toU32(uint256 ts) private pure returns (uint32) {
        if (ts > type(uint32).max) revert NoObservations();
        // casting to 'uint32' is safe because ts is bounded by the check above.
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint32(ts);
    }

    // ------------------------------------------------------------------
    // Sell volume writes
    // ------------------------------------------------------------------

    /// @notice Adds sell volume (wei) into the hourly bucket for `now_`,
    ///         resetting stale slots as the ring advances.
    /// @param state The pool oracle state (storage).
    /// @param now_ Current timestamp.
    /// @param amount Sell volume in wei.
    function recordSellVolume(OracleState storage state, uint256 now_, uint256 amount) internal {
        if (amount == 0) return;
        // casting to 'uint32' is safe because now_ / 3600 stays below uint32
        // max for any plausible block.timestamp (it would take ~year 470,000).
        // forge-lint: disable-next-line(unsafe-typecast)
        uint32 hourIndex = uint32(now_ / HOUR);
        uint256 idx = now_ / HOUR % VOLUME_SLOTS;
        VolumeBucket storage bucket = state.volume[idx];
        if (bucket.hourIndex != hourIndex) {
            // Stale slot: clear it before accumulating the new hour.
            bucket.hourIndex = hourIndex;
            bucket.sellVolumeEth = 0;
        }
        uint256 existing = bucket.sellVolumeEth;
        uint256 sum = existing + amount;
        bucket.sellVolumeEth = _toU224(sum);
    }

    // ------------------------------------------------------------------
    // Sell volume reads
    // ------------------------------------------------------------------

    /// @notice Computes rolling 1h and 24h sell volume statistics for the T2
    ///         circuit breaker and dashboards.
    /// @param state The pool oracle state (storage).
    /// @param now_ Current timestamp.
    /// @return stats Rolling volume statistics.
    function getSellVolumeStats(OracleState storage state, uint256 now_)
        internal
        view
        returns (VolumeStats memory stats)
    {
        // casting to 'uint32' is safe because now_ / 3600 stays below uint32
        // max for any plausible block.timestamp (it would take ~year 470,000).
        // forge-lint: disable-next-line(unsafe-typecast)
        uint32 currentHour = uint32(now_ / HOUR);
        uint256 total24h = 0;
        uint256 total1h = 0;

        for (uint256 i = 0; i < VOLUME_SLOTS; i++) {
            VolumeBucket storage bucket = state.volume[i];
            if (bucket.hourIndex == 0) continue;
            // Hours elapsed since this bucket (0 = current hour).
            uint256 age = currentHour > bucket.hourIndex ? currentHour - bucket.hourIndex : 0;
            // Buckets older than 24h are treated as stale (index wrapped twice).
            if (age >= VOLUME_SLOTS) continue;
            uint256 vol = bucket.sellVolumeEth;
            total24h += vol;
            if (age < 1) total1h += vol;
        }

        stats.sellVolume1h = total1h;
        stats.sellVolume24h = total24h;
        stats.avgHourly24h = total24h / VOLUME_SLOTS;
    }

    /// @dev Narrows a wei sum into the 224-bit volume field, saturating at the
    ///      field maximum instead of reverting a volume update.
    function _toU224(uint256 sum) private pure returns (uint224) {
        // casting to 'uint224' is safe because the ternary saturates at the
        // field maximum, so the cast never truncates.
        // forge-lint: disable-next-line(unsafe-typecast)
        return sum > type(uint224).max ? type(uint224).max : uint224(sum);
    }
}