// packages/contracts/src/treasury/AutonomousTreasury.sol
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
import {IAutonomousTreasury} from "../interfaces/IAutonomousTreasury.sol";
import {IBondingCurve} from "../interfaces/IBondingCurve.sol";
import {ISafeSuperToken} from "../interfaces/ISafeSuperToken.sol";
import {ISafeSuperHook} from "../interfaces/ISafeSuperHook.sol";
import {IFeeDisbursement} from "../interfaces/IFeeDisbursement.sol";
import {ITokenFactory} from "../interfaces/ITokenFactory.sol";
import {IUniswapV2Router02Minimal} from "../interfaces/IUniswapV2Minimal.sol";

/// @title AutonomousTreasury
/// @notice Per-token keyless Autonomous Treasury (T1) with math-triggered T2
///         circuit breaker and permissionless T3 50/50 buyback-burn + sealed LP
///         action (Whitepaper sections 3.3 and 3.4). Zero owner, zero CTO
///         control, zero manual withdrawal. T1 is the single forfeit destination
///         for BoostVault and creator qualifier forfeitures. The T2 circuit
///         breaker pauses ONLY T1 outflows for 1 hour and never affects user
///         buys, sells, or transfers.
contract AutonomousTreasury is IAutonomousTreasury, IUnlockCallback, ReentrancyGuardTransient {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;

    // ------------------------------------------------------------------
    // Errors
    // ------------------------------------------------------------------

    /// @notice Thrown when a restricted callback is invoked by an unauthorized caller.
    error Unauthorized();
    /// @notice Thrown when T3 is attempted before graduation.
    error NotGraduated();
    /// @notice Thrown when minTokensBurned is zero.
    error ZeroAmount();
    /// @notice Thrown when T1 outflows are paused by the T2 circuit breaker.
    error CircuitBreakerActive();
    /// @notice Thrown when T3 cooldown (1 hour) has not elapsed since last action.
    error CooldownActive();
    /// @notice Thrown when T1 ETH balance is below the 0.05 ETH action floor.
    error BelowActionFloor();
    /// @notice Thrown when spot price deviates more than 5% from the trailing TWAP.
    error TwapDeviationTooHigh();
    /// @notice Thrown when buyback output falls below minTokensBurned.
    error SlippageExceeded();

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
    address public immutable feeDisbursement;

    address public immutable poolManager;
    address public immutable hook;
    address public immutable v2Router;
    address public immutable weth;
    SafetyConstants.VenueType public immutable venue;

    // ------------------------------------------------------------------
    // T2 / T3 mutable state
    // ------------------------------------------------------------------

    uint256 public pausedUntil;
    uint256 public lastActionTimestamp;

    // ------------------------------------------------------------------
    // Constructor (zero arguments for cross-chain CREATE2 parity)
    // ------------------------------------------------------------------

    constructor() {
        SafetyConstants.DeployParams memory p = ITokenFactory(msg.sender).getDeployParams();
        factory = p.factory;
        token = p.token;
        curve = p.curve;
        feeDisbursement = p.feeDisbursement;
        poolManager = p.poolManager;
        hook = p.hook;
        v2Router = p.v2Router;
        weth = p.weth;
        venue = p.venue;
    }

    /// @notice Single forfeit and T1 fee destination; accepts ETH from any source.
    receive() external payable {}

    // ------------------------------------------------------------------
    // T2 Circuit Breaker
    // ------------------------------------------------------------------

    /// @notice Permissionlessly latches the 1-hour T2 pause on T1 outflows when
    ///         rolling 1h sell volume exceeds 3x the 24h hourly average AND >= 1 ETH.
    /// @return latched True if the breaker was newly latched or extended.
    function pokeCircuitBreaker() external returns (bool latched) {
        if (!IBondingCurve(curve).graduated()) return false;
        if (!_t2ConditionMet()) return false;
        uint256 expiry = block.timestamp + SafetyConstants.T2_BREAKER_DURATION;
        if (expiry > pausedUntil) {
            pausedUntil = expiry;
            emit CircuitBreakerLatched(expiry);
            return true;
        }
        return false;
    }

    /// @inheritdoc IAutonomousTreasury
    function isCircuitBreakerActive() public view returns (bool) {
        if (block.timestamp < pausedUntil) return true;
        if (IBondingCurve(curve).graduated() && _t2ConditionMet()) return true;
        return false;
    }

    // ------------------------------------------------------------------
    // T3 Permissionless Action (50% buyback-burn + 50% sealed LP via FDC)
    // ------------------------------------------------------------------

    /// @inheritdoc IAutonomousTreasury
    function executeTreasuryAction(uint256 minTokensBurned) external nonReentrant {
        if (!IBondingCurve(curve).graduated()) revert NotGraduated();
        if (minTokensBurned == 0) revert ZeroAmount();
        if (isCircuitBreakerActive()) revert CircuitBreakerActive();

        if (
            lastActionTimestamp != 0
                && block.timestamp < lastActionTimestamp + SafetyConstants.T1_ACTION_COOLDOWN
        ) {
            revert CooldownActive();
        }

        uint256 bal = address(this).balance;
        if (bal < SafetyConstants.T1_MIN_ACTION_ETH) revert BelowActionFloor();

        uint256 actionBal = bal;
        if (venue == SafetyConstants.VenueType.UniswapV4) {
            _requireWithinTwapBand();
            uint256 maxEthSwap = _maxV4EthSwap();
            if (maxEthSwap > 0 && actionBal > maxEthSwap * 2) {
                actionBal = maxEthSwap * 2;
            }
        }

        lastActionTimestamp = block.timestamp;

        uint256 ethForBuyback = actionBal / 2;
        uint256 ethForLp = actionBal - ethForBuyback;

        // 50% buyback-and-burn (hook enforces <= 3% impact on V4).
        uint256 tokensBought = _buybackTokens(ethForBuyback, minTokensBurned);
        ISafeSuperToken(token).burnFromProtocol(tokensBought);

        // 50% sealed LP injection via keyless FDC.
        IFeeDisbursement(feeDisbursement).depositPolFromTreasury{value: ethForLp}();

        emit TreasuryActionExecuted(actionBal, tokensBought, ethForLp);
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @inheritdoc IAutonomousTreasury
    function treasuryBalance() external view returns (uint256) {
        return address(this).balance;
    }

    // ------------------------------------------------------------------
    // Uniswap V4 unlock callback
    // ------------------------------------------------------------------

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        if (msg.sender != poolManager) revert Unauthorized();
        uint256 ethIn = abi.decode(data, (uint256));

        PoolKey memory key = _poolKey();
        // casting to 'int256' is safe because ethIn is bounded by contract ETH balance.
        // forge-lint: disable-next-line(unsafe-typecast)
        int256 specified = -int256(ethIn);

        BalanceDelta delta = IPoolManager(poolManager).swap(
            key,
            SwapParams({
                zeroForOne: true,
                amountSpecified: specified,
                sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1
            }),
            bytes("")
        );

        uint256 ethOwed = uint256(int256(-delta.amount0()));
        IPoolManager(poolManager).settle{value: ethOwed}();

        uint256 tokensOut = uint256(int256(delta.amount1()));
        if (tokensOut > 0) {
            IPoolManager(poolManager).take(key.currency1, address(this), tokensOut);
        }

        return abi.encode(tokensOut);
    }

    // ------------------------------------------------------------------
    // Internal helpers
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

    function _t2ConditionMet() private view returns (bool) {
        if (venue != SafetyConstants.VenueType.UniswapV4) return false;
        bytes32 pid = PoolId.unwrap(_poolKey().toId());
        if (!ISafeSuperHook(hook).isPoolRegistered(pid)) return false;
        (uint256 sellVol1h,, uint256 avgHourly24h) = ISafeSuperHook(hook).getSellVolumeStats(pid);
        return sellVol1h >= SafetyConstants.T2_MIN_SELL_VOL_1H
            && sellVol1h > avgHourly24h * SafetyConstants.T2_VOLUME_MULTIPLIER;
    }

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

    /// @dev Computes a safe single-swap ETH ceiling (~1.20% of active V4 ETH depth, <= ~2.41% impact)
    ///      so large T1 balances or unsolicited ETH donations can never brick T3 against the 3% cap.
    function _maxV4EthSwap() private view returns (uint256) {
        PoolId pid = _poolKey().toId();
        (uint160 sqrtPriceX96,,,) = IPoolManager(poolManager).getSlot0(pid);
        uint128 liq = IPoolManager(poolManager).getLiquidity(pid);
        if (sqrtPriceX96 == 0 || liq == 0) return 0;
        uint256 effEth = Math.mulDiv(uint256(liq), uint256(1) << 96, uint256(sqrtPriceX96));
        return Math.mulDiv(effEth, 120, SafetyConstants.BPS_DENOMINATOR);
    }

    function _buybackTokens(uint256 ethIn, uint256 minTokensBurned)
        private
        returns (uint256 tokensBought)
    {
        if (venue == SafetyConstants.VenueType.UniswapV4) {
            bytes memory res = IPoolManager(poolManager).unlock(abi.encode(ethIn));
            tokensBought = abi.decode(res, (uint256));
        } else {
            uint256 balBefore = IERC20(token).balanceOf(address(this));
            address[] memory path = new address[](2);
            path[0] = weth;
            path[1] = token;
            IUniswapV2Router02Minimal(v2Router).swapExactETHForTokensSupportingFeeOnTransferTokens{
                value: ethIn
            }(minTokensBurned, path, address(this), block.timestamp);
            tokensBought = IERC20(token).balanceOf(address(this)) - balBefore;
        }
        if (tokensBought < minTokensBurned) revert SlippageExceeded();
    }
}
