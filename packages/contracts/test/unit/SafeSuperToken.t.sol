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

        // 0.25% tx cap = 2,500,000 tokens. At start (12 ETH virtual / 1B tokens, spot
        // 1.2e-8), 0.035 ETH buys ~2.9M tokens -> exceeds the 0.25% opening tx cap.
        vm.prank(alice);
        vm.expectRevert(SafeSuperToken.OpeningTxCapExceeded.selector);
        s.curve.buy{value: 0.035 ether}(1);

        // 0.025 ETH (~2.08M tokens < 2.5M tx cap) succeeds.
        vm.prank(alice);
        uint256 out1 = s.curve.buy{value: 0.025 ether}(1);
        assertGt(out1, 0);

        // Second buy by same wallet in same block reverts OneBuyPerBlockInOpeningPhase.
        vm.prank(alice);
        vm.expectRevert(SafeSuperToken.OneBuyPerBlockInOpeningPhase.selector);
        s.curve.buy{value: 0.001 ether}(1);

        // Aggregate per-block cap on Base (0.50% = 5,000,000 tokens).
        // Bob buys ~2.3M tokens in same block (total ~4.4M <= 5M).
        vm.prank(bob);
        s.curve.buy{value: 0.028 ether}(1);

        // Charlie buying ~1.6M tokens in the same block exceeds the 0.50% block cap.
        vm.prank(charlie);
        vm.expectRevert(SafeSuperToken.OpeningBlockCapExceeded.selector);
        s.curve.buy{value: 0.020 ether}(1);

        // Next block resets per-block volume and per-wallet 1-buy/block limit.
        vm.roll(vm.getBlockNumber() + 1);
        vm.prank(alice);
        s.curve.buy{value: 0.025 ether}(1);

        // Next block: alice pushing past the 0.50% opening wallet cap (5M) reverts.
        vm.roll(vm.getBlockNumber() + 1);
        vm.prank(alice);
        vm.expectRevert(SafeSuperToken.WalletCapExceeded.selector);
        s.curve.buy{value: 0.025 ether}(1);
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

        // 0.022 ETH (~1.8M tokens) exceeds the 0.15% Robinhood per-block cap (1.5M)
        // even though it is below the 0.25% tx cap (2.5M)!
        vm.prank(alice);
        vm.expectRevert(SafeSuperToken.OpeningBlockCapExceeded.selector);
        s.curve.buy{value: 0.022 ether}(1);

        // 0.012 ETH (~1.0M tokens) succeeds in L2 block 500_000.
        vm.prank(alice);
        s.curve.buy{value: 0.012 ether}(1);

        // Advancing EVM block.number WITHOUT advancing ArbSys.arbBlockNumber() STILL blocks
        // a second buy by alice in the same L2 block!
        vm.roll(vm.getBlockNumber() + 5);
        vm.prank(alice);
        vm.expectRevert(SafeSuperToken.OneBuyPerBlockInOpeningPhase.selector);
        s.curve.buy{value: 0.012 ether}(1);

        // Advancing ArbSys.arbBlockNumber() unlocks the next L2 block.
        vm.mockCall(
            address(0x64), abi.encodeWithSignature("arbBlockNumber()"), abi.encode(uint256(500_001))
        );
        vm.prank(alice);
        s.curve.buy{value: 0.012 ether}(1);
    }

    function test_permanentWhaleWallAfterOpeningPhase() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);

        // Latch the opening phase off (25% of curve sold), then respect the permanent
        // 1% (10,000,000 tokens) W1 whale wall.
        completeOpeningPhase(s);
        assertFalse(s.token.isOpeningPhase());

        // Buy in chunks until well past 7,000,000 tokens (4 chunks ~ 8.7M, still under
        // the 1% wall).
        for (uint256 i = 0; i < 4; i++) {
            vm.prank(alice);
            s.curve.buy{value: 0.035 ether}(1);
        }
        assertGt(s.token.balanceOf(alice), 7_000_000e18);

        // Pushing over 1% (10,000,000 tokens) reverts WalletCapExceeded.
        vm.prank(alice);
        vm.expectRevert(SafeSuperToken.WalletCapExceeded.selector);
        s.curve.buy{value: 0.06 ether}(1);
    }

    function test_hardLockLinearRampTenureShorteningAndProportionalReset() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);
        uint256 lockup = s.token.lockupPeriod(); // 7 days

        // Alice buys lot 1 at T0 (opening phase; 0.005 ETH is under the 2.5M tx cap).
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

        // Read the bucket's own hard lock; the ramp midpoint sits at
        // startTs + bLock + bLock/2. Tenure is ~75% of 2*bLock there, so the tenure-
        // shortened ramp leaves ~80% of the lot unlocked.
        (uint256 bStart, uint32 bLock,) = s.token.bucketAt(alice, 0);
        assertGe(uint256(bLock), lockup); // velocity add-on can only stretch the lock
        vm.warp(bStart + uint256(bLock) + uint256(bLock) / 2);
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

        // After 2 * bLock from bucket start, all remaining tokens are 100% unlocked!
        vm.warp(bStart + 2 * uint256(bLock));
        assertEq(s.token.sellableBalanceOf(alice), s.token.balanceOf(alice));
    }

    function test_unlockedP2PCarriesFreeBalanceAndEnforcesRecipientCap() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);

        // Complete the opening phase, then buy 0.035 ether chunks across 5 wallets.
        completeOpeningPhase(s);

        address[5] memory wallets = [
            address(uint160(0xA000)),
            address(uint160(0xA001)),
            address(uint160(0xA002)),
            address(uint160(0xA003)),
            address(uint160(0xA004))
        ];
        // Each wallet buys 3 chunks (~6.5M tokens): under the permanent 1% wall, and
        // every lot is fully unlocked after 2 * MAX_LOCKUP.
        for (uint256 i = 0; i < wallets.length; i++) {
            vm.deal(wallets[i], 10 ether);
            for (uint256 j = 0; j < 3; j++) {
                vm.prank(wallets[i]);
                s.curve.buy{value: 0.035 ether}(1);
            }
        }
        vm.warp(vm.getBlockTimestamp() + 2 * SafetyConstants.MAX_LOCKUP + 1);
        for (uint256 i = 0; i < wallets.length; i++) {
            uint256 bal = s.token.balanceOf(wallets[i]);
            assertGt(bal, 5_000_000e18);
            assertLt(bal, 10_000_000e18); // under the W1 wall
        }

        // Wallet 0 transfers unlocked tokens to Bob P2P.
        uint256 transferAmt = s.token.balanceOf(wallets[0]) / 2;
        vm.prank(wallets[0]);
        assertTrue(s.token.transfer(bob, transferAmt));

        // Bob receives them directly into O(1) freeBalance and can immediately sell or re-transfer!
        assertEq(s.token.balanceOf(bob), transferAmt);
        assertEq(s.token.freeBalanceOf(bob), transferAmt);
        assertEq(s.token.sellableBalanceOf(bob), transferAmt);

        vm.prank(bob);
        assertTrue(s.token.transfer(charlie, transferAmt / 2));
        assertEq(s.token.freeBalanceOf(charlie), transferAmt / 2);

        // P2P transfer exceeding recipient's 1% W1 whale wall reverts. Transfer from the
        // remaining unlocked wallets into charlie, sizing each hop against charlie's
        // remaining capacity so the wall is reached exactly and one more token busts it.
        uint256 wall = 10_000_000e18;
        for (uint256 i = 1; i < wallets.length; i++) {
            address tmp = wallets[i];
            uint256 bal = s.token.balanceOf(tmp);
            uint256 room = wall - s.token.balanceOf(charlie);
            if (bal <= room) {
                vm.prank(tmp);
                s.token.transfer(charlie, bal);
            } else {
                vm.prank(tmp);
                s.token.transfer(charlie, room);
                assertEq(s.token.balanceOf(charlie), wall);
                vm.prank(tmp);
                vm.expectRevert(SafeSuperToken.WalletCapExceeded.selector);
                s.token.transfer(charlie, 1);
                break;
            }
        }
        assertEq(s.token.balanceOf(charlie), wall);
    }

    function test_bounded32BucketsMergeNeverRevertsOnBuy() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);

        // Buy on 40 consecutive distinct days (exceeding MAX_DAILY_BUCKETS = 32). The
        // opening phase persists (no duration warp), so each buy needs its own block for
        // the one-buy-per-block rule.
        for (uint256 day = 0; day < 40; day++) {
            vm.roll(vm.getBlockNumber() + 1);
            vm.prank(alice);
            s.curve.buy{value: 0.0002 ether}(1);
            assertLe(s.token.bucketCountOf(alice), SafetyConstants.MAX_DAILY_BUCKETS);
            vm.warp(block.timestamp + 1 days);
        }

        // Wait until all matured (2 * MAX_LOCKUP covers any velocity-stretched bucket);
        // sellable equals full balance.
        vm.warp(block.timestamp + 2 * SafetyConstants.MAX_LOCKUP + 1);
        assertEq(s.token.sellableBalanceOf(alice), s.token.balanceOf(alice));
    }

    function test_directTransfersToProtectedProtocolAddressesBlocked() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);

        vm.prank(alice);
        s.curve.buy{value: 0.005 ether}(1);
        vm.warp(block.timestamp + 2 * SafetyConstants.MAX_LOCKUP + 1);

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

    function test_openingPhasePersistsAcrossTimeUntil25PctCurveSoldAndLatchesOff() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);

        assertTrue(s.token.isOpeningPhase());
        assertFalse(s.token.openingCompleted());

        // v1.1: the opening phase is no longer duration-bounded; 15 minutes of calm buys
        // changes nothing.
        vm.warp(block.timestamp + 15 minutes);
        assertTrue(s.token.isOpeningPhase());

        // Even a full week later the 0.25% opening tx cap still binds.
        vm.warp(block.timestamp + 7 days);
        assertTrue(s.token.isOpeningPhase());
        vm.prank(alice);
        vm.expectRevert(SafeSuperToken.OpeningTxCapExceeded.selector);
        s.curve.buy{value: 0.035 ether}(1);

        // Drive bounded buys until 25% of curve tokens are sold; the phase latches off.
        address[] memory openers = completeOpeningPhase(s);
        assertFalse(s.token.isOpeningPhase());
        assertTrue(s.token.openingCompleted());
        assertGe(s.token.curveTokensSold(), s.token.openingCurveThreshold());
        assertGt(openers.length, 0);

        // One-way latch: after all openers sell back below the threshold, the opening
        // phase never re-arms.
        vm.warp(vm.getBlockTimestamp() + 2 * SafetyConstants.MAX_LOCKUP + 1);
        for (uint256 i = 0; i < openers.length; i++) {
            uint256 bal = s.token.balanceOf(openers[i]);
            if (bal == 0) continue;
            vm.startPrank(openers[i]);
            s.token.approve(address(s.curve), bal);
            s.curve.sell(bal, 1);
            vm.stopPrank();
        }
        assertLt(s.token.curveTokensSold(), s.token.openingCurveThreshold());
        assertFalse(s.token.isOpeningPhase());
        assertTrue(s.token.openingCompleted());
    }

    function test_velocityLockupScalesMonotonicallyDecaysAndNeverBlocksOrRelocks() public {
        SafetyConstants.LaunchParams memory p =
            defaultLaunchParams(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);
        p.lockupPeriod = SafetyConstants.MIN_LOCKUP;
        Suite memory s = launchSuite(creator, p, 0);

        // Calm small buy: velocity add-on is tiny (83k tokens of 25M window volume).
        vm.prank(alice);
        s.curve.buy{value: 0.001 ether}(1);
        (, uint32 lock0,) = s.token.bucketAt(alice, 0);
        assertLt(uint256(lock0), uint256(SafetyConstants.MIN_LOCKUP) + 1 hours);

        // Rapid burst: eight wallets buy 0.028 ether chunks in fast consecutive blocks
        // (~2.2M tokens/chunk, max two chunks per wallet = 4.4M, under the 5M opening
        // wallet cap; two per block = 4.4M, under the 5M block cap; chunk under the
        // 2.5M tx cap). Nothing reverts, yet the global rolling volume crosses the 25M
        // saturation point, stretching alice's same-day bucket lock toward MAX_LOCKUP.
        address[8] memory burst = [
            address(uint160(0xB000)),
            address(uint160(0xB001)),
            address(uint160(0xB002)),
            address(uint160(0xB003)),
            address(uint160(0xB004)),
            address(uint160(0xB005)),
            address(uint160(0xB006)),
            address(uint160(0xB007))
        ];
        for (uint256 i = 0; i < burst.length; i++) {
            vm.deal(burst[i], 10 ether);
        }
        vm.roll(vm.getBlockNumber() + 1);
        uint32 prevLock = lock0;
        // Blocks 0-3: eight burst wallets, two per block (~17.6M global volume).
        for (uint256 blk = 0; blk < 4; blk++) {
            vm.prank(burst[2 * blk]);
            s.curve.buy{value: 0.028 ether}(1);
            vm.prank(burst[2 * blk + 1]);
            s.curve.buy{value: 0.028 ether}(1);
            vm.roll(vm.getBlockNumber() + 1);
            vm.warp(vm.getBlockTimestamp() + 2);
        }
        // Block 4: alice's first burst buy at ~20M of 25M window volume: her bucket
        // lock stretches to ~11.7 days, strictly above lock0 and below MAX.
        vm.prank(alice);
        s.curve.buy{value: 0.028 ether}(1);
        (, uint32 lockMid,) = s.token.bucketAt(alice, 0);
        assertGt(uint256(lockMid), uint256(prevLock));
        assertLt(uint256(lockMid), uint256(SafetyConstants.MAX_LOCKUP));
        prevLock = lockMid;
        vm.prank(burst[0]);
        s.curve.buy{value: 0.028 ether}(1);
        vm.roll(vm.getBlockNumber() + 1);
        vm.warp(vm.getBlockTimestamp() + 2);
        // Blocks 5-8: remaining wallet capacity pushes global volume past 25M.
        vm.prank(burst[1]);
        s.curve.buy{value: 0.028 ether}(1);
        vm.prank(burst[2]);
        s.curve.buy{value: 0.028 ether}(1);
        vm.roll(vm.getBlockNumber() + 1);
        vm.warp(vm.getBlockTimestamp() + 2);
        vm.prank(burst[3]);
        s.curve.buy{value: 0.028 ether}(1);
        vm.prank(burst[4]);
        s.curve.buy{value: 0.028 ether}(1);
        vm.roll(vm.getBlockNumber() + 1);
        vm.warp(vm.getBlockTimestamp() + 2);
        vm.prank(burst[5]);
        s.curve.buy{value: 0.028 ether}(1);
        vm.prank(burst[6]);
        s.curve.buy{value: 0.028 ether}(1);
        vm.roll(vm.getBlockNumber() + 1);
        vm.warp(vm.getBlockTimestamp() + 2);
        vm.prank(burst[7]);
        s.curve.buy{value: 0.028 ether}(1);
        vm.roll(vm.getBlockNumber() + 1);
        vm.warp(vm.getBlockTimestamp() + 2);
        // Block 9: alice's second burst buy sees >= 25M window volume: lock hits MAX.
        vm.prank(alice);
        s.curve.buy{value: 0.028 ether}(1);
        (, uint32 lockNow,) = s.token.bucketAt(alice, 0);
        assertGe(uint256(lockNow), uint256(prevLock)); // monotonic, never shortens
        assertEq(uint256(lockNow), uint256(SafetyConstants.MAX_LOCKUP));

        // Same-day coalescing keeps max(oldLock, newLock): a calm small buy an hour
        // later (velocity fully decayed) does NOT shorten the 14-day bucket lock.
        vm.roll(vm.getBlockNumber() + 1);
        vm.warp(vm.getBlockTimestamp() + 1 hours);
        vm.prank(alice);
        s.curve.buy{value: 0.001 ether}(1);
        (, uint32 lockCoalesced,) = s.token.bucketAt(alice, 0);
        assertEq(uint256(lockCoalesced), uint256(SafetyConstants.MAX_LOCKUP));

        // After the velocity window passes, the previewed lockup decays near MIN_LOCKUP.
        vm.warp(vm.getBlockTimestamp() + SafetyConstants.VELOCITY_WINDOW + 1);
        uint256 preview = s.token.previewEffectiveLockup(100_000e18);
        assertApproxEqRel(preview, uint256(SafetyConstants.MIN_LOCKUP), 0.02e18);

        // Matured lots are 100% sellable and selling never re-locks the account.
        vm.warp(vm.getBlockTimestamp() + 2 * SafetyConstants.MAX_LOCKUP + 1);
        assertEq(s.token.sellableBalanceOf(alice), s.token.balanceOf(alice));
        vm.startPrank(alice);
        s.token.approve(address(s.curve), s.token.balanceOf(alice));
        s.curve.sell(s.token.balanceOf(alice), 1);
        vm.stopPrank();
        assertEq(s.token.balanceOf(alice), 0);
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
