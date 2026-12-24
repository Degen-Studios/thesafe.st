// packages/contracts/src/interfaces/IBondingCurve.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title IBondingCurve
/// @notice Interface for the immutable constant-product virtual AMM bonding
///         curve (Whitepaper sections 1.4, 2.6, 10). Buys are never closed,
///         paused, or blocked by any protocol mechanism; only buy size is capped.
interface IBondingCurve {
    // ------------------------------------------------------------------
    // Events
    // ------------------------------------------------------------------

    /// @notice Emitted on every successful curve buy.
    /// @param buyer The buyer wallet.
    /// @param ethIn Gross ETH input.
    /// @param tokensOut Tokens issued before burn.
    /// @param impactBps Spot price impact of the trade.
    event BuyExecuted(address indexed buyer, uint256 ethIn, uint256 tokensOut, uint256 impactBps)
        ;

    /// @notice Emitted on every successful curve sell.
    /// @param seller The seller wallet.
    /// @param tokensIn Tokens sold.
    /// @param ethOut Gross ETH output.
    /// @param impactBps Spot price impact of the trade.
    event SellExecuted(address indexed seller, uint256 tokensIn, uint256 ethOut, uint256 impactBps)
        ;

    /// @notice Emitted once when the curve reaches its ETH target and graduates
    ///         atomically into the chosen DEX venue.
    /// @param ethRaised Net ETH raised at graduation.
    /// @param sqrtPriceX96 The exact graduation sqrt price used for seeding.
    event Graduated(uint256 ethRaised, uint160 sqrtPriceX96);

    // ------------------------------------------------------------------
    // Trading
    // ------------------------------------------------------------------

    /// @notice Buys tokens on the curve. Never blocked by protocol mechanisms;
    ///         subject only to the frozen size caps (opening phase tx/block/
    ///         wallet caps, 3% impact cap, dust floor).
    /// @param minTokensOut Minimum tokens the buyer accepts (must be > 0).
    /// @return tokensOut Tokens issued (after the direct burn share).
    function buy(uint256 minTokensOut) external payable returns (uint256 tokensOut);

    /// @notice Factory-only atomic initial buy executed during TokenFactory.launchToken
    ///         when the launcher supplies ETH in the launch transaction. Still enforces
    ///         all opening-phase caps, impact caps, and lockups on `recipient`.
    /// @param recipient The launch deployer receiving the bought tokens.
    /// @param minTokensOut Minimum tokens accepted (must be > 0).
    /// @return tokensOut Tokens issued (after the direct burn share).
    function buyFor(address recipient, uint256 minTokensOut)
        external
        payable
        returns (uint256 tokensOut);

    /// @notice Sells tokens back into the curve, respecting lot lock/ramp rules
    ///         enforced by the SafeSuperToken.
    /// @param tokenAmount Tokens sold.
    /// @param minEthOut Minimum ETH the seller accepts (must be > 0).
    /// @return ethOut Gross ETH output before fees.
    function sell(uint256 tokenAmount, uint256 minEthOut) external returns (uint256 ethOut);

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @notice Returns true once the curve has graduated.
    function graduated() external view returns (bool);

    /// @notice Returns the current virtual ETH reserve X.
    function virtualEthReserve() external view returns (uint256);

    /// @notice Returns the current virtual token reserve Y.
    function virtualTokenReserve() external view returns (uint256);

    /// @notice Returns the ETH raised so far toward the graduation target.
    function ethRaised() external view returns (uint256);

    /// @notice Returns the graduation ETH target for this curve's preset.
    function graduationTarget() external view returns (uint256);
}