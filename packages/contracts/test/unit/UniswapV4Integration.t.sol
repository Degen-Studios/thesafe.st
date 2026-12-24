// packages/contracts/test/unit/UniswapV4Integration.t.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";

import {SafetyConstants} from "../../src/libraries/SafetyConstants.sol";
import {SafeSuperHook} from "../../src/dex/SafeSuperHook.sol";
import {UniswapV4Adapter} from "../../src/dex/UniswapV4Adapter.sol";
import {ProtocolHarness} from "../mocks/ProtocolHarness.sol";

/// @title UniswapV4IntegrationTest
/// @notice End-to-end integration tests against the REAL Uniswap V4 PoolManager,
///         PositionManager, and mined SafeSuperHook singleton: exact-in & exact-out
///         buys/sells, native ETH fee capture, direct 0.30% token burn, 3% impact
///         enforcement, ring-buffer TWAP & sell-volume tracking, and UniswapV4Adapter
///         sealed single-NFT custody invariants.
contract UniswapV4IntegrationTest is ProtocolHarness {
    using PoolIdLibrary for PoolKey;

    function test_v4EndToEndExactInAndExactOutBuysAndSells() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Micro);
        address[] memory curveBuyers = graduateCurve(s);
        PoolKey memory key = v4PoolKey(address(s.token));
        bytes32 pid = PoolId.unwrap(key.toId());

        assertTrue(hook.isPoolRegistered(pid));
        assertEq(hook.poolToken(pid), address(s.token));

        // Verify NFT is owned strictly by UniswapV4Adapter.
        (,,,, uint128 initialLiq,) = s.lpAdapter.position();
        uint256 posId = UniswapV4Adapter(payable(address(s.lpAdapter))).sealedPositionId();
        assertEq(IERC721(address(positionManager)).ownerOf(posId), address(s.lpAdapter));
        assertGt(initialLiq, 0);

        // 1. Exact-in buy via V4SwapHelper: native ETH fee capture + direct 0.30% burn.
        uint256 platBefore = platformTreasury.balance;
        uint256 polBefore = s.fdc.polEthBalance();
        uint256 holderBefore = s.boostVault.holderBoostPool();
        uint256 creatorBefore = creatorPayout.balance;
        uint256 t1Before = address(s.treasury).balance;
        uint256 supplyBefore = s.token.totalSupply();

        uint256 buyEth = 0.05 ether;
        vm.prank(alice);
        uint256 aliceTokens = v4Router.buyExactEth{value: buyEth}(key, 1, alice);

        assertGt(aliceTokens, 0);
        assertEq(s.token.balanceOf(alice), aliceTokens);
        assertEq(s.token.sellableBalanceOf(alice), 0); // Locked after V4 buy!

        // Exact native-ETH fee capture from the 0.05 ETH swap input.
        assertEq(platformTreasury.balance - platBefore, (buyEth * 15) / 10_000);
        assertEq(address(s.treasury).balance - t1Before, (buyEth * 5) / 10_000);
        assertEq(s.fdc.polEthBalance() - polBefore, (buyEth * 30) / 10_000);
        assertEq(s.boostVault.holderBoostPool() - holderBefore, (buyEth * 10) / 10_000);
        assertEq(creatorPayout.balance - creatorBefore, (buyEth * 100) / 10_000);
        // Direct 0.30% token burn occurred inside afterSwap!
        assertLt(s.token.totalSupply(), supplyBefore);

        // 2. Exact-out buy via V4SwapHelper.
        vm.warp(block.timestamp + 60);
        uint256 exactWanted = 200_000e18;
        vm.prank(bob);
        uint256 ethSpent = v4Router.buyExactTokens{value: 0.1 ether}(key, exactWanted, bob);
        assertGt(ethSpent, 0);
        assertGt(s.token.balanceOf(bob), 0);

        // 3. Advance past lockup so curveBuyers[0] can sell on V4 (exact-in & exact-out).
        vm.warp(block.timestamp + 2 * SafetyConstants.DEFAULT_LOCKUP + 1);
        address seller = curveBuyers[0];
        uint256 sellerBal = s.token.balanceOf(seller);
        assertGt(sellerBal, 0);

        uint256 supplyBeforeSell = s.token.totalSupply();
        uint256 sellAmt = sellerBal / 4;

        vm.startPrank(seller);
        s.token.approve(address(v4Router), sellerBal);
        uint256 ethReceived = v4Router.sellExactTokens(key, sellAmt, 1, seller);
        vm.stopPrank();

        assertGt(ethReceived, 0);
        // Direct 0.30% token burn reduced totalSupply on sell!
        assertLt(s.token.totalSupply(), supplyBeforeSell);

        // Rolling 1h sell volume recorded for T2 circuit breaker!
        (uint256 vol1h, uint256 vol24h,) = hook.getSellVolumeStats(pid);
        assertGt(vol1h, 0);
        assertEq(vol24h, vol1h);

        // 4. Exact-out sell (sell for exact ETH).
        vm.warp(block.timestamp + 60);
        vm.prank(seller);
        uint256 tokSpent = v4Router.sellForExactEth(key, 0.005 ether, sellerBal / 4, seller);
        assertGt(tokSpent, 0);

        // 5. Ring-buffer TWAP oracle returns a valid mean tick over trailing window.
        vm.warp(block.timestamp + 120);
        int256 twapTick = hook.consultTwap(pid, 120);
        assertTrue(twapTick != 0);
    }

    function test_v4HookEnforces3PctImpactCapAndDustFloor() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Micro);
        graduateCurve(s);
        PoolKey memory key = v4PoolKey(address(s.token));

        // Dust floor: < 0.0001 ETH reverts inside beforeSwap.
        vm.prank(alice);
        vm.expectRevert();
        v4Router.buyExactEth{value: 0.00005 ether}(key, 1, alice);

        // 3% price impact cap: pool has 6 ETH; a 0.25 ETH single swap moves spot > 3% -> reverts!
        vm.prank(alice);
        vm.expectRevert();
        v4Router.buyExactEth{value: 0.25 ether}(key, 1, alice);
    }

    function test_v4AdapterEnforcesOnlyFdcAndRejectsSecondDepositOrUnauthorizedNft() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Micro);
        graduateCurve(s);

        UniswapV4Adapter adapter = UniswapV4Adapter(payable(address(s.lpAdapter)));

        // Re-depositing reverts AlreadySealed / OnlyCurve.
        vm.prank(alice);
        vm.expectRevert(UniswapV4Adapter.OnlyCurve.selector);
        adapter.deposit(999);

        // Non-FDC cannot call claimFees or addLiquidity.
        vm.prank(alice);
        vm.expectRevert(UniswapV4Adapter.OnlyFDC.selector);
        adapter.claimFees();

        vm.prank(alice);
        vm.expectRevert(UniswapV4Adapter.OnlyFDC.selector);
        adapter.addLiquidity{value: 0.01 ether}(0.01 ether, 100 ether, 1);

        // Unauthorized ERC-721 transfer to sealed adapter reverts UnauthorizedNFT.
        vm.prank(alice);
        vm.expectRevert(UniswapV4Adapter.UnauthorizedNFT.selector);
        adapter.onERC721Received(alice, alice, 123, "");

        // Even PositionManager cannot send a second NFT once isSealed == true.
        vm.prank(address(positionManager));
        vm.expectRevert(UniswapV4Adapter.UnauthorizedNFT.selector);
        adapter.onERC721Received(alice, alice, 123, "");
    }

    function test_v4HookRejectsUnauthorizedPoolRegistration() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Micro);
        PoolKey memory key = v4PoolKey(address(s.token));

        vm.prank(alice);
        vm.expectRevert(SafeSuperHook.UnauthorizedRegistrar.selector);
        hook.registerPool(PoolId.unwrap(key.toId()), address(s.token));
    }
}
