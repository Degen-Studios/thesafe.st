// packages/contracts/test/unit/BurnToClaimMigration.t.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {SafetyConstants} from "../../src/libraries/SafetyConstants.sol";
import {ChainConfigLib} from "../../src/libraries/ChainConfigLib.sol";
import {TokenFactory} from "../../src/core/TokenFactory.sol";
import {SafeSuperToken} from "../../src/core/SafeSuperToken.sol";
import {BurnToClaimMigration} from "../../src/core/BurnToClaimMigration.sol";
import {BondingCurve} from "../../src/core/BondingCurve.sol";
import {ILiquidityAdapter} from "../../src/interfaces/ILiquidityAdapter.sol";
import {FeeDisbursementContract} from "../../src/treasury/FeeDisbursementContract.sol";
import {AutonomousTreasury} from "../../src/treasury/AutonomousTreasury.sol";
import {BoostVault} from "../../src/treasury/BoostVault.sol";
import {CTOGovernor} from "../../src/governance/CTOGovernor.sol";
import {SafeSuperHook} from "../../src/dex/SafeSuperHook.sol";
import {UniswapV4Adapter} from "../../src/dex/UniswapV4Adapter.sol";
import {SiblingRegistry} from "../../src/core/SiblingRegistry.sol";
import {ProtocolHarness} from "../mocks/ProtocolHarness.sol";

/// @title BurnToClaimMigrationTest
/// @notice Unit tests for the keyless v1-to-v1.1 burn-to-claim migration:
///         end-to-end claim flow with unlocked-on-claim payouts, post-cutoff
///         arbitrage blocking, whale wall enforcement, access control, the
///         single-migration guard, and reserve isolation from opening-phase
///         and graduation mechanics.
contract BurnToClaimMigrationTest is ProtocolHarness {
    /// @notice EIP-7825 base tx gas cap; suite launch must stay under it.
    uint256 private constant BASE_TX_GAS_CAP = 16_777_216;

    function setUp() public override {
        super.setUp();
    }

    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------

    /// @dev Deploys a second v1.1 TokenFactory whose v1 sibling registry is
    ///      the harness registry, with its own bound hook and test config.
    function _deployV11Factory() internal returns (TokenFactory v11Factory) {
        v11Factory = new TokenFactory(
            platformTreasury,
            manifest.tokenDeployer,
            manifest.curveDeployer,
            manifest.adapterDeployer,
            manifest.treasuryDeployer,
            manifest.governanceDeployer,
            manifest.migrationDeployer,
            address(registry),
            address(this)
        );

        bytes memory hookInitCode = abi.encodePacked(
            type(SafeSuperHook).creationCode,
            abi.encode(v11Factory.siblingRegistry(), platformTreasury, address(poolManager))
        );
        (bytes32 hookSalt,) = deployerScript.mineHookSalt(address(this), keccak256(hookInitCode));
        address v11Hook;
        assembly {
            v11Hook := create2(0, add(hookInitCode, 0x20), mload(hookInitCode), hookSalt)
        }
        require(v11Hook != address(0), "hook deploy failed");

        v11Factory.bindHook(v11Hook);
        v11Factory.setTestConfig(
            ChainConfigLib.ChainConfig({
                poolManager: address(poolManager),
                positionManager: address(positionManager),
                v2Factory: address(v2Factory),
                v2Router: address(v2Router),
                weth: address(weth),
                openingPerBlockCapBps: 50
            })
        );
    }

    /// @dev Reads the full suite record registered by the v1.1 factory for
    ///      `token` and rebuilds the harness Suite struct from it.
    function _suiteForToken(TokenFactory v11Factory, address token) internal view returns (Suite memory s) {
        SafetyConstants.LaunchRecord memory rec =
            SiblingRegistry(v11Factory.siblingRegistry()).getLaunchByToken(token);
        s = Suite({
            launchId: bytes32(0),
            token: SafeSuperToken(token),
            curve: BondingCurve(payable(rec.curve)),
            lpAdapter: ILiquidityAdapter(rec.lpAdapter),
            fdc: FeeDisbursementContract(payable(rec.feeDisbursement)),
            treasury: AutonomousTreasury(payable(rec.treasury)),
            boostVault: BoostVault(payable(rec.boostVault)),
            governor: CTOGovernor(rec.governor)
        });
    }

    /// @dev Buys approximately `tokens` v1 tokens on `s.curve` for `buyer`,
    ///      sized from the current virtual reserves with 5% headroom.
    function _buyTokens(Suite memory s, address buyer, uint256 tokens) internal {
        uint256 vEth = s.curve.virtualEthReserve();
        uint256 vTok = s.curve.virtualTokenReserve();
        uint256 buyEth = (tokens * vEth * 105) / (vTok * 100);
        vm.deal(buyer, buyer.balance + buyEth + 1 ether);
        vm.prank(buyer);
        s.curve.buy{value: buyEth}(1);
    }

    /// @dev Launches the migration suite as the v1 CTO owner and returns the
    ///      vault plus the resolved v1.1 suite.
    function _launchMigration(
        TokenFactory v11Factory,
        SafeSuperToken v1Token,
        SafetyConstants.LaunchParams memory params
    ) internal returns (BurnToClaimMigration vault, SafeSuperToken v11Token, Suite memory v11Suite) {
        vm.prank(creator);
        address vaultAddr = v11Factory.launchMigrationSuite{value: 0}(params, address(v1Token));
        vault = BurnToClaimMigration(vaultAddr);
        v11Token = SafeSuperToken(vault.v11Token());
        v11Suite = _suiteForToken(v11Factory, address(v11Token));
    }

    // ------------------------------------------------------------------
    // Tests
    // ------------------------------------------------------------------

    function test_endToEndMigrationUnlockedOnClaimAndNoDeadline() public {
        TokenFactory v11Factory = _deployV11Factory();

        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);

        // Alice buys in block N, bob in block N+1 so TWAB records cleanly.
        // Sized via the curve formula to stay under the 2.5M opening tx cap.
        _buyTokens(s, alice, 1_000_000e18);
        uint256 aliceV1Bal = s.token.balanceOf(alice);
        assertGt(aliceV1Bal, 0);

        vm.roll(vm.getBlockNumber() + 1);
        vm.warp(vm.getBlockTimestamp() + 2);
        _buyTokens(s, bob, 1_000_000e18);
        uint256 bobV1Bal = s.token.balanceOf(bob);
        assertGt(bobV1Bal, 0);

        // Warp so the cutoff timestamp is strictly after both acquisitions.
        vm.warp(vm.getBlockTimestamp() + 10);

        SafetyConstants.LaunchParams memory params =
            defaultLaunchParams(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);

        // Suite launch (as the v1 CTO owner) must fit the EIP-7825 base tx gas cap.
        uint256 gasBefore = gasleft();
        vm.prank(creator);
        address vaultAddr = v11Factory.launchMigrationSuite{value: 0}(params, address(s.token));
        uint256 gasUsed = gasBefore - gasleft();
        assertLt(gasUsed, BASE_TX_GAS_CAP);

        BurnToClaimMigration vault = BurnToClaimMigration(vaultAddr);
        SafeSuperToken v11Token = SafeSuperToken(vault.v11Token());
        Suite memory v11Suite = _suiteForToken(v11Factory, address(v11Token));

        // Vault wiring and immutable reserve.
        assertEq(vault.v1Token(), address(s.token));
        assertEq(vault.cutoffTimestamp(), block.timestamp);
        assertEq(address(v11Token.migrationVault()), vaultAddr);

        uint256 reserve = s.token.totalSupply() - s.token.balanceOf(address(s.curve));
        assertGt(reserve, 0);
        assertEq(v11Token.balanceOf(vaultAddr), reserve);
        assertEq(vault.initialAllocation(), reserve);

        // v1.1 curve holds the rest of the supply and nothing has been sold.
        assertEq(v11Token.balanceOf(address(v11Suite.curve)), SafetyConstants.TOTAL_SUPPLY - reserve);
        assertEq(v11Token.curveTokensSold(), 0);
        assertTrue(v11Token.isOpeningPhase());

        // Eligibility is the pre-cutoff v1 TWAB balance.
        assertEq(vault.eligibleBalanceOf(alice), aliceV1Bal);
        assertEq(vault.eligibleBalanceOf(bob), bobV1Bal);

        // Warp past v1 lockup plus the full unlock ramp so v1 is burnable.
        vm.warp(vm.getBlockTimestamp() + 20 days);

        uint256 half = aliceV1Bal / 2;
        vm.startPrank(alice);
        s.token.approve(address(vault), aliceV1Bal);
        vault.migrate(half);
        vault.migrateTo(aliceV1Bal - half, charlie);
        vm.stopPrank();

        // Exact v1 burn to the dead address and exact 1:1 v1.1 received.
        assertEq(s.token.balanceOf(SafetyConstants.DEAD_ADDRESS), aliceV1Bal);
        assertEq(v11Token.balanceOf(alice), half);
        assertEq(v11Token.balanceOf(charlie), aliceV1Bal - half);

        // Claimed tokens are unlocked on claim even while v1.1 is still
        // in its opening phase.
        assertTrue(v11Token.isOpeningPhase());
        assertEq(v11Token.sellableBalanceOf(alice), half);
        assertEq(v11Token.sellableBalanceOf(charlie), aliceV1Bal - half);

        assertEq(vault.totalMigrated(), aliceV1Bal);
        assertEq(vault.remainingClaimableOf(alice), 0);

        // Ten years later bob still migrates 1:1: the vault has no deadline.
        vm.warp(vm.getBlockTimestamp() + 3650 days);
        vm.prank(bob);
        s.token.approve(address(vault), bobV1Bal);
        vm.prank(bob);
        vault.migrate(bobV1Bal);

        assertEq(s.token.balanceOf(SafetyConstants.DEAD_ADDRESS), aliceV1Bal + bobV1Bal);
        assertEq(v11Token.balanceOf(bob), bobV1Bal);
        assertEq(vault.totalMigrated(), aliceV1Bal + bobV1Bal);
        assertEq(v11Token.balanceOf(vaultAddr), reserve - aliceV1Bal - bobV1Bal);
    }

    function test_postCutoffArbitrageBlocked() public {
        TokenFactory v11Factory = _deployV11Factory();

        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);

        // Alice acquires v1 strictly before the migration launches.
        _buyTokens(s, alice, 1_000_000e18);
        uint256 alicePreBal = s.token.balanceOf(alice);
        assertGt(alicePreBal, 0);

        vm.warp(vm.getBlockTimestamp() + 10);

        SafetyConstants.LaunchParams memory params =
            defaultLaunchParams(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);
        (BurnToClaimMigration vault,,) = _launchMigration(v11Factory, s.token, params);
        assertEq(vault.cutoffTimestamp(), block.timestamp);

        // Bob buys v1 only after the cutoff, then waits out the unlock ramp.
        vm.warp(vm.getBlockTimestamp() + 60);
        vm.roll(vm.getBlockNumber() + 1);
        _buyTokens(s, bob, 1_000_000e18);
        assertGt(s.token.balanceOf(bob), 0);
        vm.warp(vm.getBlockTimestamp() + 20 days);

        // Post-cutoff acquirers are fully ineligible.
        assertEq(vault.eligibleBalanceOf(bob), 0);
        assertEq(vault.remainingClaimableOf(bob), 0);
        vm.prank(bob);
        s.token.approve(address(vault), type(uint256).max);
        vm.prank(bob);
        vm.expectRevert(BurnToClaimMigration.ExceedsEligibleBalance.selector);
        vault.migrate(1e18);

        // Alice buying more v1 after the cutoff does not raise her eligible
        // balance: it stays capped at her pre-cutoff TWAB balance.
        vm.roll(vm.getBlockNumber() + 1);
        _buyTokens(s, alice, 500_000e18);
        uint256 alicePostBal = s.token.balanceOf(alice);
        assertGt(alicePostBal, alicePreBal);
        assertEq(vault.eligibleBalanceOf(alice), alicePreBal);

        // Migrating more than the pre-cutoff eligible balance reverts.
        vm.prank(alice);
        s.token.approve(address(vault), type(uint256).max);
        vm.prank(alice);
        vm.expectRevert(BurnToClaimMigration.ExceedsEligibleBalance.selector);
        vault.migrate(alicePostBal);

        // Migrating exactly the eligible balance still works.
        vm.prank(alice);
        vault.migrate(alicePreBal);
        assertEq(vault.claimed(alice), alicePreBal);
    }

    function test_whaleWallEnforcedAndDirectTransferToVaultBlocked() public {
        TokenFactory v11Factory = _deployV11Factory();

        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);

        // Drive the v1 opening phase off, then accumulate ~6M v1 each in
        // post-opening buys (under the 10M whale wall, split to stay under
        // the per-tx impact cap).
        completeOpeningPhase(s);
        _buyTokens(s, alice, 3_000_000e18);
        vm.roll(vm.getBlockNumber() + 1);
        _buyTokens(s, alice, 3_000_000e18);
        _buyTokens(s, bob, 3_000_000e18);
        vm.roll(vm.getBlockNumber() + 1);
        _buyTokens(s, bob, 3_000_000e18);
        uint256 aliceV1Bal = s.token.balanceOf(alice);
        uint256 bobV1Bal = s.token.balanceOf(bob);
        assertGe(aliceV1Bal, 5_900_000e18);
        assertGe(bobV1Bal, 5_900_000e18);

        vm.warp(vm.getBlockTimestamp() + 10);
        SafetyConstants.LaunchParams memory params =
            defaultLaunchParams(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);
        (BurnToClaimMigration vault, SafeSuperToken v11Token,) = _launchMigration(v11Factory, s.token, params);
        address vaultAddr = address(vault);

        // Direct transfers to the vault are blocked on the v1.1 token: the
        // reserve can never be poisoned or topped up.
        vm.prank(alice);
        vm.expectRevert(SafeSuperToken.DirectTransferToProtocolAddress.selector);
        v11Token.transfer(vaultAddr, 1e18);

        // Wait out the v1 unlock ramp.
        vm.warp(vm.getBlockTimestamp() + 20 days);

        // Alice claims 6M into charlie (6M < 10M wall): succeeds and unlocks.
        vm.startPrank(alice);
        s.token.approve(vaultAddr, aliceV1Bal);
        vault.migrateTo(6_000_000e18, charlie);
        vm.stopPrank();
        assertEq(v11Token.balanceOf(charlie), 6_000_000e18);
        assertEq(v11Token.sellableBalanceOf(charlie), 6_000_000e18);

        // Bob claiming another 6M into charlie would push charlie to 12M,
        // above the 1% whale wall: blocked.
        vm.prank(bob);
        s.token.approve(vaultAddr, bobV1Bal);
        vm.prank(bob);
        vm.expectRevert(SafeSuperToken.WalletCapExceeded.selector);
        vault.migrateTo(6_000_000e18, charlie);
    }

    function test_accessControlAndSingleMigrationGuard() public {
        TokenFactory v11Factory = _deployV11Factory();

        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);
        _buyTokens(s, alice, 1_000_000e18);

        SafetyConstants.LaunchParams memory params =
            defaultLaunchParams(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);

        // Non-owner cannot launch a migration suite.
        vm.prank(alice);
        vm.expectRevert(TokenFactory.Unauthorized.selector);
        v11Factory.launchMigrationSuite(params, address(s.token));

        // Unregistered v1 token is rejected.
        vm.prank(creator);
        vm.expectRevert(TokenFactory.InvalidV1Token.selector);
        v11Factory.launchMigrationSuite(params, address(0xdead));

        // Freshly launched v1 with zero circulating supply has zero reserve.
        Suite memory fresh =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);
        vm.prank(creator);
        vm.expectRevert(TokenFactory.InvalidMigrationReserve.selector);
        v11Factory.launchMigrationSuite(params, address(fresh.token));

        // First migration for a v1 token succeeds.
        vm.prank(creator);
        address vaultAddr = v11Factory.launchMigrationSuite{value: 0}(params, address(s.token));
        assertEq(v11Factory.migrationVaultForV1(address(s.token)), vaultAddr);

        // A second migration for the same v1 token is blocked.
        vm.prank(creator);
        vm.expectRevert(TokenFactory.AlreadyMigrated.selector);
        v11Factory.launchMigrationSuite(params, address(s.token));
    }

    function test_openingPhaseAndGraduationUntouchedByMigrationReserve() public {
        TokenFactory v11Factory = _deployV11Factory();

        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);

        // ~5M v1 circulating: two opening-phase buys, each under the 2.5M
        // per-tx cap and the 5M opening wallet cap.
        _buyTokens(s, alice, 2_400_000e18);
        vm.roll(vm.getBlockNumber() + 1);
        vm.warp(vm.getBlockTimestamp() + 2);
        _buyTokens(s, alice, 2_400_000e18);
        assertGe(s.token.balanceOf(alice), 4_700_000e18);

        // Launch the v1.1 migration suite with the Micro preset.
        SafetyConstants.LaunchParams memory migParams =
            defaultLaunchParams(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Micro);
        (, SafeSuperToken v11Token, Suite memory v11Suite) =
            _launchMigration(v11Factory, s.token, migParams);
        BurnToClaimMigration vault = BurnToClaimMigration(v11Token.migrationVault());
        address vaultAddr = address(vault);

        // Opening phase is live on the v1.1 token, and the migration reserve
        // is fully funded and untouched.
        assertTrue(v11Token.isOpeningPhase());
        uint256 vaultReserve = v11Token.balanceOf(vaultAddr);
        assertEq(vaultReserve, s.token.totalSupply() - s.token.balanceOf(address(s.curve)));

        // The opening phase latches off only after 125M tokens are sold on
        // the v1.1 curve.
        completeOpeningPhase(v11Suite);
        assertFalse(v11Token.isOpeningPhase());
        assertGe(v11Token.curveTokensSold(), SafetyConstants.OPENING_CURVE_SOLD_THRESHOLD);

        // Graduation burns the v1.1 curve reserve but never the vault.
        graduateCurve(v11Suite);
        assertTrue(v11Suite.curve.graduated());
        assertGt(UniswapV4Adapter(address(v11Suite.lpAdapter)).sealedPositionId(), 0);
        assertEq(v11Token.balanceOf(vaultAddr), vaultReserve);
        assertEq(vault.vaultBalance(), vaultReserve);
    }
}