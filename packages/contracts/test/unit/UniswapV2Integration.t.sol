// packages/contracts/test/unit/UniswapV2Integration.t.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {SafetyConstants} from "../../src/libraries/SafetyConstants.sol";
import {UniswapV2Adapter} from "../../src/dex/UniswapV2Adapter.sol";
import {ProtocolHarness} from "../mocks/ProtocolHarness.sol";

/// @title UniswapV2IntegrationTest
/// @notice End-to-end integration tests for the Uniswap V2 fallback venue: atomic
///         graduation burning LP tokens straight to 0x...dEaD in the same transaction,
///         transfer-fee escrow accounting with zero swaps inside _update, permissionless
///         claimEscrowedFees(minEthOut > 0), and FDC sealed addLiquidity burning new LP.
contract UniswapV2IntegrationTest is ProtocolHarness {
    function test_v2GraduationBurnsLpToDeadAndEscrowsFeesWithoutSwapInUpdate() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV2, SafetyConstants.CurvePreset.Micro);
        address[] memory curveBuyers = graduateCurve(s);

        address pair = s.token.v2Pair();
        assertTrue(pair != address(0));
        assertTrue(s.token.graduated());

        // LP tokens minted directly to 0x...dEaD in the same graduation transaction;
        // curve and adapter hold ZERO LP tokens!
        uint256 deadLpBefore = IERC20(pair).balanceOf(SafetyConstants.DEAD_ADDRESS);
        assertGt(deadLpBefore, 0);
        assertEq(IERC20(pair).balanceOf(address(s.curve)), 0);
        assertEq(IERC20(pair).balanceOf(address(s.lpAdapter)), 0);

        // Buy on V2 via Router02: triggers direct 0.30% token burn + token escrow to lpAdapter
        // with ZERO swaps inside SafeSuperToken._update.
        uint256 supplyBefore = s.token.totalSupply();
        address[] memory buyPath = new address[](2);
        buyPath[0] = address(weth);
        buyPath[1] = address(s.token);

        vm.prank(alice);
        v2Router.swapExactETHForTokensSupportingFeeOnTransferTokens{value: 0.05 ether}(
            1, buyPath, alice, block.timestamp + 60
        );

        assertGt(s.token.balanceOf(alice), 0);
        assertEq(s.token.sellableBalanceOf(alice), 0); // Locked after V2 buy!
        assertLt(s.token.totalSupply(), supplyBefore);

        // Escrowed tokens accumulated on UniswapV2Adapter!
        uint256 escrowedAfterBuy = s.token.balanceOf(address(s.lpAdapter));
        assertGt(escrowedAfterBuy, 0);

        // Advance past lockup and sell via V2Router02.
        vm.warp(vm.getBlockTimestamp() + 2 * SafetyConstants.DEFAULT_LOCKUP + 1);
        address seller = curveBuyers[0];
        uint256 sellAmt = s.token.balanceOf(seller) / 3;
        address[] memory sellPath = new address[](2);
        sellPath[0] = address(s.token);
        sellPath[1] = address(weth);

        uint256 sellerEthBefore = seller.balance;
        vm.startPrank(seller);
        s.token.approve(address(v2Router), sellAmt);
        v2Router.swapExactTokensForETHSupportingFeeOnTransferTokens(
            sellAmt, 1, sellPath, seller, vm.getBlockTimestamp() + 60
        );
        vm.stopPrank();
        assertGt(seller.balance, sellerEthBefore);

        // Permissionless claimEscrowedFees converts escrowed fee tokens to ETH and routes them.
        UniswapV2Adapter v2Adapter = UniswapV2Adapter(payable(address(s.lpAdapter)));

        // Zero minEthOut reverts InvalidAmount.
        vm.prank(bob);
        vm.expectRevert(UniswapV2Adapter.InvalidAmount.selector);
        v2Adapter.claimEscrowedFees(0);

        uint256 platBefore = platformTreasury.balance;
        uint256 polBefore = s.fdc.polEthBalance();
        uint256 holderBefore = s.boostVault.holderBoostPool();
        uint256 creatorBefore = creatorPayout.balance;
        uint256 t1Before = address(s.treasury).balance;

        vm.prank(bob);
        v2Adapter.claimEscrowedFees(1);
        assertGt(platformTreasury.balance, platBefore);
        assertGt(s.fdc.polEthBalance(), polBefore);
        assertGt(s.boostVault.holderBoostPool(), holderBefore);
        assertGt(creatorPayout.balance, creatorBefore);
        assertGt(address(s.treasury).balance, t1Before);

        // Calling FDC addSealedLiquidity adds paired V2 LP and burns it permanently to 0x...dEaD!
        // Ensure FDC has >= 0.05 ETH POL balance.
        s.fdc.depositPolEth{value: 0.1 ether}();
        vm.prank(bob);
        s.fdc.addSealedLiquidity(1, 1);

        uint256 deadLpAfter = IERC20(pair).balanceOf(SafetyConstants.DEAD_ADDRESS);
        assertGt(deadLpAfter, deadLpBefore);
        assertEq(IERC20(pair).balanceOf(address(s.lpAdapter)), 0);
        assertEq(IERC20(pair).balanceOf(address(s.fdc)), 0);
    }

    function test_v2AdapterAccessControls() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV2, SafetyConstants.CurvePreset.Micro);
        graduateCurve(s);

        UniswapV2Adapter v2Adapter = UniswapV2Adapter(payable(address(s.lpAdapter)));

        vm.prank(alice);
        vm.expectRevert(UniswapV2Adapter.OnlyCurve.selector);
        v2Adapter.deposit(0);

        vm.prank(alice);
        vm.expectRevert(UniswapV2Adapter.OnlyFDC.selector);
        v2Adapter.claimFees();

        vm.prank(alice);
        vm.expectRevert(UniswapV2Adapter.OnlyFDC.selector);
        v2Adapter.addLiquidity{value: 0.01 ether}(0.01 ether, 100 ether, 1);
    }
}
