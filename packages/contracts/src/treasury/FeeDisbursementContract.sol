// packages/contracts/src/treasury/FeeDisbursementContract.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {SafetyConstants} from "../libraries/SafetyConstants.sol";
import {IFeeDisbursement} from "../interfaces/IFeeDisbursement.sol";
import {ILiquidityAdapter} from "../interfaces/ILiquidityAdapter.sol";
import {ISafeSuperHook} from "../interfaces/ISafeSuperHook.sol";
import {ICTOGovernor} from "../interfaces/ICTOGovernor.sol";
import {ITokenFactory} from "../interfaces/ITokenFactory.sol";
import {IUniswapV2Router02Minimal} from "../interfaces/IUniswapV2Minimal.sol";

/// @title FeeDisbursementContract
/// @notice Immutable, keyless POL accounting and 6-month Creator Fee Window
///         router (Whitepaper sections 4.4 to 4.8, 5, 6). Holds zero owner,
///         zero multisig, zero upgradeability, and zero pause. Sole privileged
///         caller of ILiquidityAdapter.claimFees() and addLiquidity().
contract FeeDisbursementContract is IFeeDisbursement, IUnlockCallback, ReentrancyGuardTransient {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    // ------------------------------------------------------------------
    // Errors
    // ------------------------------------------------------------------

    /// @notice Thrown when a caller lacks authorization for a restricted entrypoint.
    error Unauthorized();
    /// @notice Thrown when onGraduated is invoked more than once.
    error AlreadyGraduated();
    /// @notice Thrown when a post-graduation action is called before graduation.
    error NotGraduated();
    /// @notice Thrown when a required amount or slippage parameter is zero.
    error ZeroAmount();
    /// @notice Thrown when POL ETH balance is below the 0.05 ETH action floor.
    error BelowActionFloor();
    /// @notice Thrown when spot price deviates more than 5% from the trailing TWAP.
    error TwapDeviationTooHigh();
    /// @notice Thrown when a swap produces fewer tokens or ETH than requested.
    error SlippageExceeded();
    /// @notice Thrown when an ETH transfer fails.
    error EthTransferFailed();
    /// @notice Thrown when claiming creator ETH with zero accrued balance.
    error NothingToClaim();
    /// @notice Thrown when plain ETH arrives from an unexpected sender.
    error UnexpectedEthSender();

    // ------------------------------------------------------------------
    // Constants
    // ------------------------------------------------------------------

    /// @notice Trailing TWAP consultation window (30 minutes).
    uint256 internal constant TWAP_WINDOW = 30 minutes;

    // ------------------------------------------------------------------
    // Immutable suite and DEX wiring
    // ------------------------------------------------------------------

    address public immutable factory;
    address public immutable token;
    address public immutable curve;
    address public immutable lpAdapter;
    address public immutable treasury;
    address public immutable governor;

    address public immutable poolManager;
    address public immutable positionManager;
    address public immutable hook;
    address public immutable v2Router;
    address public immutable weth;
    SafetyConstants.VenueType public immutable venue;

    // ------------------------------------------------------------------
    // Accounting state
    // ------------------------------------------------------------------

    uint256 public graduationTimestamp;
    uint256 public creatorEthBalance;
    uint256 public polEthBalance;
    uint256 public polTokenBalance;
    uint256 public pendingCreatorTokens;

    // ------------------------------------------------------------------
    // Constructor (zero arguments for cross-chain CREATE2 parity)
    // ------------------------------------------------------------------

    constructor() {
        SafetyConstants.DeployParams memory p = ITokenFactory(msg.sender).getDeployParams();
        factory = p.factory;
        token = p.token;
        curve = p.curve;
        lpAdapter = p.lpAdapter;
        treasury = p.treasury;
        governor = p.governor;
        poolManager = p.poolManager;
        positionManager = p.positionManager;
        hook = p.hook;
        v2Router = p.v2Router;
        weth = p.weth;
        venue = p.venue;
    }

    /// @notice Accepts ETH returned from PoolManager, PositionManager, LP adapter, or V2 router.
    receive() external payable {
        if (
            msg.sender != poolManager
                && msg.sender != positionManager
                && msg.sender != lpAdapter
                && msg.sender != v2Router
        ) {
            revert UnexpectedEthSender();
        }
    }

    /// @notice Emitted when graduation is recorded and the 6-month Creator Fee Window begins.
    event GraduationRecorded(uint256 timestamp);

    // ------------------------------------------------------------------
    // Lifecycle and funding
    // ------------------------------------------------------------------

    /// @inheritdoc IFeeDisbursement
    function onGraduated() external {
        if (msg.sender != curve) revert Unauthorized();
        if (graduationTimestamp != 0) revert AlreadyGraduated();
        graduationTimestamp = block.timestamp;
        emit GraduationRecorded(block.timestamp);
    }

    /// @inheritdoc IFeeDisbursement
    function depositPolFromTreasury() external payable {
        if (msg.sender != treasury) revert Unauthorized();
        if (msg.value == 0) revert ZeroAmount();
        polEthBalance += msg.value;
        emit PolFromTreasury(msg.value);
    }

    /// @inheritdoc IFeeDisbursement
    function depositPolEth() external payable {
        if (msg.value == 0) revert ZeroAmount();
        polEthBalance += msg.value;
    }

    // ------------------------------------------------------------------
    // Permissionless fee collection and sealed liquidity passes
    // ------------------------------------------------------------------

    /// @inheritdoc IFeeDisbursement
    function collect(uint256 minEthOutFromTokenFees) external nonReentrant {
        if (graduationTimestamp == 0) revert NotGraduated();

        (uint256 ethFees, uint256 tokenFees) = ILiquidityAdapter(lpAdapter).claimFees();
        uint256 creatorBps = currentCreatorFeeWindowBps();

        uint256 ethToCreator = (ethFees * creatorBps) / SafetyConstants.BPS_DENOMINATOR;
        uint256 ethToPol = ethFees - ethToCreator;

        uint256 tokenCreatorShare = (tokenFees * creatorBps) / SafetyConstants.BPS_DENOMINATOR;
        uint256 tokenToPol = tokenFees - tokenCreatorShare;

        pendingCreatorTokens += tokenCreatorShare;

        // Creator is always paid in ETH, never tokens. Cap single V4 swap to <= ~2.4% impact.
        uint256 toSwap = pendingCreatorTokens;
        if (toSwap > 0 && venue == SafetyConstants.VenueType.UniswapV4) {
            (, uint256 maxTokSwap) = _maxV4SwapAmounts();
            if (maxTokSwap > 0 && toSwap > maxTokSwap) {
                toSwap = maxTokSwap;
            }
        }
        if (toSwap > 0) {
            if (minEthOutFromTokenFees == 0) revert ZeroAmount();
            pendingCreatorTokens -= toSwap;
            uint256 swappedEth = _swapTokensForEth(toSwap, minEthOutFromTokenFees);
            ethToCreator += swappedEth;
        }

        creatorEthBalance += ethToCreator;
        polEthBalance += ethToPol;
        polTokenBalance += tokenToPol;

        emit FeesCollected(ethToCreator, ethToPol, tokenToPol);
    }

    /// @inheritdoc IFeeDisbursement
    function addSealedLiquidity(uint256 minTokensOut, uint128 minLiquidity) external nonReentrant {
        if (graduationTimestamp == 0) revert NotGraduated();
        if (minTokensOut == 0 || minLiquidity == 0) revert ZeroAmount();
        if (polEthBalance < SafetyConstants.FDC_MIN_ACTION_ETH) revert BelowActionFloor();

        uint256 ethAction = polEthBalance;
        if (venue == SafetyConstants.VenueType.UniswapV4) {
            _requireWithinTwapBand();
            (uint256 maxEthSwap,) = _maxV4SwapAmounts();
            if (maxEthSwap > 0 && ethAction > maxEthSwap * 2) {
                ethAction = maxEthSwap * 2;
            }
        }

        // Swap 50% of this chunk's POL ETH to tokens to pair with remaining chunk ETH + POL tokens.
        uint256 ethToSwap = ethAction / 2;
        uint256 tokensBought = _swapEthForTokens(ethToSwap, minTokensOut);
        polEthBalance -= ethToSwap;
        polTokenBalance += tokensBought;

        uint256 ethToAdd = ethAction - ethToSwap;
        uint256 tokToAdd = polTokenBalance;

        uint256 ethBefore = address(this).balance;
        uint256 tokBefore = IERC20(token).balanceOf(address(this));

        bool approved = IERC20(token).approve(lpAdapter, tokToAdd);
        if (!approved) revert ZeroAmount();

        uint128 liqAdded = ILiquidityAdapter(lpAdapter).addLiquidity{value: ethToAdd}(
            ethToAdd, tokToAdd, minLiquidity
        );

        bool cleared = IERC20(token).approve(lpAdapter, 0);
        if (!cleared) revert ZeroAmount();

        uint256 ethAfter = address(this).balance;
        uint256 tokAfter = IERC20(token).balanceOf(address(this));
        uint256 ethSpent = ethBefore > ethAfter ? ethBefore - ethAfter : 0;
        uint256 tokSpent = tokBefore > tokAfter ? tokBefore - tokAfter : 0;

        polEthBalance = ethSpent >= polEthBalance ? 0 : polEthBalance - ethSpent;
        polTokenBalance = tokSpent >= polTokenBalance ? 0 : polTokenBalance - tokSpent;

        emit SealedLiquidityAdded(ethSpent, tokSpent, liqAdded);
    }

    /// @inheritdoc IFeeDisbursement
    function withdrawCreatorEth() external nonReentrant {
        address payoutAddr = ICTOGovernor(governor).creatorPayoutAddress();
        if (msg.sender != payoutAddr) revert Unauthorized();
        uint256 amount = creatorEthBalance;
        if (amount == 0) revert NothingToClaim();

        creatorEthBalance = 0;
        (bool ok,) = payoutAddr.call{value: amount}("");
        if (!ok) revert EthTransferFailed();
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @inheritdoc IFeeDisbursement
    function currentCreatorFeeWindowBps() public view returns (uint256) {
        if (graduationTimestamp == 0) return 0;
        uint256 elapsed = block.timestamp - graduationTimestamp;
        uint256 monthIdx = elapsed / SafetyConstants.CREATOR_WINDOW_MONTH;
        if (monthIdx >= 6) return 0;
        return (6 - monthIdx) * 1000;
    }

    // ------------------------------------------------------------------
    // Uniswap V4 unlock callback
    // ------------------------------------------------------------------

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != poolManager) revert Unauthorized();
        (bool zeroForOne, uint256 amountIn) = abi.decode(data, (bool, uint256));

        PoolKey memory key = _poolKey();
        uint160 sqrtPriceLimit =
            zeroForOne ? TickMath.MIN_SQRT_PRICE + 1 : TickMath.MAX_SQRT_PRICE - 1;

        // casting to 'int256' is safe because amountIn is bounded by contract ETH/token balance.
        // forge-lint: disable-next-line(unsafe-typecast)
        int256 specified = -int256(amountIn);
        BalanceDelta delta = IPoolManager(poolManager).swap(
            key,
            SwapParams({
                zeroForOne: zeroForOne,
                amountSpecified: specified,
                sqrtPriceLimitX96: sqrtPriceLimit
            }),
            bytes("")
        );

        uint256 amountOut;
        if (zeroForOne) {
            // Settle ETH input, take token output.
            uint256 ethOwed = uint256(int256(-delta.amount0()));
            IPoolManager(poolManager).settle{value: ethOwed}();
            amountOut = uint256(int256(delta.amount1()));
            if (amountOut > 0) {
                IPoolManager(poolManager).take(key.currency1, address(this), amountOut);
            }
        } else {
            // Settle token input, take ETH output.
            uint256 tokOwed = uint256(int256(-delta.amount1()));
            IPoolManager(poolManager).sync(key.currency1);
            bool sent = IERC20(token).transfer(poolManager, tokOwed);
            if (!sent) revert ZeroAmount();
            IPoolManager(poolManager).settle();
            amountOut = uint256(int256(delta.amount0()));
            if (amountOut > 0) {
                IPoolManager(poolManager).take(key.currency0, address(this), amountOut);
            }
        }

        return abi.encode(amountOut);
    }

    // ------------------------------------------------------------------
    // Internal swap and TWAP helpers
    // ------------------------------------------------------------------

    function _poolKey() private view returns (PoolKey memory) {
        return PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: Currency.wrap(token),
            fee: SafetyConstants.V4_POOL_FEE,
            tickSpacing: SafetyConstants.V4_TICK_SPACING,
            hooks: IHooks(hook)
        });
    }

    /// @dev Enforces |P_spot / P_twap - 1| <= 500 bps against the hook ring-buffer TWAP.
    function _requireWithinTwapBand() private view {
        PoolKey memory key = _poolKey();
        PoolId pid = key.toId();
        (uint160 spotSqrt,,,) = IPoolManager(poolManager).getSlot0(pid);
        int256 twapTick = ISafeSuperHook(hook).consultTwap(PoolId.unwrap(pid), TWAP_WINDOW);
        if (twapTick < TickMath.MIN_TICK || twapTick > TickMath.MAX_TICK) {
            revert TwapDeviationTooHigh();
        }
        // casting to 'int24' is safe because twapTick is bounded by [MIN_TICK, MAX_TICK] above.
        // forge-lint: disable-next-line(unsafe-typecast)
        uint160 twapSqrt = TickMath.getSqrtPriceAtTick(int24(twapTick));

        uint256 r1 = Math.mulDiv(uint256(spotSqrt), SafetyConstants.WAD, uint256(twapSqrt));
        uint256 ratioWad = Math.mulDiv(r1, uint256(spotSqrt), uint256(twapSqrt));
        uint256 devWad = ratioWad >= SafetyConstants.WAD
            ? ratioWad - SafetyConstants.WAD
            : SafetyConstants.WAD - ratioWad;
        uint256 maxDevWad =
            (SafetyConstants.T1_TWAP_BAND_BPS * SafetyConstants.WAD) / SafetyConstants.BPS_DENOMINATOR;
        if (devWad > maxDevWad) revert TwapDeviationTooHigh();
    }

    /// @dev Computes safe single-swap ETH/token ceilings (~1.20% of active V4 depth, <= ~2.41% impact)
    ///      so large accumulated POL or fee balances can never brick FDC against the 3% hook cap.
    function _maxV4SwapAmounts() private view returns (uint256 maxEthSwap, uint256 maxTokSwap) {
        PoolId pid = _poolKey().toId();
        (uint160 sqrtPriceX96,,,) = IPoolManager(poolManager).getSlot0(pid);
        uint128 liq = IPoolManager(poolManager).getLiquidity(pid);
        if (sqrtPriceX96 == 0 || liq == 0) return (0, 0);
        uint256 effEth = Math.mulDiv(uint256(liq), uint256(1) << 96, uint256(sqrtPriceX96));
        uint256 effTok = Math.mulDiv(uint256(liq), uint256(sqrtPriceX96), uint256(1) << 96);
        maxEthSwap = Math.mulDiv(effEth, 120, SafetyConstants.BPS_DENOMINATOR);
        maxTokSwap = Math.mulDiv(effTok, 120, SafetyConstants.BPS_DENOMINATOR);
    }

    function _swapEthForTokens(uint256 ethIn, uint256 minTokensOut)
        private
        returns (uint256 tokensOut)
    {
        if (venue == SafetyConstants.VenueType.UniswapV4) {
            bytes memory res = IPoolManager(poolManager).unlock(abi.encode(true, ethIn));
            tokensOut = abi.decode(res, (uint256));
        } else {
            uint256 balBefore = IERC20(token).balanceOf(address(this));
            address[] memory path = new address[](2);
            path[0] = weth;
            path[1] = token;
            IUniswapV2Router02Minimal(v2Router).swapExactETHForTokensSupportingFeeOnTransferTokens{
                value: ethIn
            }(minTokensOut, path, address(this), block.timestamp);
            tokensOut = IERC20(token).balanceOf(address(this)) - balBefore;
        }
        if (tokensOut < minTokensOut) revert SlippageExceeded();
    }

    function _swapTokensForEth(uint256 tokensIn, uint256 minEthOut)
        private
        returns (uint256 ethOut)
    {
        if (venue == SafetyConstants.VenueType.UniswapV4) {
            bytes memory res = IPoolManager(poolManager).unlock(abi.encode(false, tokensIn));
            ethOut = abi.decode(res, (uint256));
        } else {
            uint256 ethBefore = address(this).balance;
            bool approved = IERC20(token).approve(v2Router, tokensIn);
            if (!approved) revert ZeroAmount();
            address[] memory path = new address[](2);
            path[0] = token;
            path[1] = weth;
            IUniswapV2Router02Minimal(v2Router).swapExactTokensForETHSupportingFeeOnTransferTokens(
                tokensIn, minEthOut, path, address(this), block.timestamp
            );
            ethOut = address(this).balance - ethBefore;
        }
        if (ethOut < minEthOut) revert SlippageExceeded();
    }
}
