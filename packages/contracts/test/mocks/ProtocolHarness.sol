// packages/contracts/test/mocks/ProtocolHarness.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {PoolManager} from "@uniswap/v4-core/src/PoolManager.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {PositionManager} from "@uniswap/v4-periphery/src/PositionManager.sol";
import {IPositionDescriptor} from "@uniswap/v4-periphery/src/interfaces/IPositionDescriptor.sol";
import {IWETH9} from "@uniswap/v4-periphery/src/interfaces/external/IWETH9.sol";
import {IAllowanceTransfer} from "permit2/src/interfaces/IAllowanceTransfer.sol";

import {SafetyConstants} from "../../src/libraries/SafetyConstants.sol";
import {ChainConfigLib} from "../../src/libraries/ChainConfigLib.sol";
import {ILiquidityAdapter} from "../../src/interfaces/ILiquidityAdapter.sol";
import {TokenFactory} from "../../src/core/TokenFactory.sol";
import {SiblingRegistry} from "../../src/core/SiblingRegistry.sol";
import {SafeSuperToken} from "../../src/core/SafeSuperToken.sol";
import {BondingCurve} from "../../src/core/BondingCurve.sol";
import {SafeSuperHook} from "../../src/dex/SafeSuperHook.sol";
import {FeeDisbursementContract} from "../../src/treasury/FeeDisbursementContract.sol";
import {AutonomousTreasury} from "../../src/treasury/AutonomousTreasury.sol";
import {BoostVault} from "../../src/treasury/BoostVault.sol";
import {CTOGovernor} from "../../src/governance/CTOGovernor.sol";
import {DeployProtocol} from "../../script/DeployProtocol.s.sol";

import {MockWETH, MockUniswapV2Factory, MockUniswapV2Router02} from "./MockUniswapV2.sol";
import {V4SwapHelper} from "./V4SwapHelper.sol";

/// @title ProtocolHarness
/// @notice Shared Foundry test fixture deploying real Uniswap V4 PoolManager &
///         PositionManager, mock V2 infrastructure, and the full TheSafe.st v1
///         protocol through the deterministic DeployProtocol script.
abstract contract ProtocolHarness is Test {
    PoolManager public poolManager;
    PositionManager public positionManager;
    MockWETH public weth;
    MockUniswapV2Factory public v2Factory;
    MockUniswapV2Router02 public v2Router;
    V4SwapHelper public v4Router;

    DeployProtocol public deployerScript;
    DeployProtocol.DeploymentManifest public manifest;
    TokenFactory public factory;
    SiblingRegistry public registry;
    SafeSuperHook public hook;

    address public platformTreasury;
    address public creator;
    address public creatorPayout;
    address public alice;
    address public bob;
    address public charlie;

    struct Suite {
        bytes32 launchId;
        SafeSuperToken token;
        BondingCurve curve;
        ILiquidityAdapter lpAdapter;
        FeeDisbursementContract fdc;
        AutonomousTreasury treasury;
        BoostVault boostVault;
        CTOGovernor governor;
    }

    function setUp() public virtual {
        // Start well above zero so TWAP/timestamp deltas never underflow.
        vm.warp(1_750_000_000);
        vm.roll(10_000);

        platformTreasury = makeAddr("platformTreasury");
        creator = makeAddr("creator");
        creatorPayout = makeAddr("creatorPayout");
        alice = makeAddr("alice");
        bob = makeAddr("bob");
        charlie = makeAddr("charlie");

        vm.deal(creator, 100 ether);
        vm.deal(alice, 100 ether);
        vm.deal(bob, 100 ether);
        vm.deal(charlie, 100 ether);

        poolManager = new PoolManager(address(this));
        weth = new MockWETH();
        positionManager = new PositionManager(
            IPoolManager(address(poolManager)),
            IAllowanceTransfer(address(0)),
            300_000,
            IPositionDescriptor(address(0)),
            IWETH9(address(weth))
        );
        v2Factory = new MockUniswapV2Factory();
        v2Router = new MockUniswapV2Router02(address(v2Factory), address(weth));
        v4Router = new V4SwapHelper(IPoolManager(address(poolManager)));

        deployerScript = new DeployProtocol();
        manifest = deployerScript.deployAll(
            platformTreasury, address(deployerScript), address(poolManager)
        );
        factory = TokenFactory(manifest.tokenFactory);
        registry = SiblingRegistry(manifest.siblingRegistry);
        hook = SafeSuperHook(payable(manifest.safeSuperHook));

        // Inject local Anvil (31337) chain config using real deployed PoolManager & PositionManager.
        factory.setTestConfig(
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

    function defaultLaunchParams(
        SafetyConstants.VenueType venue,
        SafetyConstants.CurvePreset preset
    ) internal view returns (SafetyConstants.LaunchParams memory) {
        return SafetyConstants.LaunchParams({
            name: "SafeSuper Test",
            symbol: "SAFE",
            lockupPeriod: SafetyConstants.DEFAULT_LOCKUP,
            buyCreatorFeeBps: uint16(SafetyConstants.DEFAULT_CREATOR_FEE_BPS),
            sellCreatorFeeBps: uint16(SafetyConstants.DEFAULT_CREATOR_FEE_BPS),
            preset: preset,
            venue: venue,
            creatorPayoutAddress: creatorPayout
        });
    }

    function launchSuite(
        address launcher,
        SafetyConstants.LaunchParams memory params,
        uint256 initialBuyEth
    ) internal returns (Suite memory s) {
        uint256 nonce = factory.deployerNonce(launcher);
        (bytes32 launchId,) =
            factory.predictSuite(launcher, nonce, params.name, params.symbol, params.venue);

        vm.prank(launcher);
        factory.launchToken{value: initialBuyEth}(params);

        SafetyConstants.LaunchRecord memory rec = registry.getLaunch(launchId);
        s = Suite({
            launchId: launchId,
            token: SafeSuperToken(rec.token),
            curve: BondingCurve(payable(rec.curve)),
            lpAdapter: ILiquidityAdapter(rec.lpAdapter),
            fdc: FeeDisbursementContract(payable(rec.feeDisbursement)),
            treasury: AutonomousTreasury(payable(rec.treasury)),
            boostVault: BoostVault(payable(rec.boostVault)),
            governor: CTOGovernor(rec.governor)
        });
    }

    function launchDefault(SafetyConstants.VenueType venue, SafetyConstants.CurvePreset preset)
        internal
        returns (Suite memory)
    {
        return launchSuite(creator, defaultLaunchParams(venue, preset), 0);
    }

    /// @notice Drives bounded opening-phase buys across fresh wallets (respecting the 5M
    ///         opening wallet cap, 2.5M tx cap, and per-block cap) until the opening phase
    ///         latches off after 25% of curve tokens are sold, then warps past the velocity
    ///         window so callers start post-opening with zero residual velocity volume.
    function completeOpeningPhase(Suite memory s) internal returns (address[] memory openingBuyers) {
        uint256 maxWallet =
            (SafetyConstants.TOTAL_SUPPLY * SafetyConstants.OPENING_MAX_WALLET_BPS) / SafetyConstants.BPS_DENOMINATOR;
        uint256 maxTx =
            (SafetyConstants.TOTAL_SUPPLY * SafetyConstants.OPENING_MAX_TX_BPS) / SafetyConstants.BPS_DENOMINATOR;
        uint256 maxBlk =
            (SafetyConstants.TOTAL_SUPPLY * s.token.openingPerBlockCapBps()) / SafetyConstants.BPS_DENOMINATOR;
        uint256 maxSingleTok = maxTx < maxBlk ? maxTx : maxBlk;

        uint256 idx = 0;
        address[] memory tmp = new address[](250);

        while (s.token.isOpeningPhase()) {
            address buyer = address(uint160(0x40000 + idx));
            vm.deal(buyer, 10 ether);

            uint256 vEth = s.curve.virtualEthReserve();
            uint256 vTok = s.curve.virtualTokenReserve();
            uint256 currentBal = s.token.balanceOf(buyer);

            // Keep each buy under the per-tx/per-block cap (88%) and under 92% of the
            // 5M opening wallet cap, converted back to ETH at the current curve price.
            uint256 allowedTok = (maxSingleTok * 88) / 100;
            uint256 walletTok = (maxWallet * 92) / 100 - currentBal;
            if (walletTok < allowedTok) allowedTok = walletTok;

            uint256 buyEth = (allowedTok * vEth) / vTok;
            uint256 capEth = (vEth * 120) / SafetyConstants.BPS_DENOMINATOR;
            if (buyEth > capEth) buyEth = capEth;

            // Rotate once the wallet is near its cap or the sized buy fell below the dust floor.
            if (currentBal >= (maxWallet * 70) / 100 || buyEth < SafetyConstants.MIN_TRADE_ETH) {
                idx++;
                continue;
            }

            vm.prank(buyer);
            s.curve.buy{value: buyEth}(1);

            if (tmp[idx] == address(0)) {
                tmp[idx] = buyer;
            }

            vm.roll(vm.getBlockNumber() + 1);
            vm.warp(vm.getBlockTimestamp() + 2);
        }

        uint256 count = 0;
        for (uint256 i = 0; i <= idx; i++) {
            if (tmp[i] != address(0)) count++;
        }
        openingBuyers = new address[](count);
        uint256 w = 0;
        for (uint256 i = 0; i <= idx; i++) {
            if (tmp[i] != address(0)) openingBuyers[w++] = tmp[i];
        }

        // Start callers post-opening with zero residual velocity volume.
        vm.warp(vm.getBlockTimestamp() + SafetyConstants.VELOCITY_WINDOW + 1);
        vm.roll(vm.getBlockNumber() + 1);
    }

    /// @notice Drives bounded buys across distinct wallets (respecting the permanent 1% W1
    ///         whale wall and 3% impact cap) until atomic graduation executes. Opening-phase
    ///         buys use the tighter 5M wallet, 2.5M tx, and per-block opening caps.
    function graduateCurve(Suite memory s) internal returns (address[] memory buyers) {
        uint256 maxWallet =
            (SafetyConstants.TOTAL_SUPPLY * SafetyConstants.WHALE_WALL_BPS) / SafetyConstants.BPS_DENOMINATOR;
        uint256 buyerIdx = 0;
        address[] memory tmp = new address[](250);

        while (!s.curve.graduated()) {
            bool inOpen = s.token.isOpeningPhase();
            uint256 wall = inOpen
                ? (SafetyConstants.TOTAL_SUPPLY * SafetyConstants.OPENING_MAX_WALLET_BPS)
                    / SafetyConstants.BPS_DENOMINATOR
                : maxWallet;

            address buyer = address(uint160(0x50000 + buyerIdx));
            vm.deal(buyer, 10 ether);

            // Size each buy so impact stays <= ~2.4% and wallet stays under the wall cap.
            uint256 vEth = s.curve.virtualEthReserve();
            uint256 vTok = s.curve.virtualTokenReserve();
            uint256 buyEth = (vEth * 120) / SafetyConstants.BPS_DENOMINATOR; // ~1.2% of virtual ETH -> ~2.4% impact
            if (buyEth < SafetyConstants.MIN_TRADE_ETH) buyEth = SafetyConstants.MIN_TRADE_ETH;

            if (inOpen) {
                // Opening: stay cleanly under min(2.5M tx cap, per-block cap) * 88%.
                uint256 maxTx =
                    (SafetyConstants.TOTAL_SUPPLY * SafetyConstants.OPENING_MAX_TX_BPS)
                        / SafetyConstants.BPS_DENOMINATOR;
                uint256 maxBlk =
                    (SafetyConstants.TOTAL_SUPPLY * s.token.openingPerBlockCapBps())
                        / SafetyConstants.BPS_DENOMINATOR;
                uint256 maxSingleTok = maxTx < maxBlk ? maxTx : maxBlk;
                uint256 tokCap = (maxSingleTok * 88) / 100;
                uint256 tokCapEth = (tokCap * vEth) / vTok;
                if (tokCapEth < buyEth) buyEth = tokCapEth;
            }

            // Check remaining headroom on current buyer; rotate to a fresh buyer near the cap.
            uint256 currentBal = s.token.balanceOf(buyer);
            if (currentBal >= (wall * 70) / 100) {
                buyerIdx++;
                continue;
            }

            // Cap buyEth so buyer never crosses the wall even at early low prices.
            uint256 estTokens = (buyEth * vTok) / (vEth + buyEth);
            if (currentBal + estTokens > (wall * 95) / 100) {
                uint256 allowedTok = (wall * 90) / 100 - currentBal;
                buyEth = (allowedTok * vEth) / vTok;
                if (buyEth < SafetyConstants.MIN_TRADE_ETH) {
                    buyerIdx++;
                    continue;
                }
            }

            vm.prank(buyer);
            s.curve.buy{value: buyEth}(1);

            if (tmp[buyerIdx] == address(0)) {
                tmp[buyerIdx] = buyer;
            }
            if (s.token.balanceOf(buyer) >= (wall * 70) / 100) {
                buyerIdx++;
            }
            vm.roll(vm.getBlockNumber() + 1);
            vm.warp(vm.getBlockTimestamp() + 2);
        }

        uint256 count = buyerIdx + 1;
        buyers = new address[](count);
        for (uint256 i = 0; i < count; i++) {
            buyers[i] = tmp[i] == address(0) ? address(uint160(0x50000 + i)) : tmp[i];
        }
    }

    function v4PoolKey(address token) internal view returns (PoolKey memory) {
        return PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: Currency.wrap(token),
            fee: SafetyConstants.V4_POOL_FEE,
            tickSpacing: SafetyConstants.V4_TICK_SPACING,
            hooks: IHooks(address(hook))
        });
    }
}
