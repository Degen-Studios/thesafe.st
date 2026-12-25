// packages/contracts/src/dex/UniswapV2Adapter.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";

import {SafetyConstants} from "../libraries/SafetyConstants.sol";
import {ILiquidityAdapter} from "../interfaces/ILiquidityAdapter.sol";
import {ISafeSuperToken} from "../interfaces/ISafeSuperToken.sol";
import {ITokenFactory} from "../interfaces/ITokenFactory.sol";
import {IFeeDisbursement} from "../interfaces/IFeeDisbursement.sol";
import {IBoostVault} from "../interfaces/IBoostVault.sol";
import {ICTOGovernor} from "../interfaces/ICTOGovernor.sol";
import {
    IUniswapV2FactoryMinimal,
    IUniswapV2PairMinimal,
    IUniswapV2Router02Minimal
} from "../interfaces/IUniswapV2Minimal.sol";

/// @title UniswapV2Adapter
/// @notice Immutable Uniswap V2 fallback LP adapter for TheSafe.st v1
///         (Whitepaper sections 4.5, 4.7). All initial and subsequent LP tokens
///         are minted directly to 0x000000000000000000000000000000000000dEaD in
///         the same transaction. Holds zero withdraw, removeLiquidity, sweep,
///         rescue, ownership, upgrade, or pause functions. Also settles V2
///         transfer-fee tokens escrowed by SafeSuperToken via permissionless
///         slippage-protected swaps (claimEscrowedFees).
contract UniswapV2Adapter is ILiquidityAdapter, ReentrancyGuardTransient {
    // ------------------------------------------------------------------
    // Errors
    // ------------------------------------------------------------------

    /// @notice Thrown when a caller other than the curve calls deposit.
    error OnlyCurve();
    /// @notice Thrown when a caller other than FDC calls claimFees or addLiquidity.
    error OnlyFDC();
    /// @notice Thrown when deposit is called more than once.
    error AlreadySealed();
    /// @notice Thrown when an operation requires a sealed pair first.
    error NotSealed();
    /// @notice Thrown when pair lookup or burned LP verification fails.
    error InvalidPair();
    /// @notice Thrown when an amount or slippage bound is zero or mismatched.
    error InvalidAmount();
    /// @notice Thrown when swap or LP mint falls below the minimum threshold.
    error SlippageExceeded();
    /// @notice Thrown when an ETH transfer fails.
    error EthTransferFailed();
    /// @notice Thrown when claiming pending pull payout with zero balance.
    error NothingToClaim();
    /// @notice Thrown when ETH arrives from an address other than the V2 router.
    error UnexpectedEthSender();

    // ------------------------------------------------------------------
    // Events
    // ------------------------------------------------------------------

    /// @notice Emitted once when the burned V2 pair is sealed.
    event PairSealed(address indexed pair, uint256 burnedLp);
    /// @notice Emitted when escrowed V2 transfer-fee tokens are swapped and routed.
    event EscrowedFeesClaimed(uint256 tokensSwapped, uint256 ethDistributed);
    /// @notice Emitted when a push ETH payout reverts and is credited for pull withdrawal.
    event PayoutCredited(address indexed recipient, uint256 amount);
    /// @notice Emitted when a credited pull payout is withdrawn.
    event PayoutClaimed(address indexed recipient, uint256 amount);

    // ------------------------------------------------------------------
    // Immutable suite and V2 wiring
    // ------------------------------------------------------------------

    address public immutable factory;
    address public immutable token;
    address public immutable curve;
    address public immutable feeDisbursement;
    address public immutable treasury;
    address public immutable boostVault;
    address public immutable governor;
    address public immutable platformTreasury;
    address public immutable v2Factory;
    address public immutable v2Router;
    address public immutable weth;
    uint256 public immutable deployChainId;

    // ------------------------------------------------------------------
    // Sealed state and pull fallback
    // ------------------------------------------------------------------

    bool public isSealed;
    address public pair;
    mapping(address => uint256) public pendingPayouts;

    // ------------------------------------------------------------------
    // Constructor (zero arguments for cross-chain CREATE2 parity)
    // ------------------------------------------------------------------

    constructor() {
        SafetyConstants.DeployParams memory p = ITokenFactory(msg.sender).getDeployParams();
        factory = p.factory;
        token = p.token;
        curve = p.curve;
        feeDisbursement = p.feeDisbursement;
        treasury = p.treasury;
        boostVault = p.boostVault;
        governor = p.governor;
        platformTreasury = p.platformTreasury;
        v2Factory = p.v2Factory;
        v2Router = p.v2Router;
        weth = p.weth;
        deployChainId = p.chainId;
    }

    /// @notice Accepts ETH returned by the V2 router during addLiquidityETH or fee swaps.
    receive() external payable {
        if (msg.sender != v2Router) revert UnexpectedEthSender();
    }

    // ------------------------------------------------------------------
    // ILiquidityAdapter
    // ------------------------------------------------------------------

    /// @inheritdoc ILiquidityAdapter
    function deposit(uint256) external {
        if (msg.sender != curve) revert OnlyCurve();
        if (isSealed) revert AlreadySealed();

        address pairAddr = IUniswapV2FactoryMinimal(v2Factory).getPair(token, weth);
        if (pairAddr == address(0)) revert InvalidPair();

        uint256 burnedLp =
            IUniswapV2PairMinimal(pairAddr).balanceOf(SafetyConstants.DEAD_ADDRESS);
        if (burnedLp == 0) revert InvalidPair();

        isSealed = true;
        pair = pairAddr;
        emit PairSealed(pairAddr, burnedLp);
    }

    /// @inheritdoc ILiquidityAdapter
    function position()
        external
        view
        returns (
            address token0,
            address token1,
            int24 tickLower,
            int24 tickUpper,
            uint128 liquidity,
            uint256 chainId
        )
    {
        uint256 burned = isSealed
            ? IUniswapV2PairMinimal(pair).balanceOf(SafetyConstants.DEAD_ADDRESS)
            : 0;
        uint128 liq = burned > type(uint128).max
            ? type(uint128).max
            // casting to 'uint128' is safe because burned is bounded by type(uint128).max above.
            // forge-lint: disable-next-line(unsafe-typecast)
            : uint128(burned);
        return (
            weth,
            token,
            SafetyConstants.V4_TICK_LOWER,
            SafetyConstants.V4_TICK_UPPER,
            liq,
            deployChainId
        );
    }

    /// @inheritdoc ILiquidityAdapter
    /// @dev V2 LP fees auto-compound inside the permanently burned LP at 0x...dEaD.
    function claimFees() external view returns (uint256 amount0, uint256 amount1) {
        if (msg.sender != feeDisbursement) revert OnlyFDC();
        if (!isSealed) revert NotSealed();
        return (0, 0);
    }

    /// @inheritdoc ILiquidityAdapter
    function addLiquidity(uint256 ethAmount, uint256 tokenAmount, uint128 minLiquidity)
        external
        payable
        nonReentrant
        returns (uint128 liquidityAdded)
    {
        if (msg.sender != feeDisbursement) revert OnlyFDC();
        if (!isSealed) revert NotSealed();
        if (msg.value != ethAmount || ethAmount == 0 || tokenAmount == 0 || minLiquidity == 0) {
            revert InvalidAmount();
        }

        uint256 burnedBefore =
            IUniswapV2PairMinimal(pair).balanceOf(SafetyConstants.DEAD_ADDRESS);
        uint256 escrowedBefore = IERC20(token).balanceOf(address(this));

        bool pulled = IERC20(token).transferFrom(feeDisbursement, address(this), tokenAmount);
        if (!pulled) revert InvalidAmount();

        bool approved = IERC20(token).approve(v2Router, tokenAmount);
        if (!approved) revert InvalidAmount();

        (uint256 tokUsed, uint256 ethUsed, uint256 liqMinted) = IUniswapV2Router02Minimal(v2Router)
            .addLiquidityETH{value: ethAmount}(
            token,
            tokenAmount,
            1,
            1,
            SafetyConstants.DEAD_ADDRESS,
            block.timestamp
        );

        bool cleared = IERC20(token).approve(v2Router, 0);
        if (!cleared) revert InvalidAmount();

        uint256 burnedAfter =
            IUniswapV2PairMinimal(pair).balanceOf(SafetyConstants.DEAD_ADDRESS);
        if (liqMinted < uint256(minLiquidity) || burnedAfter < burnedBefore + liqMinted) {
            revert SlippageExceeded();
        }

        // Return any unused ETH and non-escrow token dust to FDC.
        if (ethAmount > ethUsed) {
            (bool okEth,) = feeDisbursement.call{value: ethAmount - ethUsed}("");
            if (!okEth) revert EthTransferFailed();
        }
        uint256 leftoverTokens = tokenAmount > tokUsed ? tokenAmount - tokUsed : 0;
        uint256 currentBal = IERC20(token).balanceOf(address(this));
        if (leftoverTokens > 0 && currentBal > escrowedBefore) {
            uint256 refundable = currentBal - escrowedBefore;
            if (leftoverTokens > refundable) leftoverTokens = refundable;
            bool returned = IERC20(token).transfer(feeDisbursement, leftoverTokens);
            if (!returned) revert InvalidAmount();
        }

        // casting to 'uint128' is safe because V2 LP minted for bounded supply fits uint128.
        // forge-lint: disable-next-line(unsafe-typecast)
        liquidityAdded = liqMinted > type(uint128).max ? type(uint128).max : uint128(liqMinted);
    }

    // ------------------------------------------------------------------
    // Permissionless V2 transfer-fee escrow settlement
    // ------------------------------------------------------------------

    /// @notice Permissionlessly swaps transfer-fee tokens escrowed from V2 trades
    ///         to ETH and distributes them across platform, T1, creator boost,
    ///         POL, holder boost, and creator payout.
    /// @param minEthOut Minimum ETH output from the swap (must be > 0).
    function claimEscrowedFees(uint256 minEthOut) external nonReentrant {
        if (!isSealed) revert NotSealed();
        if (minEthOut == 0) revert InvalidAmount();

        uint256 balance = IERC20(token).balanceOf(address(this));
        if (balance == 0) revert InvalidAmount();

        (uint256 escTotal, uint256 escCreator) = ISafeSuperToken(token).consumeV2Escrow();

        bool approved = IERC20(token).approve(v2Router, balance);
        if (!approved) revert InvalidAmount();

        address[] memory path = new address[](2);
        path[0] = token;
        path[1] = weth;

        uint256 ethBefore = address(this).balance;
        IUniswapV2Router02Minimal(v2Router).swapExactTokensForETHSupportingFeeOnTransferTokens(
            balance, minEthOut, path, address(this), block.timestamp
        );
        uint256 ethReceived = address(this).balance - ethBefore;
        if (ethReceived < minEthOut) revert SlippageExceeded();

        _distributeEscrowEth(ethReceived, escTotal, escCreator);
        emit EscrowedFeesClaimed(balance, ethReceived);
    }

    /// @notice Withdraws pull-credited ETH if a push payout previously reverted.
    function claimPendingPayout() external nonReentrant {
        uint256 amount = pendingPayouts[msg.sender];
        if (amount == 0) revert NothingToClaim();
        pendingPayouts[msg.sender] = 0;
        emit PayoutClaimed(msg.sender, amount);
        (bool ok,) = msg.sender.call{value: amount}("");
        if (!ok) revert EthTransferFailed();
    }

    // ------------------------------------------------------------------
    // Internal distribution helpers
    // ------------------------------------------------------------------

    function _distributeEscrowEth(uint256 ethReceived, uint256 escTotal, uint256 escCreator)
        private
    {
        uint256 creatorEth = escTotal > 0 ? Math.mulDiv(ethReceived, escCreator, escTotal) : 0;
        if (creatorEth > ethReceived) creatorEth = ethReceived;
        uint256 nonCreatorEth = ethReceived - creatorEth;

        // Non-creator ETH fees: Platform 20 + POL 30 + Holder Boost 10 = 60 bps.
        uint256 nonCreatorBps = SafetyConstants.PLATFORM_FEE_BPS
            + SafetyConstants.LIQUIDITY_FEE_BPS
            + SafetyConstants.HOLDER_BOOST_FEE_BPS;
        uint256 polEth = (nonCreatorEth * SafetyConstants.LIQUIDITY_FEE_BPS) / nonCreatorBps;
        uint256 holderBoostEth =
            (nonCreatorEth * SafetyConstants.HOLDER_BOOST_FEE_BPS) / nonCreatorBps;
        uint256 platSlice = nonCreatorEth - polEth - holderBoostEth;

        uint256 maxCreatorBoost = SafetyConstants.PLATFORM_FEE_BPS - SafetyConstants.T1_FLOOR_BPS;
        uint256 creatorBoostBps = IBoostVault(boostVault).activeCreatorBoostBps();
        if (creatorBoostBps > maxCreatorBoost) creatorBoostBps = maxCreatorBoost;

        uint256 basePlat = SafetyConstants.PLATFORM_FEE_BPS - SafetyConstants.T1_BASE_BPS;
        uint256 platBps;
        uint256 t1Bps;
        if (creatorBoostBps <= basePlat) {
            platBps = basePlat - creatorBoostBps;
            t1Bps = SafetyConstants.T1_BASE_BPS;
        } else {
            platBps = 0;
            t1Bps = SafetyConstants.PLATFORM_FEE_BPS - creatorBoostBps;
        }

        uint256 creatorBoostEth = (platSlice * creatorBoostBps) / SafetyConstants.PLATFORM_FEE_BPS;
        uint256 t1Eth = (platSlice * t1Bps) / SafetyConstants.PLATFORM_FEE_BPS;
        uint256 platEth = platSlice - creatorBoostEth - t1Eth;
        if (platBps == 0 && platEth > 0) {
            t1Eth += platEth;
            platEth = 0;
        }

        if (polEth > 0) {
            IFeeDisbursement(feeDisbursement).depositPolEth{value: polEth}();
        }
        if (holderBoostEth > 0) {
            IBoostVault(boostVault).fundHolderBoost{value: holderBoostEth}();
        }
        if (creatorBoostEth > 0) {
            IBoostVault(boostVault).fundCreatorBonus{value: creatorBoostEth}();
        }
        if (t1Eth > 0) {
            (bool okT1,) = treasury.call{value: t1Eth}("");
            if (!okT1) revert EthTransferFailed();
        }
        if (creatorEth > 0) {
            address payoutAddr = ICTOGovernor(governor).creatorPayoutAddress();
            _pushOrCredit(payoutAddr, creatorEth);
        }
        if (platEth > 0) {
            _pushOrCredit(platformTreasury, platEth);
        }
    }

    function _pushOrCredit(address recipient, uint256 amount) private {
        bool ok;
        assembly {
            ok := call(20000, recipient, amount, 0, 0, 0, 0)
        }
        if (!ok) {
            pendingPayouts[recipient] += amount;
            emit PayoutCredited(recipient, amount);
        }
    }
}
