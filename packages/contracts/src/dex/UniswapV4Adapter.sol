// packages/contracts/src/dex/UniswapV4Adapter.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {StateLibrary} from "@uniswap/v4-core/src/libraries/StateLibrary.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {PositionInfo, PositionInfoLibrary} from "@uniswap/v4-periphery/src/libraries/PositionInfoLibrary.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {ActionConstants} from "@uniswap/v4-periphery/src/libraries/ActionConstants.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";

import {SafetyConstants} from "../libraries/SafetyConstants.sol";
import {ILiquidityAdapter} from "../interfaces/ILiquidityAdapter.sol";
import {ITokenFactory} from "../interfaces/ITokenFactory.sol";

/// @title UniswapV4Adapter
/// @notice Immutable, single-position sealed LP custodian for Uniswap V4
///         (Whitepaper sections 4.5 and 4.7). Holds exactly one full-range V4
///         position NFT permanently with zero withdraw, removeLiquidity, NFT
///         transfer, ownership, upgrade, reposition, sweep, rescue, or pause
///         surface. Only the keyless FeeDisbursementContract may call
///         claimFees() (zero-liquidity fee collection) and addLiquidity()
///         (deposit-only liquidity increase).
contract UniswapV4Adapter is ILiquidityAdapter, IERC721Receiver, ReentrancyGuardTransient {
    using PoolIdLibrary for PoolKey;
    using StateLibrary for IPoolManager;
    using PositionInfoLibrary for PositionInfo;

    // ------------------------------------------------------------------
    // Errors
    // ------------------------------------------------------------------

    /// @notice Thrown when a caller other than the curve calls deposit.
    error OnlyCurve();
    /// @notice Thrown when a caller other than FDC calls claimFees or addLiquidity.
    error OnlyFDC();
    /// @notice Thrown when deposit is called more than once.
    error AlreadySealed();
    /// @notice Thrown when an operation requires a sealed position first.
    error NotSealed();
    /// @notice Thrown when deposited NFT fails custody or full-range geometry checks.
    error InvalidPosition();
    /// @notice Thrown when an unexpected NFT is sent to this adapter.
    error UnauthorizedNFT();
    /// @notice Thrown when required amount or slippage bound is zero or mismatched.
    error InvalidAmount();
    /// @notice Thrown when post-call liquidity or NFT ownership invariant fails.
    error InvariantViolated();
    /// @notice Thrown when a value overflows uint128 bounds.
    error AmountOverflow();

    // ------------------------------------------------------------------
    // Events
    // ------------------------------------------------------------------

    /// @notice Emitted once when the single V4 position NFT is permanently sealed.
    event PositionSealed(uint256 indexed positionId, uint128 liquidity);

    // ------------------------------------------------------------------
    // Immutable suite and V4 wiring
    // ------------------------------------------------------------------

    address public immutable factory;
    address public immutable token;
    address public immutable curve;
    address public immutable feeDisbursement;
    address public immutable poolManager;
    address public immutable positionManager;
    address public immutable hook;
    uint256 public immutable deployChainId;

    // ------------------------------------------------------------------
    // Sealed position state (write-once)
    // ------------------------------------------------------------------

    bool public isSealed;
    uint256 public sealedPositionId;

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
        positionManager = p.positionManager;
        hook = p.hook;
        deployChainId = p.chainId;
    }

    // ------------------------------------------------------------------
    // ERC-721 custody acceptance (one position from PositionManager only)
    // ------------------------------------------------------------------

    function onERC721Received(address, address, uint256, bytes calldata)
        external
        view
        returns (bytes4)
    {
        if (msg.sender != positionManager || isSealed) revert UnauthorizedNFT();
        return IERC721Receiver.onERC721Received.selector;
    }

    // ------------------------------------------------------------------
    // ILiquidityAdapter
    // ------------------------------------------------------------------

    /// @inheritdoc ILiquidityAdapter
    function deposit(uint256 positionId_) external {
        if (msg.sender != curve) revert OnlyCurve();
        if (isSealed) revert AlreadySealed();
        if (IERC721(positionManager).ownerOf(positionId_) != address(this)) {
            revert InvalidPosition();
        }

        (PoolKey memory key, PositionInfo info) =
            IPositionManager(positionManager).getPoolAndPositionInfo(positionId_);
        uint128 liq = IPositionManager(positionManager).getPositionLiquidity(positionId_);

        if (
            Currency.unwrap(key.currency0) != address(0)
                || Currency.unwrap(key.currency1) != token
                || address(key.hooks) != hook
                || key.fee != SafetyConstants.V4_POOL_FEE
                || key.tickSpacing != SafetyConstants.V4_TICK_SPACING
                || info.tickLower() != SafetyConstants.V4_TICK_LOWER
                || info.tickUpper() != SafetyConstants.V4_TICK_UPPER
                || liq == 0
        ) {
            revert InvalidPosition();
        }

        isSealed = true;
        sealedPositionId = positionId_;
        emit PositionSealed(positionId_, liq);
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
        uint128 liq = isSealed
            ? IPositionManager(positionManager).getPositionLiquidity(sealedPositionId)
            : 0;
        return (
            address(0),
            token,
            SafetyConstants.V4_TICK_LOWER,
            SafetyConstants.V4_TICK_UPPER,
            liq,
            deployChainId
        );
    }

    /// @inheritdoc ILiquidityAdapter
    function claimFees() external nonReentrant returns (uint256 amount0, uint256 amount1) {
        if (msg.sender != feeDisbursement) revert OnlyFDC();
        if (!isSealed) revert NotSealed();

        uint256 posId = sealedPositionId;
        uint128 liqBefore = IPositionManager(positionManager).getPositionLiquidity(posId);

        uint256 ethBefore = feeDisbursement.balance;
        uint256 tokBefore = IERC20(token).balanceOf(feeDisbursement);

        // Zero-liquidity DECREASE_LIQUIDITY collects accrued fees without reducing principal.
        bytes memory actions = abi.encodePacked(
            // casting to 'uint8' is safe because Actions constants are single-byte opcodes (< 0x20).
            // forge-lint: disable-next-line(unsafe-typecast)
            uint8(Actions.DECREASE_LIQUIDITY),
            // casting to 'uint8' is safe because Actions constants are single-byte opcodes (< 0x20).
            // forge-lint: disable-next-line(unsafe-typecast)
            uint8(Actions.TAKE_PAIR)
        );
        bytes[] memory params = new bytes[](2);
        params[0] = abi.encode(posId, uint256(0), uint128(0), uint128(0), bytes(""));
        params[1] = abi.encode(Currency.wrap(address(0)), Currency.wrap(token), feeDisbursement);

        IPositionManager(positionManager).modifyLiquidities(
            abi.encode(actions, params), block.timestamp
        );

        // Hard post-condition invariants: liquidity unchanged, custody unchanged.
        if (IPositionManager(positionManager).getPositionLiquidity(posId) != liqBefore) {
            revert InvariantViolated();
        }
        if (IERC721(positionManager).ownerOf(posId) != address(this)) {
            revert InvariantViolated();
        }

        amount0 = feeDisbursement.balance - ethBefore;
        amount1 = IERC20(token).balanceOf(feeDisbursement) - tokBefore;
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

        uint256 posId = sealedPositionId;
        uint128 liqBefore = IPositionManager(positionManager).getPositionLiquidity(posId);

        PoolKey memory key = PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: Currency.wrap(token),
            fee: SafetyConstants.V4_POOL_FEE,
            tickSpacing: SafetyConstants.V4_TICK_SPACING,
            hooks: IHooks(hook)
        });
        (uint160 sqrtPriceX96,,,) = IPoolManager(poolManager).getSlot0(key.toId());

        uint128 targetLiq = LiquidityAmounts.getLiquidityForAmounts(
            sqrtPriceX96,
            TickMath.getSqrtPriceAtTick(SafetyConstants.V4_TICK_LOWER),
            TickMath.getSqrtPriceAtTick(SafetyConstants.V4_TICK_UPPER),
            ethAmount,
            tokenAmount
        );
        if (targetLiq < minLiquidity) revert InvalidAmount();

        bool pulled = IERC20(token).transferFrom(feeDisbursement, positionManager, tokenAmount);
        if (!pulled) revert InvalidAmount();

        bytes memory actions = abi.encodePacked(
            // casting to 'uint8' is safe because Actions constants are single-byte opcodes (< 0x20).
            // forge-lint: disable-next-line(unsafe-typecast)
            uint8(Actions.INCREASE_LIQUIDITY),
            // casting to 'uint8' is safe because Actions constants are single-byte opcodes (< 0x20).
            // forge-lint: disable-next-line(unsafe-typecast)
            uint8(Actions.SETTLE),
            // casting to 'uint8' is safe because Actions constants are single-byte opcodes (< 0x20).
            // forge-lint: disable-next-line(unsafe-typecast)
            uint8(Actions.SETTLE),
            // casting to 'uint8' is safe because Actions constants are single-byte opcodes (< 0x20).
            // forge-lint: disable-next-line(unsafe-typecast)
            uint8(Actions.SWEEP),
            // casting to 'uint8' is safe because Actions constants are single-byte opcodes (< 0x20).
            // forge-lint: disable-next-line(unsafe-typecast)
            uint8(Actions.SWEEP)
        );
        bytes[] memory params = new bytes[](5);
        params[0] = abi.encode(
            posId, uint256(targetLiq), _toU128(ethAmount), _toU128(tokenAmount), bytes("")
        );
        params[1] = abi.encode(key.currency0, ActionConstants.OPEN_DELTA, false);
        params[2] = abi.encode(key.currency1, ActionConstants.OPEN_DELTA, false);
        params[3] = abi.encode(key.currency0, feeDisbursement);
        params[4] = abi.encode(key.currency1, feeDisbursement);

        IPositionManager(positionManager).modifyLiquidities{value: ethAmount}(
            abi.encode(actions, params), block.timestamp
        );

        uint128 liqAfter = IPositionManager(positionManager).getPositionLiquidity(posId);
        if (liqAfter < liqBefore + minLiquidity) revert InvariantViolated();
        if (IERC721(positionManager).ownerOf(posId) != address(this)) {
            revert InvariantViolated();
        }
        liquidityAdded = liqAfter - liqBefore;
    }

    /// @dev Safely narrows a uint256 into uint128.
    function _toU128(uint256 value) private pure returns (uint128) {
        if (value > type(uint128).max) revert AmountOverflow();
        // casting to 'uint128' is safe because value is bounded by type(uint128).max above.
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint128(value);
    }
}
