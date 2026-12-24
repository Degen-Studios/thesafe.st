// packages/contracts/src/interfaces/ILiquidityAdapter.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title ILiquidityAdapter
/// @notice Normative narrow interface for TheSafe.st sealed LP adapters
///         (Whitepaper sections 4.5 and 4.7).
///
///         The interface intentionally exposes ONLY deposit, position
///         introspection, fee claiming, and paired add-liquidity. It must NEVER
///         expose withdraw, removeLiquidity, decreaseLiquidity (external), NFT
///         transfers, ownership transfer, upgradeTo, reposition, migrate, sweep,
///         rescueTokens, emergencyWithdraw, compoundFees, or pause. Any adapter
///         implementation sticking to this surface keeps sealed liquidity
///         non-withdrawable by construction.
interface ILiquidityAdapter {
    /// @notice Deposits (seals) the single managed position. Called once at
    ///         graduation by the bonding curve; permanently binds the position.
    /// @param positionId The position NFT identifier to seal.
    function deposit(uint256 positionId) external;

    /// @notice Returns the sealed position's immutable geometry.
    /// @return token0 Pool token0 (native ETH wrapped).
    /// @return token1 Pool token1 (the SafeSuperToken).
    /// @return tickLower Sealed position lower tick.
    /// @return tickUpper Sealed position upper tick.
    /// @return liquidity Current position liquidity.
    /// @return chainId The chain the adapter operates on.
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
        );

    /// @notice Claims accrued position fees and delivers them to the caller
    ///         (FDC only in implementations). Never removes liquidity.
    /// @return amount0 Fee amount in token0.
    /// @return amount1 Fee amount in token1.
    function claimFees() external returns (uint256 amount0, uint256 amount1);

    /// @notice Adds paired liquidity to the sealed position (FDC only),
    ///         deposit-only: ticks never change and liquidity never decreases.
    /// @param ethAmount Token0 (ETH) amount to add.
    /// @param tokenAmount Token1 (token) amount to add.
    /// @param minLiquidity Minimum liquidity that must be added (must be > 0).
    /// @return liquidityAdded Liquidity added to the position.
    function addLiquidity(
        uint256 ethAmount,
        uint256 tokenAmount,
        uint128 minLiquidity
    ) external payable returns (uint128 liquidityAdded);
}