// packages/contracts/src/core/BondingCurve.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {PoolId, PoolIdLibrary} from "@uniswap/v4-core/src/types/PoolId.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {IPositionManager} from "@uniswap/v4-periphery/src/interfaces/IPositionManager.sol";
import {Actions} from "@uniswap/v4-periphery/src/libraries/Actions.sol";
import {ActionConstants} from "@uniswap/v4-periphery/src/libraries/ActionConstants.sol";
import {LiquidityAmounts} from "@uniswap/v4-periphery/src/libraries/LiquidityAmounts.sol";

import {SafetyConstants} from "../libraries/SafetyConstants.sol";
import {CurveMathLib} from "../libraries/CurveMathLib.sol";
import {IBondingCurve} from "../interfaces/IBondingCurve.sol";
import {ISafeSuperToken} from "../interfaces/ISafeSuperToken.sol";
import {ITokenFactory} from "../interfaces/ITokenFactory.sol";
import {ILiquidityAdapter} from "../interfaces/ILiquidityAdapter.sol";
import {IFeeDisbursement} from "../interfaces/IFeeDisbursement.sol";
import {IBoostVault} from "../interfaces/IBoostVault.sol";
import {ICTOGovernor} from "../interfaces/ICTOGovernor.sol";
import {ISafeSuperHook} from "../interfaces/ISafeSuperHook.sol";
import {
    IUniswapV2FactoryMinimal,
    IUniswapV2Router02Minimal
} from "../interfaces/IUniswapV2Minimal.sol";

/// @title BondingCurve
/// @notice Immutable constant-product virtual AMM bonding curve for TheSafe.st v1.1
///         (Whitepaper sections 1.4, 2.6, 10). Supports Micro, Standard, and Deep
///         presets with exact zero-discontinuity atomic graduation into either
///         Uniswap V4 (sealed NFT in UniswapV4Adapter) or Uniswap V2 (same-tx LP
///         burn to 0x...dEaD), with the surplus curve balance atomically burned
///         at graduation. Buys are never paused or closed prior to graduation.
contract BondingCurve is IBondingCurve, ReentrancyGuardTransient {
    using PoolIdLibrary for PoolKey;

    // ------------------------------------------------------------------
    // Errors
    // ------------------------------------------------------------------

    /// @notice Thrown when trading is attempted after graduation.
    error CurveGraduated();
    /// @notice Thrown when trade ETH amount is below the 0.0001 ETH dust floor.
    error BelowDustFloor();
    /// @notice Thrown when a mandatory slippage bound or amount is zero.
    error ZeroAmount();
    /// @notice Thrown when execution output falls below the caller's minOut bound.
    error SlippageExceeded();
    /// @notice Thrown when sell output exceeds ETH held on the curve.
    error InsufficientCurveEth();
    /// @notice Thrown when an ETH transfer fails.
    error EthTransferFailed();
    /// @notice Thrown when an LP amount exceeds uint128 bounds.
    error AmountOverflow();
    /// @notice Thrown when a non-factory caller invokes buyFor.
    error OnlyFactory();
    /// @notice Thrown when claiming pending pull payout with zero balance.
    error NothingToClaim();
    /// @notice Thrown when an unexpected ETH sender triggers receive().
    error UnexpectedEthSender();

    // ------------------------------------------------------------------
    // Events
    // ------------------------------------------------------------------

    /// @notice Emitted when a push ETH payout reverts and is credited for pull withdrawal.
    event PayoutCredited(address indexed recipient, uint256 amount);
    /// @notice Emitted when a credited pull payout is withdrawn.
    event PayoutClaimed(address indexed recipient, uint256 amount);

    // ------------------------------------------------------------------
    // Immutable suite and DEX configuration
    // ------------------------------------------------------------------

    address public immutable factory;
    address public immutable token;
    address public immutable lpAdapter;
    address public immutable feeDisbursement;
    address public immutable treasury;
    address public immutable boostVault;
    address public immutable governor;
    address public immutable platformTreasury;

    address public immutable poolManager;
    address public immutable positionManager;
    address public immutable hook;
    address public immutable v2Factory;
    address public immutable v2Router;
    address public immutable weth;

    SafetyConstants.CurvePreset public immutable preset;
    SafetyConstants.VenueType public immutable venue;
    uint16 public immutable buyCreatorFeeBps;
    uint16 public immutable sellCreatorFeeBps;
    uint256 public immutable graduationTarget;

    // ------------------------------------------------------------------
    // Mutable curve state
    // ------------------------------------------------------------------

    bool public graduated;
    uint256 public virtualEthReserve;
    uint256 public virtualTokenReserve;
    uint256 public ethRaised;

    /// @notice Pull-claimable ETH fallback when a push payout to creator/platform reverts.
    mapping(address => uint256) public pendingPayouts;

    // ------------------------------------------------------------------
    // Constructor (zero arguments for cross-chain CREATE2 parity)
    // ------------------------------------------------------------------

    constructor() {
        SafetyConstants.DeployParams memory p = ITokenFactory(msg.sender).getDeployParams();

        factory = p.factory;
        token = p.token;
        lpAdapter = p.lpAdapter;
        feeDisbursement = p.feeDisbursement;
        treasury = p.treasury;
        boostVault = p.boostVault;
        governor = p.governor;
        platformTreasury = p.platformTreasury;

        poolManager = p.poolManager;
        positionManager = p.positionManager;
        hook = p.hook;
        v2Factory = p.v2Factory;
        v2Router = p.v2Router;
        weth = p.weth;

        preset = p.preset;
        venue = p.venue;
        buyCreatorFeeBps = p.buyCreatorFeeBps;
        sellCreatorFeeBps = p.sellCreatorFeeBps;

        CurveMathLib.PresetParams memory cp = CurveMathLib.getPresetParams(p.preset);
        graduationTarget = cp.graduationEthTarget;
        virtualEthReserve = cp.virtualEth;
        virtualTokenReserve = CurveMathLib.initialVirtualTokens();
    }

    /// @notice Accepts ETH dust returned by Uniswap V2 Router during graduation seeding.
    receive() external payable {
        if (msg.sender != v2Router) revert UnexpectedEthSender();
    }

    // ------------------------------------------------------------------
    // Trading
    // ------------------------------------------------------------------

    /// @inheritdoc IBondingCurve
    function buy(uint256 minTokensOut)
        external
        payable
        nonReentrant
        returns (uint256 tokensOut)
    {
        return _buy(msg.sender, minTokensOut);
    }

    /// @inheritdoc IBondingCurve
    function buyFor(address recipient, uint256 minTokensOut)
        external
        payable
        nonReentrant
        returns (uint256 tokensOut)
    {
        if (msg.sender != factory) revert OnlyFactory();
        if (recipient == address(0)) revert ZeroAmount();
        return _buy(recipient, minTokensOut);
    }

    /// @dev Shared buy implementation used by buy() and factory-only atomic initial buyFor().
    function _buy(address recipient, uint256 minTokensOut) private returns (uint256 tokensOut) {
        if (graduated) revert CurveGraduated();
        if (msg.value < SafetyConstants.MIN_TRADE_ETH) revert BelowDustFloor();
        if (minTokensOut == 0) revert ZeroAmount();

        uint256 ethNeeded = graduationTarget - ethRaised;
        uint256 totalEthFeeBps = SafetyConstants.PLATFORM_FEE_BPS
            + SafetyConstants.LIQUIDITY_FEE_BPS
            + SafetyConstants.HOLDER_BOOST_FEE_BPS
            + uint256(buyCreatorFeeBps);

        uint256 grossUsed = msg.value;
        uint256 estNet = grossUsed - (grossUsed * totalEthFeeBps) / SafetyConstants.BPS_DENOMINATOR;
        if (estNet > ethNeeded) {
            grossUsed = Math.mulDiv(
                ethNeeded,
                SafetyConstants.BPS_DENOMINATOR,
                SafetyConstants.BPS_DENOMINATOR - totalEthFeeBps,
                Math.Rounding.Ceil
            );
            if (grossUsed > msg.value) grossUsed = msg.value;
        }

        (
            uint256 platEth,
            uint256 t1Eth,
            uint256 creatorBoostEth,
            uint256 polEth,
            uint256 holderBoostEth,
            uint256 creatorEth,
            uint256 totalFees
        ) = _computeEthFees(grossUsed, uint256(buyCreatorFeeBps));

        uint256 netEth = grossUsed - totalFees;
        uint256 excessRefund = msg.value - grossUsed;
        if (netEth > ethNeeded) {
            excessRefund += netEth - ethNeeded;
            netEth = ethNeeded;
        }

        CurveMathLib.Quote memory q =
            CurveMathLib.quoteBuy(virtualEthReserve, virtualTokenReserve, netEth);

        uint256 burnTokens =
            (q.amountOut * SafetyConstants.BURN_FEE_BPS) / SafetyConstants.BPS_DENOMINATOR;
        tokensOut = q.amountOut - burnTokens;
        if (tokensOut < minTokensOut) revert SlippageExceeded();

        virtualEthReserve += netEth;
        virtualTokenReserve -= q.amountOut;
        ethRaised += netEth;

        _routeEthFees(platEth, t1Eth, creatorBoostEth, polEth, holderBoostEth, creatorEth);

        if (burnTokens > 0) {
            ISafeSuperToken(token).burnFromProtocol(burnTokens);
        }
        bool transferred = ISafeSuperToken(token).transfer(recipient, tokensOut);
        if (!transferred) revert SlippageExceeded();

        emit BuyExecuted(recipient, grossUsed, q.amountOut, q.impactBps);

        if (ethRaised >= graduationTarget) {
            _graduate();
        }

        if (excessRefund > 0) {
            (bool ok,) = recipient.call{value: excessRefund}("");
            if (!ok) revert EthTransferFailed();
        }
    }

    /// @inheritdoc IBondingCurve
    function sell(uint256 tokenAmount, uint256 minEthOut)
        external
        nonReentrant
        returns (uint256 netEthOut)
    {
        if (graduated) revert CurveGraduated();
        if (tokenAmount == 0 || minEthOut == 0) revert ZeroAmount();

        bool pulled = ISafeSuperToken(token).transferFrom(msg.sender, address(this), tokenAmount);
        if (!pulled) revert ZeroAmount();

        uint256 burnTokens =
            (tokenAmount * SafetyConstants.BURN_FEE_BPS) / SafetyConstants.BPS_DENOMINATOR;
        uint256 tokensIntoCurve = tokenAmount - burnTokens;
        if (burnTokens > 0) {
            ISafeSuperToken(token).burnFromProtocol(burnTokens);
        }

        CurveMathLib.Quote memory q =
            CurveMathLib.quoteSell(virtualEthReserve, virtualTokenReserve, tokensIntoCurve);
        if (q.amountOut < SafetyConstants.MIN_TRADE_ETH) revert BelowDustFloor();
        if (q.amountOut > ethRaised) revert InsufficientCurveEth();

        virtualEthReserve -= q.amountOut;
        virtualTokenReserve += tokensIntoCurve;
        ethRaised -= q.amountOut;

        (
            uint256 platEth,
            uint256 t1Eth,
            uint256 creatorBoostEth,
            uint256 polEth,
            uint256 holderBoostEth,
            uint256 creatorEth,
            uint256 totalFees
        ) = _computeEthFees(q.amountOut, uint256(sellCreatorFeeBps));
        netEthOut = q.amountOut - totalFees;
        if (netEthOut < minEthOut) revert SlippageExceeded();

        _routeEthFees(platEth, t1Eth, creatorBoostEth, polEth, holderBoostEth, creatorEth);

        emit SellExecuted(msg.sender, tokenAmount, q.amountOut, q.impactBps);

        (bool ok,) = msg.sender.call{value: netEthOut}("");
        if (!ok) revert EthTransferFailed();
    }

    /// @notice Withdraws any pull-credited ETH payout if a push payout previously reverted.
    function claimPendingPayout() external nonReentrant {
        uint256 amount = pendingPayouts[msg.sender];
        if (amount == 0) revert NothingToClaim();
        pendingPayouts[msg.sender] = 0;
        emit PayoutClaimed(msg.sender, amount);
        (bool ok,) = msg.sender.call{value: amount}("");
        if (!ok) revert EthTransferFailed();
    }

    // ------------------------------------------------------------------
    // Fee routing
    // ------------------------------------------------------------------

    /// @dev Computes exact ETH fee split across platform, T1, creator boost, POL, holder boost, and creator.
    function _computeEthFees(uint256 grossEth, uint256 creatorBps)
        private
        view
        returns (
            uint256 platEth,
            uint256 t1Eth,
            uint256 creatorBoostEth,
            uint256 polEth,
            uint256 holderBoostEth,
            uint256 creatorEth,
            uint256 totalFees
        )
    {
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

        platEth = (grossEth * platBps) / SafetyConstants.BPS_DENOMINATOR;
        t1Eth = (grossEth * t1Bps) / SafetyConstants.BPS_DENOMINATOR;
        creatorBoostEth = (grossEth * creatorBoostBps) / SafetyConstants.BPS_DENOMINATOR;
        polEth = (grossEth * SafetyConstants.LIQUIDITY_FEE_BPS) / SafetyConstants.BPS_DENOMINATOR;
        holderBoostEth =
            (grossEth * SafetyConstants.HOLDER_BOOST_FEE_BPS) / SafetyConstants.BPS_DENOMINATOR;
        creatorEth = (grossEth * creatorBps) / SafetyConstants.BPS_DENOMINATOR;

        totalFees = platEth + t1Eth + creatorBoostEth + polEth + holderBoostEth + creatorEth;
    }

    /// @dev Routes previously computed ETH fees after state updates (CEI).
    function _routeEthFees(
        uint256 platEth,
        uint256 t1Eth,
        uint256 creatorBoostEth,
        uint256 polEth,
        uint256 holderBoostEth,
        uint256 creatorEth
    ) private {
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

    // ------------------------------------------------------------------
    // Atomic graduation
    // ------------------------------------------------------------------

    /// @dev Atomically graduates curve reserves into sealed V4 or burned V2
    ///      liquidity: at most lpMigrationTokens seed the DEX, and any excess
    ///      curve balance is atomically burned at graduation.
    function _graduate() private {
        graduated = true;

        CurveMathLib.PresetParams memory cp = CurveMathLib.getPresetParams(preset);
        uint256 ethForLp = ethRaised;
        uint256 curveBal = ISafeSuperToken(token).balanceOf(address(this));
        uint256 tokensForLp = curveBal > cp.lpMigrationTokens ? cp.lpMigrationTokens : curveBal;
        uint256 gradBurn = curveBal - tokensForLp;
        if (gradBurn > 0) {
            ISafeSuperToken(token).burnFromProtocol(gradBurn);
        }
        uint160 sqrtPriceX96 = CurveMathLib.computeGraduationSqrtPriceX96(ethForLp, tokensForLp);

        if (venue == SafetyConstants.VenueType.UniswapV4) {
            _graduateV4(ethForLp, tokensForLp, sqrtPriceX96);
        } else {
            _graduateV2(ethForLp, tokensForLp);
        }

        emit Graduated(ethForLp, sqrtPriceX96);
    }

    /// @dev Initializes V4 pool, mints full-range sealed NFT into UniswapV4Adapter, and notifies suite.
    function _graduateV4(uint256 ethForLp, uint256 tokensForLp, uint160 sqrtPriceX96) private {
        PoolKey memory key = PoolKey({
            currency0: Currency.wrap(address(0)),
            currency1: Currency.wrap(token),
            fee: SafetyConstants.V4_POOL_FEE,
            tickSpacing: SafetyConstants.V4_TICK_SPACING,
            hooks: IHooks(hook)
        });

        ISafeSuperHook(hook).registerPool(PoolId.unwrap(key.toId()), token);
        // forge-lint: disable-next-line(unused-return)
        IPoolManager(poolManager).initialize(key, sqrtPriceX96);

        uint128 liquidity = LiquidityAmounts.getLiquidityForAmounts(
            sqrtPriceX96,
            TickMath.getSqrtPriceAtTick(SafetyConstants.V4_TICK_LOWER),
            TickMath.getSqrtPriceAtTick(SafetyConstants.V4_TICK_UPPER),
            ethForLp,
            tokensForLp
        );
        if (liquidity == 0) revert ZeroAmount();

        uint256 positionId = IPositionManager(positionManager).nextTokenId();
        bool sent = ISafeSuperToken(token).transfer(positionManager, tokensForLp);
        if (!sent) revert ZeroAmount();

        bytes memory actions = abi.encodePacked(
            uint8(Actions.MINT_POSITION),
            uint8(Actions.SETTLE),
            uint8(Actions.SETTLE),
            uint8(Actions.SWEEP),
            uint8(Actions.SWEEP)
        );
        bytes[] memory params = new bytes[](5);
        params[0] = abi.encode(
            key,
            SafetyConstants.V4_TICK_LOWER,
            SafetyConstants.V4_TICK_UPPER,
            uint256(liquidity),
            _toU128(ethForLp),
            _toU128(tokensForLp),
            lpAdapter,
            bytes("")
        );
        params[1] = abi.encode(key.currency0, ActionConstants.OPEN_DELTA, false);
        params[2] = abi.encode(key.currency1, ActionConstants.OPEN_DELTA, false);
        params[3] = abi.encode(key.currency0, treasury);
        params[4] = abi.encode(key.currency1, SafetyConstants.DEAD_ADDRESS);

        IPositionManager(positionManager).modifyLiquidities{value: ethForLp}(
            abi.encode(actions, params), block.timestamp
        );

        ILiquidityAdapter(lpAdapter).deposit(positionId);
        ISafeSuperToken(token).notifyGraduation(poolManager);
        IFeeDisbursement(feeDisbursement).onGraduated();
    }

    /// @dev Creates V2 pair, mints LP directly to 0x...dEaD in same tx, and notifies suite.
    function _graduateV2(uint256 ethForLp, uint256 tokensForLp) private {
        address pair = IUniswapV2FactoryMinimal(v2Factory).getPair(token, weth);
        if (pair == address(0)) {
            pair = IUniswapV2FactoryMinimal(v2Factory).createPair(token, weth);
        }

        ISafeSuperToken(token).notifyGraduation(pair);

        bool approved = IERC20(token).approve(v2Router, tokensForLp);
        if (!approved) revert ZeroAmount();

        (, uint256 ethUsed,) = IUniswapV2Router02Minimal(v2Router).addLiquidityETH{value: ethForLp}(
            token,
            tokensForLp,
            (tokensForLp * 99) / 100,
            (ethForLp * 99) / 100,
            SafetyConstants.DEAD_ADDRESS,
            block.timestamp
        );

        // Route any unspent ETH dust to T1 treasury and burn any leftover token dust.
        if (ethForLp > ethUsed) {
            (bool okDust,) = treasury.call{value: ethForLp - ethUsed}("");
            if (!okDust) revert EthTransferFailed();
        }
        uint256 leftoverTokens = ISafeSuperToken(token).balanceOf(address(this));
        if (leftoverTokens > 0) {
            ISafeSuperToken(token).burnFromProtocol(leftoverTokens);
        }

        ILiquidityAdapter(lpAdapter).deposit(0);
        IFeeDisbursement(feeDisbursement).onGraduated();
    }

    /// @dev Safely narrows a uint256 into uint128.
    function _toU128(uint256 value) private pure returns (uint128) {
        if (value > type(uint128).max) revert AmountOverflow();
        // casting to 'uint128' is safe because value is bounded by the check above.
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint128(value);
    }
}
