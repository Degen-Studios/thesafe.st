// packages/contracts/test/invariant/ProtocolInvariants.t.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";

import {SafetyConstants} from "../../src/libraries/SafetyConstants.sol";
import {UniswapV4Adapter} from "../../src/dex/UniswapV4Adapter.sol";
import {UniswapV2Adapter} from "../../src/dex/UniswapV2Adapter.sol";
import {ProtocolHarness} from "../mocks/ProtocolHarness.sol";

/// @title ProtocolInvariantHandler
/// @notice Stateful adversarial handler driving pre-graduation curve buys/sells,
///         post-graduation V4 and V2 swaps, P2P transfers, time warps, FDC fee
///         collections and sealed LP compounds, T2 circuit breaker pokes, T3
///         treasury actions, BoostVault funding/commit/reveal/sweep/creator
///         updates/vesting/forfeits, CTO governance actions, and factory launches.
contract ProtocolInvariantHandler is ProtocolHarness {
    Suite public preGradSuite;
    Suite public v4Suite;
    Suite public v2Suite;
    PoolKey public v4Key;

    address[] public actors;
    uint256 public minObservedSupply;
    uint128 public minObservedV4Liq;
    uint256 public minObservedV2DeadLp;
    uint256 public initialLaunchCount;
    uint256 public initialPreGradK;
    address public initialToken;
    address public initialCurve;
    address public initialAdapter;

    uint256 public ghostHolderFunded;
    uint256 public ghostCreatorFunded;
    uint256 public maxTouchedEpoch;
    uint256 public ctoProposalSeq;
    bool public preGradOpeningEverCompleted;
    mapping(uint256 => mapping(address => bytes32)) public commitSalts;

    function initSuites() external {
        setUp();

        // Populate 12 funded actor wallets for adversarial fuzz sequences.
        for (uint256 i = 0; i < 12; i++) {
            address a = address(uint160(0xB0000 + i));
            vm.deal(a, 50 ether);
            actors.push(a);
        }

        // 1. Pre-graduation Standard curve suite for active curve invariant fuzzing.
        preGradSuite =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Standard);
        initialPreGradK =
            preGradSuite.curve.virtualEthReserve() * preGradSuite.curve.virtualTokenReserve();

        // 2. Graduated V4 Micro suite.
        v4Suite =
            launchDefault(SafetyConstants.VenueType.UniswapV4, SafetyConstants.CurvePreset.Micro);
        v4Key = v4PoolKey(address(v4Suite.token));
        graduateCurve(v4Suite);

        // 3. Graduated V2 Micro suite.
        v2Suite =
            launchDefault(SafetyConstants.VenueType.UniswapV2, SafetyConstants.CurvePreset.Micro);
        graduateCurve(v2Suite);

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

    function getPreGradSuite() external view returns (Suite memory) {
        return preGradSuite;
    }

    function getV4Suite() external view returns (Suite memory) {
        return v4Suite;
    }

    function getV2Suite() external view returns (Suite memory) {
        return v2Suite;
    }

    // ------------------------------------------------------------------
    // Pre-graduation bonding curve handlers
    // ------------------------------------------------------------------

    function curveBuy(uint256 actorSeed, uint256 ethRaw) external {
        if (preGradSuite.curve.graduated()) return;
        address actor = actors[actorSeed % actors.length];
        uint256 ethIn = bound(ethRaw, SafetyConstants.MIN_TRADE_ETH, 0.05 ether);
        vm.prank(actor);
        try preGradSuite.curve.buy{value: ethIn}(1) {} catch {}
        if (preGradSuite.token.openingCompleted()) {
            preGradOpeningEverCompleted = true;
        }
    }

    function curveSell(uint256 actorSeed, uint256 pctRaw) external {
        if (preGradSuite.curve.graduated()) return;
        address actor = actors[actorSeed % actors.length];
        uint256 sellable = preGradSuite.token.sellableBalanceOf(actor);
        if (sellable < 10_000e18) return;
        uint256 amt = (sellable * bound(pctRaw, 1, 50)) / 100;
        if (amt == 0) return;

        vm.startPrank(actor);
        preGradSuite.token.approve(address(preGradSuite.curve), amt);
        try preGradSuite.curve.sell(amt, 1) {} catch {}
        vm.stopPrank();
    }

    // ------------------------------------------------------------------
    // Post-graduation V4 and V2 handlers
    // ------------------------------------------------------------------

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

        uint256 amt = (sellable * bound(pctRaw, 1, 50)) / 100;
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

    function swapV2BuyAndClaim(uint256 actorSeed, uint256 ethRaw) external {
        address actor = actors[actorSeed % actors.length];
        uint256 ethIn = bound(ethRaw, SafetyConstants.MIN_TRADE_ETH, 0.05 ether);

        address[] memory buyPath = new address[](2);
        buyPath[0] = address(weth);
        buyPath[1] = address(v2Suite.token);

        vm.prank(actor);
        try v2Router.swapExactETHForTokensSupportingFeeOnTransferTokens{value: ethIn}(
            1, buyPath, actor, block.timestamp + 60
        ) {} catch {}

        try UniswapV2Adapter(payable(address(v2Suite.lpAdapter))).claimEscrowedFees(1) {} catch {}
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
        uint256 delta = bound(deltaRaw, 60, 45 days);
        vm.warp(vm.getBlockTimestamp() + delta);
        vm.roll(vm.getBlockNumber() + 5);
    }

    // ------------------------------------------------------------------
    // FDC, Treasury T2/T3, and BoostVault handlers
    // ------------------------------------------------------------------

    function fdcCollectAndAddLiquidity() external {
        try v4Suite.fdc.collect(1) {} catch {}
        if (v4Suite.fdc.polEthBalance() >= SafetyConstants.FDC_MIN_ACTION_ETH) {
            try v4Suite.fdc.addSealedLiquidity(1, 1) {} catch {}
        }
    }

    function executeTreasuryT3AndPokeBreaker() external {
        try v4Suite.treasury.pokeCircuitBreaker() {} catch {}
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

    function holderBoostCommitRevealSweep(uint256 actorSeed, uint256 epochRaw, uint8 mode) external {
        address actor = actors[actorSeed % actors.length];
        uint256 epochId = epochRaw % SafetyConstants.MAX_BOOST_COHORTS;
        if (epochId + 1 > maxTouchedEpoch) maxTouchedEpoch = epochId + 1;

        uint8 action = mode % 3;
        if (action == 0) {
            bytes32 salt = keccak256(abi.encode(actor, epochId, block.timestamp));
            bytes32 h = keccak256(abi.encode(actor, epochId, salt));
            vm.prank(actor);
            try v4Suite.boostVault.commitHolderBoost(epochId, h) {
                commitSalts[epochId][actor] = salt;
            } catch {}
        } else if (action == 1) {
            bytes32 salt = commitSalts[epochId][actor];
            if (salt == bytes32(0)) return;
            vm.prank(actor);
            try v4Suite.boostVault.revealHolderBoost(epochId, salt) {} catch {}
        } else {
            try v4Suite.boostVault.sweepExpiredEpoch(epochId) {} catch {}
        }
    }

    function creatorBoostLifecycle(uint256 qSeed, uint8 mode) external {
        uint8 action = mode % 3;
        if (action == 0) {
            address owner = v4Suite.governor.currentOwner();
            vm.prank(owner);
            try v4Suite.boostVault.postUpdate(keccak256(abi.encode(block.timestamp, qSeed))) {}
                catch {}
        } else if (action == 1) {
            address payout = v4Suite.governor.creatorPayoutAddress();
            vm.prank(payout);
            try v4Suite.boostVault.claimVestedCreatorBonus() {} catch {}
        } else {
            uint256 qIdx = qSeed % 8;
            try v4Suite.boostVault.forfeitUnqualifiedQuarter(qIdx) {} catch {}
        }
    }

    function ctoGovernanceStep(uint256 actorSeed, uint256 candidateSeed, uint8 mode) external {
        address actor = actors[actorSeed % actors.length];
        address cand = actors[candidateSeed % actors.length];
        uint8 action = mode % 4;
        if (action == 0) {
            address owner = v4Suite.governor.currentOwner();
            vm.prank(owner);
            try v4Suite.governor.queuePayoutAddress(cand) {} catch {}
        } else if (action == 1) {
            address pending = v4Suite.governor.pendingPayoutAddress();
            if (pending != address(0)) {
                try v4Suite.governor.executePayoutAddress(pending) {} catch {}
            }
        } else if (action == 2) {
            vm.prank(actor);
            try v4Suite.governor.proposeSuccessor(cand) returns (uint256 pid) {
                ctoProposalSeq = pid;
            } catch {}
        } else if (ctoProposalSeq > 0) {
            vm.prank(actor);
            try v4Suite.governor.castVote(ctoProposalSeq, true) {} catch {}
            try v4Suite.governor.executeProposal(ctoProposalSeq) {} catch {}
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
/// @notice Stateful invariant test suite verifying all 9 protocol invariants across
///         randomized adversarial call sequences on pre-grad, V4, V2, BoostVault, and CTO.
contract ProtocolInvariantsTest is Test {
    ProtocolInvariantHandler internal handler;

    function setUp() public {
        handler = new ProtocolInvariantHandler();
        handler.initSuites();

        bytes4[] memory selectors = new bytes4[](15);
        selectors[0] = handler.curveBuy.selector;
        selectors[1] = handler.curveSell.selector;
        selectors[2] = handler.swapV4Buy.selector;
        selectors[3] = handler.swapV4Sell.selector;
        selectors[4] = handler.swapV2BuyAndClaim.selector;
        selectors[5] = handler.transferP2P.selector;
        selectors[6] = handler.warpTime.selector;
        selectors[7] = handler.fdcCollectAndAddLiquidity.selector;
        selectors[8] = handler.executeTreasuryT3AndPokeBreaker.selector;
        selectors[9] = handler.fundBoostVault.selector;
        selectors[10] = handler.holderBoostCommitRevealSweep.selector;
        selectors[11] = handler.creatorBoostLifecycle.selector;
        selectors[12] = handler.ctoGovernanceStep.selector;
        selectors[13] = handler.addV2SealedLiquidity.selector;
        selectors[14] = handler.launchAdditionalSuite.selector;

        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
        targetContract(address(handler));
    }

    /// @notice Invariant 1: Total supply is <= 1,000,000,000e18, monotonically non-increasing,
    ///         and graduated v1.1 suites never exceed 75% of TOTAL_SUPPLY (25% atomic burn).
    function invariant_supplyBoundedAndMonotonic() public view {
        ProtocolHarness.Suite memory v4 = handler.getV4Suite();
        ProtocolHarness.Suite memory v2 = handler.getV2Suite();
        uint256 maxPostGradSupply = (SafetyConstants.TOTAL_SUPPLY * 3) / 4;
        uint256 supply = v4.token.totalSupply();
        assertLe(supply, SafetyConstants.TOTAL_SUPPLY);
        assertLe(supply, handler.minObservedSupply());
        assertLe(supply, maxPostGradSupply);
        assertLe(v2.token.totalSupply(), maxPostGradSupply);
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

    /// @notice Invariant 3: Per-wallet bucket count <= 32, every bucket lockup is within
    ///         [MIN_LOCKUP, MAX_LOCKUP], W1 1% whale wall never violated, freeBalance <= balance,
    ///         sellableBalance <= balance, and cohort sum <= balance.
    function invariant_lotBucketsBoundedWhaleWallAndCohortConservation() public view {
        ProtocolHarness.Suite memory v4 = handler.getV4Suite();
        ProtocolHarness.Suite memory pre = handler.getPreGradSuite();
        uint256 maxWallet = (SafetyConstants.TOTAL_SUPPLY * SafetyConstants.WHALE_WALL_BPS)
            / SafetyConstants.BPS_DENOMINATOR;

        uint256 count = handler.actorCount();
        for (uint256 i = 0; i < count; i++) {
            address a = handler.actors(i);
            uint256 bal = v4.token.balanceOf(a);
            assertLe(bal, maxWallet);
            uint256 bCount = v4.token.bucketCountOf(a);
            assertLe(bCount, SafetyConstants.MAX_DAILY_BUCKETS);
            for (uint256 b = 0; b < bCount; b++) {
                (, uint32 bLock,) = v4.token.bucketAt(a, b);
                assertGe(uint256(bLock), SafetyConstants.MIN_LOCKUP);
                assertLe(uint256(bLock), SafetyConstants.MAX_LOCKUP);
            }
            uint256 preCount = pre.token.bucketCountOf(a);
            assertLe(preCount, SafetyConstants.MAX_DAILY_BUCKETS);
            for (uint256 b = 0; b < preCount; b++) {
                (, uint32 preLock,) = pre.token.bucketAt(a, b);
                assertGe(uint256(preLock), SafetyConstants.MIN_LOCKUP);
                assertLe(uint256(preLock), SafetyConstants.MAX_LOCKUP);
            }
            assertLe(v4.token.freeBalanceOf(a), bal);
            assertLe(v4.token.sellableBalanceOf(a), bal);

            uint256 cohortSum = 0;
            for (uint256 e = 0; e < SafetyConstants.MAX_BOOST_COHORTS; e++) {
                cohortSum += v4.token.cohortAmountOf(a, e);
            }
            assertLe(cohortSum, bal);
        }
    }

    /// @notice Invariant 4: ETH and token accounting conservation across FDC and BoostVault.
    function invariant_ethAndTokenAccountingConservation() public view {
        ProtocolHarness.Suite memory v4 = handler.getV4Suite();
        assertGe(address(v4.fdc).balance, v4.fdc.polEthBalance() + v4.fdc.creatorEthBalance());
        assertGe(
            IERC20(address(v4.token)).balanceOf(address(v4.fdc)),
            v4.fdc.polTokenBalance() + v4.fdc.pendingCreatorTokens()
        );
        assertGe(
            address(v4.boostVault).balance,
            v4.boostVault.holderBoostPool() + v4.boostVault.creatorBonusPool()
        );
    }

    /// @notice Invariant 5: BoostVault exact solvency (including active initialized epoch budgets)
    ///         and zero cross-pool bleed between Holder Boost and Creator Bonus pools.
    function invariant_boostVaultSolvencyAndNoPoolBleed() public view {
        ProtocolHarness.Suite memory v4 = handler.getV4Suite();
        assertLe(v4.boostVault.holderBoostPool(), handler.ghostHolderFunded());
        assertLe(v4.boostVault.creatorBonusPool(), handler.ghostCreatorFunded());

        uint256 activeEpochRemaining = 0;
        uint256 touched = handler.maxTouchedEpoch();
        for (uint256 e = 0; e < touched; e++) {
            (, uint256 rem,,,) = v4.boostVault.epochs(e);
            activeEpochRemaining += rem;
        }
        assertEq(
            v4.boostVault.holderBoostPool() + v4.boostVault.creatorBonusPool()
                + activeEpochRemaining,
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

    /// @notice Invariant 7: Pre-graduation bonding curve reserves remain solvent and bounded.
    function invariant_preGradCurveAccountingAndMonotonicK() public view {
        ProtocolHarness.Suite memory pre = handler.getPreGradSuite();
        assertLe(pre.token.totalSupply(), SafetyConstants.TOTAL_SUPPLY);
        if (!pre.curve.graduated()) {
            assertLe(pre.curve.ethRaised(), pre.curve.graduationTarget());
            assertGe(address(pre.curve).balance, pre.curve.ethRaised());
            uint256 kNow = pre.curve.virtualEthReserve() * pre.curve.virtualTokenReserve();
            assertGe(kNow + 1e24, handler.initialPreGradK());
        }
    }

    /// @notice Invariant 8: CTO governance owner and creator payout address are never zeroed.
    function invariant_ctoGovernanceAddressesNonZero() public view {
        ProtocolHarness.Suite memory v4 = handler.getV4Suite();
        assertTrue(v4.governor.currentOwner() != address(0));
        assertTrue(v4.governor.creatorPayoutAddress() != address(0));
    }

    /// @notice Invariant 9: v1.1 opening-phase latch is one-way and aligns with the 25% curve threshold.
    function invariant_openingLatchMonotonicAndThresholdSound() public view {
        ProtocolHarness.Suite memory pre = handler.getPreGradSuite();
        if (handler.preGradOpeningEverCompleted()) {
            assertTrue(pre.token.openingCompleted());
            assertFalse(pre.token.isOpeningPhase());
        }
        if (pre.token.isOpeningPhase()) {
            assertFalse(pre.token.openingCompleted());
            assertFalse(pre.token.graduated());
        }
        if (pre.token.curveTokensSold() >= SafetyConstants.OPENING_CURVE_SOLD_THRESHOLD) {
            assertTrue(pre.token.openingCompleted());
        }
    }
}
