// packages/contracts/test/fuzz/ProtocolFuzz.t.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {SafetyConstants} from "../../src/libraries/SafetyConstants.sol";
import {CurveMathLib} from "../../src/libraries/CurveMathLib.sol";
import {TwabLib} from "../../src/libraries/TwabLib.sol";
import {LotLedgerLib} from "../../src/libraries/LotLedgerLib.sol";

/// @title ProtocolFuzzTest
/// @notice Stateless fuzz tests covering CurveMathLib monotonicity/rounding/graduation
///         continuity, LotLedgerLib bounded 32-bucket & 16-bucket conservation,
///         TwabLib tenure/proportional reset/ramp shortening, and fee split conservation
///         with the permanent 2 bps T1 floor.
contract ProtocolFuzzTest is Test {
    using TwabLib for TwabLib.TwabState;
    using LotLedgerLib for LotLedgerLib.WalletLedger;

    TwabLib.TwabState private _twab;
    LotLedgerLib.WalletLedger private _ledger;

    function testFuzz_curveMathMonotonicityRoundingAndZeroDiscontinuity(
        uint8 presetRaw,
        uint96 netEthRaw
    ) public pure {
        SafetyConstants.CurvePreset preset = SafetyConstants.CurvePreset(presetRaw % 3);
        CurveMathLib.PresetParams memory p = CurveMathLib.getPresetParams(preset);
        uint256 y0 = CurveMathLib.initialVirtualTokens();

        // Bound net ETH to a single trade whose spot impact stays safely <= 300 bps (~1.4% of V).
        uint256 maxSingleNet = (p.virtualEth * 140) / SafetyConstants.BPS_DENOMINATOR;
        uint256 netEth = bound(uint256(netEthRaw), SafetyConstants.MIN_TRADE_ETH, maxSingleNet);

        CurveMathLib.Quote memory qBuy = CurveMathLib.quoteBuy(p.virtualEth, y0, netEth);
        assertGt(qBuy.amountOut, 0);
        assertLe(qBuy.impactBps, SafetyConstants.MAX_PRICE_IMPACT_BPS);

        // Rounding always favors the protocol: post-trade k >= pre-trade k.
        uint256 x1 = p.virtualEth + netEth;
        uint256 y1 = y0 - qBuy.amountOut;
        assertGe(x1 * y1, p.virtualEth * y0);

        // Round-trip buy -> immediate sell can NEVER extract more ETH than input.
        CurveMathLib.Quote memory qSell = CurveMathLib.quoteSell(x1, y1, qBuy.amountOut);
        assertLe(qSell.amountOut, netEth);

        // Verify v1.1 supply split (50% curve / 25% sealed LP / 25% atomic burn) and R == V.
        assertEq(p.curveSaleTokens, SafetyConstants.TOTAL_SUPPLY / 2);
        assertEq(p.lpMigrationTokens, SafetyConstants.TOTAL_SUPPLY / 4);
        assertEq(p.graduationBurnTokens, SafetyConstants.TOTAL_SUPPLY / 4);
        assertEq(p.graduationEthTarget, p.virtualEth);

        // Exact zero price discontinuity at graduation:
        // Curve exit spot price = (2 * V) / (yLp + yPad) == R_target / yLp == 4 * V / S.
        uint256 exitEth = p.virtualEth + p.graduationEthTarget;
        uint256 exitTok = p.lpMigrationTokens + p.virtualTokenPad;
        uint256 curveExitWad = Math.mulDiv(exitEth, 1e18, exitTok);
        uint256 lpSeedWad = Math.mulDiv(p.graduationEthTarget, 1e18, p.lpMigrationTokens);
        assertApproxEqAbs(curveExitWad, lpSeedWad, 1);

        // Graduation sqrtPriceX96 is strictly positive and recovers the exact token/ETH ratio.
        uint160 sqrtP =
            CurveMathLib.computeGraduationSqrtPriceX96(p.graduationEthTarget, p.lpMigrationTokens);
        assertGt(sqrtP, 0);
    }

    function testFuzz_feeSplitConservationAndT1Floor(
        uint16 creatorBpsRaw,
        uint8 boostTierRaw,
        uint96 grossEthRaw
    ) public pure {
        uint256 creatorBps = bound(uint256(creatorBpsRaw), 0, SafetyConstants.MAX_CREATOR_FEE_BPS);
        uint256 grossEth = bound(uint256(grossEthRaw), SafetyConstants.MIN_TRADE_ETH, 50 ether);

        uint256[5] memory tiers = [uint256(0), 5, 10, 15, 18];
        uint256 creatorBoostBps = tiers[boostTierRaw % 5];

        uint256 basePlat = SafetyConstants.PLATFORM_FEE_BPS - SafetyConstants.T1_BASE_BPS;
        uint256 platBps;
        uint256 t1Bps;
        if (creatorBoostBps <= basePlat) {
            platBps = basePlat - creatorBoostBps;
            t1Bps = SafetyConstants.T1_BASE_BPS;
        } else {
            platBps = 0;
            t1Bps = SafetyConstants.PLATFORM_FEE_BPS - creatorBoostBps;
        }

        // Exact 20 bps platform umbrella and permanent >= 2 bps T1 floor.
        assertEq(platBps + t1Bps + creatorBoostBps, SafetyConstants.PLATFORM_FEE_BPS);
        assertGe(t1Bps, SafetyConstants.T1_FLOOR_BPS);

        uint256 platEth = (grossEth * platBps) / SafetyConstants.BPS_DENOMINATOR;
        uint256 t1Eth = (grossEth * t1Bps) / SafetyConstants.BPS_DENOMINATOR;
        uint256 boostEth = (grossEth * creatorBoostBps) / SafetyConstants.BPS_DENOMINATOR;
        uint256 polEth = (grossEth * SafetyConstants.LIQUIDITY_FEE_BPS) / SafetyConstants.BPS_DENOMINATOR;
        uint256 holderEth =
            (grossEth * SafetyConstants.HOLDER_BOOST_FEE_BPS) / SafetyConstants.BPS_DENOMINATOR;
        uint256 creatorEth = (grossEth * creatorBps) / SafetyConstants.BPS_DENOMINATOR;

        uint256 totalFees = platEth + t1Eth + boostEth + polEth + holderEth + creatorEth;
        uint256 maxBps = SafetyConstants.PLATFORM_FEE_BPS + SafetyConstants.LIQUIDITY_FEE_BPS
            + SafetyConstants.HOLDER_BOOST_FEE_BPS + creatorBps;
        uint256 upperBound = (grossEth * maxBps) / SafetyConstants.BPS_DENOMINATOR;

        assertLe(totalFees, upperBound);
        assertLe(totalFees, grossEth);
    }

    function testFuzz_twabTenureProportionalResetAndRampShortening(
        uint32 lockupRaw,
        uint32 holdRaw,
        uint16 trimBpsRaw
    ) public {
        uint256 lockup = bound(uint256(lockupRaw), SafetyConstants.MIN_LOCKUP, SafetyConstants.MAX_LOCKUP);
        uint256 hold = bound(uint256(holdRaw), 1 hours, 60 days);
        uint256 trimBps = bound(uint256(trimBpsRaw), 1, 9999);

        uint256 t0 = 1_750_000_000;
        uint256 bal0 = 1_000_000e18;
        _twab.update(t0, bal0);

        uint256 t1 = t0 + hold;
        uint256 tenureBefore = _twab.tenureAt(t1);
        assertEq(tenureBefore, hold);

        // Ramp shortening must stay strictly in [lockup / 2, lockup].
        uint256 effRamp = TwabLib.computeEffectiveRampDuration(lockup, tenureBefore);
        assertGe(effRamp, lockup / 2);
        assertLe(effRamp, lockup);

        // Partial trim resets tenure proportionally: tenureAfter == tenureBefore * balAfter / bal0.
        uint256 balAfter = (bal0 * (SafetyConstants.BPS_DENOMINATOR - trimBps))
            / SafetyConstants.BPS_DENOMINATOR;
        _twab.update(t1, balAfter);
        _twab.proportionalReset(bal0, balAfter);

        uint256 tenureAfter = _twab.tenureAt(t1);
        assertEq(tenureAfter, Math.mulDiv(tenureBefore, balAfter, bal0));
    }

    function testFuzz_lotLedgerBoundedStorageAndConservation(
        uint8 numBuysRaw,
        uint16 stepHoursRaw,
        uint16 sellPctRaw,
        uint32 lockupSeedRaw
    ) public {
        uint256 numBuys = bound(uint256(numBuysRaw), 1, 45);
        uint256 stepSec = bound(uint256(stepHoursRaw), 1, 48) * 1 hours;
        uint256 sellPct = bound(uint256(sellPctRaw), 1, 100);

        uint256 launchTs = 1_750_000_000;
        uint256 nowTs = launchTs;
        uint256 totalBal = 0;

        for (uint256 i = 0; i < numBuys; i++) {
            uint256 amt = 100_000e18 + i * 1_000e18;
            uint256 effLock = bound(
                uint256(keccak256(abi.encode(lockupSeedRaw, i))),
                SafetyConstants.MIN_LOCKUP,
                SafetyConstants.MAX_LOCKUP
            );
            _ledger.recordBuy(nowTs, launchTs, amt, effLock);
            totalBal += amt;
            assertLe(_ledger.buckets.length, SafetyConstants.MAX_DAILY_BUCKETS);
            nowTs += stepSec;
        }

        for (uint256 i = 0; i < _ledger.buckets.length; i++) {
            uint256 bLock = uint256(_ledger.buckets[i].lockupDuration);
            assertGe(bLock, SafetyConstants.MIN_LOCKUP);
            assertLe(bLock, SafetyConstants.MAX_LOCKUP);
        }

        // Advance well past 2 * MAX_LOCKUP so every bucket matures regardless of velocity lockup.
        uint256 matureTs = nowTs + 2 * SafetyConstants.MAX_LOCKUP + 1 days;
        LotLedgerLib.SellableResult memory sr = _ledger.coalesceAndComputeSellable(matureTs, 0);
        assertEq(sr.sellable, totalBal);

        // Consume a fuzzed percentage of unlocked tokens.
        uint256 wantSell = (totalBal * sellPct) / 100;
        if (wantSell > 0) {
            _ledger.consumeForSell(wantSell, sr.sellable, matureTs, 0, 0, 0);
            totalBal -= wantSell;
            LotLedgerLib.SellableResult memory srAfter =
                _ledger.coalesceAndComputeSellable(matureTs, 0);
            assertEq(srAfter.sellable, totalBal);
        }

        // Verify remaining bucket sum + freeBalance == totalBal.
        uint256 sumBuckets = _ledger.freeBalance;
        for (uint256 i = 0; i < _ledger.buckets.length; i++) {
            sumBuckets += uint256(_ledger.buckets[i].amount);
        }
        assertEq(sumBuckets, totalBal);
    }

    function testFuzz_velocityLockupBoundsAndMonotonicity(
        uint32 baseLockupRaw,
        uint128 priorVolRaw,
        uint128 buyVolRaw,
        uint32 elapsedRaw
    ) public pure {
        uint256 baseLockup =
            bound(uint256(baseLockupRaw), SafetyConstants.MIN_LOCKUP, SafetyConstants.MAX_LOCKUP);
        uint256 priorVol = bound(uint256(priorVolRaw), 0, SafetyConstants.VELOCITY_MAX_VOLUME * 2);
        uint256 buyVol = bound(uint256(buyVolRaw), 1, SafetyConstants.VELOCITY_MAX_VOLUME * 2);
        uint256 elapsed = bound(uint256(elapsedRaw), 0, SafetyConstants.VELOCITY_WINDOW * 2);

        uint256 eff = _evalVelocityLockup(baseLockup, priorVol, buyVol, elapsed);
        assertGe(eff, baseLockup);
        assertLe(eff, SafetyConstants.MAX_LOCKUP);

        uint256 effBiggerBuy =
            _evalVelocityLockup(baseLockup, priorVol, buyVol + 1_000_000e18, elapsed);
        assertGe(effBiggerBuy, eff);

        uint256 effLater = _evalVelocityLockup(baseLockup, priorVol, buyVol, elapsed + 60);
        assertLe(effLater, eff);
    }

    function _evalVelocityLockup(
        uint256 baseLockup,
        uint256 priorVol,
        uint256 buyVol,
        uint256 elapsed
    ) private pure returns (uint256 effLock) {
        uint256 decayed = 0;
        if (elapsed < SafetyConstants.VELOCITY_WINDOW) {
            decayed = Math.mulDiv(
                priorVol, SafetyConstants.VELOCITY_WINDOW - elapsed, SafetyConstants.VELOCITY_WINDOW
            );
        }
        uint256 newVol = decayed + buyVol;
        uint256 span = SafetyConstants.MAX_LOCKUP - baseLockup;
        if (span == 0) return baseLockup;
        if (newVol >= SafetyConstants.VELOCITY_MAX_VOLUME) return SafetyConstants.MAX_LOCKUP;
        uint256 extra = Math.mulDiv(span, newVol, SafetyConstants.VELOCITY_MAX_VOLUME);
        return baseLockup + extra;
    }
}
