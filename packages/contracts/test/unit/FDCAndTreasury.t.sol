// packages/contracts/test/unit/FDCAndTreasury.t.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";

import {SafetyConstants} from "../../src/libraries/SafetyConstants.sol";
import {FeeDisbursementContract} from "../../src/treasury/FeeDisbursementContract.sol";
import {AutonomousTreasury} from "../../src/treasury/AutonomousTreasury.sol";
import {ProtocolHarness} from "../mocks/ProtocolHarness.sol";

/// @title FDCAndTreasuryTest
/// @notice Unit tests covering the keyless FeeDisbursementContract (6-month Creator
///         Fee Window taper 6000..1000 -> 0 bps, ETH-only creator payout, pull
///         withdrawCreatorEth, permissionless addSealedLiquidity >= 0.05 ETH and
///         TWAP guard) and keyless AutonomousTreasury (T1 forfeit receipt, T2
///         circuit breaker >3x 24h avg & >= 1 ETH pausing T1 outflows only for 1h,
///         and T3 permissionless 50/50 buyback-burn + sealed LP with 1h cooldown).
contract FDCAndTreasuryTest is ProtocolHarness {
    using PoolIdLibrary for PoolKey;

    function test_creatorFeeWindowSixMonthTaperAndEthOnlyPayout() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Micro);
        address[] memory buyers = graduateCurve(s);
        PoolKey memory key = v4PoolKey(address(s.token));

        uint256 gradTs = s.fdc.graduationTimestamp();
        assertGt(gradTs, 0);

        // Verify exact 6-month Creator Fee Window taper schedule.
        assertEq(s.fdc.currentCreatorFeeWindowBps(), 6000);
        vm.warp(gradTs + 30 days);
        assertEq(s.fdc.currentCreatorFeeWindowBps(), 5000);
        vm.warp(gradTs + 60 days);
        assertEq(s.fdc.currentCreatorFeeWindowBps(), 4000);
        vm.warp(gradTs + 90 days);
        assertEq(s.fdc.currentCreatorFeeWindowBps(), 3000);
        vm.warp(gradTs + 120 days);
        assertEq(s.fdc.currentCreatorFeeWindowBps(), 2000);
        vm.warp(gradTs + 150 days);
        assertEq(s.fdc.currentCreatorFeeWindowBps(), 1000);
        vm.warp(gradTs + 180 days);
        assertEq(s.fdc.currentCreatorFeeWindowBps(), 0);

        // Return to Month 0 (6000 bps) in a fresh suite to test collect() + ETH-only creator withdraw.
        Suite memory s2 =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Micro);
        address[] memory buyers2 = graduateCurve(s2);
        PoolKey memory key2 = v4PoolKey(address(s2.token));

        // Generate real V4 swap fees on the pool (both buys and sells).
        vm.prank(alice);
        v4Router.buyExactEth{value: 0.05 ether}(key2, 1, alice);

        vm.warp(block.timestamp + 2 * SafetyConstants.DEFAULT_LOCKUP + 1);
        address seller = buyers2[0];
        uint256 sellAmt = s2.token.balanceOf(seller) / 4;
        vm.startPrank(seller);
        s2.token.approve(address(v4Router), sellAmt);
        v4Router.sellExactTokens(key2, sellAmt, 1, seller);
        vm.stopPrank();

        // Permissionless collect() claims V4 LP fees, swaps token fees to ETH, and credits
        // creatorClaimableEth (never transfers tokens to creator!).
        uint256 creatorTokBefore = s2.token.balanceOf(creatorPayout);
        vm.prank(bob);
        s2.fdc.collect(1);

        uint256 claimable = s2.fdc.creatorEthBalance();
        assertGt(claimable, 0);
        assertEq(s2.token.balanceOf(creatorPayout), creatorTokBefore); // Creator NEVER receives tokens!

        // Pull withdrawal sends ETH to creatorPayoutAddress.
        uint256 payoutBefore = creatorPayout.balance;
        vm.prank(creatorPayout);
        s2.fdc.withdrawCreatorEth();
        assertEq(creatorPayout.balance - payoutBefore, claimable);
        assertEq(s2.fdc.creatorEthBalance(), 0);

        // Suppress unused warnings.
        assertGt(buyers.length, 0);
        assertTrue(key.fee == SafetyConstants.V4_POOL_FEE);
    }

    function test_fdcAddSealedLiquidityIncreasesSealedV4Liquidity() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Micro);
        graduateCurve(s);
        PoolKey memory key = v4PoolKey(address(s.token));

        // Ensure TWAP has at least two observations and spot == TWAP.
        vm.warp(block.timestamp + 60);
        vm.prank(alice);
        v4Router.buyExactEth{value: 0.01 ether}(key, 1, alice);
        vm.warp(block.timestamp + 600);

        (,,,, uint128 liqBefore,) = s.lpAdapter.position();

        // Fund FDC POL with >= 0.05 ETH (if not already above threshold).
        if (s.fdc.polEthBalance() < 0.08 ether) {
            s.fdc.depositPolEth{value: 0.08 ether}();
        }
        uint256 polBefore = s.fdc.polEthBalance();
        assertGe(polBefore, SafetyConstants.FDC_MIN_ACTION_ETH);

        // Permissionless addSealedLiquidity swaps 50% ETH to tokens + paired deposit-only add.
        vm.prank(bob);
        s.fdc.addSealedLiquidity(1, 1);

        (,,,, uint128 liqAfter,) = s.lpAdapter.position();
        assertGt(liqAfter, liqBefore);
        // Any tiny unused ETH dust swept back by PositionManager returns to polEthBalance (< 0.05 ETH floor).
        assertLt(s.fdc.polEthBalance(), SafetyConstants.FDC_MIN_ACTION_ETH);
        assertLt(s.fdc.polEthBalance(), polBefore / 100);

        // Calling again with < 0.05 ETH reverts BelowActionFloor.
        vm.prank(bob);
        vm.expectRevert(FeeDisbursementContract.BelowActionFloor.selector);
        s.fdc.addSealedLiquidity(1, 1);
    }

    function test_autonomousTreasuryT3BuybackBurnAndSealedLpAndCooldown() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Micro);
        graduateCurve(s);
        PoolKey memory key = v4PoolKey(address(s.token));

        // Seed TWAP observations.
        vm.warp(block.timestamp + 60);
        vm.prank(alice);
        v4Router.buyExactEth{value: 0.01 ether}(key, 1, alice);
        vm.warp(block.timestamp + 600);

        // Fund T1 treasury directly (keyless forfeit/fee destination).
        (bool ok,) = address(s.treasury).call{value: 0.1 ether}("");
        assertTrue(ok);
        uint256 t1BalBefore = address(s.treasury).balance;
        assertGe(t1BalBefore, SafetyConstants.T1_MIN_ACTION_ETH);

        uint256 supplyBefore = s.token.totalSupply();
        uint256 fdcPolBefore = s.fdc.polEthBalance();

        // Zero minTokensBurned reverts ZeroAmount.
        vm.prank(bob);
        vm.expectRevert(AutonomousTreasury.ZeroAmount.selector);
        s.treasury.executeTreasuryAction(0);

        // Execute permissionless T3: 50% buyback-burn + 50% POL deposit to FDC!
        vm.prank(bob);
        s.treasury.executeTreasuryAction(1);

        assertLt(s.token.totalSupply(), supplyBefore); // 50% bought back and burned!
        assertGt(s.fdc.polEthBalance(), fdcPolBefore); // 50% forwarded to FDC POL!

        // Re-funding and calling immediately reverts CooldownActive (1h cooldown).
        (bool ok2,) = address(s.treasury).call{value: 0.1 ether}("");
        assertTrue(ok2);
        vm.prank(bob);
        vm.expectRevert(AutonomousTreasury.CooldownActive.selector);
        s.treasury.executeTreasuryAction(1);

        // After 1 hour cooldown, executes again cleanly.
        vm.warp(block.timestamp + SafetyConstants.T1_ACTION_COOLDOWN + 1);
        vm.prank(bob);
        s.treasury.executeTreasuryAction(1);
    }

    function test_t2CircuitBreakerPausesOnlyT1OutflowsNeverTrading() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Micro);
        address[] memory buyers = graduateCurve(s);
        PoolKey memory key = v4PoolKey(address(s.token));
        bytes32 pid = PoolId.unwrap(key.toId());

        // Unlock curve buyers so we can generate a > 1 ETH rolling 1h sell spike.
        vm.warp(block.timestamp + 2 * SafetyConstants.DEFAULT_LOCKUP + 1);

        // Drive multiple sells across distinct unlocked buyers (each <= 3% impact) summing > 1 ETH.
        uint256 totalSoldEth = 0;
        for (uint256 i = 0; i < buyers.length && totalSoldEth < 1.2 ether; i++) {
            address seller = buyers[i];
            uint256 bal = s.token.balanceOf(seller);
            if (bal == 0) continue;
            uint256 chunk = bal / 4;
            if (chunk == 0) continue;

            vm.startPrank(seller);
            s.token.approve(address(v4Router), chunk);
            uint256 ethOut = v4Router.sellExactTokens(key, chunk, 1, seller);
            vm.stopPrank();
            totalSoldEth += ethOut;
            vm.warp(block.timestamp + 10);
        }

        (uint256 vol1h,, uint256 avg24h) = hook.getSellVolumeStats(pid);
        assertGe(vol1h, SafetyConstants.T2_MIN_SELL_VOL_1H);
        assertGt(vol1h, avg24h * SafetyConstants.T2_VOLUME_MULTIPLIER);

        // Poke T2 circuit breaker -> latches for 1 hour!
        assertTrue(s.treasury.pokeCircuitBreaker());
        assertTrue(s.treasury.isCircuitBreakerActive());

        // T1 outflows are paused during the 1h T2 window.
        (bool ok,) = address(s.treasury).call{value: 0.1 ether}("");
        assertTrue(ok);
        vm.prank(bob);
        vm.expectRevert(AutonomousTreasury.CircuitBreakerActive.selector);
        s.treasury.executeTreasuryAction(1);

        // CRITICAL INVARIANT: T2 NEVER blocks user buys, sells, or P2P transfers!
        vm.prank(alice);
        uint256 bought = v4Router.buyExactEth{value: 0.01 ether}(key, 1, alice);
        assertGt(bought, 0);

        address lastSeller = buyers[buyers.length - 1];
        uint256 sBal = s.token.balanceOf(lastSeller);
        if (sBal > 0) {
            vm.startPrank(lastSeller);
            s.token.approve(address(v4Router), sBal / 5);
            uint256 sold = v4Router.sellExactTokens(key, sBal / 5, 1, lastSeller);
            vm.stopPrank();
            assertGt(sold, 0);
        }

        // After 1 hour, T2 auto-expires and T1 outflows resume cleanly!
        vm.warp(block.timestamp + SafetyConstants.T2_BREAKER_DURATION + 1);
        assertFalse(s.treasury.isCircuitBreakerActive());
    }
}
