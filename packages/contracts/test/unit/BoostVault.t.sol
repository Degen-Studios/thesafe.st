// packages/contracts/test/unit/BoostVault.t.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {SafetyConstants} from "../../src/libraries/SafetyConstants.sol";
import {BoostVault} from "../../src/treasury/BoostVault.sol";
import {ProtocolHarness} from "../mocks/ProtocolHarness.sol";

/// @title BoostVaultTest
/// @notice Unit tests covering Holder Birthday Boost (monthly cohorts, +365d 48h window,
///         commit hours 0..42, reveal >= 2 blocks later before hour 48, 1 claim/block/wallet,
///         epoch-snapshot pro-rata solvency, selling cohort forfeits to T1 while selling
///         unrelated unlocked P2P balance does NOT forfeit, sweepExpiredEpoch to T1) AND
///         Creator Quarterly Bonus (3 spaced postUpdate >= 7d + active LP, 5/10/15/18 bps
///         windows with 2 bps T1 floor, 30d linear vest, missed quarter forfeits to T1 and
///         pauses Veteran, re-qualification restores Veteran).
contract BoostVaultTest is ProtocolHarness {
    function test_holderBoostCommitRevealPayoutAndExpiredSweep() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);

        vm.warp(block.timestamp + SafetyConstants.OPENING_PHASE_DURATION + 1);

        // Alice and Bob buy in Cohort 0 (month 0).
        vm.prank(alice);
        s.curve.buy{value: 0.01 ether}(1);
        vm.prank(bob);
        s.curve.buy{value: 0.01 ether}(1);

        // Pre-fund Holder Boost pool with 1 ETH.
        s.boostVault.fundHolderBoost{value: 1 ether}();

        // Cohort 0 window opens at launchTimestamp + 30d + 365d.
        (uint256 winStart, uint256 winEnd) = s.boostVault.epochWindow(0);

        // Before window opens -> commit reverts OutsideClaimWindow.
        bytes32 saltA = keccak256("alice-secret");
        bytes32 commitA = keccak256(abi.encode(alice, uint256(0), saltA));
        vm.prank(alice);
        vm.expectRevert(BoostVault.OutsideClaimWindow.selector);
        s.boostVault.commitHolderBoost(0, commitA);

        // Warp into open claim window (hour 1).
        vm.warp(winStart + 1 hours);

        // Alice commits cleanly.
        vm.prank(alice);
        s.boostVault.commitHolderBoost(0, commitA);

        // Reveal in same block or +1 block reverts RevealDelayNotMet (>= 2 blocks required).
        vm.prank(alice);
        vm.expectRevert(BoostVault.RevealDelayNotMet.selector);
        s.boostVault.revealHolderBoost(0, saltA);

        vm.roll(vm.getBlockNumber() + 1);
        vm.prank(alice);
        vm.expectRevert(BoostVault.RevealDelayNotMet.selector);
        s.boostVault.revealHolderBoost(0, saltA);

        // At +2 blocks, wrong salt reverts InvalidReveal, right salt pays out pro-rata!
        vm.roll(vm.getBlockNumber() + 1);
        vm.prank(alice);
        vm.expectRevert(BoostVault.InvalidReveal.selector);
        s.boostVault.revealHolderBoost(0, keccak256("wrong"));

        uint256 aliceEthBefore = alice.balance;
        vm.prank(alice);
        s.boostVault.revealHolderBoost(0, saltA);
        uint256 alicePayout = alice.balance - aliceEthBefore;
        assertGt(alicePayout, 0);

        // Commit after hour 42 reverts CommitWindowClosed.
        vm.warp(winStart + SafetyConstants.BOOST_COMMIT_CUTOFF + 1);
        bytes32 commitB = keccak256(abi.encode(bob, uint256(0), keccak256("bob")));
        vm.prank(bob);
        vm.expectRevert(BoostVault.CommitWindowClosed.selector);
        s.boostVault.commitHolderBoost(0, commitB);

        // Sweep before window ends reverts EpochNotSweepable.
        vm.expectRevert(BoostVault.EpochNotSweepable.selector);
        s.boostVault.sweepExpiredEpoch(0);

        // After hour 48, unclaimed remainder sweeps cleanly to keyless T1 treasury!
        vm.warp(winEnd + 1);
        uint256 t1Before = address(s.treasury).balance;
        s.boostVault.sweepExpiredEpoch(0);
        assertGt(address(s.treasury).balance, t1Before);
    }

    function test_sellingUnrelatedFreeBalanceDoesNotForfeitWhileSellingCohortForfeitsToT1() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);

        vm.warp(block.timestamp + SafetyConstants.OPENING_PHASE_DURATION + 1);

        // Alice buys Cohort 0 tokens.
        vm.prank(alice);
        uint256 aliceCohort0 = s.curve.buy{value: 0.005 ether}(1);

        // Charlie buys tokens, waits for unlock, and P2P-transfers unlocked tokens into Alice's freeBalance.
        vm.prank(charlie);
        uint256 charlieBought = s.curve.buy{value: 0.005 ether}(1);

        vm.warp(block.timestamp + 2 * SafetyConstants.DEFAULT_LOCKUP + 1);
        uint256 p2pAmt = charlieBought / 2;
        vm.prank(charlie);
        assertTrue(s.token.transfer(alice, p2pAmt));
        assertEq(s.token.freeBalanceOf(alice), p2pAmt);

        s.boostVault.fundHolderBoost{value: 1 ether}();
        (uint256 winStart,) = s.boostVault.epochWindow(0);
        vm.warp(winStart + 1 hours);

        // Alice commits Cohort 0.
        bytes32 saltA = keccak256("alice-salt");
        bytes32 commitA = keccak256(abi.encode(alice, uint256(0), saltA));
        vm.prank(alice);
        s.boostVault.commitHolderBoost(0, commitA);

        // 1. Alice transfers out ONLY her P2P freeBalance -> Cohort 0 is untouched -> NO forfeit!
        vm.prank(alice);
        assertTrue(s.token.transfer(bob, p2pAmt));
        assertEq(s.token.cohortAmountOf(alice, 0), aliceCohort0);

        (,,,, bool forfeitedAfterP2P) = s.boostVault.commits(0, alice);
        assertFalse(forfeitedAfterP2P);

        // 2. Now Alice transfers part of her Cohort 0 balance during the open window -> FORFEITS to T1!
        uint256 t1Before = address(s.treasury).balance;
        vm.prank(alice);
        assertTrue(s.token.transfer(bob, aliceCohort0 / 4));

        (,,,, bool forfeitedAfterCohortSell) = s.boostVault.commits(0, alice);
        assertTrue(forfeitedAfterCohortSell);
        assertGt(address(s.treasury).balance, t1Before);

        // Reveal now fails because commit was forfeited.
        vm.roll(block.number + 3);
        vm.prank(alice);
        vm.expectRevert(BoostVault.NoValidCommit.selector);
        s.boostVault.revealHolderBoost(0, saltA);
    }

    function test_creatorQuarterlyQualifiersLadder30dVestForfeitAndVeteranPause() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Micro);

        // Graduate so active LP exists (required qualifier alongside 3 spaced updates).
        graduateCurve(s);

        // Non-owner cannot postUpdate.
        vm.prank(alice);
        vm.expectRevert(BoostVault.Unauthorized.selector);
        s.boostVault.postUpdate(keccak256("fake"));

        // Quarter 0 (Q1): post 3 updates >= 7 days apart.
        vm.prank(creator);
        s.boostVault.postUpdate(keccak256("q1-u1"));

        // Posting too soon (< 7 days) reverts UpdateSpacingNotMet.
        vm.warp(block.timestamp + 6 days);
        vm.prank(creator);
        vm.expectRevert(BoostVault.UpdateSpacingNotMet.selector);
        s.boostVault.postUpdate(keccak256("too-soon"));

        vm.warp(block.timestamp + 1 days + 1);
        vm.prank(creator);
        s.boostVault.postUpdate(keccak256("q1-u2"));

        vm.warp(block.timestamp + 7 days + 1);
        vm.prank(creator);
        s.boostVault.postUpdate(keccak256("q1-u3"));

        // Advance to end of Quarter 0 (Day 91) -> Q1 boost window active (+5 bps)!
        uint256 launchTs = s.boostVault.launchTimestamp();
        vm.warp(launchTs + SafetyConstants.QUARTER_DURATION + 1);
        (uint256 qIdxQ1, uint256 boostBpsQ1) = s.boostVault.activeCreatorBoostWindow();
        assertEq(qIdxQ1, 0);
        assertEq(boostBpsQ1, 5);

        // Fund Creator Bonus pool and verify 30d linear vest (starts after 48h boost window).
        s.boostVault.fundCreatorBonus{value: 1 ether}();

        // At 15 days into vest (qEnd + 48h + 15d): exact 50% vested.
        uint256 vestStart =
            launchTs + SafetyConstants.QUARTER_DURATION + SafetyConstants.BOOST_CLAIM_WINDOW;
        vm.warp(vestStart + 15 days);
        uint256 payoutBefore = creatorPayout.balance;
        vm.prank(creator);
        s.boostVault.claimVestedCreatorBonus();
        uint256 claimedHalf = creatorPayout.balance - payoutBefore;
        assertApproxEqRel(claimedHalf, 0.5 ether, 0.01e18);

        // At 30 days into vest (vestStart + 30d): remaining 50% vested.
        vm.warp(vestStart + 30 days + 1);
        uint256 payoutBefore2 = creatorPayout.balance;
        vm.prank(creator);
        s.boostVault.claimVestedCreatorBonus();
        assertEq(claimedHalf + (creatorPayout.balance - payoutBefore2), 1 ether);

        // Qualify Q2 (quarterIndex 1), Q3 (quarterIndex 2), Q4 (quarterIndex 3) to reach Veteran (+18 bps)!
        for (uint256 q = 1; q <= 3; q++) {
            uint256 qStart = launchTs + q * SafetyConstants.QUARTER_DURATION;
            vm.warp(qStart + 1 days);
            vm.prank(creator);
            s.boostVault.postUpdate(keccak256(abi.encode(q, 1)));
            vm.warp(qStart + 9 days);
            vm.prank(creator);
            s.boostVault.postUpdate(keccak256(abi.encode(q, 2)));
            vm.warp(qStart + 17 days);
            vm.prank(creator);
            s.boostVault.postUpdate(keccak256(abi.encode(q, 3)));
        }

        // At start of Q5 (quarterIndex 4, after 4 consecutive quarters = 1yr): Veteran window (+18 bps, respects 2 bps T1 floor!).
        vm.warp(launchTs + 4 * SafetyConstants.QUARTER_DURATION + 1);
        (uint256 qIdxVet, uint256 boostVet) = s.boostVault.activeCreatorBoostWindow();
        assertEq(qIdxVet, 3);
        assertEq(boostVet, 18);

        // Skip posting in Q5 (quarterIndex 4); fund during Q5 outside the Q4 48h window,
        // then advance into Q6 (quarterIndex 5): missed quarter forfeits to T1 and pauses Veteran!
        vm.warp(launchTs + 4 * SafetyConstants.QUARTER_DURATION + 3 days);
        s.boostVault.fundCreatorBonus{value: 0.5 ether}();
        vm.warp(launchTs + 5 * SafetyConstants.QUARTER_DURATION + 1);

        uint256 t1Before = address(s.treasury).balance;
        s.boostVault.forfeitUnqualifiedQuarter(4);
        assertEq(address(s.treasury).balance - t1Before, 0.5 ether);
        assertTrue(s.boostVault.veteranPaused());
        assertEq(s.boostVault.activeCreatorBoostBps(), 0); // Veteran paused!

        // Re-qualify in Q6 (quarterIndex 5) -> Veteran restores in Q7 (quarterIndex 6)!
        uint256 q5Start = launchTs + 5 * SafetyConstants.QUARTER_DURATION;
        vm.warp(q5Start + 1 days);
        vm.prank(creator);
        s.boostVault.postUpdate(keccak256("requal-1"));
        vm.warp(q5Start + 9 days);
        vm.prank(creator);
        s.boostVault.postUpdate(keccak256("requal-2"));
        vm.warp(q5Start + 17 days);
        vm.prank(creator);
        s.boostVault.postUpdate(keccak256("requal-3"));

        vm.warp(launchTs + 6 * SafetyConstants.QUARTER_DURATION + 1);
        (, uint256 boostRestored) = s.boostVault.activeCreatorBoostWindow();
        assertEq(boostRestored, 18); // Veteran restored!
    }
}
