// packages/contracts/test/unit/BondingCurve.t.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {SafetyConstants} from "../../src/libraries/SafetyConstants.sol";
import {CurveMathLib} from "../../src/libraries/CurveMathLib.sol";
import {BondingCurve} from "../../src/core/BondingCurve.sol";
import {ProtocolHarness} from "../mocks/ProtocolHarness.sol";
import {RevertingEthReceiver, GasGriefingEthReceiver} from "../mocks/ProtocolMocks.sol";

/// @title BondingCurveTest
/// @notice Unit tests covering all 3 presets (Micro/Standard/Deep), exact ETH/burn fee
///         conservation, reverting and gas-griefing creator payout fallbacks, 3% price
///         impact cap, 0.0001 ETH dust floor, mandatory minOut > 0, excess ETH refund on
///         graduation, and zero price discontinuity at graduation.
contract BondingCurveTest is ProtocolHarness {
    function test_presetsAndExactGraduationTargets() public {
        Suite memory micro =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Micro);
        Suite memory std =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);
        Suite memory deep =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Deep);

        assertEq(micro.curve.virtualEthReserve(), 1.5 ether);
        assertEq(micro.curve.graduationTarget(), 6 ether);

        assertEq(std.curve.virtualEthReserve(), 3 ether);
        assertEq(std.curve.graduationTarget(), 12 ether);

        assertEq(deep.curve.virtualEthReserve(), 6 ether);
        assertEq(deep.curve.graduationTarget(), 24 ether);
    }

    function test_feeSplitConservationAndDirectBurn() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);

        vm.warp(block.timestamp + SafetyConstants.OPENING_PHASE_DURATION + 1);

        uint256 platBefore = platformTreasury.balance;
        uint256 t1Before = address(s.treasury).balance;
        uint256 polBefore = s.fdc.polEthBalance();
        uint256 holderBoostBefore = s.boostVault.holderBoostPool();
        uint256 creatorBefore = creatorPayout.balance;
        uint256 supplyBefore = s.token.totalSupply();

        uint256 grossIn = 0.01 ether;
        vm.prank(alice);
        uint256 tokensOut = s.curve.buy{value: grossIn}(1);

        // Frozen fee split (default 100 bps creator, 0 bps active creator boost):
        // Platform 15 bps, T1 5 bps, POL 30 bps, HolderBoost 10 bps, Creator 100 bps = 160 bps ETH.
        assertEq(platformTreasury.balance - platBefore, (grossIn * 15) / 10_000);
        assertEq(address(s.treasury).balance - t1Before, (grossIn * 5) / 10_000);
        assertEq(s.fdc.polEthBalance() - polBefore, (grossIn * 30) / 10_000);
        assertEq(s.boostVault.holderBoostPool() - holderBoostBefore, (grossIn * 10) / 10_000);
        assertEq(creatorPayout.balance - creatorBefore, (grossIn * 100) / 10_000);

        uint256 totalFees = (grossIn * 160) / 10_000;
        assertEq(s.curve.ethRaised(), grossIn - totalFees);

        // Direct 0.30% token burn reduced totalSupply immediately.
        uint256 burned = supplyBefore - s.token.totalSupply();
        assertGt(burned, 0);
        assertApproxEqRel(burned, ((tokensOut + burned) * 30) / 10_000, 0.001e18);
    }

    function test_dustFloorMinOutAnd3PctImpactCap() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Micro);

        vm.warp(block.timestamp + SafetyConstants.OPENING_PHASE_DURATION + 1);

        // Dust floor: < 0.0001 ETH reverts BelowDustFloor.
        vm.prank(alice);
        vm.expectRevert(BondingCurve.BelowDustFloor.selector);
        s.curve.buy{value: 0.00009 ether}(1);

        // Mandatory minOut > 0 reverts ZeroAmount.
        vm.prank(alice);
        vm.expectRevert(BondingCurve.ZeroAmount.selector);
        s.curve.buy{value: 0.001 ether}(0);

        // 3% price impact cap: on Micro (V = 1.5 ETH), > ~0.023 ETH net moves spot > 3%.
        // 0.03 ETH exceeds 300 bps spot impact and reverts PriceImpactTooHigh.
        vm.prank(alice);
        vm.expectRevert(); // CurveMathLib.PriceImpactTooHigh
        s.curve.buy{value: 0.03 ether}(1);

        // Slippage check: absurd minTokensOut reverts SlippageExceeded.
        vm.prank(alice);
        vm.expectRevert(BondingCurve.SlippageExceeded.selector);
        s.curve.buy{value: 0.001 ether}(type(uint256).max);
    }

    function test_revertingAndGasGriefingCreatorPayoutNeverDoS() public {
        // Case 1: Reverting receiver -> credits pendingPayouts, then withdraws cleanly.
        RevertingEthReceiver rev = new RevertingEthReceiver();
        SafetyConstants.LaunchParams memory p1 =
            defaultLaunchParams(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);
        p1.creatorPayoutAddress = address(rev);
        Suite memory s1 = launchSuite(creator, p1, 0);

        vm.warp(block.timestamp + SafetyConstants.OPENING_PHASE_DURATION + 1);
        vm.prank(alice);
        s1.curve.buy{value: 0.01 ether}(1);

        uint256 expected = (0.01 ether * 100) / 10_000;
        assertEq(s1.curve.pendingPayouts(address(rev)), expected);

        rev.setAcceptEth(true);
        rev.claim(address(s1.curve), abi.encodeCall(BondingCurve.claimPendingPayout, ()));
        assertEq(address(rev).balance, expected);
        assertEq(s1.curve.pendingPayouts(address(rev)), 0);

        // Case 2: Gas-griefing receiver -> 20k gas cap causes fallback instead of DoS.
        GasGriefingEthReceiver griefer = new GasGriefingEthReceiver();
        SafetyConstants.LaunchParams memory p2 =
            defaultLaunchParams(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);
        p2.creatorPayoutAddress = address(griefer);
        Suite memory s2 = launchSuite(creator, p2, 0);

        vm.warp(vm.getBlockTimestamp() + SafetyConstants.OPENING_PHASE_DURATION + 1);
        vm.prank(alice);
        s2.curve.buy{value: 0.01 ether}(1);
        assertEq(s2.curve.pendingPayouts(address(griefer)), expected);

        griefer.setGrief(false);
        griefer.claim(address(s2.curve), abi.encodeCall(BondingCurve.claimPendingPayout, ()));
        assertEq(address(griefer).balance, expected);
    }

    function test_atomicV4GraduationZeroDiscontinuityAndExcessRefund() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Micro);

        vm.warp(block.timestamp + SafetyConstants.OPENING_PHASE_DURATION + 1);
        vm.roll(block.number + 10);

        // Advance curve up to within 0.01 ETH of the 6 ETH graduation target.
        uint256 maxWallet =
            (SafetyConstants.TOTAL_SUPPLY * SafetyConstants.WHALE_WALL_BPS) / SafetyConstants.BPS_DENOMINATOR;
        uint256 idx = 0;
        while (s.curve.graduationTarget() - s.curve.ethRaised() > 0.015 ether) {
            address buyer = address(uint160(0x60000 + idx));
            vm.deal(buyer, 5 ether);
            uint256 vEth = s.curve.virtualEthReserve();
            uint256 remaining = s.curve.graduationTarget() - s.curve.ethRaised();
            uint256 buyEth = (vEth * 100) / 10_000;
            if (buyEth > remaining - 0.005 ether) {
                buyEth = remaining - 0.005 ether;
            }
            uint256 bal = s.token.balanceOf(buyer);
            if (bal >= (maxWallet * 7) / 10) {
                idx++;
                continue;
            }
            uint256 estTok = (buyEth * s.curve.virtualTokenReserve()) / (vEth + buyEth);
            if (bal + estTok > (maxWallet * 95) / 100) {
                buyEth = (((maxWallet * 90) / 100 - bal) * vEth) / s.curve.virtualTokenReserve();
                if (buyEth < SafetyConstants.MIN_TRADE_ETH) {
                    idx++;
                    continue;
                }
            }
            vm.prank(buyer);
            s.curve.buy{value: buyEth}(1);
            if (s.token.balanceOf(buyer) >= (maxWallet * 7) / 10) idx++;
            vm.roll(vm.getBlockNumber() + 1);
        }

        // Send an oversized graduating buy (0.05 ETH) from fresh wallet charlie; verify excess ETH refunded!
        uint256 ethNeeded = s.curve.graduationTarget() - s.curve.ethRaised();
        assertGt(ethNeeded, 0);
        uint256 charlieEthBefore = charlie.balance;

        vm.prank(charlie);
        s.curve.buy{value: 0.05 ether}(1);

        assertTrue(s.curve.graduated());
        assertTrue(s.token.graduated());
        assertEq(s.curve.ethRaised(), s.curve.graduationTarget());

        // Charlie should only have spent ~ethNeeded / (1 - 0.016), NOT the full 0.05 ETH!
        uint256 charlieSpent = charlieEthBefore - charlie.balance;
        assertLt(charlieSpent, 0.025 ether);

        // Sealed V4 position check: 1 position owned permanently by lpAdapter with non-zero liquidity.
        (address t0, address t1, int24 tickLower, int24 tickUpper, uint128 liq,) =
            s.lpAdapter.position();
        assertEq(t0, address(0));
        assertEq(t1, address(s.token));
        assertEq(tickLower, SafetyConstants.V4_TICK_LOWER);
        assertEq(tickUpper, SafetyConstants.V4_TICK_UPPER);
        assertGt(liq, 0);

        // Zero price discontinuity check: curve exit spot price X1/Y1 matches DEX seeding price R/yLp
        // (Micro: 24 * 1.5 / 1e9 = 3.6e-8 ETH/token => 6 ETH / (1/6 * 1e9 tokens) = 3.6e-8 ETH/token).
        uint256 curveExitPriceWad =
            (s.curve.virtualEthReserve() * 1e18) / s.curve.virtualTokenReserve();
        uint256 expectedExitWad = (24 * 1.5 ether * 1e18) / SafetyConstants.TOTAL_SUPPLY;
        assertApproxEqRel(curveExitPriceWad, expectedExitWad, 0.0001e18);

        // Post-graduation curve buy reverts CurveGraduated.
        vm.prank(alice);
        vm.expectRevert(BondingCurve.CurveGraduated.selector);
        s.curve.buy{value: 0.01 ether}(1);
    }

    function test_sellBeforeGraduationAndZeroSlippageProtection() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);

        vm.warp(block.timestamp + SafetyConstants.OPENING_PHASE_DURATION + 1);
        vm.prank(alice);
        uint256 bought = s.curve.buy{value: 0.01 ether}(1);

        // Unlock after 2 * lockupPeriod.
        vm.warp(block.timestamp + 2 * SafetyConstants.DEFAULT_LOCKUP + 1);

        vm.startPrank(alice);
        s.token.approve(address(s.curve), bought);

        // Zero minEthOut reverts ZeroAmount.
        vm.expectRevert(BondingCurve.ZeroAmount.selector);
        s.curve.sell(bought / 2, 0);

        uint256 ethBefore = alice.balance;
        uint256 netOut = s.curve.sell(bought / 2, 1);
        vm.stopPrank();

        assertGt(netOut, 0);
        assertEq(alice.balance - ethBefore, netOut);
    }

    function test_curveBuyForRestrictedToFactory() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);

        vm.prank(alice);
        vm.expectRevert(BondingCurve.OnlyFactory.selector);
        s.curve.buyFor{value: 0.001 ether}(bob, 1);
    }
}
