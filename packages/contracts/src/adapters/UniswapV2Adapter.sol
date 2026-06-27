// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ILiquidityAdapter} from "../interfaces/ILiquidityAdapter.sol";

interface IUniswapV2Router02 {
    function swapExactTokensForTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external returns (uint256[] memory amounts);

    function addLiquidity(
        address tokenA,
        address tokenB,
        uint256 amountADesired,
        uint256 amountBDesired,
        uint256 amountAMin,
        uint256 amountBMin,
        address to,
        uint256 deadline
    ) external returns (uint256 amountA, uint256 amountB, uint256 liquidity);
}

contract UniswapV2Adapter is ILiquidityAdapter {
    address public immutable ROUTER;

    constructor(address _router) {
        ROUTER = _router;
    }

    function swapTokensForPair(
        address tokenAddress,
        address pairAddress,
        uint256 tokenAmount
    ) external override returns (uint256 amountPairedReceived) {
        IERC20(tokenAddress).transferFrom(msg.sender, address(this), tokenAmount);
        IERC20(tokenAddress).approve(ROUTER, tokenAmount);

        address[] memory path = new address[](2);
        path[0] = tokenAddress;
        path[1] = pairAddress;

        uint256[] memory amounts = IUniswapV2Router02(ROUTER).swapExactTokensForTokens(
            tokenAmount,
            0,
            path,
            msg.sender,
            block.timestamp
        );
        return amounts[1];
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

        IERC20(tokenAddress).approve(ROUTER, tokenAmount);
        IERC20(pairAddress).approve(ROUTER, pairAmount);

        (,, liquidityCreated) = IUniswapV2Router02(ROUTER).addLiquidity(
            tokenAddress,
            pairAddress,
            tokenAmount,
            pairAmount,
            0, 0,
            recipient,
            block.timestamp
        );
    }

    function compoundFees() external override {}
}
