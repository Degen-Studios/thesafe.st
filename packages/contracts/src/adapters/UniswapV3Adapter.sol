// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ILiquidityAdapter} from "../interfaces/ILiquidityAdapter.sol";

interface ISwapRouter {
    struct ExactInputSingleParams {
        address tokenIn;
        address tokenOut;
        uint24 fee;
        address recipient;
        uint256 deadline;
        uint256 amountIn;
        uint256 amountOutMinimum;
        uint160 sqrtPriceLimitX96;
    }
    function exactInputSingle(ExactInputSingleParams calldata params) external payable returns (uint256 amountOut);
}

interface INonfungiblePositionManager {
    struct MintParams {
        address token0;
        address token1;
        uint24 fee;
        int24 tickLower;
        int24 tickUpper;
        uint256 amount0Desired;
        uint256 amount1Desired;
        uint256 amount0Min;
        uint256 amount1Min;
        address recipient;
        uint256 deadline;
    }
    function mint(MintParams calldata params) external payable returns (uint256 tokenId, uint128 liquidity, uint256 amount0, uint256 amount1);

    struct CollectParams {
        uint256 tokenId;
        address recipient;
        uint128 amount0Max;
        uint128 amount1Max;
    }
    function collect(CollectParams calldata params) external payable returns (uint256 amount0, uint256 amount1);

    struct IncreaseLiquidityParams {
        uint256 tokenId;
        uint256 amount0Desired;
        uint256 amount1Desired;
        uint256 amount0Min;
        uint256 amount1Min;
        uint256 deadline;
    }
    function increaseLiquidity(IncreaseLiquidityParams calldata params) external payable returns (uint128 liquidity, uint256 amount0, uint256 amount1);
}

contract UniswapV3Adapter is ILiquidityAdapter {
    address public immutable ROUTER;
    address public immutable POSITION_MANAGER;

    uint24 public constant POOL_FEE = 3000;
    int24 public constant TICK_LOWER = -887220;
    int24 public constant TICK_UPPER = 887220;

    mapping(address => uint256) public tokenToNftId;

    constructor(address _router, address _positionManager) {
        ROUTER = _router;
        POSITION_MANAGER = _positionManager;
    }

    function swapTokensForPair(
        address tokenAddress,
        address pairAddress,
        uint256 tokenAmount
    ) external override returns (uint256 amountPairedReceived) {
        IERC20(tokenAddress).transferFrom(msg.sender, address(this), tokenAmount);
        IERC20(tokenAddress).approve(ROUTER, tokenAmount);

        ISwapRouter.ExactInputSingleParams memory params = ISwapRouter.ExactInputSingleParams({
            tokenIn: tokenAddress,
            tokenOut: pairAddress,
            fee: POOL_FEE,
            recipient: msg.sender,
            deadline: block.timestamp,
            amountIn: tokenAmount,
            amountOutMinimum: 0,
            sqrtPriceLimitX96: 0
        });

        return ISwapRouter(ROUTER).exactInputSingle(params);
    }

    function addLiquidity(
        address tokenAddress,
        address pairAddress,
        uint256 tokenAmount,
        uint256 pairAmount,
        address recipient
    ) external override returns (uint256 liquidityCreated) {
        IERC20(tokenAddress).transferFrom(msg.sender, address(this), tokenAmount);
        IERC20(pairAddress).transferFrom(msg.sender, address(this), pairAmount);

        IERC20(tokenAddress).approve(POSITION_MANAGER, tokenAmount);
        IERC20(pairAddress).approve(POSITION_MANAGER, pairAmount);

        (address token0, address token1) = tokenAddress < pairAddress
            ? (tokenAddress, pairAddress)
            : (pairAddress, tokenAddress);

        (uint256 amount0, uint256 amount1) = tokenAddress < pairAddress
            ? (tokenAmount, pairAmount)
            : (pairAmount, tokenAmount);

        address actualRecipient = recipient == address(0) ? address(this) : recipient;

        INonfungiblePositionManager.MintParams memory params = INonfungiblePositionManager.MintParams({
            token0: token0,
            token1: token1,
            fee: POOL_FEE,
            tickLower: TICK_LOWER,
            tickUpper: TICK_UPPER,
            amount0Desired: amount0,
            amount1Desired: amount1,
            amount0Min: 0,
            amount1Min: 0,
            recipient: actualRecipient,
            deadline: block.timestamp
        });

        (uint256 tokenId, uint128 liquidity,,) = INonfungiblePositionManager(POSITION_MANAGER).mint(params);

        if (actualRecipient == address(this)) {
            tokenToNftId[tokenAddress] = tokenId;
        }

        return uint256(liquidity);
    }

    function compoundFees() external override {
        address tokenAddress = msg.sender;
        uint256 tokenId = tokenToNftId[tokenAddress];

        if (tokenId == 0) return;

        INonfungiblePositionManager.CollectParams memory collectParams = INonfungiblePositionManager.CollectParams({
            tokenId: tokenId,
            recipient: address(this),
            amount0Max: type(uint128).max,
            amount1Max: type(uint128).max
        });

        (uint256 collected0, uint256 collected1) = INonfungiblePositionManager(POSITION_MANAGER).collect(collectParams);

        if (collected0 > 0 || collected1 > 0) {
            IERC20(ISwapRouter(ROUTER).exactInputSingle(ISwapRouter.ExactInputSingleParams({
                tokenIn: address(0),
                tokenOut: address(0),
                fee: 0,
                recipient: address(this),
                deadline: 0,
                amountIn: 0,
                amountOutMinimum: 0,
                sqrtPriceLimitX96: 0
            })));

            INonfungiblePositionManager.IncreaseLiquidityParams memory increaseParams = INonfungiblePositionManager.IncreaseLiquidityParams({
                tokenId: tokenId,
                amount0Desired: collected0,
                amount1Desired: collected1,
                amount0Min: 0,
                amount1Min: 0,
                deadline: block.timestamp
            });

            INonfungiblePositionManager(POSITION_MANAGER).increaseLiquidity(increaseParams);
        }
    }
}
