// packages/contracts/src/dex/SafeSuperHook.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {
    BeforeSwapDelta,
    BeforeSwapDeltaLibrary,
    toBeforeSwapDelta
} from "@uniswap/v4-core/src/types/BeforeSwapDelta.sol";
import {ModifyLiquidityParams, SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

import {SafetyConstants} from "../libraries/SafetyConstants.sol";
import {ChainConfigLib} from "../libraries/ChainConfigLib.sol";
import {TwapOracleLib} from "../libraries/TwapOracleLib.sol";
import {ISafeSuperHook} from "../interfaces/ISafeSuperHook.sol";
import {ISafeSuperToken} from "../interfaces/ISafeSuperToken.sol";
import {ISiblingRegistry} from "../interfaces/ISiblingRegistry.sol";
import {IFeeDisbursement} from "../interfaces/IFeeDisbursement.sol";
import {IBoostVault} from "../interfaces/IBoostVault.sol";
import {ICTOGovernor} from "../interfaces/ICTOGovernor.sol";

/// @title SafeSuperHook
/// @notice Chain-singleton, immutable Uniswap V4 hook for TheSafe.st v1 launches
///         (Whitepaper sections 3.1, 4). Handles native-ETH fee capture, direct
///         0.30% token burns, permanent 3% price-impact enforcement, 0.0001 ETH
///         dust floor, ring-buffer TWAP observations, and rolling 1h/24h sell
///         volume tracking for the T2 circuit breaker. Zero owner, zero pause.
contract SafeSuperHook is IHooks, ISafeSuperHook, ReentrancyGuardTransient {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using TwapOracleLib for TwapOracleLib.OracleState;

    // ------------------------------------------------------------------
    // Errors
    // ------------------------------------------------------------------

    /// @notice Thrown when a caller other than PoolManager invokes a hook callback.
    error OnlyPoolManager();
    /// @notice Thrown when an unregistered or unauthorized caller registers a pool.
    error UnauthorizedRegistrar();
    /// @notice Thrown when attempting to register a poolId more than once.
    error PoolAlreadyRegistered();
    /// @notice Thrown when a pool has not been registered before initialization or swap.
    error PoolNotRegistered();
    /// @notice Thrown when pool geometry violates frozen V4 parameters.
    error InvalidPoolKey();
    /// @notice Thrown when a trade violates the 0.0001 ETH dust floor.
    error BelowDustFloor();
    /// @notice Thrown when a single swap moves spot price by more than 300 bps.
    error PriceImpactTooHigh();
    /// @notice Thrown when an unimplemented hook callback is unexpectedly invoked.
    error HookNotImplemented();
    /// @notice Thrown when an amount overflows int128 hook delta bounds.
    error DeltaOverflow();
    /// @notice Thrown when a required constructor address is zero.
    error ZeroAddress();
    /// @notice Thrown when an ETH transfer fails.
    error EthTransferFailed();
    /// @notice Thrown when claiming pending pull payout with zero balance.
    error NothingToClaim();
    /// @notice Thrown when ETH arrives from an address other than PoolManager.
    error UnexpectedEthSender();

    // ------------------------------------------------------------------
    // Events
    // ------------------------------------------------------------------

    /// @notice Emitted when a push ETH payout reverts and is credited for pull withdrawal.
    event PayoutCredited(address indexed recipient, uint256 amount);
    /// @notice Emitted when a credited pull payout is withdrawn.
    event PayoutClaimed(address indexed recipient, uint256 amount);

    // ------------------------------------------------------------------
    // Transient storage slot for pre-swap sqrtPriceX96
    // ------------------------------------------------------------------

    // keccak256("safest.hook.preSwapSqrtPriceX96")
    bytes32 private constant PRE_SWAP_SQRT_SLOT =
        0x4c9e35d59c0b16403c4e2447d7a368a18e54784d4df092e781f9e6b21a3c0b11;

    // ------------------------------------------------------------------
    // Immutable configuration
    // ------------------------------------------------------------------

    address public immutable poolManager;
    address public immutable siblingRegistry;
    address public immutable platformTreasury;

    // ------------------------------------------------------------------
    // Append-only pool registry and per-pool oracle state
    // ------------------------------------------------------------------

    mapping(bytes32 => address) private _poolTokens;
    mapping(bytes32 => TwapOracleLib.OracleState) private _oracles;

    /// @notice Pull-claimable ETH fallback when a creator or platform push reverts.
    mapping(address => uint256) public pendingPayouts;

    // ------------------------------------------------------------------
    // Modifiers
    // ------------------------------------------------------------------

    modifier onlyPoolManager() {
        if (msg.sender != poolManager) revert OnlyPoolManager();
        _;
    }

    // ------------------------------------------------------------------
    // Constructor
    // ------------------------------------------------------------------

    /// @notice Deploys the immutable singleton SafeSuperHook. On live admitted
    ///         chains, `poolManagerOverride` MUST be address(0) so PoolManager
    ///         resolves strictly from ChainConfigLib (giving identical CREATE2
    ///         initcode and mined hook address across Base and Robinhood Chain).
    ///         On Anvil (chainId 31337), `poolManagerOverride` supplies the local
    ///         test PoolManager address.
    constructor(
        address siblingRegistry_,
        address platformTreasury_,
        address poolManagerOverride_
    ) {
        if (siblingRegistry_ == address(0) || platformTreasury_ == address(0)) {
            revert ZeroAddress();
        }
        address pm;
        if (block.chainid == ChainConfigLib.ANVIL_LOCAL && poolManagerOverride_ != address(0)) {
            pm = poolManagerOverride_;
        } else {
            pm = ChainConfigLib.current().poolManager;
        }
        if (pm == address(0)) revert ZeroAddress();

        poolManager = pm;
        siblingRegistry = siblingRegistry_;
        platformTreasury = platformTreasury_;

        Hooks.validateHookPermissions(IHooks(address(this)), getHookPermissions());
    }

    /// @notice Accepts native ETH taken from PoolManager during swap fee capture.
    receive() external payable {
        if (msg.sender != poolManager) revert UnexpectedEthSender();
    }

    /// @notice Returns the exact Uniswap V4 hook permission flags (bitmask 0x30CC).
    function getHookPermissions() public pure returns (Hooks.Permissions memory) {
        return Hooks.Permissions({
            beforeInitialize: true,
            afterInitialize: true,
            beforeAddLiquidity: false,
            afterAddLiquidity: false,
            beforeRemoveLiquidity: false,
            afterRemoveLiquidity: false,
            beforeSwap: true,
            afterSwap: true,
            beforeDonate: false,
            afterDonate: false,
            beforeSwapReturnDelta: true,
            afterSwapReturnDelta: true,
            afterAddLiquidityReturnDelta: false,
            afterRemoveLiquidityReturnDelta: false
        });
    }

    // ------------------------------------------------------------------
    // Pool registration (curve-only, append-only)
    // ------------------------------------------------------------------

    /// @inheritdoc ISafeSuperHook
    function registerPool(bytes32 poolId, address token) external {
        if (poolId == bytes32(0) || token == address(0)) revert ZeroAddress();
        if (_poolTokens[poolId] != address(0)) revert PoolAlreadyRegistered();
        if (!ISiblingRegistry(siblingRegistry).isCurveForToken(msg.sender, token)) {
            revert UnauthorizedRegistrar();
        }

        _poolTokens[poolId] = token;
        emit PoolRegistered(poolId, token);
    }

    // ------------------------------------------------------------------
    // Pull payout withdrawal
    // ------------------------------------------------------------------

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
    // Views (ISafeSuperHook)
    // ------------------------------------------------------------------

    /// @inheritdoc ISafeSuperHook
    function consultTwap(bytes32 poolId, uint256 windowSeconds) external view returns (int256) {
        if (_poolTokens[poolId] == address(0)) revert PoolNotRegistered();
        return _oracles[poolId].consultTwap(block.timestamp, windowSeconds);
    }

    /// @inheritdoc ISafeSuperHook
    function getSellVolumeStats(bytes32 poolId)
        external
        view
        returns (uint256 sellVolume1h, uint256 sellVolume24h, uint256 avgHourly24h)
    {
        if (_poolTokens[poolId] == address(0)) revert PoolNotRegistered();
        TwapOracleLib.VolumeStats memory stats = _oracles[poolId].getSellVolumeStats(block.timestamp);
        return (stats.sellVolume1h, stats.sellVolume24h, stats.avgHourly24h);
    }

    /// @inheritdoc ISafeSuperHook
    function poolToken(bytes32 poolId) external view returns (address) {
        return _poolTokens[poolId];
    }

    /// @inheritdoc ISafeSuperHook
    function isPoolRegistered(bytes32 poolId) external view returns (bool) {
        return _poolTokens[poolId] != address(0);
    }

    // ------------------------------------------------------------------
    // IHooks callbacks
    // ------------------------------------------------------------------

    function beforeInitialize(address, PoolKey calldata key, uint160)
        external
        view
        onlyPoolManager
        returns (bytes4)
    {
        bytes32 pid = PoolId.unwrap(key.toId());
        address token = _poolTokens[pid];
        if (token == address(0)) revert PoolNotRegistered();
        if (
            Currency.unwrap(key.currency0) != address(0)
                || Currency.unwrap(key.currency1) != token
                || key.fee != SafetyConstants.V4_POOL_FEE
                || key.tickSpacing != SafetyConstants.V4_TICK_SPACING
        ) {
            revert InvalidPoolKey();
        }
        return IHooks.beforeInitialize.selector;
    }

    function afterInitialize(address, PoolKey calldata key, uint160, int24 tick)
        external
        onlyPoolManager
        returns (bytes4)
    {
        bytes32 pid = PoolId.unwrap(key.toId());
        _oracles[pid].initialize(block.timestamp, tick);
        return IHooks.afterInitialize.selector;
    }

    function beforeSwap(
        address sender,
        PoolKey calldata key,
        SwapParams calldata params,
        bytes calldata
    ) external onlyPoolManager returns (bytes4, BeforeSwapDelta, uint24) {
        bytes32 pid = PoolId.unwrap(key.toId());
        address token = _poolTokens[pid];
        if (token == address(0)) revert PoolNotRegistered();

        // Snapshot pre-swap sqrtPriceX96 in transient storage for 3% impact guard.
        (uint160 sqrtBefore,,,) = IPoolManager(poolManager).getSlot0(key.toId());
        bytes32 slot = PRE_SWAP_SQRT_SLOT;
        assembly {
            tstore(slot, sqrtBefore)
        }

        SafetyConstants.LaunchRecord memory rec =
            ISiblingRegistry(siblingRegistry).getLaunchByToken(token);
        if (sender == rec.feeDisbursement || sender == rec.treasury) {
            return (IHooks.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
        }

        bool isBuy = params.zeroForOne;
        bool exactIn = params.amountSpecified < 0;
        uint256 absSpecified =
            exactIn ? uint256(-params.amountSpecified) : uint256(params.amountSpecified);

        // specifiedIsToken0 == (exactIn == zeroForOne)
        bool specifiedIsEth = (exactIn == isBuy);
        if (specifiedIsEth) {
            if (absSpecified < SafetyConstants.MIN_TRADE_ETH) revert BelowDustFloor();
            uint256 creatorBps = isBuy
                ? ISafeSuperToken(token).buyCreatorFeeBps()
                : ISafeSuperToken(token).sellCreatorFeeBps();
            uint256 ethFee = _computeEthFee(absSpecified, creatorBps);
            if (ethFee > 0) {
                IPoolManager(poolManager).take(key.currency0, address(this), ethFee);
                _distributeEthFees(rec, absSpecified, creatorBps);
                return (
                    IHooks.beforeSwap.selector,
                    toBeforeSwapDelta(_toI128(ethFee), 0),
                    0
                );
            }
            return (IHooks.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
        } else {
            uint256 burnFee =
                (absSpecified * SafetyConstants.BURN_FEE_BPS) / SafetyConstants.BPS_DENOMINATOR;
            if (burnFee > 0) {
                IPoolManager(poolManager).take(key.currency1, address(this), burnFee);
                ISafeSuperToken(token).burnFromProtocol(burnFee);
                return (
                    IHooks.beforeSwap.selector,
                    toBeforeSwapDelta(_toI128(burnFee), 0),
                    0
                );
            }
            return (IHooks.beforeSwap.selector, BeforeSwapDeltaLibrary.ZERO_DELTA, 0);
        }
    }

    function afterSwap(
        address sender,
        PoolKey calldata key,
        SwapParams calldata params,
        BalanceDelta delta,
        bytes calldata
    ) external onlyPoolManager returns (bytes4, int128) {
        bytes32 pid = PoolId.unwrap(key.toId());
        address token = _poolTokens[pid];
        if (token == address(0)) revert PoolNotRegistered();

        // Enforce permanent 3% (300 bps) spot price impact cap on every swap.
        uint160 sqrtBefore;
        bytes32 slot = PRE_SWAP_SQRT_SLOT;
        assembly {
            sqrtBefore := tload(slot)
        }
        (uint160 sqrtAfter, int24 tickAfter,,) = IPoolManager(poolManager).getSlot0(key.toId());
        _enforcePriceImpact(sqrtBefore, sqrtAfter);

        // Update ring-buffer TWAP observation.
        _oracles[pid].observe(block.timestamp, tickAfter);

        SafetyConstants.LaunchRecord memory rec =
            ISiblingRegistry(siblingRegistry).getLaunchByToken(token);
        bool isBuy = params.zeroForOne;

        // Track rolling 1h/24h sell volume in ETH for the T2 circuit breaker.
        if (!isBuy) {
            int128 amt0 = delta.amount0();
            uint256 ethSold = amt0 > 0 ? uint256(int256(amt0)) : 0;
            if (ethSold > 0) {
                _oracles[pid].recordSellVolume(block.timestamp, ethSold);
            }
        }

        if (sender == rec.feeDisbursement || sender == rec.treasury) {
            return (IHooks.afterSwap.selector, 0);
        }

        bool exactIn = params.amountSpecified < 0;
        // unspecifiedIsEth == (exactIn != zeroForOne)
        bool unspecifiedIsEth = (exactIn != isBuy);

        if (unspecifiedIsEth) {
            int128 amt0 = delta.amount0();
            uint256 ethVol = amt0 >= 0 ? uint256(int256(amt0)) : uint256(-int256(amt0));
            if (ethVol < SafetyConstants.MIN_TRADE_ETH) revert BelowDustFloor();

            uint256 creatorBps = isBuy
                ? ISafeSuperToken(token).buyCreatorFeeBps()
                : ISafeSuperToken(token).sellCreatorFeeBps();
            uint256 ethFee = _computeEthFee(ethVol, creatorBps);
            if (ethFee > 0) {
                IPoolManager(poolManager).take(key.currency0, address(this), ethFee);
                _distributeEthFees(rec, ethVol, creatorBps);
                return (IHooks.afterSwap.selector, _toI128(ethFee));
            }
            return (IHooks.afterSwap.selector, 0);
        } else {
            int128 amt1 = delta.amount1();
            uint256 tokVol = amt1 >= 0 ? uint256(int256(amt1)) : uint256(-int256(amt1));
            uint256 burnFee =
                (tokVol * SafetyConstants.BURN_FEE_BPS) / SafetyConstants.BPS_DENOMINATOR;
            if (burnFee > 0) {
                IPoolManager(poolManager).take(key.currency1, address(this), burnFee);
                ISafeSuperToken(token).burnFromProtocol(burnFee);
                return (IHooks.afterSwap.selector, _toI128(burnFee));
            }
            return (IHooks.afterSwap.selector, 0);
        }
    }

    // ------------------------------------------------------------------
    // Unused IHooks stubs (flags disabled; revert if ever called)
    // ------------------------------------------------------------------

    function beforeAddLiquidity(address, PoolKey calldata, ModifyLiquidityParams calldata, bytes calldata)
        external
        pure
        returns (bytes4)
    {
        revert HookNotImplemented();
    }

    function afterAddLiquidity(
        address,
        PoolKey calldata,
        ModifyLiquidityParams calldata,
        BalanceDelta,
        BalanceDelta,
        bytes calldata
    ) external pure returns (bytes4, BalanceDelta) {
        revert HookNotImplemented();
    }

    function beforeRemoveLiquidity(
        address,
        PoolKey calldata,
        ModifyLiquidityParams calldata,
        bytes calldata
    ) external pure returns (bytes4) {
        revert HookNotImplemented();
    }

    function afterRemoveLiquidity(
        address,
        PoolKey calldata,
        ModifyLiquidityParams calldata,
        BalanceDelta,
        BalanceDelta,
        bytes calldata
    ) external pure returns (bytes4, BalanceDelta) {
        revert HookNotImplemented();
    }

    function beforeDonate(address, PoolKey calldata, uint256, uint256, bytes calldata)
        external
        pure
        returns (bytes4)
    {
        revert HookNotImplemented();
    }

    function afterDonate(address, PoolKey calldata, uint256, uint256, bytes calldata)
        external
        pure
        returns (bytes4)
    {
        revert HookNotImplemented();
    }

    // ------------------------------------------------------------------
    // Internal fee and impact helpers
    // ------------------------------------------------------------------

    /// @dev Enforces |(P_after / P_before) - 1| <= 300 bps using overflow-safe mulDiv.
    function _enforcePriceImpact(uint160 sqrtBefore, uint160 sqrtAfter) private pure {
        if (sqrtBefore == 0 || sqrtAfter == 0) revert PriceImpactTooHigh();
        uint256 r1 = Math.mulDiv(uint256(sqrtAfter), SafetyConstants.WAD, uint256(sqrtBefore));
        uint256 ratioWad = Math.mulDiv(r1, uint256(sqrtAfter), uint256(sqrtBefore));
        uint256 impactWad =
            ratioWad >= SafetyConstants.WAD ? ratioWad - SafetyConstants.WAD : SafetyConstants.WAD - ratioWad;
        uint256 maxImpactWad =
            (SafetyConstants.MAX_PRICE_IMPACT_BPS * SafetyConstants.WAD) / SafetyConstants.BPS_DENOMINATOR;
        if (impactWad > maxImpactWad) revert PriceImpactTooHigh();
    }

    /// @dev Computes the exact sum of floored ETH fee slices (matches _distributeEthFees).
    function _computeEthFee(uint256 grossEth, uint256 creatorBps) private pure returns (uint256) {
        // Compute using the exact same per-slice flooring as _distributeEthFees.
        uint256 platSlice = (grossEth * SafetyConstants.PLATFORM_FEE_BPS) / SafetyConstants.BPS_DENOMINATOR;
        uint256 polEth = (grossEth * SafetyConstants.LIQUIDITY_FEE_BPS) / SafetyConstants.BPS_DENOMINATOR;
        uint256 holderBoostEth =
            (grossEth * SafetyConstants.HOLDER_BOOST_FEE_BPS) / SafetyConstants.BPS_DENOMINATOR;
        uint256 creatorEth = (grossEth * creatorBps) / SafetyConstants.BPS_DENOMINATOR;
        return platSlice + polEth + holderBoostEth + creatorEth;
    }

    /// @dev Routes captured ETH fees with zero rounding drift versus _computeEthFee.
    function _distributeEthFees(
        SafetyConstants.LaunchRecord memory rec,
        uint256 grossEth,
        uint256 creatorBps
    ) private {
        uint256 platSlice = (grossEth * SafetyConstants.PLATFORM_FEE_BPS) / SafetyConstants.BPS_DENOMINATOR;
        uint256 polEth = (grossEth * SafetyConstants.LIQUIDITY_FEE_BPS) / SafetyConstants.BPS_DENOMINATOR;
        uint256 holderBoostEth =
            (grossEth * SafetyConstants.HOLDER_BOOST_FEE_BPS) / SafetyConstants.BPS_DENOMINATOR;
        uint256 creatorEth = (grossEth * creatorBps) / SafetyConstants.BPS_DENOMINATOR;

        // Split the 20 bps platSlice across Platform, T1 (min 2 bps floor), and Creator Boost.
        uint256 maxCreatorBoost = SafetyConstants.PLATFORM_FEE_BPS - SafetyConstants.T1_FLOOR_BPS;
        uint256 creatorBoostBps = IBoostVault(rec.boostVault).activeCreatorBoostBps();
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
            // Preserve exact conservation when platBps == 0 by routing 1-wei dust to T1.
            t1Eth += platEth;
            platEth = 0;
        }

        if (polEth > 0) {
            IFeeDisbursement(rec.feeDisbursement).depositPolEth{value: polEth}();
        }
        if (holderBoostEth > 0) {
            IBoostVault(rec.boostVault).fundHolderBoost{value: holderBoostEth}();
        }
        if (creatorBoostEth > 0) {
            IBoostVault(rec.boostVault).fundCreatorBonus{value: creatorBoostEth}();
        }
        if (t1Eth > 0) {
            (bool okT1,) = rec.treasury.call{value: t1Eth}("");
            if (!okT1) revert EthTransferFailed();
        }
        if (creatorEth > 0) {
            address payoutAddr = ICTOGovernor(rec.governor).creatorPayoutAddress();
            _pushOrCredit(payoutAddr, creatorEth);
        }
        if (platEth > 0) {
            _pushOrCredit(platformTreasury, platEth);
        }
    }

    /// @dev Sends ETH via gas-capped, return-bomb-proof push call and credits pull storage on failure.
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

    /// @dev Safely narrows a non-negative uint256 fee to int128.
    function _toI128(uint256 value) private pure returns (int128) {
        if (value > uint256(int256(type(int128).max))) revert DeltaOverflow();
        // casting to 'int128' is safe because value is bounded by type(int128).max above.
        // forge-lint: disable-next-line(unsafe-typecast)
        return int128(int256(value));
    }
}
