// packages/contracts/test/fork/LiveRobinhoodFork.t.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";

import {SafetyConstants} from "../../src/libraries/SafetyConstants.sol";
import {ChainConfigLib} from "../../src/libraries/ChainConfigLib.sol";
import {IArbSys} from "../../src/libraries/BlockNumberLib.sol";
import {ILiquidityAdapter} from "../../src/interfaces/ILiquidityAdapter.sol";
import {TokenFactory} from "../../src/core/TokenFactory.sol";
import {SiblingRegistry} from "../../src/core/SiblingRegistry.sol";
import {SafeSuperToken} from "../../src/core/SafeSuperToken.sol";
import {BondingCurve} from "../../src/core/BondingCurve.sol";
import {UniswapV4Adapter} from "../../src/dex/UniswapV4Adapter.sol";
import {FeeDisbursementContract} from "../../src/treasury/FeeDisbursementContract.sol";
import {AutonomousTreasury} from "../../src/treasury/AutonomousTreasury.sol";
import {BoostVault} from "../../src/treasury/BoostVault.sol";
import {CTOGovernor} from "../../src/governance/CTOGovernor.sol";
import {DeployProtocol} from "../../script/DeployProtocol.s.sol";
import {V4SwapHelper} from "../mocks/V4SwapHelper.sol";

/// @notice Minimal Arbitrum ArbSys(0x64) shim etched ONLY inside Foundry local fork
///         execution where revm does not emulate Arbitrum Nitro precompiles natively.
contract ArbSysForkShim {
    function arbBlockNumber() external view returns (uint256) {
        return block.number;
    }
}

/// @title LiveRobinhoodForkTest
/// @notice End-to-end fork tests against live Robinhood Chain (4663) plus 3-chain
///         Arachnid CREATE2 deterministic address parity across Base Mainnet (8453),
///         Robinhood Chain (4663), and Base Sepolia (84532).
contract LiveRobinhoodForkTest is Test {
    address internal constant ARACHNID_CREATE2 = 0x4e59b44847b379578588920cA78FbF26c0B4956C;
    address internal constant MULTICALL3 = 0xcA11bde05977b3631167028862bE2a173976CA11;
    address internal constant ARBSYS = address(0x64);

    struct LiveSuite {
        bytes32 launchId;
        SafeSuperToken token;
        BondingCurve curve;
        ILiquidityAdapter lpAdapter;
        FeeDisbursementContract fdc;
        AutonomousTreasury treasury;
        BoostVault boostVault;
        CTOGovernor governor;
    }

    function _ensureArbSysPrecompileInFork() internal {
        (bool ok, bytes memory ret) = ARBSYS.staticcall(abi.encodeWithSignature("arbBlockNumber()"));
        if (!ok || ret.length != 32) {
            ArbSysForkShim shim = new ArbSysForkShim();
            vm.etch(ARBSYS, address(shim).code);
        }
    }

    function _launchMicroV4(
        TokenFactory factory,
        SiblingRegistry registry,
        address creator,
        address creatorPayout
    ) internal returns (LiveSuite memory s) {
        SafetyConstants.LaunchParams memory params = SafetyConstants.LaunchParams({
            name: "Live Robinhood Safe",
            symbol: "LRHSAFE",
            lockupPeriod: SafetyConstants.DEFAULT_LOCKUP,
            buyCreatorFeeBps: uint16(SafetyConstants.DEFAULT_CREATOR_FEE_BPS),
            sellCreatorFeeBps: uint16(SafetyConstants.DEFAULT_CREATOR_FEE_BPS),
            preset: SafetyConstants.CurvePreset.Micro,
            venue: SafetyConstants.VenueType.UniswapV4,
            creatorPayoutAddress: creatorPayout
        });

        uint256 nonce = factory.deployerNonce(creator);
        (bytes32 launchId,) =
            factory.predictSuite(creator, nonce, params.name, params.symbol, params.venue);

        vm.prank(creator);
        factory.launchToken(params);

        SafetyConstants.LaunchRecord memory rec = registry.getLaunch(launchId);
        s = LiveSuite({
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

    function _graduateCurve(LiveSuite memory s) internal returns (address firstBuyer) {
        uint256 maxWallet = (SafetyConstants.TOTAL_SUPPLY * SafetyConstants.WHALE_WALL_BPS)
            / SafetyConstants.BPS_DENOMINATOR;
        uint256 buyerIdx = 0;
        bool sawOpening = false;
        bool mockedArbSys = false;

        while (!s.curve.graduated()) {
            bool inOpening = s.token.isOpeningPhase();
            if (inOpening) {
                sawOpening = true;
            } else if (sawOpening) {
                sawOpening = false;
                buyerIdx = 0;
            }

            uint256 walletCap = inOpening ? (maxWallet * 44) / 100 : (maxWallet * 90) / 100;
            uint256 rotateAt = inOpening ? (maxWallet * 35) / 100 : (maxWallet * 7) / 10;

            address buyer = address(uint160(0x70000 + buyerIdx));
            vm.deal(buyer, 10 ether);

            uint256 vEth = s.curve.virtualEthReserve();
            uint256 vTok = s.curve.virtualTokenReserve();
            uint256 buyEth = (vEth * 120) / SafetyConstants.BPS_DENOMINATOR;
            if (inOpening) {
                // Stay safely below Robinhood's 15 bps (1.5M tokens) per-block cap.
                uint256 openCapEth = (1_350_000e18 * vEth) / vTok;
                if (buyEth > openCapEth) buyEth = openCapEth;
            }
            if (buyEth < SafetyConstants.MIN_TRADE_ETH) buyEth = SafetyConstants.MIN_TRADE_ETH;

            uint256 currentBal = s.token.balanceOf(buyer);
            if (currentBal >= rotateAt) {
                buyerIdx++;
                continue;
            }

            uint256 estTokens = (buyEth * vTok) / (vEth + buyEth);
            if (currentBal + estTokens > walletCap) {
                uint256 allowedTok = walletCap > currentBal ? walletCap - currentBal : 0;
                buyEth = (allowedTok * vEth) / vTok;
                if (buyEth < SafetyConstants.MIN_TRADE_ETH) {
                    buyerIdx++;
                    continue;
                }
            }

            uint256 prevArbBlock = s.token.currentBlock();
            vm.prank(buyer);
            s.curve.buy{value: buyEth}(1);
            if (firstBuyer == address(0)) firstBuyer = buyer;

            if (s.token.balanceOf(buyer) >= rotateAt) {
                buyerIdx++;
            }
            vm.roll(vm.getBlockNumber() + 1);
            if (s.token.currentBlock() == prevArbBlock) {
                vm.mockCall(
                    ARBSYS,
                    abi.encodeWithSelector(IArbSys.arbBlockNumber.selector),
                    abi.encode(prevArbBlock + 1)
                );
                mockedArbSys = true;
            }
            vm.warp(vm.getBlockTimestamp() + 2);
        }
        if (mockedArbSys) vm.clearMockedCalls();
    }

    function testFork_robinhoodChainFullLifecycleV4() public {
        string memory rhRpc = vm.envOr("ROBINHOOD_RPC_URL", string(""));
        if (bytes(rhRpc).length == 0) {
            vm.skip(true);
            return;
        }

        vm.createSelectFork(rhRpc);
        assertEq(block.chainid, ChainConfigLib.ROBINHOOD_CHAIN);
        _ensureArbSysPrecompileInFork();

        // Verify live canonical infrastructure bytecode on Robinhood Chain (4663).
        ChainConfigLib.ChainConfig memory cfg = ChainConfigLib.current();
        assertEq(cfg.poolManager, 0x8366a39CC670B4001A1121B8F6A443A643e40951);
        assertEq(cfg.positionManager, 0x58daec3116aae6D93017bAAea7749052E8a04fA7);
        assertEq(cfg.openingPerBlockCapBps, 15);
        assertEq(cfg.v2Factory, address(0));
        assertEq(cfg.v2Router, address(0));
        assertGt(ARACHNID_CREATE2.code.length, 0);
        assertGt(cfg.poolManager.code.length, 0);
        assertGt(cfg.positionManager.code.length, 0);
        assertGt(MULTICALL3.code.length, 0);

        address platformTreasury = makeAddr("rhPlatform");
        address creator = makeAddr("rhCreator");
        address creatorPayout = makeAddr("rhPayout");
        address trader = makeAddr("rhTrader");
        address openBuyer1 = makeAddr("rhOpenBuyer1");
        address openBuyer2 = makeAddr("rhOpenBuyer2");
        vm.deal(trader, 10 ether);
        vm.deal(openBuyer1, 1 ether);
        vm.deal(openBuyer2, 1 ether);

        DeployProtocol script = new DeployProtocol();
        DeployProtocol.DeploymentManifest memory m =
            script.deployAll(platformTreasury, address(script), address(0));
        TokenFactory factory = TokenFactory(m.tokenFactory);
        SiblingRegistry registry = SiblingRegistry(m.siblingRegistry);

        // V2 venue MUST revert cleanly on Robinhood Chain (V4-only chain config).
        SafetyConstants.LaunchParams memory v2Params = SafetyConstants.LaunchParams({
            name: "Unsupported V2",
            symbol: "NOV2",
            lockupPeriod: SafetyConstants.DEFAULT_LOCKUP,
            buyCreatorFeeBps: 100,
            sellCreatorFeeBps: 100,
            preset: SafetyConstants.CurvePreset.Micro,
            venue: SafetyConstants.VenueType.UniswapV2,
            creatorPayoutAddress: creatorPayout
        });
        vm.prank(creator);
        vm.expectRevert(TokenFactory.VenueNotSupportedOnChain.selector);
        factory.launchToken(v2Params);

        // Launch V4 Micro suite on live Robinhood Chain.
        LiveSuite memory s = _launchMicroV4(factory, registry, creator, creatorPayout);
        assertEq(s.token.openingPerBlockCapBps(), 15);
        uint256 arbBlock0 = IArbSys(ARBSYS).arbBlockNumber();
        assertEq(s.token.currentBlock(), arbBlock0);
        assertGt(arbBlock0, 0);

        // Verify Robinhood Chain 15 bps/block opening cap + 1-buy-per-block enforcement via ArbSys.
        // On v1.1 Micro (V = 6 ETH, Y0 = 1B), 0.008 ETH buys ~1.3M tokens (~13 bps), so a second
        // same-block 0.008 ETH buy exceeds the 15 bps (1.5M) per-block cap.
        vm.prank(openBuyer1);
        s.curve.buy{value: 0.008 ether}(1);

        vm.prank(openBuyer1);
        vm.expectRevert(SafeSuperToken.OneBuyPerBlockInOpeningPhase.selector);
        s.curve.buy{value: 0.0005 ether}(1);

        vm.prank(openBuyer2);
        vm.expectRevert(SafeSuperToken.OpeningBlockCapExceeded.selector);
        s.curve.buy{value: 0.008 ether}(1);

        // Next Arbitrum L2 block resets the 15 bps per-block bucket.
        vm.roll(vm.getBlockNumber() + 1);
        if (s.token.currentBlock() == arbBlock0) {
            vm.mockCall(
                ARBSYS,
                abi.encodeWithSelector(IArbSys.arbBlockNumber.selector),
                abi.encode(arbBlock0 + 1)
            );
        }
        assertEq(s.token.currentBlock(), arbBlock0 + 1);
        vm.prank(openBuyer2);
        s.curve.buy{value: 0.008 ether}(1);
        vm.clearMockedCalls();

        // Graduate atomically into live Robinhood Chain Uniswap V4 PoolManager & PositionManager.
        address seller = _graduateCurve(s);
        assertTrue(s.curve.graduated());
        assertTrue(s.token.graduated());

        (address t0, address t1, int24 tLo, int24 tHi, uint128 liqBefore, uint256 cid) =
            s.lpAdapter.position();
        assertEq(t0, address(0));
        assertEq(t1, address(s.token));
        assertEq(tLo, SafetyConstants.V4_TICK_LOWER);
        assertEq(tHi, SafetyConstants.V4_TICK_UPPER);
        assertGt(liqBefore, 0);
        assertEq(cid, ChainConfigLib.ROBINHOOD_CHAIN);

        uint256 posId = UniswapV4Adapter(payable(address(s.lpAdapter))).sealedPositionId();
        assertEq(IERC721(cfg.positionManager).ownerOf(posId), address(s.lpAdapter));

        // Execute live post-grad buy & unlocked sell on live Robinhood Chain V4 PoolManager.
        V4SwapHelper v4Router = new V4SwapHelper(IPoolManager(cfg.poolManager));
        PoolKey memory key = PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: Currency.wrap(address(s.token)),
            fee: SafetyConstants.V4_POOL_FEE,
            tickSpacing: SafetyConstants.V4_TICK_SPACING,
            hooks: IHooks(m.safeSuperHook)
        });

        uint256 supplyBeforeBuy = s.token.totalSupply();
        vm.prank(trader);
        uint256 bought = v4Router.buyExactEth{value: 0.05 ether}(key, 1, trader);
        assertGt(bought, 0);
        assertLt(s.token.totalSupply(), supplyBeforeBuy);

        vm.warp(vm.getBlockTimestamp() + 2 * SafetyConstants.MAX_LOCKUP + 1);
        uint256 sellAmt = s.token.balanceOf(seller) / 4;
        vm.startPrank(seller);
        s.token.approve(address(v4Router), sellAmt);
        uint256 ethOut = v4Router.sellExactTokens(key, sellAmt, 1, seller);
        vm.stopPrank();
        assertGt(ethOut, 0);

        // FDC collect + sealed V4 liquidity increase on live Robinhood Chain PositionManager.
        vm.warp(vm.getBlockTimestamp() + 35 minutes);
        s.fdc.collect(1);
        vm.deal(address(this), 1 ether);
        s.fdc.depositPolEth{value: 0.1 ether}();
        s.fdc.addSealedLiquidity(1, 1);

        (,,,, uint128 liqAfter,) = s.lpAdapter.position();
        assertGt(liqAfter, liqBefore);
        assertEq(IERC721(cfg.positionManager).ownerOf(posId), address(s.lpAdapter));

        // AutonomousTreasury T3 buyback-burn + sealed LP on live Robinhood Chain.
        vm.warp(vm.getBlockTimestamp() + 1 hours + 1);
        (bool okT1,) = address(s.treasury).call{value: 0.1 ether}("");
        assertTrue(okT1);

        uint256 supplyBeforeT3 = s.token.totalSupply();
        uint256 polBeforeT3 = s.fdc.polEthBalance();
        s.treasury.executeTreasuryAction(1);
        assertLt(s.token.totalSupply(), supplyBeforeT3);
        assertGt(s.fdc.polEthBalance(), polBeforeT3);
    }

    function testFork_threeChainDeterministicCreate2Parity() public {
        string memory baseRpc = vm.envOr("BASE_MAINNET_RPC_URL", string(""));
        string memory rhRpc = vm.envOr("ROBINHOOD_RPC_URL", string(""));
        string memory sepRpc = vm.envOr("BASE_SEPOLIA_RPC_URL", string(""));
        if (bytes(baseRpc).length == 0 || bytes(rhRpc).length == 0 || bytes(sepRpc).length == 0) {
            vm.skip(true);
            return;
        }

        address platformTreasury = makeAddr("triChainPlatform");
        address creator = makeAddr("triChainCreator");

        // 1. Live Base Mainnet (8453)
        vm.createSelectFork(baseRpc);
        assertEq(block.chainid, ChainConfigLib.BASE_MAINNET);
        DeployProtocol dBase = new DeployProtocol{salt: bytes32(uint256(7))}();
        DeployProtocol.DeploymentManifest memory mBase =
            dBase.deployAll(platformTreasury, address(dBase), address(0));
        (bytes32 idBase, TokenFactory.SuiteAddresses memory pBase) = TokenFactory(mBase.tokenFactory)
            .predictSuite(creator, 0, "TriChain Safe", "TRI", SafetyConstants.VenueType.UniswapV4);

        // 2. Live Robinhood Chain (4663)
        vm.createSelectFork(rhRpc);
        assertEq(block.chainid, ChainConfigLib.ROBINHOOD_CHAIN);
        DeployProtocol dRh = new DeployProtocol{salt: bytes32(uint256(7))}();
        assertEq(address(dRh), address(dBase));
        DeployProtocol.DeploymentManifest memory mRh =
            dRh.deployAll(platformTreasury, address(dRh), address(0));
        (bytes32 idRh, TokenFactory.SuiteAddresses memory pRh) = TokenFactory(mRh.tokenFactory)
            .predictSuite(creator, 0, "TriChain Safe", "TRI", SafetyConstants.VenueType.UniswapV4);

        // 3. Live Base Sepolia (84532)
        vm.createSelectFork(sepRpc);
        assertEq(block.chainid, ChainConfigLib.BASE_SEPOLIA);
        DeployProtocol dSep = new DeployProtocol{salt: bytes32(uint256(7))}();
        assertEq(address(dSep), address(dBase));
        DeployProtocol.DeploymentManifest memory mSep =
            dSep.deployAll(platformTreasury, address(dSep), address(0));
        (bytes32 idSep, TokenFactory.SuiteAddresses memory pSep) = TokenFactory(mSep.tokenFactory)
            .predictSuite(creator, 0, "TriChain Safe", "TRI", SafetyConstants.VenueType.UniswapV4);

        // Exact byte-for-byte parity across all 8 protocol singletons + hook salt on all 3 chains!
        assertEq(mBase.tokenDeployer, mRh.tokenDeployer);
        assertEq(mBase.tokenDeployer, mSep.tokenDeployer);
        assertEq(mBase.curveDeployer, mRh.curveDeployer);
        assertEq(mBase.curveDeployer, mSep.curveDeployer);
        assertEq(mBase.adapterDeployer, mRh.adapterDeployer);
        assertEq(mBase.adapterDeployer, mSep.adapterDeployer);
        assertEq(mBase.treasuryDeployer, mRh.treasuryDeployer);
        assertEq(mBase.treasuryDeployer, mSep.treasuryDeployer);
        assertEq(mBase.governanceDeployer, mRh.governanceDeployer);
        assertEq(mBase.governanceDeployer, mSep.governanceDeployer);
        assertEq(mBase.tokenFactory, mRh.tokenFactory);
        assertEq(mBase.tokenFactory, mSep.tokenFactory);
        assertEq(mBase.siblingRegistry, mRh.siblingRegistry);
        assertEq(mBase.siblingRegistry, mSep.siblingRegistry);
        assertEq(mBase.safeSuperHook, mRh.safeSuperHook);
        assertEq(mBase.safeSuperHook, mSep.safeSuperHook);
        assertEq(mBase.hookSalt, mRh.hookSalt);
        assertEq(mBase.hookSalt, mSep.hookSalt);

        // Exact byte-for-byte parity across launchId and all 7 child suite contracts on all 3 chains!
        assertEq(idBase, idRh);
        assertEq(idBase, idSep);
        assertEq(pBase.token, pRh.token);
        assertEq(pBase.token, pSep.token);
        assertEq(pBase.curve, pRh.curve);
        assertEq(pBase.curve, pSep.curve);
        assertEq(pBase.lpAdapter, pRh.lpAdapter);
        assertEq(pBase.lpAdapter, pSep.lpAdapter);
        assertEq(pBase.feeDisbursement, pRh.feeDisbursement);
        assertEq(pBase.feeDisbursement, pSep.feeDisbursement);
        assertEq(pBase.treasury, pRh.treasury);
        assertEq(pBase.treasury, pSep.treasury);
        assertEq(pBase.boostVault, pRh.boostVault);
        assertEq(pBase.boostVault, pSep.boostVault);
        assertEq(pBase.governor, pRh.governor);
        assertEq(pBase.governor, pSep.governor);
    }
}
