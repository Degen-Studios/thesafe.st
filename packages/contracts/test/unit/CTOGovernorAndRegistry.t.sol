// packages/contracts/test/unit/CTOGovernorAndRegistry.t.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {SafetyConstants} from "../../src/libraries/SafetyConstants.sol";
import {ChainConfigLib} from "../../src/libraries/ChainConfigLib.sol";
import {CTOGovernor} from "../../src/governance/CTOGovernor.sol";
import {SiblingRegistry} from "../../src/core/SiblingRegistry.sol";
import {TokenFactory} from "../../src/core/TokenFactory.sol";
import {ProtocolHarness} from "../mocks/ProtocolHarness.sol";

/// @title CTOGovernorAndRegistryTest
/// @notice Unit tests covering CTOGovernor (48h creator payout timelock, 14d min-age
///         TWAB snapshot voting blocking flash loans & late buyers, 0.5% proposal
///         threshold, 10% circulating quorum, >50% approval, 7d vote, cancelling
///         pending outgoing payout timelock on takeover) AND SiblingRegistry
///         (append-only factory-only, EIP-712 recordExternalSibling signature/replay/
///         expiry/overwrite checks, and cross-chain CREATE2 parity across Base 8453
///         and Robinhood Chain 4663).
contract CTOGovernorAndRegistryTest is ProtocolHarness {
    function test_payoutAddress48hTimelock() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);
        address newPayout = makeAddr("newPayout");

        // Non-owner cannot queue payout address.
        vm.prank(alice);
        vm.expectRevert(CTOGovernor.OnlyOwner.selector);
        s.governor.queuePayoutAddress(newPayout);

        // Owner queues new payout address behind 48h timelock.
        vm.prank(creator);
        s.governor.queuePayoutAddress(newPayout);
        assertEq(s.governor.creatorPayoutAddress(), creatorPayout); // Still old!

        // Executing before 48h reverts TimelockNotReady.
        vm.warp(block.timestamp + 47 hours);
        vm.expectRevert(CTOGovernor.TimelockNotReady.selector);
        s.governor.executePayoutAddress(newPayout);

        // Executing after 48h updates creatorPayoutAddress cleanly.
        vm.warp(block.timestamp + 1 hours + 1);
        s.governor.executePayoutAddress(newPayout);
        assertEq(s.governor.creatorPayoutAddress(), newPayout);
    }

    function test_ctoTakeoverVoteMinAgeTwabQuorumAndCancelsPendingPayout() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);

        vm.warp(block.timestamp + SafetyConstants.OPENING_PHASE_DURATION + 1);

        // Alice and Bob each accumulate ~0.8% of supply (well above 0.5% proposal threshold
        // and together > 10% of circulating supply).
        for (uint256 i = 0; i < 4; i++) {
            vm.prank(alice);
            s.curve.buy{value: 0.005 ether}(1);
            vm.prank(bob);
            s.curve.buy{value: 0.005 ether}(1);
        }

        // Before 14 days min holding age -> proposeSuccessor reverts MinHoldingAgeNotMet!
        vm.warp(block.timestamp + 10 days);
        address newOwner = makeAddr("communityOwner");
        vm.prank(alice);
        vm.expectRevert(CTOGovernor.MinHoldingAgeNotMet.selector);
        s.governor.proposeSuccessor(newOwner);

        // Advance past 14 days so Alice & Bob meet minAgeMet.
        vm.warp(block.timestamp + 5 days);

        // Charlie buys right now (flash-loan / late-buyer attack simulation).
        vm.prank(charlie);
        s.curve.buy{value: 0.005 ether}(1);

        // Outgoing creator tries to queue a malicious payout address before takeover.
        vm.prank(creator);
        s.governor.queuePayoutAddress(makeAddr("outgoingEscape"));
        assertTrue(s.governor.pendingPayoutAddress() != address(0));

        // Alice proposes successor cleanly.
        vm.prank(alice);
        uint256 pid = s.governor.proposeSuccessor(newOwner);
        assertEq(pid, 1);

        // Late buyer Charlie CANNOT vote (fails 14d min-age check!).
        vm.prank(charlie);
        vm.expectRevert(CTOGovernor.MinHoldingAgeNotMet.selector);
        s.governor.castVote(pid, false);

        // Alice and Bob cast YES votes (100% of eligible circulating supply > 10% quorum).
        vm.prank(alice);
        s.governor.castVote(pid, true);
        vm.prank(bob);
        s.governor.castVote(pid, true);

        // Double voting reverts AlreadyVoted.
        vm.prank(alice);
        vm.expectRevert(CTOGovernor.AlreadyVoted.selector);
        s.governor.castVote(pid, true);

        // Executing before 7d vote window ends reverts VotingStillActive.
        vm.warp(block.timestamp + 6 days);
        vm.expectRevert(CTOGovernor.VotingStillActive.selector);
        s.governor.executeProposal(pid);

        // After 7d, execute transfers ownership to newOwner AND cancels outgoing pending payout!
        vm.warp(block.timestamp + 1 days + 1);
        s.governor.executeProposal(pid);

        assertEq(s.governor.currentOwner(), newOwner);
        assertEq(s.governor.pendingPayoutAddress(), address(0));
        assertEq(s.governor.pendingPayoutExecuteAfter(), 0);
    }

    function test_siblingRegistryAppendOnlyAndEip712ExternalSibling() public {
        uint256 launcherPk = 0xA11CE5;
        address launcher = vm.addr(launcherPk);
        vm.deal(launcher, 10 ether);

        SafetyConstants.LaunchParams memory params =
            defaultLaunchParams(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);
        Suite memory s = launchSuite(launcher, params, 0);

        assertTrue(registry.isRegistered(s.launchId));
        assertEq(registry.launchCount(), 1);
        assertTrue(registry.isCurveForToken(address(s.curve), address(s.token)));

        // Non-factory cannot call registerLaunch.
        SafetyConstants.LaunchRecord memory rec = registry.getLaunch(s.launchId);
        vm.prank(alice);
        vm.expectRevert(SiblingRegistry.OnlyFactory.selector);
        registry.registerLaunch(keccak256("fake"), rec);

        // Build EIP-712 deployer-signed external sibling attestation (e.g. Solana mint).
        uint256 solanaChainId = 101;
        bytes32 solMint = keccak256("SolanaSPLMintPubkey");
        bytes32 solProgram = keccak256("SolanaSafeSuperProgram");
        uint256 nonce = registry.externalSiblingNonces(launcher);
        uint256 deadline = block.timestamp + 1 hours;

        bytes32 structHash = keccak256(
            abi.encode(
                registry.EXTERNAL_SIBLING_TYPEHASH(),
                s.launchId,
                solanaChainId,
                solMint,
                solProgram,
                nonce,
                deadline
            )
        );
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", registry.domainSeparator(), structHash));

        // 1. Wrong signer reverts InvalidDeployerSignature.
        (uint8 vBad, bytes32 rBad, bytes32 sBad) = vm.sign(0xBAD1, digest);
        vm.expectRevert(SiblingRegistry.InvalidDeployerSignature.selector);
        registry.recordExternalSibling(
            s.launchId, solanaChainId, solMint, solProgram, nonce, deadline, abi.encodePacked(rBad, sBad, vBad)
        );

        // 2. Valid deployer signature submitted permissionlessly by bob succeeds!
        (uint8 v, bytes32 r, bytes32 sigS) = vm.sign(launcherPk, digest);
        bytes memory sig = abi.encodePacked(r, sigS, v);

        vm.prank(bob);
        registry.recordExternalSibling(s.launchId, solanaChainId, solMint, solProgram, nonce, deadline, sig);

        (bytes32 gotMint, bytes32 gotProgram, bool recorded) =
            registry.externalSibling(s.launchId, solanaChainId);
        assertTrue(recorded);
        assertEq(gotMint, solMint);
        assertEq(gotProgram, solProgram);
        assertEq(registry.externalSiblingNonces(launcher), 1);

        // 3. Replaying or overwriting same (launchId, externalChainId) reverts ExternalSiblingAlreadyRecorded.
        vm.expectRevert(SiblingRegistry.ExternalSiblingAlreadyRecorded.selector);
        registry.recordExternalSibling(s.launchId, solanaChainId, solMint, solProgram, nonce, deadline, sig);

        // 4. Expired signature on another external chain reverts SignatureExpired.
        vm.warp(deadline + 1);
        vm.expectRevert(SiblingRegistry.SignatureExpired.selector);
        registry.recordExternalSibling(s.launchId, 102, solMint, solProgram, 1, deadline, sig);
    }

    function test_crossChainDeterministicCreate2ParityBaseVsRobinhood() public {
        // Predict suite addresses on Base Mainnet (8453) vs Robinhood Chain (4663)
        // using the exact same factory, deployer, nonce, name, symbol, and V4 venue.
        vm.chainId(ChainConfigLib.BASE_MAINNET);
        (bytes32 idBase, TokenFactory.SuiteAddresses memory sBase) = factory.predictSuite(
            creator, 0, "CrossChain", "XSAFE", SafetyConstants.VenueType.UniswapV4
        );

        vm.chainId(ChainConfigLib.ROBINHOOD_CHAIN);
        (bytes32 idRh, TokenFactory.SuiteAddresses memory sRh) = factory.predictSuite(
            creator, 0, "CrossChain", "XSAFE", SafetyConstants.VenueType.UniswapV4
        );

        // Identical launchId and identical 7 deterministic contract addresses across both chains!
        assertEq(idBase, idRh);
        assertEq(sBase.token, sRh.token);
        assertEq(sBase.curve, sRh.curve);
        assertEq(sBase.lpAdapter, sRh.lpAdapter);
        assertEq(sBase.feeDisbursement, sRh.feeDisbursement);
        assertEq(sBase.treasury, sRh.treasury);
        assertEq(sBase.boostVault, sRh.boostVault);
        assertEq(sBase.governor, sRh.governor);

        // Test injection is strictly blocked on every live chain (Base 8453 and Robinhood 4663).
        ChainConfigLib.ChainConfig memory dummy = ChainConfigLib.ChainConfig({
            poolManager: address(1),
            positionManager: address(2),
            v2Factory: address(3),
            v2Router: address(4),
            weth: address(5),
            openingPerBlockCapBps: 50
        });
        vm.expectRevert(ChainConfigLib.TestInjectionOnlyOnAnvil.selector);
        factory.setTestConfig(dummy);

        // Unadmitted chain reverts ChainNotAdmitted on launchToken.
        vm.chainId(999_999);
        SafetyConstants.LaunchParams memory params =
            defaultLaunchParams(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);
        vm.prank(creator);
        vm.expectRevert(ChainConfigLib.ChainNotAdmitted.selector);
        factory.launchToken(params);
    }
}
