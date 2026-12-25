// packages/contracts/test/unit/SecurityAuditFixes.t.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";

import {SafetyConstants} from "../../src/libraries/SafetyConstants.sol";
import {SafeSuperToken} from "../../src/core/SafeSuperToken.sol";
import {LotLedgerLib} from "../../src/libraries/LotLedgerLib.sol";
import {UniswapV2Adapter} from "../../src/dex/UniswapV2Adapter.sol";
import {CTOGovernor} from "../../src/governance/CTOGovernor.sol";
import {ProtocolHarness} from "../mocks/ProtocolHarness.sol";

/// @notice Malicious payout recipient that reverts with a 64 KB return bomb.
contract ReturnBombRecipient {
    receive() external payable {
        assembly {
            revert(0, 65536)
        }
    }
}

/// @notice Adversarial V4 helper attempting to bypass SafeSuperToken lockups by
///         routing PoolManager.take() into PositionManager and calling SWEEP.
contract V4PositionManagerSweepExploiter is IUnlockCallback {
    IPoolManager public immutable pm;
    IPositionManager public immutable posm;

    constructor(IPoolManager _pm, IPositionManager _posm) {
        pm = _pm;
        posm = _posm;
    }

    function buyViaPositionManagerSweep(PoolKey calldata key, address recipient)
        external
        payable
        returns (uint256 tokensOut)
    {
        bytes memory res = pm.unlock(abi.encode(key, msg.value));
        tokensOut = abi.decode(res, (uint256));

        // Now outside PoolManager.unlock, call PositionManager.SWEEP to drain tokens to recipient.
        bytes memory actions = abi.encodePacked(uint8(Actions.SWEEP));
        bytes[] memory params = new bytes[](1);
        params[0] = abi.encode(key.currency1, recipient);
        posm.modifyLiquidities(abi.encode(actions, params), block.timestamp);
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        require(msg.sender == address(pm), "ONLY_PM");
        (PoolKey memory key, uint256 ethIn) = abi.decode(data, (PoolKey, uint256));

        // forge-lint: disable-next-line(unsafe-typecast)
        BalanceDelta delta = pm.swap(
            key,
            SwapParams({
                zeroForOne: true,
                amountSpecified: -int256(ethIn),
                sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1
            }),
            bytes("")
        );

        uint256 ethOwed = uint256(int256(-delta.amount0()));
        pm.settle{value: ethOwed}();

        uint256 tokensOut = uint256(int256(delta.amount1()));
        // Route swap output into PositionManager instead of recipient.
        pm.take(key.currency1, address(posm), tokensOut);

        return abi.encode(tokensOut);
    }
}

/// @title SecurityAuditFixesTest
/// @notice Regression tests covering every security finding identified and resolved
///         during the Track 3C manual and static security audit.
contract SecurityAuditFixesTest is ProtocolHarness {
    /// @notice Finding 1 (Critical): Routing a V4 buy through PositionManager.SWEEP
    ///         must still enforce lockup lots, zero freeBalance, and sell lockups.
    function test_v4PositionManagerSweepCannotBypassLockupOrOpeningCap() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Micro);

        // Verify venue-scoped exemptions on V4 launch.
        assertTrue(s.token.isExempt(address(poolManager)));
        assertTrue(s.token.isExempt(address(positionManager)));
        assertTrue(s.token.isExempt(address(hook)));
        assertFalse(s.token.isExempt(address(v2Router)));

        graduateCurve(s);
        PoolKey memory key = v4PoolKey(address(s.token));

        address attacker = makeAddr("sweepAttacker");
        vm.deal(attacker, 5 ether);

        V4PositionManagerSweepExploiter exploiter = new V4PositionManagerSweepExploiter(
            IPoolManager(address(poolManager)), IPositionManager(address(positionManager))
        );

        vm.prank(attacker);
        uint256 bought = exploiter.buyViaPositionManagerSweep{value: 0.02 ether}(key, attacker);
        assertGt(bought, 0);
        assertEq(s.token.balanceOf(attacker), bought);

        // Exploited sweep tokens MUST be locked in a daily lot bucket, NOT unlocked freeBalance.
        assertEq(s.token.freeBalanceOf(attacker), 0);
        assertEq(s.token.sellableBalanceOf(attacker), 0);
        assertEq(s.token.bucketCountOf(attacker), 1);

        // Immediate P2P transfer or sell attempt MUST revert with InsufficientSellable.
        vm.prank(attacker);
        vm.expectRevert(LotLedgerLib.InsufficientSellable.selector);
        bool ok = s.token.transfer(bob, bought);
        ok;

        // Also confirm opening-phase caps apply to any PositionManager -> user transfer.
        Suite memory openSuite =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);
        uint256 overOpeningTxCap = (
            SafetyConstants.TOTAL_SUPPLY * (SafetyConstants.OPENING_MAX_TX_BPS + 5)
        ) / SafetyConstants.BPS_DENOMINATOR;

        vm.prank(address(openSuite.curve));
        assertTrue(openSuite.token.transfer(address(positionManager), overOpeningTxCap));

        vm.prank(address(positionManager));
        vm.expectRevert(SafeSuperToken.OpeningTxCapExceeded.selector);
        bool ok2 = openSuite.token.transfer(alice, overOpeningTxCap);
        ok2;
    }

    /// @notice Finding 1 (Critical, V2 side): V4 addresses and v2Router are NOT exempt on V2,
    ///         so swapping into them cannot bypass V2 burn/escrow fees or lockups.
    function test_v2CrossVenueExemptDoesNotBypassFeesOrLockup() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV2, SafetyConstants.CurvePreset.Micro);

        assertFalse(s.token.isExempt(address(poolManager)));
        assertFalse(s.token.isExempt(address(positionManager)));
        assertFalse(s.token.isExempt(address(hook)));
        assertFalse(s.token.isExempt(address(v2Router)));
        assertTrue(s.token.v2Pair() != address(0));
        assertTrue(s.token.isExempt(s.token.v2Pair()));

        graduateCurve(s);

        address[] memory buyPath = new address[](2);
        buyPath[0] = address(weth);
        buyPath[1] = address(s.token);

        uint256 supplyBefore = s.token.totalSupply();
        uint256 escrowBefore = s.token.balanceOf(address(s.lpAdapter));

        // Even if an attacker sets the V2 swap recipient to positionManager, fees + lockup apply!
        vm.prank(alice);
        v2Router.swapExactETHForTokensSupportingFeeOnTransferTokens{value: 0.02 ether}(
            1, buyPath, address(positionManager), block.timestamp + 60
        );

        assertLt(s.token.totalSupply(), supplyBefore);
        assertGt(s.token.balanceOf(address(s.lpAdapter)), escrowBefore);
        assertGt(s.token.balanceOf(address(positionManager)), 0);
        assertEq(s.token.sellableBalanceOf(address(positionManager)), 0);
    }

    /// @notice Finding 3 (High): Pre-creating v2Pair in TokenFactory and blocking pre-graduation
    ///         transfers to v2Pair prevents pair-squatting graduation DoS.
    function test_v2PreGraduationPairSquattingBlocked() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV2, SafetyConstants.CurvePreset.Micro);

        address pair = s.token.v2Pair();
        assertTrue(pair != address(0));
        assertEq(pair, v2Factory.getPair(address(s.token), address(weth)));

        // Alice buys on the curve and waits for lockup to expire so her balance is unlocked.
        vm.warp(block.timestamp + SafetyConstants.OPENING_PHASE_DURATION + 1);
        vm.prank(alice);
        s.curve.buy{value: 0.01 ether}(1);

        vm.warp(block.timestamp + 2 * SafetyConstants.DEFAULT_LOCKUP + 1);
        uint256 aliceBal = s.token.balanceOf(alice);
        assertGt(s.token.sellableBalanceOf(alice), 0);

        // Direct transfer into v2Pair before graduation MUST revert.
        vm.prank(alice);
        vm.expectRevert(SafeSuperToken.DirectTransferToProtocolAddress.selector);
        bool ok = s.token.transfer(pair, aliceBal / 2);
        ok;

        // transferFrom into v2Pair before graduation MUST also revert.
        vm.prank(alice);
        s.token.approve(bob, aliceBal / 2);
        vm.prank(bob);
        vm.expectRevert(SafeSuperToken.DirectTransferToProtocolAddress.selector);
        bool ok2 = s.token.transferFrom(alice, pair, aliceBal / 2);
        ok2;

        // Graduation still succeeds cleanly and burns LP to DEAD_ADDRESS.
        graduateCurve(s);
        assertTrue(s.curve.graduated());
        assertTrue(s.token.graduated());
        assertGt(IERC20(pair).balanceOf(SafetyConstants.DEAD_ADDRESS), 0);
    }

    /// @notice Finding 2 (High): Massive unsolicited ETH donations to AutonomousTreasury or
    ///         FeeDisbursementContract cannot brick T3 or addSealedLiquidity against the 3% cap.
    function test_t3AndFdcSurviveLargeEthGriefingDonations() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Micro);
        graduateCurve(s);

        // Settle TWAP.
        vm.warp(block.timestamp + 35 minutes);

        // Grief both T1 and FDC with 10 ETH each on a ~1 ETH Micro pool (10x pool depth!).
        vm.deal(bob, 25 ether);
        vm.prank(bob);
        (bool okT1,) = address(s.treasury).call{value: 10 ether}("");
        assertTrue(okT1);

        vm.prank(bob);
        s.fdc.depositPolEth{value: 10 ether}();

        // T3 MUST execute cleanly in a depth-capped chunk without reverting PriceImpactTooHigh.
        uint256 supplyBefore = s.token.totalSupply();
        uint256 t1Before = address(s.treasury).balance;
        s.treasury.executeTreasuryAction(1);
        assertLt(s.token.totalSupply(), supplyBefore);
        assertLt(address(s.treasury).balance, t1Before);
        assertGt(address(s.treasury).balance, 9 ether);

        // FDC addSealedLiquidity MUST execute cleanly in depth-capped chunks across repeated calls.
        (,,,, uint128 liq0,) = s.lpAdapter.position();
        s.fdc.addSealedLiquidity(1, 1);
        (,,,, uint128 liq1,) = s.lpAdapter.position();
        assertGt(liq1, liq0);
        assertEq(address(s.fdc).balance, s.fdc.polEthBalance() + s.fdc.creatorEthBalance());

        // Settle TWAP slightly and confirm a second chunked addSealedLiquidity succeeds too.
        vm.warp(block.timestamp + 35 minutes);
        s.fdc.addSealedLiquidity(1, 1);
        (,,,, uint128 liq2,) = s.lpAdapter.position();
        assertGt(liq2, liq1);
        assertEq(address(s.fdc).balance, s.fdc.polEthBalance() + s.fdc.creatorEthBalance());
    }

    /// @notice Finding 2 (High, FDC.collect): Large accrued V4 LP token fees queue into
    ///         pendingCreatorTokens and drain cleanly across multiple collect() calls.
    function test_fdcCollectQueuesAndDrainsLargeCreatorTokenFeesAcrossCalls() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Micro);
        address[] memory buyers = graduateCurve(s);
        PoolKey memory key = v4PoolKey(address(s.token));

        // Unlock graduated buyer balances so we can generate substantial token-denominated LP fees.
        vm.warp(block.timestamp + 2 * SafetyConstants.DEFAULT_LOCKUP + 1);

        // Perform repeated buys & sells across distinct actors to accrue > 1.5% depth in token fees.
        for (uint256 round = 0; round < 90; round++) {
            address seller = buyers[round % buyers.length];
            uint256 sellable = s.token.sellableBalanceOf(seller);
            if (sellable > 100_000e18) {
                uint256 sellAmt = sellable / 8;
                vm.startPrank(seller);
                s.token.approve(address(v4Router), sellAmt);
                try v4Router.sellExactTokens(key, sellAmt, 1, seller) {} catch {}
                vm.stopPrank();
            }

            address freshBuyer = address(uint160(0x90000 + round));
            vm.deal(freshBuyer, 1 ether);
            vm.prank(freshBuyer);
            try v4Router.buyExactEth{value: 0.015 ether}(key, 1, freshBuyer) {} catch {}

            vm.warp(block.timestamp + 5);
        }

        // First collect claims all LP fees; if tokenCreatorShare > maxTokSwap, excess queues cleanly.
        uint256 creatorEthBefore = s.fdc.creatorEthBalance();
        s.fdc.collect(1);
        assertGt(s.fdc.creatorEthBalance(), creatorEthBefore);

        // Drain any remaining pendingCreatorTokens across follow-up calls without reverting.
        uint256 guard = 0;
        while (s.fdc.pendingCreatorTokens() > 0 && guard < 10) {
            uint256 prevPending = s.fdc.pendingCreatorTokens();
            uint256 prevCreatorEth = s.fdc.creatorEthBalance();
            s.fdc.collect(1);
            assertLt(s.fdc.pendingCreatorTokens(), prevPending);
            assertGt(s.fdc.creatorEthBalance(), prevCreatorEth);
            guard++;
        }
        assertEq(s.fdc.pendingCreatorTokens(), 0);

        // Creator payout address can withdraw all accumulated ETH cleanly.
        uint256 payoutBefore = creatorPayout.balance;
        vm.prank(creatorPayout);
        s.fdc.withdrawCreatorEth();
        assertGt(creatorPayout.balance, payoutBefore);
    }

    /// @notice Finding 4 (Medium, CTOGovernor): Passed proposals expire after CTO_EXECUTION_WINDOW
    ///         (7 days) and older proposals are invalidated once a later takeover executes.
    function test_ctoGovernorRejectsExpiredAndSupersededProposals() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);
        vm.warp(block.timestamp + SafetyConstants.OPENING_PHASE_DURATION + 1);

        // Give alice and bob eligible balances (> 0.5% each, combined > 10% circulating).
        for (uint256 i = 0; i < 4; i++) {
            vm.prank(alice);
            s.curve.buy{value: 0.005 ether}(1);
            vm.prank(bob);
            s.curve.buy{value: 0.005 ether}(1);
        }

        vm.warp(block.timestamp + SafetyConstants.CTO_MIN_HOLDING_AGE + 1);

        address candA = makeAddr("candidateA");
        address candB = makeAddr("candidateB");
        address candC = makeAddr("candidateC");

        // Create two competing proposals (pid1 and pid2) and pass both.
        vm.prank(alice);
        uint256 pid1 = s.governor.proposeSuccessor(candA);
        vm.warp(block.timestamp + 10);
        vm.prank(bob);
        uint256 pid2 = s.governor.proposeSuccessor(candB);

        vm.prank(alice);
        s.governor.castVote(pid1, true);
        vm.prank(bob);
        s.governor.castVote(pid1, true);

        vm.prank(alice);
        s.governor.castVote(pid2, true);
        vm.prank(bob);
        s.governor.castVote(pid2, true);

        // Advance past both vote windows and execute pid2 first.
        vm.warp(block.timestamp + SafetyConstants.CTO_VOTE_DURATION + 1);
        s.governor.executeProposal(pid2);
        assertEq(s.governor.currentOwner(), candB);

        // Attempting to replay older passed pid1 MUST revert ProposalSuperseded!
        vm.expectRevert(CTOGovernor.ProposalSuperseded.selector);
        s.governor.executeProposal(pid1);

        // Create pid3 AFTER the takeover, pass it, then let the 7d execution window expire.
        vm.warp(block.timestamp + 1);
        vm.prank(alice);
        uint256 pid3 = s.governor.proposeSuccessor(candC);
        vm.prank(alice);
        s.governor.castVote(pid3, true);
        vm.prank(bob);
        s.governor.castVote(pid3, true);

        // At exact expiry + 1 second, execution MUST revert ProposalExpired.
        uint256 expireTs = vm.getBlockTimestamp() + SafetyConstants.CTO_VOTE_DURATION
            + SafetyConstants.CTO_EXECUTION_WINDOW + 1;
        vm.warp(expireTs);
        vm.expectRevert(CTOGovernor.ProposalExpired.selector);
        s.governor.executeProposal(pid3);
    }

    /// @notice Finding 4 (Medium, BoostVault): Retroactively forfeiting an older missed quarter
    ///         after re-qualifying in newer quarters must NOT pause the active Veteran boost.
    function test_boostVaultRetroactiveForfeitDoesNotPauseVeteranAfterRequalification() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Micro);
        graduateCurve(s);
        uint256 launchTs = s.boostVault.launchTimestamp();

        // Qualify Q0.
        _postThreeUpdates(s, launchTs + 2 days);

        // Skip Q1 (miss updates), but fund Q1 with 0.1 ETH so it is forfeitable.
        vm.warp(launchTs + SafetyConstants.QUARTER_DURATION + 10 days);
        s.boostVault.fundCreatorBonus{value: 0.1 ether}();

        // Re-qualify in Q2 and qualify Q3 (entering Veteran tier).
        _postThreeUpdates(s, launchTs + 2 * SafetyConstants.QUARTER_DURATION + 2 days);
        _postThreeUpdates(s, launchTs + 3 * SafetyConstants.QUARTER_DURATION + 2 days);

        // Enter Q3's claim window (start of Q4): Veteran boost MUST be active at 18 bps.
        vm.warp(launchTs + 4 * SafetyConstants.QUARTER_DURATION + 1 hours);
        (uint256 qIdx, uint256 bpsBefore) = s.boostVault.activeCreatorBoostWindow();
        assertEq(qIdx, 3);
        assertEq(bpsBefore, 18);

        // Attacker calls forfeitUnqualifiedQuarter(1) retroactively!
        uint256 treasuryBefore = address(s.treasury).balance;
        vm.prank(bob);
        s.boostVault.forfeitUnqualifiedQuarter(1);

        // Q1 ETH moves to T1, yet Veteran boost stays unpaused and active at 18 bps!
        assertEq(address(s.treasury).balance, treasuryBefore + 0.1 ether);
        assertFalse(s.boostVault.veteranPaused());
        (, uint256 bpsAfter) = s.boostVault.activeCreatorBoostWindow();
        assertEq(bpsAfter, 18);

        // Skipping Q4 (newest quarter >= highestQualifiedQuarter) and forfeiting Q4 DOES pause Veteran.
        vm.warp(launchTs + 5 * SafetyConstants.QUARTER_DURATION + 1 hours);
        s.boostVault.forfeitUnqualifiedQuarter(4);
        assertTrue(s.boostVault.veteranPaused());
    }

    /// @notice Finding 5 (Low): A return-bombing payout recipient cannot DoS curve buys,
    ///         V4 swaps, or V2 escrowed fee claims; ETH safely credits to pendingPayouts.
    function test_returnBombPayoutRecipientDoesNotDosCurveOrV4OrV2() public {
        ReturnBombRecipient bomb = new ReturnBombRecipient();

        // 1. V4 suite with return-bomb creatorPayoutAddress.
        SafetyConstants.LaunchParams memory v4Params =
            defaultLaunchParams(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Micro);
        v4Params.creatorPayoutAddress = address(bomb);
        Suite memory v4 = launchSuite(creator, v4Params, 0);

        vm.warp(block.timestamp + SafetyConstants.OPENING_PHASE_DURATION + 1);
        vm.prank(alice);
        v4.curve.buy{value: 0.01 ether}(1);
        assertGt(v4.curve.pendingPayouts(address(bomb)), 0);

        graduateCurve(v4);
        PoolKey memory key = v4PoolKey(address(v4.token));
        vm.prank(bob);
        uint256 out = v4Router.buyExactEth{value: 0.02 ether}(key, 1, bob);
        assertGt(out, 0);
        assertGt(hook.pendingPayouts(address(bomb)), 0);

        // 2. V2 suite with return-bomb creatorPayoutAddress.
        SafetyConstants.LaunchParams memory v2Params =
            defaultLaunchParams(SafetyConstants.VenueType.UniswapV2, SafetyConstants.CurvePreset.Micro);
        v2Params.creatorPayoutAddress = address(bomb);
        Suite memory v2 = launchSuite(creator, v2Params, 0);
        graduateCurve(v2);

        address[] memory buyPath = new address[](2);
        buyPath[0] = address(weth);
        buyPath[1] = address(v2.token);
        vm.prank(bob);
        v2Router.swapExactETHForTokensSupportingFeeOnTransferTokens{value: 0.02 ether}(
            1, buyPath, bob, block.timestamp + 60
        );

        UniswapV2Adapter v2Adapter = UniswapV2Adapter(payable(address(v2.lpAdapter)));
        v2Adapter.claimEscrowedFees(1);
        assertGt(v2Adapter.pendingPayouts(address(bomb)), 0);
    }

    function _postThreeUpdates(Suite memory s, uint256 startTs) private {
        for (uint256 i = 0; i < 3; i++) {
            vm.warp(startTs + i * (SafetyConstants.CREATOR_UPDATE_MIN_SPACING + 1 hours));
            vm.prank(creator);
            s.boostVault.postUpdate(keccak256(abi.encode(startTs, i)));
        }
    }
}
