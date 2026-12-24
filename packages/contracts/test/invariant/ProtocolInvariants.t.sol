// packages/contracts/test/invariant/ProtocolInvariants.t.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";

import {SafetyConstants} from "../../src/libraries/SafetyConstants.sol";
import {UniswapV4Adapter} from "../../src/dex/UniswapV4Adapter.sol";
import {ProtocolHarness} from "../mocks/ProtocolHarness.sol";

/// @title ProtocolInvariantHandler
/// @notice Stateful adversarial handler driving buys, sells, P2P transfers,
///         time warps, post-graduation V4 swaps, FDC fee collections & sealed LP
///         compounds, T3 treasury actions, BoostVault funding & claims, and new
///         factory launches against real deployed contracts.
contract ProtocolInvariantHandler is ProtocolHarness {
    Suite public v4Suite;
    Suite public v2Suite;
    PoolKey public v4Key;

    address[] public actors;
    uint256 public minObservedSupply;
    uint128 public minObservedV4Liq;
    uint256 public minObservedV2DeadLp;
    uint256 public initialLaunchCount;
    address public initialToken;
    address public initialCurve;
    address public initialAdapter;

    uint256 public ghostHolderFunded;
    uint256 public ghostCreatorFunded;

    function initSuites() external {
        setUp();

        // Populate 12 funded actor wallets for adversarial fuzz sequences.
        for (uint256 i = 0; i < 12; i++) {
            address a = address(uint160(0xB0000 + i));
            vm.deal(a, 50 ether);
            actors.push(a);
        }

        // Launch a V4 Micro suite (graduated partway or during fuzzing) and a graduated V2 suite.
        v4Suite =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Micro);
        v4Key = v4PoolKey(address(v4Suite.token));

        v2Suite =
            launchDefault(SafetyConstants.VenueType.UniswapV2, SafetyConstants.CurvePreset.Micro);
        graduateCurve(v2Suite);

        // Also graduate v4Suite after a clean initial curve trade so both pre/post-grad paths are live.
        graduateCurve(v4Suite);

        minObservedSupply = v4Suite.token.totalSupply();
        (,,,, minObservedV4Liq,) = v4Suite.lpAdapter.position();
        minObservedV2DeadLp =
            IERC20(v2Suite.token.v2Pair()).balanceOf(SafetyConstants.DEAD_ADDRESS);

        initialLaunchCount = registry.launchCount();
        initialToken = address(v4Suite.token);
        initialCurve = address(v4Suite.curve);
        initialAdapter = address(v4Suite.lpAdapter);

        ghostHolderFunded = v4Suite.boostVault.holderBoostPool();
        ghostCreatorFunded = v4Suite.boostVault.creatorBonusPool();
    }

    function actorCount() external view returns (uint256) {
        return actors.length;
    }

    function getV4Suite() external view returns (Suite memory) {
        return v4Suite;
    }

    function getV2Suite() external view returns (Suite memory) {
        return v2Suite;
    }

    function swapV4Buy(uint256 actorSeed, uint256 ethRaw) external {
        address actor = actors[actorSeed % actors.length];
        uint256 ethIn = bound(ethRaw, SafetyConstants.MIN_TRADE_ETH, 0.08 ether);

        uint256 holderBefore = v4Suite.boostVault.holderBoostPool();
        uint256 creatorBefore = v4Suite.boostVault.creatorBonusPool();

        vm.prank(actor);
        try v4Router.buyExactEth{value: ethIn}(v4Key, 1, actor) {
            _syncGhostFunds(holderBefore, creatorBefore);
        } catch {}
    }

    function swapV4Sell(uint256 actorSeed, uint256 pctRaw) external {
        address actor = actors[actorSeed % actors.length];
        uint256 sellable = v4Suite.token.sellableBalanceOf(actor);
        if (sellable < 10_000e18) return;

        uint256 pct = bound(pctRaw, 1, 50);
        uint256 amt = (sellable * pct) / 100;
        if (amt == 0) return;

        uint256 holderBefore = v4Suite.boostVault.holderBoostPool();
        uint256 creatorBefore = v4Suite.boostVault.creatorBonusPool();

        vm.startPrank(actor);
        v4Suite.token.approve(address(v4Router), amt);
        try v4Router.sellExactTokens(v4Key, amt, 1, actor) {
            _syncGhostFunds(holderBefore, creatorBefore);
        } catch {}
        vm.stopPrank();
    }

    function transferP2P(uint256 fromSeed, uint256 toSeed, uint256 pctRaw) external {
        address from = actors[fromSeed % actors.length];
        address to = actors[toSeed % actors.length];
        if (from == to) return;

        uint256 sellable = v4Suite.token.sellableBalanceOf(from);
        if (sellable == 0) return;

        uint256 amt = (sellable * bound(pctRaw, 1, 50)) / 100;
        if (amt == 0) return;

        vm.prank(from);
        try v4Suite.token.transfer(to, amt) {} catch {}
    }

    function warpTime(uint256 deltaRaw) external {
        uint256 delta = bound(deltaRaw, 60, 15 days);
        vm.warp(vm.getBlockTimestamp() + delta);
        vm.roll(vm.getBlockNumber() + 5);
    }

    function fdcCollectAndAddLiquidity() external {
        try v4Suite.fdc.collect(1) {} catch {}
        if (v4Suite.fdc.polEthBalance() >= SafetyConstants.FDC_MIN_ACTION_ETH) {
            try v4Suite.fdc.addSealedLiquidity(1, 1) {} catch {}
        }
    }

    function executeTreasuryT3() external {
        if (address(v4Suite.treasury).balance >= SafetyConstants.T1_MIN_ACTION_ETH) {
            try v4Suite.treasury.executeTreasuryAction(1) {} catch {}
        }
    }

    function fundBoostVault(uint256 ethRaw, bool isHolder) external {
        uint256 amt = bound(ethRaw, 0.001 ether, 0.2 ether);
        vm.deal(address(this), address(this).balance + amt);
        if (isHolder) {
            v4Suite.boostVault.fundHolderBoost{value: amt}();
            ghostHolderFunded += amt;
        } else {
            v4Suite.boostVault.fundCreatorBonus{value: amt}();
            ghostCreatorFunded += amt;
        }
    }

    function addV2SealedLiquidity() external {
        vm.deal(address(this), address(this).balance + 0.06 ether);
        v2Suite.fdc.depositPolEth{value: 0.06 ether}();
        try v2Suite.fdc.addSealedLiquidity(1, 1) {} catch {}
    }

    function launchAdditionalSuite(uint256 actorSeed) external {
        address actor = actors[actorSeed % actors.length];
        SafetyConstants.LaunchParams memory p =
            defaultLaunchParams(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Micro);
        vm.prank(actor);
        try factory.launchToken(p) {} catch {}
    }

    function _syncGhostFunds(uint256 holderBefore, uint256 creatorBefore) private {
        uint256 holderAfter = v4Suite.boostVault.holderBoostPool();
        uint256 creatorAfter = v4Suite.boostVault.creatorBonusPool();
        if (holderAfter > holderBefore) ghostHolderFunded += holderAfter - holderBefore;
        if (creatorAfter > creatorBefore) ghostCreatorFunded += creatorAfter - creatorBefore;
    }
}

/// @title ProtocolInvariantsTest
/// @notice Stateful invariant test suite verifying all 6 frozen protocol invariants
///         across randomized adversarial call sequences.
contract ProtocolInvariantsTest is Test {
    ProtocolInvariantHandler internal handler;

    function setUp() public {
        handler = new ProtocolInvariantHandler();
        handler.initSuites();

        bytes4[] memory selectors = new bytes4[](9);
        selectors[0] = handler.swapV4Buy.selector;
        selectors[1] = handler.swapV4Sell.selector;
        selectors[2] = handler.transferP2P.selector;
        selectors[3] = handler.warpTime.selector;
        selectors[4] = handler.fdcCollectAndAddLiquidity.selector;
        selectors[5] = handler.executeTreasuryT3.selector;
        selectors[6] = handler.fundBoostVault.selector;
        selectors[7] = handler.addV2SealedLiquidity.selector;
        selectors[8] = handler.launchAdditionalSuite.selector;

        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
        targetContract(address(handler));
    }

    /// @notice Invariant 1: Total supply is <= 1,000,000,000e18 and monotonically non-increasing.
    function invariant_supplyBoundedAndMonotonic() public view {
        ProtocolHarness.Suite memory v4 = handler.getV4Suite();
        uint256 supply = v4.token.totalSupply();
        assertLe(supply, SafetyConstants.TOTAL_SUPPLY);
        assertLe(supply, handler.minObservedSupply());
    }

    /// @notice Invariant 2: Sealed V4 LP liquidity & burned V2 LP are monotonically non-decreasing,
    ///         and the sealed V4 NFT remains permanently owned by UniswapV4Adapter.
    function invariant_sealedLpMonotonicAndCustodyImmutable() public view {
        ProtocolHarness.Suite memory v4 = handler.getV4Suite();
        (,,,, uint128 liq,) = v4.lpAdapter.position();
        assertGe(liq, handler.minObservedV4Liq());

        uint256 posId = UniswapV4Adapter(payable(address(v4.lpAdapter))).sealedPositionId();
        assertEq(IERC721(address(handler.positionManager())).ownerOf(posId), address(v4.lpAdapter));

        ProtocolHarness.Suite memory v2 = handler.getV2Suite();
        uint256 deadLp = IERC20(v2.token.v2Pair()).balanceOf(SafetyConstants.DEAD_ADDRESS);
        assertGe(deadLp, handler.minObservedV2DeadLp());
        assertEq(IERC20(v2.token.v2Pair()).balanceOf(address(v2.lpAdapter)), 0);
    }

    /// @notice Invariant 3: Per-wallet bucket count <= 32, W1 1% whale wall never violated,
    ///         freeBalance <= balance, sellableBalance <= balance, and cohort sum <= balance.
    function invariant_lotBucketsBoundedWhaleWallAndCohortConservation() public view {
        ProtocolHarness.Suite memory v4 = handler.getV4Suite();
        uint256 maxWallet = (SafetyConstants.TOTAL_SUPPLY * SafetyConstants.WHALE_WALL_BPS)
            / SafetyConstants.BPS_DENOMINATOR;

        uint256 count = handler.actorCount();
        for (uint256 i = 0; i < count; i++) {
            address a = handler.actors(i);
            uint256 bal = v4.token.balanceOf(a);
            assertLe(bal, maxWallet);
            assertLe(v4.token.bucketCountOf(a), SafetyConstants.MAX_DAILY_BUCKETS);
            assertLe(v4.token.freeBalanceOf(a), bal);
            assertLe(v4.token.sellableBalanceOf(a), bal);

            uint256 cohortSum = 0;
            for (uint256 e = 0; e < SafetyConstants.MAX_BOOST_COHORTS; e++) {
                cohortSum += v4.token.cohortAmountOf(a, e);
            }
            assertLe(cohortSum, bal);
        }
    }

    /// @notice Invariant 4: ETH accounting conservation across FDC and BoostVault.
    function invariant_ethAccountingConservation() public view {
        ProtocolHarness.Suite memory v4 = handler.getV4Suite();
        assertGe(address(v4.fdc).balance, v4.fdc.polEthBalance() + v4.fdc.creatorEthBalance());
        assertGe(
            address(v4.boostVault).balance,
            v4.boostVault.holderBoostPool() + v4.boostVault.creatorBonusPool()
        );
    }

    /// @notice Invariant 5: BoostVault solvency and zero cross-pool bleed between Holder Boost
    ///         and Creator Bonus pools.
    function invariant_boostVaultSolvencyAndNoPoolBleed() public view {
        ProtocolHarness.Suite memory v4 = handler.getV4Suite();
        assertLe(v4.boostVault.holderBoostPool(), handler.ghostHolderFunded());
        assertLe(v4.boostVault.creatorBonusPool(), handler.ghostCreatorFunded());
        assertEq(
            v4.boostVault.holderBoostPool() + v4.boostVault.creatorBonusPool(),
            address(v4.boostVault).balance
        );
    }

    /// @notice Invariant 6: SiblingRegistry is strictly append-only and existing records are immutable.
    function invariant_siblingRegistryMonotonicAndImmutable() public view {
        ProtocolHarness.Suite memory v4 = handler.getV4Suite();
        assertGe(handler.registry().launchCount(), handler.initialLaunchCount());
        SafetyConstants.LaunchRecord memory rec = handler.registry().getLaunch(v4.launchId);
        assertEq(rec.token, handler.initialToken());
        assertEq(rec.curve, handler.initialCurve());
        assertEq(rec.lpAdapter, handler.initialAdapter());
    }
}
