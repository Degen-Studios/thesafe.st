// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

interface ICrossChainMinter {
    function crosschainMint(address _to, uint256 _amount) external;
    function crosschainBurn(address _from, uint256 _amount) external;
}
