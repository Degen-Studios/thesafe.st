// packages/contracts/test/fork/LiveBaseFork.t.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";

import {SafetyConstants} from "../../src/libraries/SafetyConstants.sol";
import {ChainConfigLib} from "../../src/libraries/ChainConfigLib.sol";
import {ILiquidityAdapter} from "../../src/interfaces/ILiquidityAdapter.sol";
import {IUniswapV2Router02Minimal} from "../../src/interfaces/IUniswapV2Minimal.sol";
import {TokenFactory} from "../../src/core/TokenFactory.sol";
import {SiblingRegistry} from "../../src/core/SiblingRegistry.sol";
import {SafeSuperToken} from "../../src/core/SafeSuperToken.sol";
import {BondingCurve} from "../../src/core/BondingCurve.sol";
import {SafeSuperHook} from "../../src/dex/SafeSuperHook.sol";
import {UniswapV4Adapter} from "../../src/dex/UniswapV4Adapter.sol";
import {UniswapV2Adapter} from "../../src/dex/UniswapV2Adapter.sol";
import {FeeDisbursementContract} from "../../src/treasury/FeeDisbursementContract.sol";
import {AutonomousTreasury} from "../../src/treasury/AutonomousTreasury.sol";
import {BoostVault} from "../../src/treasury/BoostVault.sol";
import {CTOGovernor} from "../../src/governance/CTOGovernor.sol";
import {DeployProtocol} from "../../script/DeployProtocol.s.sol";
import {V4SwapHelper} from "../mocks/V4SwapHelper.sol";

/// @title LiveBaseForkTest
/// @notice End-to-end fork tests against live Base Mainnet (8453) and Base Sepolia (84532),
///         verifying Arachnid CREATE2 cross-chain parity and live Uniswap V4 / V2 execution
///         with zero Permit2 usage and zero test config overrides.
contract LiveBaseForkTest is Test {
    using PoolIdLibrary for PoolKey;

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

    function _forkOrSkip(string memory envVar, uint256 expectedChainId) internal returns (bool) {
        string memory rpcUrl = vm.envOr(envVar, string(""));
        if (bytes(rpcUrl).length == 0) {
            vm.skip(true);
            return false;
        }
        vm.createSelectFork(rpcUrl);
        assertEq(block.chainid, expectedChainId);
        return true;
    }

    function _launchMicro(
        TokenFactory factory,
        SiblingRegistry registry,
        address creator,
        address creatorPayout,
        SafetyConstants.VenueType venue
    ) internal returns (LiveSuite memory s) {
        SafetyConstants.LaunchParams memory params = SafetyConstants.LaunchParams({
            name: "Live Base Safe",
            symbol: "LBSAFE",
            lockupPeriod: SafetyConstants.DEFAULT_LOCKUP,
            buyCreatorFeeBps: uint16(SafetyConstants.DEFAULT_CREATOR_FEE_BPS),
            sellCreatorFeeBps: uint16(SafetyConstants.DEFAULT_CREATOR_FEE_BPS),
            preset: SafetyConstants.CurvePreset.Micro,
            venue: venue,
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
        // Keep +15m warp so legacy deployed v1 Base Sepolia fork test exits v1 opening phase.
        vm.warp(vm.getBlockTimestamp() + 15 minutes + 1);
        vm.roll(vm.getBlockNumber() + 10);

        uint256 maxWallet =
            (SafetyConstants.TOTAL_SUPPLY * SafetyConstants.WHALE_WALL_BPS) / SafetyConstants.BPS_DENOMINATOR;
        uint256 buyerIdx = 0;
        bool sawOpening = false;

        while (!s.curve.graduated()) {
            bool inOpening = false;
            try s.token.isOpeningPhase() returns (bool open) {
                inOpening = open;
            } catch {}

            if (inOpening) {
                sawOpening = true;
            } else if (sawOpening) {
                sawOpening = false;
                buyerIdx = 0;
            }

            uint256 walletCap = inOpening ? (maxWallet * 44) / 100 : (maxWallet * 90) / 100;
            uint256 rotateAt = inOpening ? (maxWallet * 35) / 100 : (maxWallet * 7) / 10;

            address buyer = address(uint160(0x60000 + buyerIdx));
            vm.deal(buyer, 10 ether);

            uint256 vEth = s.curve.virtualEthReserve();
            uint256 vTok = s.curve.virtualTokenReserve();
            uint256 buyEth = (vEth * 120) / SafetyConstants.BPS_DENOMINATOR;
            if (inOpening) {
                uint256 openCapEth = (2_200_000e18 * vEth) / vTok;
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

            vm.prank(buyer);
            s.curve.buy{value: buyEth}(1);
            if (firstBuyer == address(0)) firstBuyer = buyer;

            if (s.token.balanceOf(buyer) >= rotateAt) {
                buyerIdx++;
            }
            vm.roll(vm.getBlockNumber() + 1);
            vm.warp(vm.getBlockTimestamp() + 2);
        }
    }

    function testFork_baseMainnetFullLifecycleV4() public {
        if (!_forkOrSkip("BASE_MAINNET_RPC_URL", ChainConfigLib.BASE_MAINNET)) return;

        ChainConfigLib.ChainConfig memory cfg = ChainConfigLib.current();
        assertEq(cfg.poolManager, 0x498581fF718922c3f8e6A244956aF099B2652b2b);
        assertEq(cfg.positionManager, 0x7C5f5A4bBd8fD63184577525326123B519429bDc);

        address platformTreasury = makeAddr("forkPlatform");
        address creator = makeAddr("forkCreator");
        address creatorPayout = makeAddr("forkPayout");
        address trader = makeAddr("forkTrader");
        vm.deal(trader, 10 ether);

        DeployProtocol script = new DeployProtocol();
        DeployProtocol.DeploymentManifest memory m =
            script.deployAll(platformTreasury, address(script), address(0));

        LiveSuite memory s = _launchMicro(
            TokenFactory(m.tokenFactory),
            SiblingRegistry(m.siblingRegistry),
            creator,
            creatorPayout,
            SafetyConstants.VenueType.UniswapV4
        );

        address seller = _graduateCurve(s);
        assertTrue(s.curve.graduated());
        assertTrue(s.token.graduated());

        // Verify sealed NFT custody on the REAL Base Mainnet PositionManager.
        (address t0, address t1, int24 tLo, int24 tHi, uint128 liqBefore, uint256 cid) =
            s.lpAdapter.position();
        assertEq(t0, address(0));
        assertEq(t1, address(s.token));
        assertEq(tLo, SafetyConstants.V4_TICK_LOWER);
        assertEq(tHi, SafetyConstants.V4_TICK_UPPER);
        assertGt(liqBefore, 0);
        assertEq(cid, ChainConfigLib.BASE_MAINNET);

        uint256 posId = UniswapV4Adapter(payable(address(s.lpAdapter))).sealedPositionId();
        assertEq(IERC721(cfg.positionManager).ownerOf(posId), address(s.lpAdapter));

        // Execute live post-grad buy & unlocked sell on REAL Base Mainnet V4 PoolManager.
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

        // Increase sealed V4 liquidity through FDC on live Base Mainnet PositionManager.
        vm.warp(vm.getBlockTimestamp() + 60);
        vm.deal(address(this), 1 ether);
        s.fdc.depositPolEth{value: 0.1 ether}();
        s.fdc.addSealedLiquidity(1, 1);

        (,,,, uint128 liqAfter,) = s.lpAdapter.position();
        assertGt(liqAfter, liqBefore);
        assertEq(IERC721(cfg.positionManager).ownerOf(posId), address(s.lpAdapter));

        // Execute AutonomousTreasury T3 (50% buyback-burn + 50% sealed LP) on live Base Mainnet.
        vm.warp(vm.getBlockTimestamp() + 1 hours + 1);
        (bool okT1,) = address(s.treasury).call{value: 0.1 ether}("");
        assertTrue(okT1);

        uint256 supplyBeforeT3 = s.token.totalSupply();
        uint256 polBeforeT3 = s.fdc.polEthBalance();
        s.treasury.executeTreasuryAction(1);
        assertLt(s.token.totalSupply(), supplyBeforeT3);
        assertGt(s.fdc.polEthBalance(), polBeforeT3);
    }

    function testFork_baseMainnetFullLifecycleV2() public {
        if (!_forkOrSkip("BASE_MAINNET_RPC_URL", ChainConfigLib.BASE_MAINNET)) return;

        ChainConfigLib.ChainConfig memory cfg = ChainConfigLib.current();
        address platformTreasury = makeAddr("forkPlatformV2");
        address creator = makeAddr("forkCreatorV2");
        address creatorPayout = makeAddr("forkPayoutV2");
        address trader = makeAddr("forkTraderV2");
        vm.deal(trader, 10 ether);

        DeployProtocol script = new DeployProtocol();
        DeployProtocol.DeploymentManifest memory m =
            script.deployAll(platformTreasury, address(script), address(0));

        LiveSuite memory s = _launchMicro(
            TokenFactory(m.tokenFactory),
            SiblingRegistry(m.siblingRegistry),
            creator,
            creatorPayout,
            SafetyConstants.VenueType.UniswapV2
        );

        address seller = _graduateCurve(s);
        address pair = s.token.v2Pair();
        assertTrue(pair != address(0));

        uint256 deadLpBefore = IERC20(pair).balanceOf(SafetyConstants.DEAD_ADDRESS);
        assertGt(deadLpBefore, 0);
        assertEq(IERC20(pair).balanceOf(address(s.lpAdapter)), 0);

        // Live V2 buy & unlocked sell through REAL Base Mainnet Uniswap V2 Router02.
        address[] memory buyPath = new address[](2);
        buyPath[0] = cfg.weth;
        buyPath[1] = address(s.token);

        vm.prank(trader);
        IUniswapV2Router02Minimal(cfg.v2Router).swapExactETHForTokensSupportingFeeOnTransferTokens{
            value: 0.05 ether
        }(1, buyPath, trader, vm.getBlockTimestamp() + 60);
        assertGt(s.token.balanceOf(trader), 0);
        assertGt(s.token.balanceOf(address(s.lpAdapter)), 0);

        vm.warp(vm.getBlockTimestamp() + 2 * SafetyConstants.MAX_LOCKUP + 1);
        address[] memory sellPath = new address[](2);
        sellPath[0] = address(s.token);
        sellPath[1] = cfg.weth;
        uint256 sellAmt = s.token.balanceOf(seller) / 4;

        vm.startPrank(seller);
        s.token.approve(cfg.v2Router, sellAmt);
        IUniswapV2Router02Minimal(cfg.v2Router).swapExactTokensForETHSupportingFeeOnTransferTokens(
            sellAmt, 1, sellPath, seller, vm.getBlockTimestamp() + 60
        );
        vm.stopPrank();

        // Flush escrowed V2 fee tokens and add sealed V2 LP burned to 0x...dEaD.
        uint256 polBefore = s.fdc.polEthBalance();
        UniswapV2Adapter(payable(address(s.lpAdapter))).claimEscrowedFees(1);
        assertGt(s.fdc.polEthBalance(), polBefore);

        vm.deal(address(this), 0.2 ether);
        s.fdc.depositPolEth{value: 0.1 ether}();
        s.fdc.addSealedLiquidity(1, 1);
        assertGt(IERC20(pair).balanceOf(SafetyConstants.DEAD_ADDRESS), deadLpBefore);
        assertEq(IERC20(pair).balanceOf(address(s.lpAdapter)), 0);
    }

    function testFork_baseSepoliaAndCrossChainCreate2Parity() public {
        string memory mainnetRpc = vm.envOr("BASE_MAINNET_RPC_URL", string(""));
        string memory sepoliaRpc = vm.envOr("BASE_SEPOLIA_RPC_URL", string(""));
        if (bytes(mainnetRpc).length == 0 || bytes(sepoliaRpc).length == 0) {
            vm.skip(true);
            return;
        }

        address platformTreasury = makeAddr("crossChainPlatform");
        address creator = makeAddr("crossChainCreator");
        address creatorPayout = makeAddr("crossChainPayout");

        // 1. Deploy on live Base Mainnet (8453) via real Arachnid CREATE2.
        vm.createSelectFork(mainnetRpc);
        assertEq(block.chainid, ChainConfigLib.BASE_MAINNET);
        DeployProtocol dMain = new DeployProtocol{salt: bytes32(uint256(1))}();
        DeployProtocol.DeploymentManifest memory mMain =
            dMain.deployAll(platformTreasury, address(dMain), address(0));
        (bytes32 idMain, TokenFactory.SuiteAddresses memory predMain) = TokenFactory(
            mMain.tokenFactory
        ).predictSuite(creator, 0, "Parity Token", "PAR", SafetyConstants.VenueType.UniswapV4);

        // 2. Deploy on live Base Sepolia (84532) with identical inputs via real Arachnid CREATE2.
        vm.createSelectFork(sepoliaRpc);
        assertEq(block.chainid, ChainConfigLib.BASE_SEPOLIA);
        DeployProtocol dSep = new DeployProtocol{salt: bytes32(uint256(1))}();
        assertEq(address(dSep), address(dMain));
        DeployProtocol.DeploymentManifest memory mSep =
            dSep.deployAll(platformTreasury, address(dSep), address(0));
        (bytes32 idSep, TokenFactory.SuiteAddresses memory predSep) = TokenFactory(
            mSep.tokenFactory
        ).predictSuite(creator, 0, "Parity Token", "PAR", SafetyConstants.VenueType.UniswapV4);

        // Exact byte-for-byte cross-chain CREATE2 parity across every deployed contract!
        assertEq(mMain.tokenDeployer, mSep.tokenDeployer);
        assertEq(mMain.curveDeployer, mSep.curveDeployer);
        assertEq(mMain.adapterDeployer, mSep.adapterDeployer);
        assertEq(mMain.treasuryDeployer, mSep.treasuryDeployer);
        assertEq(mMain.governanceDeployer, mSep.governanceDeployer);
        assertEq(mMain.tokenFactory, mSep.tokenFactory);
        assertEq(mMain.siblingRegistry, mSep.siblingRegistry);
        assertEq(mMain.safeSuperHook, mSep.safeSuperHook);
        assertEq(idMain, idSep);
        assertEq(predMain.token, predSep.token);
        assertEq(predMain.curve, predSep.curve);
        assertEq(predMain.lpAdapter, predSep.lpAdapter);
        assertEq(predMain.feeDisbursement, predSep.feeDisbursement);
        assertEq(predMain.treasury, predSep.treasury);
        assertEq(predMain.boostVault, predSep.boostVault);
        assertEq(predMain.governor, predSep.governor);

        // 3. Verify live V4 launch + atomic graduation on Base Sepolia (84532).
        LiveSuite memory s = _launchMicro(
            TokenFactory(mSep.tokenFactory),
            SiblingRegistry(mSep.siblingRegistry),
            creator,
            creatorPayout,
            SafetyConstants.VenueType.UniswapV4
        );
        _graduateCurve(s);
        assertTrue(s.curve.graduated());
        (,,,, uint128 sepLiq, uint256 sepChainId) = s.lpAdapter.position();
        assertGt(sepLiq, 0);
        assertEq(sepChainId, ChainConfigLib.BASE_SEPOLIA);
    }

    function testFork_deployedBaseSepoliaFullLifecycle() public {
        if (!_forkOrSkip("BASE_SEPOLIA_RPC_URL", ChainConfigLib.BASE_SEPOLIA)) return;

        TokenFactory factory = TokenFactory(0x5a01D9602F6387f870D19af430e1CB9faA013048);
        SiblingRegistry registry = SiblingRegistry(0xcDf4EA2c5e1dE034c07c2A0af60c7411F4c79151);
        assertEq(address(factory.hook()), 0x87Aa018D5D7abABcA7A98334E58A72c7c54b70cC);
        assertEq(address(factory.siblingRegistry()), 0xcDf4EA2c5e1dE034c07c2A0af60c7411F4c79151);

        address creator = makeAddr("depSepCreator");
        address creatorPayout = makeAddr("depSepPayout");
        vm.deal(creator, 10 ether);

        LiveSuite memory s = _deployedLaunch(factory, registry, creator, creatorPayout);
        uint256 launchTs = s.boostVault.launchTimestamp();

        // Opening-phase + lockup gating.
        vm.expectRevert(SafeSuperToken.OneBuyPerBlockInOpeningPhase.selector);
        vm.prank(creator);
        s.curve.buy{value: 0.01 ether}(1);

        vm.deal(address(0xB0B), 1 ether);
        vm.expectRevert(SafeSuperToken.OpeningTxCapExceeded.selector);
        vm.prank(address(0xB0B));
        s.curve.buy{value: 0.01 ether}(1);

        uint256 creatorTokens = s.token.balanceOf(creator);
        vm.expectRevert();
        vm.prank(creator);
        s.curve.sell(creatorTokens, 1);

        // Graduate the Micro curve and verify sealed custody on live Base Sepolia V4.
        _graduateCurve(s);
        assertTrue(s.curve.graduated());
        assertTrue(s.token.graduated());
        uint256 posId = UniswapV4Adapter(payable(address(s.lpAdapter))).sealedPositionId();
        assertEq(
            IERC721(0x4B2C77d209D3405F41a037Ec6c77F7F5b8e2ca80).ownerOf(posId), address(s.lpAdapter)
        );
        (,,,, uint128 liqBefore,) = s.lpAdapter.position();
        assertGt(liqBefore, 0);

        // Qualify Q0 for the creator quarterly bonus with three spaced postUpdates.
        vm.prank(creator);
        s.boostVault.postUpdate(keccak256("dep-sep-update-1"));

        V4SwapHelper v4Router = new V4SwapHelper(IPoolManager(0x05E73354cFDd6745C338b50BcFDfA3Aa6fA03408));
        PoolKey memory key = _depSepPoolKey(address(s.token));

        // Post-grad V4 buy (fresh wallet stays under the whale wall), then unlocked sell.
        _depSepV4Buy(v4Router, key, address(0xF00D), 0.05 ether);
        vm.warp(launchTs + 2 * SafetyConstants.MIN_LOCKUP + 1);
        _depSepV4Sell(v4Router, key, s.token, address(0x60000), s.token.balanceOf(address(0x60000)) / 4);

        // FDC: settle TWAP, collect, deposit POL, grow sealed liquidity, withdraw creator ETH.
        vm.warp(vm.getBlockTimestamp() + 35 minutes);
        s.fdc.collect(1);
        vm.deal(address(this), 1 ether);
        s.fdc.depositPolEth{value: 0.1 ether}();
        s.fdc.addSealedLiquidity(1, 1);
        (,,,, uint128 liqAfter,) = s.lpAdapter.position();
        assertGt(liqAfter, liqBefore);
        if (s.fdc.creatorEthBalance() > 0) {
            vm.prank(creatorPayout);
            s.fdc.withdrawCreatorEth();
        }

        // T3 treasury action after the action cooldown.
        vm.warp(vm.getBlockTimestamp() + 1 hours + 1);
        (bool funded,) = address(s.treasury).call{value: 0.1 ether}("");
        assertTrue(funded);
        uint256 supplyBeforeT3 = s.token.totalSupply();
        uint256 polBeforeT3 = s.fdc.polEthBalance();
        s.treasury.executeTreasuryAction(1);
        assertLt(s.token.totalSupply(), supplyBeforeT3);
        assertGt(s.fdc.polEthBalance(), polBeforeT3);

        // T2 circuit breaker: heavy sells within one hour trip the breaker; buys still work.
        vm.warp(vm.getBlockTimestamp() + 35 minutes + 1);
        _depSepTripBreaker(v4Router, key, s.token, s.treasury);
        assertTrue(s.treasury.isCircuitBreakerActive());
        vm.expectRevert(AutonomousTreasury.CircuitBreakerActive.selector);
        s.treasury.executeTreasuryAction(1);
        _depSepV4Buy(v4Router, key, address(0xBEEF), 0.02 ether);

        // Creator payout timelock, then CTO governance takeover.
        address newPayout = makeAddr("depSepNewPayout");
        address successor = makeAddr("depSepSuccessor");
        vm.prank(creator);
        s.governor.queuePayoutAddress(newPayout);
        vm.expectRevert(CTOGovernor.TimelockNotReady.selector);
        s.governor.executePayoutAddress(newPayout);
        vm.warp(vm.getBlockTimestamp() + 48 hours + 1);
        s.governor.executePayoutAddress(newPayout);
        assertEq(s.governor.creatorPayoutAddress(), newPayout);

        // Space out the remaining creator updates monotonically and age past CTO_MIN_HOLDING_AGE.
        vm.warp(vm.getBlockTimestamp() + 1 hours);
        vm.prank(creator);
        s.boostVault.postUpdate(keccak256("dep-sep-update-2"));
        vm.warp(vm.getBlockTimestamp() + SafetyConstants.CREATOR_UPDATE_MIN_SPACING + 1 hours);
        vm.prank(creator);
        s.boostVault.postUpdate(keccak256("dep-sep-update-3"));

        vm.prank(address(0x60020));
        uint256 pid = s.governor.proposeSuccessor(successor);
        _depSepVoteUntilQuorum(s.governor, s.token, pid, s.token.totalSupply());
        vm.warp(vm.getBlockTimestamp() + 7 days + 1);
        s.governor.executeProposal(pid);
        assertEq(s.governor.currentOwner(), successor);

        // Creator quarterly bonus: credit Q0 inside its claim window, wait out vesting, claim.
        vm.warp(launchTs + SafetyConstants.QUARTER_DURATION + 60);
        _depSepV4Buy(v4Router, key, address(0xCAFE), 0.05 ether);
        vm.warp(
            launchTs + SafetyConstants.QUARTER_DURATION + SafetyConstants.BOOST_CLAIM_WINDOW + 15 days
        );
        uint256 payoutBefore = newPayout.balance;
        vm.prank(newPayout);
        s.boostVault.claimVestedCreatorBonus();
        assertGt(newPayout.balance, payoutBefore);

        // Holder birthday boost: commit, reveal, then sweep the expired epoch to the treasury.
        (uint256 qStart, uint256 qEnd) = s.boostVault.epochWindow(0);
        vm.warp(qStart + 60);
        address holder = address(0x60025);
        bytes32 salt = keccak256("dep-sep-salt");
        vm.deal(holder, 1 ether);
        vm.prank(holder);
        s.boostVault.commitHolderBoost(0, keccak256(abi.encode(holder, uint256(0), salt)));
        vm.roll(vm.getBlockNumber() + SafetyConstants.BOOST_MIN_REVEAL_DELAY_BLOCKS);
        uint256 holderBefore = holder.balance;
        vm.prank(holder);
        s.boostVault.revealHolderBoost(0, salt);
        assertGt(holder.balance, holderBefore);
        vm.warp(qEnd + 1);
        uint256 treasuryBefore = address(s.treasury).balance;
        s.boostVault.sweepExpiredEpoch(0);
        assertGt(address(s.treasury).balance, treasuryBefore);
    }

    function _deployedLaunch(
        TokenFactory factory,
        SiblingRegistry registry,
        address creator,
        address creatorPayout
    ) private returns (LiveSuite memory s) {
        SafetyConstants.LaunchParams memory params = SafetyConstants.LaunchParams({
            name: "SafeTest Genesis",
            symbol: "STGEN",
            lockupPeriod: SafetyConstants.MIN_LOCKUP,
            buyCreatorFeeBps: 100,
            sellCreatorFeeBps: 100,
            preset: SafetyConstants.CurvePreset.Micro,
            venue: SafetyConstants.VenueType.UniswapV4,
            creatorPayoutAddress: creatorPayout
        });

        uint256 nonce = factory.deployerNonce(creator);
        (bytes32 launchId, TokenFactory.SuiteAddresses memory pred) =
            factory.predictSuite(creator, nonce, params.name, params.symbol, params.venue);

        vm.prank(creator);
        factory.launchToken{value: 0.002 ether}(params);

        SafetyConstants.LaunchRecord memory rec = registry.getLaunch(launchId);
        assertEq(rec.token, pred.token);
        assertEq(rec.curve, pred.curve);
        assertEq(rec.lpAdapter, pred.lpAdapter);
        assertEq(rec.feeDisbursement, pred.feeDisbursement);
        assertEq(rec.treasury, pred.treasury);
        assertEq(rec.boostVault, pred.boostVault);
        assertEq(rec.governor, pred.governor);
        assertLt(SafeSuperToken(payable(rec.token)).totalSupply(), 1_000_000_000e18);

        s = LiveSuite({
            launchId: launchId,
            token: SafeSuperToken(payable(rec.token)),
            curve: BondingCurve(payable(rec.curve)),
            lpAdapter: ILiquidityAdapter(rec.lpAdapter),
            fdc: FeeDisbursementContract(payable(rec.feeDisbursement)),
            treasury: AutonomousTreasury(payable(rec.treasury)),
            boostVault: BoostVault(payable(rec.boostVault)),
            governor: CTOGovernor(rec.governor)
        });
    }

    function _depSepPoolKey(address token) private pure returns (PoolKey memory key) {
        key = PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: Currency.wrap(token),
            fee: SafetyConstants.V4_POOL_FEE,
            tickSpacing: SafetyConstants.V4_TICK_SPACING,
            hooks: IHooks(0x87Aa018D5D7abABcA7A98334E58A72c7c54b70cC)
        });
    }

    function _depSepV4Buy(V4SwapHelper v4Router, PoolKey memory key, address buyer, uint256 ethAmt) private {
        vm.deal(buyer, ethAmt + 1 ether);
        vm.prank(buyer);
        assertGt(v4Router.buyExactEth{value: ethAmt}(key, 1, buyer), 0);
    }

    function _depSepV4Sell(
        V4SwapHelper v4Router,
        PoolKey memory key,
        SafeSuperToken token,
        address seller,
        uint256 tokAmt
    ) private {
        vm.startPrank(seller);
        token.approve(address(v4Router), tokAmt);
        assertGt(v4Router.sellExactTokens(key, tokAmt, 1, seller), 0);
        vm.stopPrank();
    }

    function _depSepTripBreaker(
        V4SwapHelper v4Router,
        PoolKey memory key,
        SafeSuperToken token,
        AutonomousTreasury treasury
    ) private {
        uint256 cumulativeEth;
        for (uint256 i = 1; i <= 21 && cumulativeEth < 1.1 ether; i++) {
            address buyer = address(uint160(0x60000 + i));
            uint256 sellAmt = token.balanceOf(buyer) / 4;
            if (sellAmt == 0) continue;
            uint256 ethBefore = buyer.balance;
            bool sold = false;
            vm.startPrank(buyer);
            for (uint256 attempt = 0; attempt < 3 && !sold; attempt++) {
                token.approve(address(v4Router), sellAmt);
                try v4Router.sellExactTokens(key, sellAmt, 0, buyer) returns (uint256 ethOut) {
                    cumulativeEth += ethOut;
                    sold = true;
                } catch {
                    sellAmt /= 2;
                }
            }
            vm.stopPrank();
            assertTrue(sold);
            assertLe(buyer.balance, ethBefore + 0.15 ether);
            vm.roll(vm.getBlockNumber() + 1);
        }
        assertTrue(cumulativeEth >= 1.1 ether);
        assertTrue(treasury.pokeCircuitBreaker());
    }

    function _depSepVoteUntilQuorum(
        CTOGovernor governor,
        SafeSuperToken token,
        uint256 pid,
        uint256 circulating
    ) private {
        uint256 votes;
        for (uint256 i = 0x20; i <= 0x40 && votes * 10 < circulating; i++) {
            address voter = address(uint160(0x60000 + i));
            uint256 bal = token.balanceOf(voter);
            if (bal == 0) continue;
            vm.prank(voter);
            governor.castVote(pid, true);
            votes += bal;
            vm.roll(vm.getBlockNumber() + 1);
        }
        assertGe(votes * 10, circulating);
    }
}
