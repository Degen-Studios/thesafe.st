// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

interface ILiquidityAdapter {
    function swapTokensForPair(
        address tokenAddress,
        address pairAddress,
        uint256 tokenAmount
    ) external returns (uint256 amountPairedReceived);

    function addLiquidity(
        address tokenAddress,
        address pairAddress,
        uint256 tokenAmount,
        uint256 pairAmount,
        address recipient
    ) external returns (uint256 liquidityCreated);

    function compoundFees() external;
}
