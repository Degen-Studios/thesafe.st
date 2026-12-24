// packages/contracts/src/libraries/BlockNumberLib.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title BlockNumberLib
/// @notice Chain-aware block number helper (Whitepaper sections 2.5 and 8.0).
///         On Robinhood Chain (Arbitrum Nitro, chain id 4663) protocol "block"
///         accounting must use the sequencer block number from ArbSys so that
///         per-block caps mean the same thing as on Base. Every other admitted
///         chain uses plain block.number.
interface IArbSys {
    function arbBlockNumber() external view returns (uint256);
}

library BlockNumberLib {
    /// @notice ArbSys precompile address.
    address internal constant ARBSYS = address(0x64);
    /// @notice Robinhood Chain id (Arbitrum Nitro based).
    uint256 internal constant ROBINHOOD_CHAIN_ID = 4663;

    /// @notice Returns the current chain block number using the correct source
    ///         for the executing chain. Never reverts on admitted chains.
    /// @return Current block number.
    function currentBlock() internal view returns (uint256) {
        if (block.chainid == ROBINHOOD_CHAIN_ID) {
            return IArbSys(ARBSYS).arbBlockNumber();
        }
        return block.number;
    }
}