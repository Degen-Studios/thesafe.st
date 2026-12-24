// packages/contracts/src/interfaces/IUniswapV2Minimal.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title IUniswapV2FactoryMinimal
/// @notice Minimal Uniswap V2-style factory surface consumed by the V2 fallback
///         venue. Only pair lookup, pair creation, and the fee recipient are
///         exposed; nothing here grants administrative control over the venue.
///         Signatures match the standard Uniswap V2 factory ABI exactly.
interface IUniswapV2FactoryMinimal {
    /// @notice Returns the pair address for a token pair (zero when unused).
    /// @param tokenA One token of the pair.
    /// @param tokenB The other token of the pair.
    /// @return The pair address.
    function getPair(address tokenA, address tokenB) external view returns (address);

    /// @notice Creates a pair for two tokens (idempotent per pair).
    /// @param tokenA One token of the pair.
    /// @param tokenB The other token of the pair.
    /// @return The pair address.
    function createPair(address tokenA, address tokenB) external returns (address);

    /// @notice Returns the factory fee recipient (set at deployment, immutable).
    /// @return The fee-to address.
    function feeTo() external view returns (address);
}

/// @title IUniswapV2PairMinimal
/// @notice Minimal Uniswap V2-style pair surface: token identity, reserves, LP
///         bookkeeping, and swaps used by the fallback adapter. Signatures
///         match the standard Uniswap V2 pair ABI exactly.
interface IUniswapV2PairMinimal {
    /// @notice Returns the sorted-lower token of the pair.
    /// @return The token0 address.
    function token0() external view returns (address);

    /// @notice Returns the sorted-higher token of the pair.
    /// @return The token1 address.
    function token1() external view returns (address);

    /// @notice Returns the current stored reserves.
    /// @return reserve0 Token0 reserve.
    /// @return reserve1 Token1 reserve.
    /// @return blockTimestampLast Last reserve update timestamp.
    function getReserves() external view returns (uint112 reserve0, uint112 reserve1, uint32 blockTimestampLast);

    /// @notice Returns the total LP supply.
    /// @return The total supply of LP tokens.
    function totalSupply() external view returns (uint256);

    /// @notice Returns the LP balance of an account.
    /// @param account The LP holder.
    /// @return The LP balance.
    function balanceOf(address account) external view returns (uint256);

    /// @notice Transfers LP tokens to a recipient.
    /// @param to The LP recipient.
    /// @param amount The LP amount to transfer.
    /// @return True on success.
    function transfer(address to, uint256 amount) external returns (bool);

    /// @notice Mints LP to a recipient (same-tx add-liquidity).
    /// @param to The LP recipient.
    /// @return The amount of LP minted.
    function mint(address to) external returns (uint256);

    /// @notice Swaps raw token amounts out of the pair (router-driven).
    /// @param amount0Out Token0 amount sent out.
    /// @param amount1Out Token1 amount sent out.
    /// @param to The output recipient.
    /// @param data Optional callback payload (unused by this protocol).
    function swap(uint256 amount0Out, uint256 amount1Out, address to, bytes calldata data) external;
}

/// @title IUniswapV2Router02Minimal
/// @notice Minimal Uniswap V2-style router surface for the fallback venue:
///         seeding and slippage-protected fee-on-transfer swaps only.
///         Signatures match the standard Uniswap V2 Router02 ABI exactly.
interface IUniswapV2Router02Minimal {
    /// @notice Returns the factory used by the router.
    /// @return The factory address.
    function factory() external view returns (address);

    /// @notice Returns the router's WETH.
    /// @return The WETH address.
    function WETH() external view returns (address);

    /// @notice Adds ETH paired liquidity for a recipient (used with
    ///         DEAD_ADDRESS for same-tx add-and-burn seeding).
    /// @param token The token side.
    /// @param amountTokenDesired Desired token amount.
    /// @param amountTokenMin Minimum token in (slippage guard).
    /// @param amountETHMin Minimum ETH in (slippage guard).
    /// @param to The LP recipient.
    /// @param deadline The transaction deadline timestamp.
    /// @return amountToken Token used.
    /// @return amountETH ETH used.
    /// @return liquidity LP minted.
    function addLiquidityETH(
        address token,
        uint256 amountTokenDesired,
        uint256 amountTokenMin,
        uint256 amountETHMin,
        address to,
        uint256 deadline
    ) external payable returns (uint256 amountToken, uint256 amountETH, uint256 liquidity);

    /// @notice Swaps exact tokens for ETH along a path, tolerant of
    ///         fee-on-transfer tokens (no exact-output guarantee).
    /// @param amountIn Exact input amount.
    /// @param amountOutMin Minimum ETH out (slippage guard).
    /// @param path The swap path ending in WETH.
    /// @param to The ETH recipient.
    /// @param deadline The transaction deadline timestamp.
    function swapExactTokensForETHSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external;

    /// @notice Swaps exact ETH for tokens along a path, tolerant of
    ///         fee-on-transfer tokens (no exact-output guarantee).
    /// @param amountOutMin Minimum tokens out (slippage guard).
    /// @param path The swap path starting in WETH.
    /// @param to The token recipient.
    /// @param deadline The transaction deadline timestamp.
    function swapExactETHForTokensSupportingFeeOnTransferTokens(
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external payable;

    /// @notice Returns the expected amount chain for an input along a path.
    /// @param amountIn The input amount.
    /// @param path The swap path.
    /// @return amounts The full amount chain.
    function getAmountsOut(uint256 amountIn, address[] calldata path)
        external
        view
        returns (uint256[] memory amounts);
}