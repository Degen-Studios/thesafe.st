// packages/contracts/test/unit/SafeSuperToken.t.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {SafetyConstants} from "../../src/libraries/SafetyConstants.sol";
import {LotLedgerLib} from "../../src/libraries/LotLedgerLib.sol";
import {ChainConfigLib} from "../../src/libraries/ChainConfigLib.sol";
import {SafeSuperToken} from "../../src/core/SafeSuperToken.sol";
import {TokenFactory} from "../../src/core/TokenFactory.sol";
import {ProtocolHarness} from "../mocks/ProtocolHarness.sol";

/// @title SafeSuperTokenTest
/// @notice Unit tests covering fixed supply, opening-phase caps (Base vs Robinhood Chain),
///         permanent W1 whale wall, 3-14d hard lock, linear unlock ramp with TWAB tenure
///         shortening and proportional reset, unlocked P2P transfer rules, bounded 32-bucket
///         storage, and section 8.5 direct-transfer protection.
contract SafeSuperTokenTest is ProtocolHarness {
    function test_fixedSupplyAndZeroMint() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);

        assertEq(s.token.totalSupply(), SafetyConstants.TOTAL_SUPPLY);
        assertEq(s.token.balanceOf(address(s.curve)), SafetyConstants.TOTAL_SUPPLY);
        assertEq(s.token.name(), "SafeSuper Test");
        assertEq(s.token.symbol(), "SAFE");
        assertEq(s.token.lockupPeriod(), SafetyConstants.DEFAULT_LOCKUP);

        // Unauthorized burnFromProtocol reverts.
        vm.prank(alice);
        vm.expectRevert(SafeSuperToken.Unauthorized.selector);
        s.token.burnFromProtocol(1 ether);
    }

    function test_openingPhaseCaps_txBlockWalletAndOneBuyPerBlock() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);

        // 0.25% tx cap = 2,500,000 tokens. At start (3 ETH virtual / 1.04166B tokens),
        // 0.008 ETH buys ~2.7M tokens -> exceeds 0.25% opening tx cap.
        vm.prank(alice);
        vm.expectRevert(SafeSuperToken.OpeningTxCapExceeded.selector);
        s.curve.buy{value: 0.009 ether}(1);

        // Small valid buy (~1.7M tokens < 0.25% tx cap).
        vm.prank(alice);
        uint256 out1 = s.curve.buy{value: 0.005 ether}(1);
        assertGt(out1, 0);

        // Second buy by same wallet in same block reverts OneBuyPerBlockInOpeningPhase.
        vm.prank(alice);
        vm.expectRevert(SafeSuperToken.OneBuyPerBlockInOpeningPhase.selector);
        s.curve.buy{value: 0.001 ether}(1);

        // Aggregate per-block cap on Base (0.50% = 5,000,000 tokens).
        // Bob buys ~2.3M tokens in same block (total ~4.0M <= 5M).
        vm.prank(bob);
        s.curve.buy{value: 0.007 ether}(1);

        // Charlie buying ~2.0M tokens in the same block exceeds 0.50% block cap.
        vm.prank(charlie);
        vm.expectRevert(SafeSuperToken.OpeningBlockCapExceeded.selector);
        s.curve.buy{value: 0.006 ether}(1);

        // Next block resets per-block volume and per-wallet 1-buy/block limit.
        vm.roll(vm.getBlockNumber() + 1);
        vm.prank(alice);
        s.curve.buy{value: 0.005 ether}(1);

        // Next block: alice pushing past 0.50% opening wallet cap reverts WalletCapExceeded.
        vm.roll(vm.getBlockNumber() + 1);
        vm.prank(alice);
        vm.expectRevert(SafeSuperToken.WalletCapExceeded.selector);
        s.curve.buy{value: 0.007 ether}(1);
    }

    function test_robinhoodChainArbSysPerBlockCap() public {
        // Mock Arbitrum Nitro ArbSys(0x64).arbBlockNumber() and simulate Robinhood Chain (4663).
        vm.mockCall(
            address(0x64), abi.encodeWithSignature("arbBlockNumber()"), abi.encode(uint256(500_000))
        );

        // Switch chainId to 4663; ChainConfigLib.get(4663) has openingPerBlockCapBps = 15 (0.15%).
        vm.chainId(ChainConfigLib.ROBINHOOD_CHAIN);

        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);
        assertEq(s.token.openingPerBlockCapBps(), 15);

        // 0.005 ETH buys ~1.67M tokens -> exceeds 0.15% Robinhood per-block cap (1.5M)
        // even though it is below the 0.25% tx cap (2.5M)!
        vm.prank(alice);
        vm.expectRevert(SafeSuperToken.OpeningBlockCapExceeded.selector);
        s.curve.buy{value: 0.005 ether}(1);

        // 0.003 ETH (~1.0M tokens) succeeds in L2 block 500_000.
        vm.prank(alice);
        s.curve.buy{value: 0.003 ether}(1);

        // Advancing EVM block.number WITHOUT advancing ArbSys.arbBlockNumber() STILL blocks
        // a second buy by alice in the same L2 block!
        vm.roll(vm.getBlockNumber() + 5);
        vm.prank(alice);
        vm.expectRevert(SafeSuperToken.OneBuyPerBlockInOpeningPhase.selector);
        s.curve.buy{value: 0.001 ether}(1);

        // Advancing ArbSys.arbBlockNumber() unlocks the next L2 block.
        vm.mockCall(
            address(0x64), abi.encodeWithSignature("arbBlockNumber()"), abi.encode(uint256(500_001))
        );
        vm.prank(alice);
        s.curve.buy{value: 0.003 ether}(1);
    }

    function test_permanentWhaleWallAfterOpeningPhase() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);

        vm.warp(block.timestamp + SafetyConstants.OPENING_PHASE_DURATION + 1);
        vm.roll(block.number + 10);

        // Buy in small chunks until near 1% (10,000,000 tokens).
        for (uint256 i = 0; i < 4; i++) {
            vm.prank(alice);
            s.curve.buy{value: 0.006 ether}(1);
        }
        assertGt(s.token.balanceOf(alice), 7_000_000e18);

        // Pushing over 1% (10,000,000 tokens) reverts WalletCapExceeded.
        vm.prank(alice);
        vm.expectRevert(SafeSuperToken.WalletCapExceeded.selector);
        s.curve.buy{value: 0.012 ether}(1);
    }

    function test_hardLockLinearRampTenureShorteningAndProportionalReset() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);
        uint256 lockup = s.token.lockupPeriod(); // 7 days

        vm.warp(block.timestamp + SafetyConstants.OPENING_PHASE_DURATION + 1);

        // Alice buys lot 1 at T0.
        vm.prank(alice);
        uint256 lot1 = s.curve.buy{value: 0.005 ether}(1);
        assertEq(s.token.sellableBalanceOf(alice), 0);
        assertEq(s.token.freeBalanceOf(alice), 0);

        // Cannot sell or P2P-transfer during hard lock (day 3).
        vm.warp(block.timestamp + 3 days);
        assertEq(s.token.sellableBalanceOf(alice), 0);

        vm.startPrank(alice);
        s.token.approve(address(s.curve), lot1);
        vm.expectRevert(LotLedgerLib.InsufficientSellable.selector);
        s.curve.sell(1 ether, 1);

        vm.expectRevert(LotLedgerLib.InsufficientSellable.selector);
        s.token.transfer(bob, 1 ether);
        vm.stopPrank();

        // At midpoint of ramp (lockup + lockup/2 = 10.5 days), tenure is 10.5d (~75% of 2*lockup).
        // Ramp shortened by 50% * (10.5 / 14) = 37.5%, so effective ramp = 62.5% * 7d = 4.375d.
        // Elapsed since lockup = 3.5d => unlocked ratio = 3.5 / 4.375 = 80%!
        vm.warp(block.timestamp + (lockup - 3 days) + (lockup / 2));
        uint256 sellableMid = s.token.sellableBalanceOf(alice);
        assertApproxEqRel(sellableMid, (lot1 * 80) / 100, 0.01e18);

        // Partial trim of 50% proportionally resets TWAB tenure by ~50%.
        uint256 tenureBefore = s.token.tenureOf(alice);
        assertGt(tenureBefore, 0);
        uint256 trimAmt = lot1 / 2;
        vm.prank(alice);
        s.curve.sell(trimAmt, 1);

        uint256 tenureAfter = s.token.tenureOf(alice);
        assertApproxEqRel(tenureAfter, tenureBefore / 2, 0.02e18);

        // After full 2 * lockup (14 days from buy), all remaining tokens are 100% unlocked!
        vm.warp(block.timestamp + lockup);
        assertEq(s.token.sellableBalanceOf(alice), s.token.balanceOf(alice));
    }

    function test_unlockedP2PCarriesFreeBalanceAndEnforcesRecipientCap() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);

        vm.warp(block.timestamp + SafetyConstants.OPENING_PHASE_DURATION + 1);
        vm.prank(alice);
        uint256 bought = s.curve.buy{value: 0.005 ether}(1);

        // Wait until lot is fully unlocked (2 * 7 days).
        vm.warp(block.timestamp + 2 * SafetyConstants.DEFAULT_LOCKUP + 1);
        assertEq(s.token.sellableBalanceOf(alice), bought);

        // Alice transfers unlocked tokens to Bob P2P.
        uint256 transferAmt = bought / 2;
        vm.prank(alice);
        assertTrue(s.token.transfer(bob, transferAmt));

        // Bob receives them directly into O(1) freeBalance and can immediately sell or re-transfer!
        assertEq(s.token.balanceOf(bob), transferAmt);
        assertEq(s.token.freeBalanceOf(bob), transferAmt);
        assertEq(s.token.sellableBalanceOf(bob), transferAmt);

        vm.prank(bob);
        assertTrue(s.token.transfer(charlie, transferAmt / 2));
        assertEq(s.token.freeBalanceOf(charlie), transferAmt / 2);

        // P2P transfer exceeding recipient's 1% W1 whale wall reverts.
        // Fill Bob close to 1% cap first.
        for (uint256 i = 0; i < 5; i++) {
            address tmp = address(uint160(0xA000 + i));
            vm.deal(tmp, 1 ether);
            vm.prank(tmp);
            s.curve.buy{value: 0.006 ether}(1);
        }
        vm.warp(block.timestamp + 2 * SafetyConstants.DEFAULT_LOCKUP + 1);

        // Transfer from 4 unlocked holders into charlie until charlie hits 1% cap.
        for (uint256 i = 0; i < 4; i++) {
            address tmp = address(uint160(0xA000 + i));
            uint256 bal = s.token.balanceOf(tmp);
            vm.prank(tmp);
            s.token.transfer(charlie, bal);
        }
        address fifth = address(uint160(0xA004));
        uint256 fifthBal = s.token.balanceOf(fifth);
        vm.prank(fifth);
        vm.expectRevert(SafeSuperToken.WalletCapExceeded.selector);
        s.token.transfer(charlie, fifthBal);
    }

    function test_bounded32BucketsMergeNeverRevertsOnBuy() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);

        vm.warp(block.timestamp + SafetyConstants.OPENING_PHASE_DURATION + 1);

        // Buy on 40 consecutive distinct days (exceeding MAX_DAILY_BUCKETS = 32).
        for (uint256 day = 0; day < 40; day++) {
            vm.prank(alice);
            s.curve.buy{value: 0.0002 ether}(1);
            assertLe(s.token.bucketCountOf(alice), SafetyConstants.MAX_DAILY_BUCKETS);
            vm.warp(block.timestamp + 1 days);
        }

        // Wait until all matured; sellable equals full balance.
        vm.warp(block.timestamp + 2 * SafetyConstants.DEFAULT_LOCKUP + 1);
        assertEq(s.token.sellableBalanceOf(alice), s.token.balanceOf(alice));
    }

    function test_directTransfersToProtectedProtocolAddressesBlocked() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);

        vm.warp(block.timestamp + SafetyConstants.OPENING_PHASE_DURATION + 1);
        vm.prank(alice);
        s.curve.buy{value: 0.005 ether}(1);
        vm.warp(block.timestamp + 2 * SafetyConstants.DEFAULT_LOCKUP + 1);

        address[7] memory protectedAddrs = [
            address(s.curve),
            address(s.boostVault),
            address(s.governor),
            address(s.treasury),
            address(s.lpAdapter),
            address(s.fdc),
            address(hook)
        ];

        for (uint256 i = 0; i < protectedAddrs.length; i++) {
            vm.prank(alice);
            vm.expectRevert(SafeSuperToken.DirectTransferToProtocolAddress.selector);
            s.token.transfer(protectedAddrs[i], 1 ether);
        }
    }

    function test_factoryParameterValidation() public {
        SafetyConstants.LaunchParams memory bad =
            defaultLaunchParams(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);

        bad.lockupPeriod = 2 days;
        vm.prank(creator);
        vm.expectRevert(TokenFactory.InvalidLockupPeriod.selector);
        factory.launchToken(bad);

        bad.lockupPeriod = 15 days;
        vm.prank(creator);
        vm.expectRevert(TokenFactory.InvalidLockupPeriod.selector);
        factory.launchToken(bad);

        bad.lockupPeriod = 7 days;
        bad.buyCreatorFeeBps = 201;
        vm.prank(creator);
        vm.expectRevert(TokenFactory.InvalidCreatorFee.selector);
        factory.launchToken(bad);

        bad.buyCreatorFeeBps = 100;
        bad.creatorPayoutAddress = address(0);
        vm.prank(creator);
        vm.expectRevert(TokenFactory.ZeroAddress.selector);
        factory.launchToken(bad);

        // Optional atomic launch buy enforces opening-phase caps & lockups on deployer!
        SafetyConstants.LaunchParams memory good =
            defaultLaunchParams(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);
        Suite memory s = launchSuite(creator, good, 0.004 ether);
        assertGt(s.token.balanceOf(creator), 0);
        assertEq(s.token.sellableBalanceOf(creator), 0); // Deployer tokens are locked!
    }
}
