// packages/contracts/test/unit/ForbiddenSurfaceAudit.t.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {SafetyConstants} from "../../src/libraries/SafetyConstants.sol";
import {TokenFactory} from "../../src/core/TokenFactory.sol";
import {BurnToClaimMigration} from "../../src/core/BurnToClaimMigration.sol";
import {ProtocolHarness} from "../mocks/ProtocolHarness.sol";

/// @title ForbiddenSurfaceAuditTest
/// @notice Mechanical ABI/selector audit proving Whitepaper section 4.7 and 8.0
///         immutability guarantees:
///         - Zero post-launch mint function on SafeSuperToken.
///         - Zero forbidden LP withdrawal, NFT transfer, admin, pause, rescue, or
///           upgrade selectors on UniswapV4Adapter and UniswapV2Adapter.
///         - Zero owner/pause/upgrade selectors on FDC, AutonomousTreasury,
///           BoostVault, SafeSuperHook, SiblingRegistry, and TokenFactory.
///         - One-time bindHook permanently disabled once bound.
contract ForbiddenSurfaceAuditTest is ProtocolHarness {
    function _assertSelectorAbsent(address target, string memory sig) internal view {
        bytes4 sel = bytes4(keccak256(bytes(sig)));
        // Call with empty extra args: any unknown selector must revert without executing.
        // We check the bytecode does not contain the 4-byte PUSH4 selector pattern in its dispatcher.
        bytes memory code = target.code;
        assertGt(code.length, 0);

        bool found = false;
        for (uint256 i = 0; i + 4 < code.length; i++) {
            // PUSH4 opcode is 0x63 followed by the 4-byte selector.
            if (
                code[i] == 0x63 && code[i + 1] == sel[0] && code[i + 2] == sel[1]
                    && code[i + 3] == sel[2] && code[i + 4] == sel[3]
            ) {
                found = true;
                break;
            }
        }
        assertFalse(found, string.concat("Forbidden selector found: ", sig));
    }

    function test_safeSuperTokenHasZeroMintAndZeroAdminSurface() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);

        address t = address(s.token);
        _assertSelectorAbsent(t, "mint(address,uint256)");
        _assertSelectorAbsent(t, "mint(uint256)");
        _assertSelectorAbsent(t, "pause()");
        _assertSelectorAbsent(t, "unpause()");
        _assertSelectorAbsent(t, "blacklist(address)");
        _assertSelectorAbsent(t, "setFee(uint256)");
        _assertSelectorAbsent(t, "transferOwnership(address)");
        _assertSelectorAbsent(t, "upgradeTo(address)");
        _assertSelectorAbsent(t, "upgradeToAndCall(address,bytes)");
    }

    function test_lpAdaptersHaveZeroSection47ForbiddenFunctions() public {
        Suite memory sV4 =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Micro);
        Suite memory sV2 =
            launchDefault(SafetyConstants.VenueType.UniswapV2, SafetyConstants.CurvePreset.Micro);

        address[2] memory adapters = [address(sV4.lpAdapter), address(sV2.lpAdapter)];
        string[17] memory forbidden = [
            "withdraw()",
            "withdraw(uint256)",
            "removeLiquidity(uint128)",
            "decreaseLiquidity(uint128)",
            "transferNFT(address)",
            "safeTransferFrom(address,address,uint256)",
            "transferOwnership(address)",
            "upgradeTo(address)",
            "upgradeToAndCall(address,bytes)",
            "reposition(int24,int24)",
            "migrate(address)",
            "sweep(address)",
            "rescueTokens(address,uint256)",
            "emergencyWithdraw()",
            "compoundFees()",
            "pause()",
            "unpause()"
        ];

        for (uint256 a = 0; a < adapters.length; a++) {
            for (uint256 f = 0; f < forbidden.length; f++) {
                _assertSelectorAbsent(adapters[a], forbidden[f]);
            }
        }
    }

    function test_keylessProtocolContractsHaveZeroAdminOrPauseSurface() public {
        Suite memory s =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Micro);

        address[6] memory keyless = [
            address(s.fdc),
            address(s.treasury),
            address(s.boostVault),
            address(hook),
            address(registry),
            address(factory)
        ];

        string[9] memory adminSigs = [
            "owner()",
            "transferOwnership(address)",
            "renounceOwnership()",
            "pause()",
            "unpause()",
            "upgradeTo(address)",
            "upgradeToAndCall(address,bytes)",
            "emergencyWithdraw()",
            "rescueTokens(address,uint256)"
        ];

        for (uint256 i = 0; i < keyless.length; i++) {
            for (uint256 j = 0; j < adminSigs.length; j++) {
                _assertSelectorAbsent(keyless[i], adminSigs[j]);
            }
        }

        // TokenFactory.bindHook is permanently disabled after bootstrap.
        vm.expectRevert(TokenFactory.HookAlreadyBound.selector);
        factory.bindHook(address(hook));
    }

    function test_burnToClaimMigrationHasZeroAdminPauseWithdrawOrDeadlineSurface() public {
        BurnToClaimMigration vault = new BurnToClaimMigration(
            makeAddr("v1Token"), makeAddr("v11Token"), block.timestamp, 1e18
        );

        string[17] memory forbidden = [
            "owner()",
            "transferOwnership(address)",
            "renounceOwnership()",
            "pause()",
            "unpause()",
            "withdraw()",
            "withdraw(uint256)",
            "sweep(address)",
            "rescueTokens(address,uint256)",
            "emergencyWithdraw()",
            "setDeadline(uint256)",
            "setCutoff(uint256)",
            "setSnapshot(bytes32)",
            "setMerkleRoot(bytes32)",
            "upgradeTo(address)",
            "upgradeToAndCall(address,bytes)",
            "blacklist(address)"
        ];

        for (uint256 i = 0; i < forbidden.length; i++) {
            _assertSelectorAbsent(address(vault), forbidden[i]);
        }
    }
}
