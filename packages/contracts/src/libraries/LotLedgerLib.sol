// packages/contracts/src/libraries/LotLedgerLib.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {SafetyConstants} from "./SafetyConstants.sol";
import {TwabLib} from "./TwabLib.sol";

/// @title LotLedgerLib
/// @notice Bounded lot and Boost cohort accounting for SafeSuperToken wallets
///         (Whitepaper sections 2.1 to 2.4 and the bounded-storage invariants).
///
///         Per-wallet state is intentionally bounded:
///         - at most 32 daily lot buckets (1 packed slot each),
///         - at most 13 monthly Boost cohort slots in a ring buffer,
///         - an O(1) freeBalance for fully unlocked tokens.
///
///         Buy-side invariant: buys NEVER revert from lot bookkeeping. When the
///         32-bucket cap is reached, new buys merge into the newest bucket (which
///         takes the newer timestamp), so a full ledger can never block a buy.
///
///         Sell-side invariants: at most 16 buckets are consumed per sell,
///         oldest-first. Buckets whose cohort sits inside an open 48h Boost claim
///         window are skipped whenever the wallet's other unlocked balance
///         suffices; if such a cohort must be touched, its epoch id is returned
///         so the token can notify BoostVault and forfeit the cohort share to T1.
library LotLedgerLib {
    // ------------------------------------------------------------------
    // Errors
    // ------------------------------------------------------------------

    /// @notice Thrown when the sellable balance is below the requested amount.
    error InsufficientSellable();
    /// @notice Thrown when a zero amount is passed where a positive amount is required.
    error ZeroAmount();
    /// @notice Thrown when a token amount exceeds the cohort field capacity.
    error CohortAmountOverflow();
    /// @notice Thrown when now_ precedes launchTs while recording a cohort.
    error InvalidCohortTimestamp();
    /// @notice Thrown when an effective lockup falls outside [MIN_LOCKUP, MAX_LOCKUP].
    error InvalidLockupDuration();

    // ------------------------------------------------------------------
    // Types
    // ------------------------------------------------------------------

    /// @notice One daily lot bucket, packed into a single 256-bit storage slot
    ///         (48 + 32 + 176 = 256 bits).
    struct LotBucket {
        // Bucket start timestamp (seconds since epoch).
        uint48 startTs;
        // Per-bucket hard lock duration selected for this buy.
        uint32 lockupDuration;
        // Token amount locked in this bucket.
        uint176 amount;
    }

    /// @notice One 30-day Boost purchase cohort, packed into a single 256-bit
    ///         slot (32 + 48 + 168 + 8 bits).
    struct BoostCohort {
        // Monotonic epoch index: (now - launchTs) / BOOST_COHORT_DURATION.
        uint32 epochId;
        // Timestamp when the cohort's 30-day purchase window closes.
        uint48 cohortEndTs;
        // Remaining (unforfeited, unsold) cohort amount.
        uint168 amount;
        // True once the cohort has been forfeited to T1.
        bool forfeited;
    }

    /// @notice Full bounded lot ledger for one wallet.
    struct WalletLedger {
        // Fully unlocked, immediately sellable tokens (O(1) coalesced pool).
        uint256 freeBalance;
        // Active daily buckets, ordered oldest-first. Length never exceeds 32.
        LotBucket[] buckets;
        // Fixed 13-slot ring of monthly Boost cohorts (literal required for
        // storage array sizing; equals SafetyConstants.MAX_BOOST_COHORTS).
        BoostCohort[13] cohorts;
        // Number of distinct cohorts created so far (saturates at 13).
        uint8 cohortCount;
        // Ring index of the oldest cohort slot (next overwrite target).
        uint8 cohortRingIndex;
    }

    /// @notice Result of coalescing and computing the sellable balance.
    struct SellableResult {
        // Sellable tokens: freeBalance plus ramp-available bucket amounts.
        uint256 sellable;
        // Number of active buckets examined (bounded by 32).
        uint256 bucketsConsidered;
    }

    /// @notice Result of consuming balance for a sell.
    struct ConsumeResult {
        // Tokens consumed from freeBalance and bucket amounts.
        uint256 consumed;
        // Epoch ids of open-window cohorts that had to be touched (forfeit list).
        uint256[16] forfeitCohortIds;
        // Number of valid entries in forfeitCohortIds.
        uint256 forfeitCount;
    }

    // ------------------------------------------------------------------
    // Buy path
    // ------------------------------------------------------------------

    /// @notice Records a buy for the recipient wallet. Daily buckets coalesce:
    ///         if the newest bucket started within the same 24h window its amount
    ///         grows; otherwise a fresh bucket is appended. At the 32-bucket cap
    ///         the buy merges into the newest bucket and takes the newer start
    ///         timestamp (and the longer effective lockup), so buys never revert.
    ///         The 30-day Boost cohort is updated in lockstep, keyed by the
    ///         monotonic epoch derived from the token launch timestamp.
    /// @param ledger The wallet ledger (storage).
    /// @param now_ Current timestamp.
    /// @param launchTs The token launch timestamp anchoring Boost epochs.
    /// @param amount Tokens bought (must be > 0).
    /// @param effectiveLockup Velocity-scaled hard lock for this buy, in
    ///        [MIN_LOCKUP, MAX_LOCKUP].
    function recordBuy(
        WalletLedger storage ledger,
        uint256 now_,
        uint256 launchTs,
        uint256 amount,
        uint256 effectiveLockup
    ) internal {
        if (amount == 0) revert ZeroAmount();
        if (now_ < launchTs) revert InvalidCohortTimestamp();
        uint48 ts = _toTime(now_);
        uint32 lock32 = _toLockup(effectiveLockup);

        uint256 len = ledger.buckets.length;
        if (len == 0) {
            ledger.buckets.push(LotBucket({
                startTs: ts,
                lockupDuration: lock32,
                amount: _toAmount(amount)
            }));
        } else {
            LotBucket storage newest = ledger.buckets[len - 1];
            bool sameDay = ts >= newest.startTs
                && uint256(ts) - uint256(newest.startTs) < SafetyConstants.BUCKET_DURATION;
            if (sameDay || len >= SafetyConstants.MAX_DAILY_BUCKETS) {
                // Coalesce into the newest bucket. At the cap this keeps buys
                // non-reverting; the newest timestamp and the longer effective
                // lockup win for lock accounting.
                newest.amount += _toAmount(amount);
                if (ts > newest.startTs) newest.startTs = ts;
                if (lock32 > newest.lockupDuration) newest.lockupDuration = lock32;
            } else {
                ledger.buckets.push(LotBucket({
                    startTs: ts,
                    lockupDuration: lock32,
                    amount: _toAmount(amount)
                }));
            }
        }

        _recordCohort(ledger, now_, launchTs, amount);
    }

    /// @notice Credits an unlocked P2P transfer-in to the recipient's freeBalance.
    ///         Unlocked tokens keep their unlocked status (no surprise relock).
    /// @param ledger The wallet ledger (storage).
    /// @param amount Tokens received (must be > 0).
    function recordUnlockedTransferIn(WalletLedger storage ledger, uint256 amount) internal {
        if (amount == 0) revert ZeroAmount();
        ledger.freeBalance += amount;
    }

    // ------------------------------------------------------------------
    // Sell path
    // ------------------------------------------------------------------

    /// @notice View-only computation of the sellable balance matching
    ///         coalesceAndComputeSellable without mutating storage.
    /// @param ledger The wallet ledger (storage).
    /// @param now_ Current timestamp.
    /// @param tenure The wallet's passive TWAB tenure (seconds).
    /// @return sellable Currently sellable token amount.
    function previewSellable(
        WalletLedger storage ledger,
        uint256 now_,
        uint256 tenure
    ) internal view returns (uint256 sellable) {
        sellable = ledger.freeBalance;
        uint256 len = ledger.buckets.length;
        for (uint256 i = 0; i < len; i++) {
            LotBucket storage bucket = ledger.buckets[i];
            uint256 bLock = uint256(bucket.lockupDuration);
            uint256 bRamp = TwabLib.computeEffectiveRampDuration(bLock, tenure);
            uint256 unlockStart = uint256(bucket.startTs) + bLock;
            uint256 unlockEnd = unlockStart + bRamp;
            if (now_ >= unlockEnd) {
                sellable += uint256(bucket.amount);
            } else if (now_ > unlockStart) {
                sellable += (uint256(bucket.amount) * (now_ - unlockStart)) / bRamp;
            }
        }
    }

    /// @notice Coalesces fully matured buckets into freeBalance and computes the
    ///         sellable balance under the per-bucket linear unlock ramp.
    ///
    ///         Each bucket unlocks linearly from 0% to 100% over
    ///         [startTs + bLock, startTs + bLock + bRamp), where bLock is the
    ///         bucket's own hard lock and bRamp is the tenure-shortened ramp for
    ///         that lock. Before the lockup ends nothing is sellable; once the
    ///         full window elapses the bucket matures into freeBalance (bounded
    ///         loop <= 32).
    /// @param ledger The wallet ledger (storage).
    /// @param now_ Current timestamp.
    /// @param tenure The wallet's passive TWAB tenure (seconds).
    /// @return result Sellable balance and bucket count considered.
    function coalesceAndComputeSellable(
        WalletLedger storage ledger,
        uint256 now_,
        uint256 tenure
    ) internal returns (SellableResult memory result) {
        uint256 matured = 0;
        uint256 sellable = ledger.freeBalance;
        uint256 len = ledger.buckets.length;

        for (uint256 i = 0; i < len; ) {
            LotBucket storage bucket = ledger.buckets[i];
            uint256 bLock = uint256(bucket.lockupDuration);
            uint256 bRamp = TwabLib.computeEffectiveRampDuration(bLock, tenure);
            uint256 unlockStart = uint256(bucket.startTs) + bLock;
            uint256 unlockEnd = unlockStart + bRamp;

            if (now_ >= unlockEnd) {
                // Matured: coalesce into freeBalance, then shift out the bucket.
                matured += bucket.amount;
                _removeBucket(ledger, i);
                len = ledger.buckets.length;
                continue;
            }

            result.bucketsConsidered++;
            if (now_ > unlockStart) {
                uint256 elapsed = now_ - unlockStart;
                sellable += (uint256(bucket.amount) * elapsed) / bRamp;
            }
            // Else: still hard-locked, contributes nothing.
            i++;
        }

        ledger.freeBalance += matured;
        // Matured buckets coalesced on THIS tx are already unlocked: include
        // them in sellable so the caller can sell them in the same transaction.
        result.sellable = sellable + matured;
    }

    /// @notice Consumes balance for a sell: freeBalance first, then oldest-first
    ///         ramped buckets, with Passes 2 and 3 sharing one 16-bucket budget
    ///         so a single sell never exceeds MAX_BUCKETS_PER_SELL buckets.
    ///         Open Boost claim-window cohorts are only touched in a second
    ///         bucket pass when other unlocked balance is insufficient.
    ///         Afterwards the tracked Boost cohort balances are reduced by the
    ///         EXCESS of the active cohort ledger over the wallet's remaining
    ///         token balance (oldest active non-open-window cohorts first;
    ///         open-window cohorts are reduced, marked forfeited, and their
    ///         epoch ids returned for forfeit routing to T1 only when the
    ///         excess still requires it), so the cohort ledger never claims
    ///         more tokens than the wallet actually holds.
    /// @param ledger The wallet ledger (storage).
    /// @param amount Tokens to consume (must be <= sellable).
    /// @param sellable Sellable balance from coalesceAndComputeSellable.
    /// @param now_ Current timestamp.
    /// @param tenure The wallet's passive TWAB tenure (seconds).
    /// @param boostWindowOpenStart Start of the currently open Boost claim window.
    /// @param boostWindowOpenEnd End of the currently open Boost claim window.
    /// @return result Consumption breakdown and forfeited cohort epoch ids.
    function consumeForSell(
        WalletLedger storage ledger,
        uint256 amount,
        uint256 sellable,
        uint256 now_,
        uint256 tenure,
        uint256 boostWindowOpenStart,
        uint256 boostWindowOpenEnd
    ) internal returns (ConsumeResult memory result) {
        if (amount > sellable) revert InsufficientSellable();

        uint256 remaining = amount;

        // Pass 1: freeBalance first.
        uint256 fromFree = remaining > ledger.freeBalance ? ledger.freeBalance : remaining;
        ledger.freeBalance -= fromFree;
        remaining -= fromFree;
        result.consumed = fromFree;

        // One shared bucket budget across both passes so a single sell never
        // consumes more than MAX_BUCKETS_PER_SELL (16) buckets in total.
        uint256 bucketBudget = SafetyConstants.MAX_BUCKETS_PER_SELL;

        // Pass 2: oldest-first non-window ramped buckets, bounded to 16.
        (uint256 left, uint256 used, uint256 bucketsUsed) = _consumeBuckets(
            ledger, remaining, now_, tenure,
            boostWindowOpenStart, boostWindowOpenEnd, true, bucketBudget
        );
        result.consumed += used;
        remaining = left;
        bucketBudget -= bucketsUsed;

        // Pass 3: open-window buckets only when other balance was
        // insufficient, bounded by the budget Pass 2 did not use.
        if (remaining > 0 && bucketBudget > 0) {
            (left, used, bucketsUsed) = _consumeBuckets(
                ledger, remaining, now_, tenure,
                boostWindowOpenStart, boostWindowOpenEnd, false, bucketBudget
            );
            result.consumed += used;
            remaining = left;
        }

        if (remaining > 0) revert InsufficientSellable();

        // Pass 4: reduce tracked Boost cohort balances by the EXCESS of the
        // active cohort ledger over the wallet's remaining token balance, so
        // the cohort ledger never claims more tokens than the wallet holds.
        _reduceCohortBalances(ledger, now_, result);
    }

    // ------------------------------------------------------------------
    // Boost cohort accessors
    // ------------------------------------------------------------------

    /// @notice Returns the remaining amount of the Boost cohort with the given
    ///         epoch id, searching all 13 ring slots.
    /// @param ledger The wallet ledger (storage).
    /// @param epochId Monotonic Boost epoch id.
    /// @return amount Remaining cohort amount (zero if unused or forfeited).
    function getCohortAmount(WalletLedger storage ledger, uint256 epochId)
        internal
        view
        returns (uint256 amount)
    {
        if (epochId > type(uint32).max) return 0;
        // casting to 'uint32' is safe because epochId is bounded by the check
        // above.
        // forge-lint: disable-next-line(unsafe-typecast)
        uint32 target = uint32(epochId);
        uint256 count = ledger.cohortCount;
        for (uint256 i; i < count; i++) {
            BoostCohort storage cohort = ledger.cohorts[i];
            if (cohort.epochId == target && !cohort.forfeited) {
                return cohort.amount;
            }
        }
    }

    /// @notice Marks the Boost cohort with the given epoch id as forfeited
    ///         (share routes to T1), searching all 13 ring slots.
    /// @param ledger The wallet ledger (storage).
    /// @param epochId Monotonic Boost epoch id.
    function markCohortForfeited(WalletLedger storage ledger, uint256 epochId) internal {
        if (epochId > type(uint32).max) return;
        // casting to 'uint32' is safe because epochId is bounded by the check
        // above.
        // forge-lint: disable-next-line(unsafe-typecast)
        uint32 target = uint32(epochId);
        uint256 count = ledger.cohortCount;
        for (uint256 i; i < count; i++) {
            BoostCohort storage cohort = ledger.cohorts[i];
            if (cohort.epochId == target) {
                cohort.forfeited = true;
                cohort.amount = 0;
                return;
            }
        }
    }

    // ------------------------------------------------------------------
    // Internals
    // ------------------------------------------------------------------

    /// @dev Consumes up to `remaining` from buckets, oldest-first, bounded to
    ///      `bucketBudget` buckets (the caller shares one MAX_BUCKETS_PER_SELL
    ///      budget across passes). When `skipWindow` is true, buckets whose
    ///      cohort sits in an open claim window are skipped; when false, window
    ///      buckets are consumed too. Tracked Boost cohort balances are
    ///      reduced separately by _reduceCohortBalances after bucket consumption.
    /// @return left Tokens still needed.
    /// @return consumed Tokens taken from buckets.
    /// @return bucketsUsed Buckets consumed in this pass (for the shared budget).
    function _consumeBuckets(
        WalletLedger storage ledger,
        uint256 remaining,
        uint256 now_,
        uint256 tenure,
        uint256 boostWindowOpenStart,
        uint256 boostWindowOpenEnd,
        bool skipWindow,
        uint256 bucketBudget
    ) private returns (uint256 left, uint256 consumed, uint256 bucketsUsed) {
        left = remaining;
        consumed = 0;
        bucketsUsed = 0;
        uint256 len = ledger.buckets.length;

        for (uint256 i = 0; i < len && left > 0
            && bucketsUsed < bucketBudget; )
        {
            LotBucket storage bucket = ledger.buckets[i];
            uint256 start = uint256(bucket.startTs);
            uint256 bLock = uint256(bucket.lockupDuration);
            uint256 bRamp = TwabLib.computeEffectiveRampDuration(bLock, tenure);
            uint256 unlockStart = start + bLock;
            uint256 unlockEnd = unlockStart + bRamp;
            if (now_ >= unlockEnd) {
                // Matured leftovers (coalesced above) should not exist here.
                i++;
                continue;
            }

            bool inWindow = boostWindowOpenEnd > boostWindowOpenStart
                && now_ >= boostWindowOpenStart
                && now_ < boostWindowOpenEnd
                && _cohortWindowMatches(start, boostWindowOpenStart, boostWindowOpenEnd);
            if (inWindow && skipWindow) {
                i++;
                continue;
            }

            uint256 elapsed = now_ > unlockStart ? now_ - unlockStart : 0;
            uint256 ramped = elapsed == 0 ? 0 : (uint256(bucket.amount) * elapsed) / bRamp;
            uint256 take = ramped > left ? left : ramped;
            if (take == 0) {
                i++;
                continue;
            }

            bucket.amount -= _toAmount(take);
            consumed += take;
            left -= take;
            bucketsUsed++;

            if (bucket.amount == 0) {
                _removeBucket(ledger, i);
                len = ledger.buckets.length;
            } else {
                i++;
            }
        }
    }

    /// @dev Records a buy into the wallet's current Boost cohort, keyed by the
    ///      monotonic epoch (now - launchTs) / BOOST_COHORT_DURATION. If the
    ///      most recently written ring slot already matches this epoch and is
    ///      not forfeited its amount grows; otherwise the ring advances and a
    ///      fresh epoch slot is opened.
    function _recordCohort(
        WalletLedger storage ledger,
        uint256 now_,
        uint256 launchTs,
        uint256 amount
    ) private {
        // casting to 'uint32' is safe because the epoch index (elapsed
        // seconds / 30 days) stays far below uint32 max for any plausible
        // launch-to-now span (it would take hundreds of millions of years).
        // forge-lint: disable-next-line(unsafe-typecast)
        uint32 epochId = uint32((now_ - launchTs) / SafetyConstants.BOOST_COHORT_DURATION);
        uint48 cohortEndTs = _toTime(
            launchTs + (uint256(epochId) + 1) * SafetyConstants.BOOST_COHORT_DURATION
        );

        if (ledger.cohortCount > 0) {
            // The newest written slot sits one step behind the ring cursor.
            uint256 lastIndex = (uint256(ledger.cohortRingIndex)
                + SafetyConstants.MAX_BOOST_COHORTS - 1) % SafetyConstants.MAX_BOOST_COHORTS;
            BoostCohort storage active = ledger.cohorts[lastIndex];
            if (!active.forfeited && active.epochId == epochId) {
                active.amount = _toCohortAmount(uint256(active.amount) + amount);
                return;
            }
        }

        uint256 ringIndex = uint256(ledger.cohortRingIndex);
        ledger.cohorts[ringIndex] = BoostCohort({
            epochId: epochId,
            cohortEndTs: cohortEndTs,
            amount: _toCohortAmount(amount),
            forfeited: false
        });
        ledger.cohortRingIndex =
            // casting to 'uint8' is safe because the modulo by 13 keeps the
            // value in [0, 12], well within uint8 range.
            // forge-lint: disable-next-line(unsafe-typecast)
            uint8((ringIndex + 1) % SafetyConstants.MAX_BOOST_COHORTS);
        if (ledger.cohortCount < SafetyConstants.MAX_BOOST_COHORTS) ledger.cohortCount++;
    }

    /// @dev Reduces tracked Boost cohort balances down to the wallet's
    ///      remaining token balance. Excess = total active cohort balance minus
    ///      the remaining token balance (freeBalance plus all active bucket
    ///      amounts), and only that excess is reduced. Pass A reduces the
    ///      oldest active cohorts whose 48h claim window is NOT open. Pass B
    ///      (only when excess remains after Pass A) reduces cohorts whose claim
    ///      window is currently open to zero, marks each touched one forfeited,
    ///      and records its epoch id in the result forfeit list for routing to
    ///      T1. Because unlocked P2P transfers inflate freeBalance without
    ///      opening cohorts, selling them yields zero excess, so an open-window
    ///      Boost cohort is never forfeited just to match a balance the wallet
    ///      already holds elsewhere; the invariant totalCohorts <=
    ///      remainingBalance still holds after every sell.
    function _reduceCohortBalances(
        WalletLedger storage ledger,
        uint256 now_,
        ConsumeResult memory result
    ) private {
        // Total remaining token balance after consumption: the O(1)
        // freeBalance plus every active bucket amount (bounded loop <= 32).
        uint256 remainingBalance = ledger.freeBalance;
        uint256 bucketLen = ledger.buckets.length;
        for (uint256 i = 0; i < bucketLen; i++) {
            remainingBalance += ledger.buckets[i].amount;
        }

        // Total active (non-forfeited) cohort balance (bounded loop <= 13).
        uint256 totalCohorts = 0;
        uint256 count = ledger.cohortCount;
        for (uint256 i = 0; i < count; i++) {
            BoostCohort storage cohort = ledger.cohorts[i];
            if (!cohort.forfeited) totalCohorts += cohort.amount;
        }

        // Only the excess of the cohort ledger over the remaining balance is
        // reduced; when the wallet still holds at least as many tokens as the
        // cohorts track, every cohort stays intact.
        uint256 remaining = totalCohorts > remainingBalance ? totalCohorts - remainingBalance : 0;
        if (remaining == 0) return;

        // Pass A: oldest active non-open-window cohorts first.
        for (uint256 round = 0; round < SafetyConstants.MAX_BOOST_COHORTS && remaining > 0; round++) {
            uint256 bestIdx = type(uint256).max;
            uint32 bestEpoch = 0;
            for (uint256 i; i < count; i++) {
                BoostCohort storage candidate = ledger.cohorts[i];
                if (candidate.forfeited || candidate.amount == 0) continue;
                if (_isClaimWindowOpen(uint256(candidate.cohortEndTs), now_)) continue;
                if (bestIdx == type(uint256).max || candidate.epochId < bestEpoch) {
                    bestIdx = i;
                    bestEpoch = candidate.epochId;
                }
            }
            if (bestIdx == type(uint256).max) break;
            BoostCohort storage cohort = ledger.cohorts[bestIdx];
            uint256 take = remaining > uint256(cohort.amount) ? uint256(cohort.amount) : remaining;
            cohort.amount = _toCohortAmount(uint256(cohort.amount) - take);
            remaining -= take;
        }

        // Pass B: cohorts whose 48h claim window is currently open are
        // forfeited, but only while excess from the pass above remains.
        if (remaining > 0) {
            for (uint256 i; i < count; i++) {
                BoostCohort storage cohort = ledger.cohorts[i];
                if (cohort.forfeited || cohort.amount == 0) continue;
                if (!_isClaimWindowOpen(uint256(cohort.cohortEndTs), now_)) continue;
                uint256 take = remaining > uint256(cohort.amount) ? uint256(cohort.amount) : remaining;
                remaining -= take;
                cohort.forfeited = true;
                cohort.amount = 0;
                if (result.forfeitCount < 16) {
                    result.forfeitCohortIds[result.forfeitCount++] = cohort.epochId;
                }
            }
        }
    }

    /// @dev True when `now_` falls inside the 48h claim window that opens
    ///      BOOST_ANNIVERSARY after the cohort window closes.
    function _isClaimWindowOpen(uint256 cohortEndTs, uint256 now_) private pure returns (bool) {
        uint256 windowStart = cohortEndTs + SafetyConstants.BOOST_ANNIVERSARY;
        return now_ >= windowStart && now_ < windowStart + SafetyConstants.BOOST_CLAIM_WINDOW;
    }

    /// @dev True when the open window aligns with the anniversary of the cohort
    ///      that started at `bucketStartTs` (window opens 365d after cohort close).
    function _cohortWindowMatches(
        uint256 bucketStartTs,
        uint256 windowStart,
        uint256 windowEnd
    ) private pure returns (bool) {
        uint256 expectedStart = bucketStartTs + SafetyConstants.BOOST_COHORT_DURATION
            + SafetyConstants.BOOST_ANNIVERSARY;
        return windowStart <= expectedStart && expectedStart < windowEnd;
    }

    /// @dev Removes the bucket at index i, preserving oldest-first order.
    function _removeBucket(WalletLedger storage ledger, uint256 i) private {
        LotBucket[] storage buckets = ledger.buckets;
        uint256 len = buckets.length;
        for (uint256 j = i; j + 1 < len; j++) {
            buckets[j] = buckets[j + 1];
        }
        buckets.pop();
    }

    /// @dev Narrows a token amount into the 176-bit bucket field.
    function _toAmount(uint256 amount) private pure returns (uint176) {
        // The revert below is a field-capacity guard, not a loop check: it
        // rejects amounts that cannot fit the bucket field at all.
        // forge-lint: disable-next-line(require-revert-in-loop)
        if (amount > type(uint176).max) revert ZeroAmount();
        // casting to 'uint176' is safe because amount is bounded by the check
        // above.
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint176(amount);
    }

    /// @dev Narrows an effective lockup into the 32-bit bucket field, reverting
    ///      InvalidLockupDuration when outside [MIN_LOCKUP, MAX_LOCKUP].
    function _toLockup(uint256 lockup) private pure returns (uint32) {
        // The revert below is a field-capacity guard, not a loop check: it
        // rejects lockups outside the protocol's frozen bounds.
        // forge-lint: disable-next-line(require-revert-in-loop)
        if (lockup < SafetyConstants.MIN_LOCKUP || lockup > SafetyConstants.MAX_LOCKUP) {
            revert InvalidLockupDuration();
        }
        // casting to 'uint32' is safe because lockup is bounded by MAX_LOCKUP
        // (14 days) checked above.
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint32(lockup);
    }

    /// @dev Narrows a token amount into the 168-bit cohort field.
    function _toCohortAmount(uint256 amount) private pure returns (uint168) {
        // The revert below is a field-capacity guard, not a loop check: it
        // rejects amounts that cannot fit the cohort field at all.
        // forge-lint: disable-next-line(require-revert-in-loop)
        if (amount > type(uint168).max) revert CohortAmountOverflow();
        // casting to 'uint168' is safe because amount is bounded by the check
        // above.
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint168(amount);
    }

    /// @dev Narrows a timestamp into the 48-bit field.
    function _toTime(uint256 ts) private pure returns (uint48) {
        if (ts > type(uint48).max) revert ZeroAmount();
        // casting to 'uint48' is safe because ts is bounded by the check above.
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint48(ts);
    }
}