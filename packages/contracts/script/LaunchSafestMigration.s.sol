// packages/contracts/script/LaunchSafestMigration.s.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {SafetyConstants} from "../src/libraries/SafetyConstants.sol";
import {TokenFactory} from "../src/core/TokenFactory.sol";
import {BurnToClaimMigration} from "../src/core/BurnToClaimMigration.sol";
import {SiblingRegistry} from "../src/core/SiblingRegistry.sol";

/// @title LaunchSafestMigration
/// @notice Launches the v1.1 migration suite for TheSafest (legacy v1 on Base)
///         through a pre-configured v1.1 TokenFactory, then logs every deployed
///         suite address and optionally writes a deployment manifest.
///         Base mainnet (8453) and local Anvil (31337) only.
///
///         Env vars:
///         - V11_TOKEN_FACTORY (required): the v1.1 TokenFactory address.
///         - CREATOR_PAYOUT (required): the v1.1 creator payout address.
///         - V1_SAFEST (optional): legacy v1 token, defaults to V1_SAFEST_BASE.
///         - WRITE_MANIFEST (optional): default true; writes the JSON manifest.
contract LaunchSafestMigration is Script {
    /// @notice Thrown when run on a chain other than Base or Anvil.
    error UnsupportedChain(uint256 chainId);

    /// @notice TheSafest v1 token on Base mainnet.
    address public constant V1_SAFEST_BASE = 0xa31080524c3E4aC4B8B063cDb7fE2aCe60EfAd4D;
    uint256 public constant BASE_CHAIN_ID = 8453;
    uint256 public constant ANVIL_CHAIN_ID = 31337;

    function run() external {
        uint256 chainId = block.chainid;
        if (chainId != BASE_CHAIN_ID && chainId != ANVIL_CHAIN_ID) {
            revert UnsupportedChain(chainId);
        }

        address v11FactoryAddr = vm.envAddress("V11_TOKEN_FACTORY");
        address creatorPayout = vm.envAddress("CREATOR_PAYOUT");
        address v1Safest = vm.envOr("V1_SAFEST", V1_SAFEST_BASE);
        bool writeManifest = vm.envOr("WRITE_MANIFEST", true);

        SafetyConstants.LaunchParams memory params = SafetyConstants.LaunchParams({
            name: "TheSafest",
            symbol: "SAFEST",
            lockupPeriod: SafetyConstants.DEFAULT_LOCKUP,
            buyCreatorFeeBps: uint16(SafetyConstants.DEFAULT_CREATOR_FEE_BPS),
            sellCreatorFeeBps: uint16(SafetyConstants.DEFAULT_CREATOR_FEE_BPS),
            preset: SafetyConstants.CurvePreset.Standard,
            venue: SafetyConstants.VenueType.UniswapV4,
            creatorPayoutAddress: creatorPayout
        });

        // 0 ETH: the migration suite launches with no pre-buy.
        vm.startBroadcast();
        address migrationVault =
            TokenFactory(v11FactoryAddr).launchMigrationSuite{value: 0}(params, v1Safest);
        vm.stopBroadcast();

        BurnToClaimMigration vault = BurnToClaimMigration(migrationVault);
        address v11Token = vault.v11Token();
        SafetyConstants.LaunchRecord memory rec =
            SiblingRegistry(TokenFactory(v11FactoryAddr).siblingRegistry()).getLaunchByToken(v11Token);

        console2.log("chainId", chainId);
        console2.log("v1Safest", v1Safest);
        console2.log("migrationVault", migrationVault);
        console2.log("v11Token", v11Token);
        console2.log("v11Curve", rec.curve);
        console2.log("lpAdapter", rec.lpAdapter);
        console2.log("feeDisbursement", rec.feeDisbursement);
        console2.log("treasury", rec.treasury);
        console2.log("boostVault", rec.boostVault);
        console2.log("governor", rec.governor);
        console2.log("cutoffTimestamp", vault.cutoffTimestamp());
        console2.log("initialAllocation", vault.initialAllocation());

        if (writeManifest) {
            vm.createDir("./deployments", true);
            string memory json = string.concat(
                "{\n",
                "  \"chainId\": ",
                vm.toString(chainId),
                ",\n",
                "  \"v1Token\": \"",
                vm.toString(v1Safest),
                "\",\n",
                "  \"migrationVault\": \"",
                vm.toString(migrationVault),
                "\",\n",
                "  \"v11Token\": \"",
                vm.toString(v11Token),
                "\",\n",
                "  \"v11Curve\": \"",
                vm.toString(rec.curve),
                "\",\n",
                "  \"lpAdapter\": \"",
                vm.toString(rec.lpAdapter),
                "\",\n",
                "  \"feeDisbursement\": \"",
                vm.toString(rec.feeDisbursement),
                "\",\n",
                "  \"treasury\": \"",
                vm.toString(rec.treasury),
                "\",\n",
                "  \"boostVault\": \"",
                vm.toString(rec.boostVault),
                "\",\n",
                "  \"governor\": \"",
                vm.toString(rec.governor),
                "\",\n",
                "  \"cutoffTimestamp\": ",
                vm.toString(vault.cutoffTimestamp()),
                ",\n",
                "  \"initialAllocation\": ",
                vm.toString(vault.initialAllocation()),
                "\n",
                "}\n"
            );
            vm.writeFile(
                string.concat("./deployments/safest-v1.1-migration-", vm.toString(chainId), ".json"), json
            );
            console2.log("manifest written");
        }
    }
}