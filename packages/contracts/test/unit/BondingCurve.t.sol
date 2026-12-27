// packages/contracts/test/unit/BondingCurve.t.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {SafetyConstants} from "../../src/libraries/SafetyConstants.sol";
import {CurveMathLib} from "../../src/libraries/CurveMathLib.sol";
import {BondingCurve} from "../../src/core/BondingCurve.sol";
import {ProtocolHarness} from "../mocks/ProtocolHarness.sol";
import {MockUniswapV2Pair} from "../mocks/MockUniswapV2.sol";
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

        // v1.1 CurveMathLib presets: Micro 6/6 ETH, Standard 12/12 ETH, Deep 24/24 ETH.
        assertEq(micro.curve.virtualEthReserve(), 6 ether);
        assertEq(micro.curve.graduationTarget(), 6 ether);

        assertEq(std.curve.virtualEthReserve(), 12 ether);
        assertEq(std.curve.graduationTarget(), 12 ether);

        assertEq(deep.curve.virtualEthReserve(), 24 ether);
        assertEq(deep.curve.graduationTarget(), 24 ether);
    }

    function test_feeSplitConservationAndDirectBurn() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);

        // 0.01 ether on Standard buys ~830k tokens, under the 2.5M opening tx cap, so no
        // opening-phase warp is needed.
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

        // Dust floor: < 0.0001 ETH reverts BelowDustFloor.
        vm.prank(alice);
        vm.expectRevert(BondingCurve.BelowDustFloor.selector);
        s.curve.buy{value: 0.00009 ether}(1);

        // Mandatory minOut > 0 reverts ZeroAmount.
        vm.prank(alice);
        vm.expectRevert(BondingCurve.ZeroAmount.selector);
        s.curve.buy{value: 0.001 ether}(0);

        // 3% price impact cap: on Micro (V = 6 ETH), a 0.11 ETH buy moves spot to exactly
        // 364 bps impact, past the frozen 300 bps cap, reverting PriceImpactTooHigh with
        // the (impactBps, maxImpactBps) pair. The check runs before any token transfer.
        // (forge's expectRevert exact-matches full revert data for errors with arguments.)
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(CurveMathLib.PriceImpactTooHigh.selector, 364, 300));
        s.curve.buy{value: 0.11 ether}(1);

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

        // Complete the opening phase (25% of curve sold), then drive bounded buys.
        completeOpeningPhase(s);

        // Advance curve up to within 0.015 ETH of the 6 ETH graduation target.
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

        // Zero price discontinuity check: curve exit spot price X1/Y1 matches DEX seeding price.
        // Micro exit spot price = 4 * V / S = 4 * 6 ETH / 1B tokens = 2.4e-8 ETH/token.
        uint256 curveExitPriceWad =
            (s.curve.virtualEthReserve() * 1e18) / s.curve.virtualTokenReserve();
        uint256 expectedExitWad = (4 * 6 ether * 1e18) / SafetyConstants.TOTAL_SUPPLY;
        assertApproxEqRel(curveExitPriceWad, expectedExitWad, 0.001e18);

        // 25% atomic graduation burn: totalSupply drops to at most 75% of the fixed supply,
        // and the curve holds zero tokens after seeding the DEX.
        assertLe(s.token.totalSupply(), (SafetyConstants.TOTAL_SUPPLY * 3) / 4);
        assertEq(s.token.balanceOf(address(s.curve)), 0);

        // Post-graduation curve buy reverts CurveGraduated.
        vm.prank(alice);
        vm.expectRevert(BondingCurve.CurveGraduated.selector);
        s.curve.buy{value: 0.01 ether}(1);
    }

    function test_atomicV2GraduationBurns25PctSurplusAndMatchesExitPrice() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV2, SafetyConstants.CurvePreset.Micro);
        graduateCurve(s);

        assertTrue(s.curve.graduated());
        assertTrue(s.token.graduated());

        // 25% atomic graduation burn: totalSupply drops to at most 75% of the fixed supply,
        // and the curve holds zero tokens after seeding the V2 pair.
        assertLe(s.token.totalSupply(), (SafetyConstants.TOTAL_SUPPLY * 3) / 4);
        assertEq(s.token.balanceOf(address(s.curve)), 0);

        // LP is minted directly to 0x...dEaD in the same graduation transaction.
        address pair = s.token.v2Pair();
        assertTrue(pair != address(0));
        assertGt(IERC20(pair).balanceOf(SafetyConstants.DEAD_ADDRESS), 0);

        // Pair reserve price matches the curve exit spot price: 4 * V / S = 4 * 6 ETH / 1B.
        MockUniswapV2Pair v2Pair = MockUniswapV2Pair(pair);
        (uint112 r0, uint112 r1,) = v2Pair.getReserves();
        bool ethIsToken0 = v2Pair.token0() == address(weth);
        uint256 reserveEth = ethIsToken0 ? uint256(r0) : uint256(r1);
        uint256 reserveTok = ethIsToken0 ? uint256(r1) : uint256(r0);
        uint256 pairPriceWad = (reserveEth * 1e18) / reserveTok;
        uint256 expectedExitWad = (4 * 6 ether * 1e18) / SafetyConstants.TOTAL_SUPPLY;
        assertApproxEqRel(pairPriceWad, expectedExitWad, 0.01e18);
    }

    function test_sellBeforeGraduationAndZeroSlippageProtection() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);

        vm.prank(alice);
        uint256 bought = s.curve.buy{value: 0.01 ether}(1);

        // Unlock after 2 * max lockup (velocity can stretch a bucket to MAX_LOCKUP).
        vm.warp(block.timestamp + 2 * SafetyConstants.MAX_LOCKUP + 1);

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
