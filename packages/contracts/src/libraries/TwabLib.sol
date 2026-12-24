// packages/contracts/src/libraries/TwabLib.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title TwabLib
/// @notice Compact time-weighted average balance (TWAB) and governance snapshot
///         checkpoint library (Whitepaper sections 2.4, 7.4).
///
///         Tracks, per wallet:
///         - continuous TWAB via an accumulated weighted balance sum,
///         - firstAcquireTs (first non-zero balance),
///         - tenureAccumulated (seconds held with a non-zero balance),
///         - proportional reset of tenure on partial trims,
///         - a bounded, binary-searchable checkpoint history of
///           {timestamp, balance, tenure, weightedSum} for CTO 14-day min-age
///           voting and exact historical TWAB.
///
///         Checkpoints store the EXACT wallet balance and the EXACT weighted
///         sum (no clamping), so historical TWAB queries extrapolate from a
///         checkpoint and never rewind using the current balance.
///
///         Checkpoints are compacted by halving resolution when the cap is
///         reached, so history stays bounded while the oldest coverage (needed
///         for 14-day-old governance snapshots) is preserved.
library TwabLib {
    // ------------------------------------------------------------------
    // Errors
    // ------------------------------------------------------------------

    /// @notice Thrown when a TWAB window is inverted or empty.
    error InvalidWindow();
    /// @notice Thrown when querying history before the wallet first acquired.
    error BeforeFirstAcquire();

    // ------------------------------------------------------------------
    // Types
    // ------------------------------------------------------------------

    /// @notice One compact TWAB checkpoint. The first four fields pack into a
    ///         single 256-bit storage slot (48 + 112 + 48 + 48 bits); the exact
    ///         weighted sum occupies its own full slot (no clamping, ever).
    struct Checkpoint {
        // Timestamp of the checkpoint (seconds since epoch).
        uint48 timestamp;
        // Exact wallet balance recorded at the checkpoint.
        uint112 balance;
        // Tenure accumulated at the checkpoint (seconds held non-zero).
        uint48 tenure;
        // Reserved for future packing; always zero.
        uint48 reserved;
        // Exact accumulated weighted balance sum at the checkpoint.
        uint256 weightedSum;
    }

    /// @notice Full TWAB state for one wallet. The first four fields pack into a
    ///         single storage slot (48 + 48 + 112 + 48 = 256 bits).
    struct TwabState {
        // Timestamp of first non-zero balance (0 while never held).
        uint48 firstAcquireTs;
        // Timestamp of the last balance update.
        uint48 lastUpdateTs;
        // Balance held since lastUpdateTs.
        uint112 lastBalance;
        // Seconds held with a non-zero balance (reset proportionally on trims).
        uint48 tenureAccumulated;
        // Accumulated weighted balance sum: sum(balance * dt) over all time.
        uint256 weightedSum;
        // Bounded checkpoint history, oldest-first.
        Checkpoint[] checkpoints;
    }

    // ------------------------------------------------------------------
    // Constants
    // ------------------------------------------------------------------

    /// @notice Maximum checkpoints kept per wallet before halving compaction.
    uint256 internal constant MAX_CHECKPOINTS = 128;

    // ------------------------------------------------------------------
    // Updates
    // ------------------------------------------------------------------

    /// @notice Advances the TWAB state to `now_` with a new balance and appends
    ///         a checkpoint. Callers pass the post-transfer balance.
    /// @param s The wallet TWAB state (storage).
    /// @param now_ Current timestamp.
    /// @param newBalance The wallet's balance after the update.
    function update(TwabState storage s, uint256 now_, uint256 newBalance) internal {
        if (s.lastUpdateTs == 0 && s.firstAcquireTs == 0) {
            // First ever update: initialize anchors without accruing time.
            s.lastUpdateTs = _toTime48(now_);
            s.lastBalance = _toBalance(newBalance);
            if (newBalance > 0) {
                s.firstAcquireTs = _toTime48(now_);
                s.tenureAccumulated = 0;
            }
            _pushCheckpoint(s, now_, newBalance);
            return;
        }

        // A balance arriving while firstAcquireTs is still zero means the
        // anchors were initialized earlier with a zero balance; set the
        // first-acquire timestamp now so tenure accrues from this point.
        if (s.firstAcquireTs == 0 && newBalance > 0) {
            s.firstAcquireTs = _toTime48(now_);
        }

        uint256 last = uint256(s.lastUpdateTs);
        if (now_ > last) {
            uint256 dt = now_ - last;
            s.weightedSum += uint256(s.lastBalance) * dt;
            if (s.lastBalance > 0) {
                s.tenureAccumulated = _toTime48(uint256(s.tenureAccumulated) + dt);
            }
            s.lastUpdateTs = _toTime48(now_);
        }
        s.lastBalance = _toBalance(newBalance);
        _pushCheckpoint(s, now_, newBalance);
    }

    /// @notice Proportionally resets tenure after a partial trim:
    ///         tenure = tenure * balAfter / balBefore. A full exit (balAfter = 0)
    ///         zeroes tenure so re-accumulation starts fresh.
    /// @param s The wallet TWAB state (storage).
    /// @param balBefore Balance before the trim.
    /// @param balAfter Balance after the trim.
    function proportionalReset(TwabState storage s, uint256 balBefore, uint256 balAfter) internal {
        if (balBefore == 0) return;
        if (balAfter == 0) {
            s.tenureAccumulated = 0;
        } else {
            s.tenureAccumulated =
                _toTime48((uint256(s.tenureAccumulated) * balAfter) / balBefore);
        }
        // Keep the newest checkpoint's tenure in sync with the reset so
        // tenureAt reports the post-reset value instead of the stale one.
        uint256 len = s.checkpoints.length;
        if (len > 0) {
            s.checkpoints[len - 1].tenure = s.tenureAccumulated;
        }
    }

    // ------------------------------------------------------------------
    // Queries
    // ------------------------------------------------------------------

    /// @notice Computes the TWAB over [startTs, endTs) from the checkpoint
    ///         history. Returns 0 when the wallet held nothing in the window.
    /// @param s The wallet TWAB state (storage).
    /// @param startTs Window start (inclusive).
    /// @param endTs Window end (exclusive).
    /// @return twab The time-weighted average balance over the window.
    function twabAt(TwabState storage s, uint256 startTs, uint256 endTs)
        internal
        view
        returns (uint256 twab)
    {
        if (endTs <= startTs) revert InvalidWindow();
        if (s.firstAcquireTs == 0 || startTs < uint256(s.firstAcquireTs)) {
            revert BeforeFirstAcquire();
        }

        uint256 wsStart = _weightedSumAt(s, startTs);
        uint256 wsEnd = _weightedSumAt(s, endTs);
        if (wsEnd <= wsStart) return 0;
        twab = (wsEnd - wsStart) / (endTs - startTs);
    }

    /// @notice Current TWAB since first acquisition (convenience for gas-heavy
    ///         live checks; governance must use twabAt with explicit windows).
    /// @param s The wallet TWAB state (storage).
    /// @param now_ Current timestamp.
    /// @return twab The continuous TWAB up to now.
    function currentTwab(TwabState storage s, uint256 now_) internal view returns (uint256 twab) {
        if (s.firstAcquireTs == 0 || now_ <= uint256(s.firstAcquireTs)) return 0;
        uint256 wsEnd = _weightedSumAt(s, now_);
        twab = wsEnd / (now_ - uint256(s.firstAcquireTs));
    }

    /// @notice Returns the tenure (seconds held non-zero) as recorded at or
    ///         before `snapshotTs`, used for CTO 14-day min-age gating.
    /// @param s The wallet TWAB state (storage).
    /// @param snapshotTs Snapshot timestamp.
    /// @return tenure Tenure at the snapshot (0 when no checkpoint covers it).
    function tenureAt(TwabState storage s, uint256 snapshotTs) internal view returns (uint256 tenure) {
        int256 idx = _upperCheckpointIndex(s, snapshotTs);
        if (idx < 0) return 0;
        // casting to 'uint256' is safe because idx is non-negative after the
        // check above.
        // forge-lint: disable-next-line(unsafe-typecast)
        Checkpoint storage cp = s.checkpoints[uint256(idx)];
        if (cp.balance > 0) {
            // Passive long-term holders accrue tenure without needing a recent tx.
            return uint256(cp.tenure) + (snapshotTs - uint256(cp.timestamp));
        }
        return cp.tenure;
    }

    /// @notice Checks the CTO minimum holding age gate: the wallet must have
    ///         acquired before snapshotTs - minAge AND recorded tenure at the
    ///         snapshot of at least minAge seconds.
    /// @param s The wallet TWAB state (storage).
    /// @param snapshotTs Governance snapshot timestamp.
    /// @param minAge Minimum continuous holding age (e.g. 14 days).
    /// @return True when the minimum age gate passes.
    function minAgeMet(TwabState storage s, uint256 snapshotTs, uint256 minAge)
        internal
        view
        returns (bool)
    {
        if (s.firstAcquireTs == 0) return false;
        if (uint256(s.firstAcquireTs) + minAge > snapshotTs) return false;
        return tenureAt(s, snapshotTs) >= minAge;
    }

    /// @notice Computes the effective sell-ramp duration for a wallet: the base
    ///         ramp shortens continuously and linearly from baseLockup down to
    ///         baseLockup / 2 as tenure grows from 0 to 2 * baseLockup.
    /// @param baseLockup The wallet's base ramp duration (equals its lockup).
    /// @param tenure Tenure accumulated by the wallet.
    /// @return The effective ramp duration in seconds.
    function computeEffectiveRampDuration(uint256 baseLockup, uint256 tenure)
        internal
        pure
        returns (uint256)
    {
        if (baseLockup == 0) return 0;
        uint256 capped = tenure >= 2 * baseLockup ? 2 * baseLockup : tenure;
        return baseLockup - (baseLockup * capped) / (4 * baseLockup);
    }

    // ------------------------------------------------------------------
    // Internals
    // ------------------------------------------------------------------

    /// @dev Weighted balance sum at an arbitrary timestamp: binary search for
    ///      the newest checkpoint with timestamp <= ts and extrapolate with the
    ///      EXACT balance stored in that checkpoint (never the current balance,
    ///      so historical queries can never rewind). Returns 0 when no
    ///      checkpoint covers ts.
    function _weightedSumAt(TwabState storage s, uint256 ts) private view returns (uint256) {
        int256 idx = _upperCheckpointIndex(s, ts);
        if (idx < 0) return 0;
        // casting to 'uint256' is safe because idx is non-negative after the
        // check above.
        // forge-lint: disable-next-line(unsafe-typecast)
        Checkpoint storage cp = s.checkpoints[uint256(idx)];
        return cp.weightedSum + uint256(cp.balance) * (ts - uint256(cp.timestamp));
    }

    /// @dev Appends a checkpoint, compacting by halving when the cap is reached.
    ///      Checkpoint history must stay timestamp-ascending for the binary
    ///      search, so an out-of-order (older) timestamp is ignored.
    function _pushCheckpoint(TwabState storage s, uint256 now_, uint256 balance) private {
        Checkpoint[] storage cps = s.checkpoints;
        uint256 len = cps.length;
        if (len > 0) {
            uint256 lastTs = uint256(cps[len - 1].timestamp);
            // Replace a same-timestamp checkpoint instead of duplicating it.
            if (now_ == lastTs) {
                cps[len - 1] = _makeCheckpoint(s, now_, balance);
                return;
            }
            // Never append an older checkpoint: that would break the ascending
            // order the binary search relies on.
            if (now_ < lastTs) return;
        }
        cps.push(_makeCheckpoint(s, now_, balance));
        if (cps.length > MAX_CHECKPOINTS) {
            _compact(cps);
        }
    }

    /// @dev Builds a checkpoint from the current accumulators plus the exact
    ///      post-update balance. weightedSum is stored exactly (uint256, zero
    ///      clamping) so historical TWAB and tenure queries stay faithful.
    function _makeCheckpoint(
        TwabState storage s,
        uint256 now_,
        uint256 balance
    ) private view returns (Checkpoint memory c) {
        c.timestamp = _toTime48(now_);
        c.balance = _toBalance(balance);
        c.tenure = _toTime48(uint256(s.tenureAccumulated));
        c.reserved = 0;
        c.weightedSum = s.weightedSum;
    }

    /// @dev Halves checkpoint resolution: keeps the oldest checkpoint and every
    ///      second checkpoint, preserving full time coverage while bounding size.
    function _compact(Checkpoint[] storage cps) private {
        uint256 len = cps.length;
        uint256 write = 1;
        for (uint256 read = 2; read < len; read += 2) {
            cps[write] = cps[read];
            write++;
        }
        // Trim the tail; keep index 0 (oldest coverage anchor).
        while (cps.length > write) {
            cps.pop();
        }
    }

    /// @dev Binary search: index of the newest checkpoint with timestamp <= ts,
    ///      or -1 when none covers ts.
    function _upperCheckpointIndex(TwabState storage s, uint256 ts) private view returns (int256) {
        Checkpoint[] storage cps = s.checkpoints;
        uint256 len = cps.length;
        if (len == 0 || uint256(cps[0].timestamp) > ts) return -1;
        uint256 lo = 0;
        uint256 hi = len - 1;
        while (lo < hi) {
            uint256 mid = (lo + hi + 1) / 2;
            if (uint256(cps[mid].timestamp) <= ts) {
                lo = mid;
            } else {
                hi = mid - 1;
            }
        }
        // casting to 'int256' is safe because lo is bounded by the checkpoint
        // length (at most 128 after compaction), far below 2^255.
        // forge-lint: disable-next-line(unsafe-typecast)
        return int256(lo);
    }

    /// @dev Narrows a balance into the 112-bit field.
    function _toBalance(uint256 balance) private pure returns (uint112) {
        require(balance <= type(uint112).max, "TwabLib: balance overflow");
        // casting to 'uint112' is safe because balance is bounded by the
        // require above.
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint112(balance);
    }

    /// @dev Narrows a timestamp into the 48-bit field.
    function _toTime48(uint256 ts) private pure returns (uint48) {
        require(ts <= type(uint48).max, "TwabLib: timestamp overflow");
        // casting to 'uint48' is safe because ts is bounded by the require
        // above.
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint48(ts);
    }
}