// packages/contracts/test/mocks/V4SwapHelper.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {IPoolManager} from "@uniswap/v4-core/src/interfaces/IPoolManager.sol";
import {IUnlockCallback} from "@uniswap/v4-core/src/interfaces/callback/IUnlockCallback.sol";
import {TickMath} from "@uniswap/v4-core/src/libraries/TickMath.sol";
import {PoolKey} from "@uniswap/v4-core/src/types/PoolKey.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {BalanceDelta} from "@uniswap/v4-core/src/types/BalanceDelta.sol";
import {SwapParams} from "@uniswap/v4-core/src/types/PoolOperation.sol";

/// @title V4SwapHelper
/// @notice Test swap router executing exact-in and exact-out buys and sells
///         against the real Uniswap V4 PoolManager, settling directly between
///         the trader and PoolManager (matching Uniswap V4 Universal Router).
contract V4SwapHelper is IUnlockCallback {
    IPoolManager public immutable poolManager;

    enum Mode {
        BuyExactEth,
        BuyExactTokens,
        SellExactTokens,
        SellForExactEth
    }

    struct CallbackData {
        Mode mode;
        PoolKey key;
        address trader;
        address recipient;
        uint256 amount;
        uint256 limit;
    }

    constructor(IPoolManager poolManager_) {
        poolManager = poolManager_;
    }

    receive() external payable {}

    /// @notice Exact-input ETH -> Token buy on V4.
    function buyExactEth(PoolKey calldata key, uint256 minTokensOut, address recipient)
        external
        payable
        returns (uint256 tokensOut)
    {
        bytes memory res = poolManager.unlock(
            abi.encode(
                CallbackData({
                    mode: Mode.BuyExactEth,
                    key: key,
                    trader: msg.sender,
                    recipient: recipient,
                    amount: msg.value,
                    limit: minTokensOut
                })
            )
        );
        tokensOut = abi.decode(res, (uint256));
    }

    /// @notice Exact-output ETH -> Token buy on V4.
    function buyExactTokens(PoolKey calldata key, uint256 exactTokensOut, address recipient)
        external
        payable
        returns (uint256 ethSpent)
    {
        bytes memory res = poolManager.unlock(
            abi.encode(
                CallbackData({
                    mode: Mode.BuyExactTokens,
                    key: key,
                    trader: msg.sender,
                    recipient: recipient,
                    amount: exactTokensOut,
                    limit: msg.value
                })
            )
        );
        ethSpent = abi.decode(res, (uint256));
        if (msg.value > ethSpent) {
            (bool ok,) = msg.sender.call{value: msg.value - ethSpent}("");
            require(ok, "REFUND_FAIL");
        }
    }

    /// @notice Exact-input Token -> ETH sell on V4.
    function sellExactTokens(
        PoolKey calldata key,
        uint256 tokenAmount,
        uint256 minEthOut,
        address recipient
    ) external returns (uint256 ethOut) {
        bytes memory res = poolManager.unlock(
            abi.encode(
                CallbackData({
                    mode: Mode.SellExactTokens,
                    key: key,
                    trader: msg.sender,
                    recipient: recipient,
                    amount: tokenAmount,
                    limit: minEthOut
                })
            )
        );
        ethOut = abi.decode(res, (uint256));
    }

    /// @notice Exact-output Token -> ETH sell on V4.
    function sellForExactEth(
        PoolKey calldata key,
        uint256 exactEthOut,
        uint256 maxTokensIn,
        address recipient
    ) external returns (uint256 tokensSpent) {
        bytes memory res = poolManager.unlock(
            abi.encode(
                CallbackData({
                    mode: Mode.SellForExactEth,
                    key: key,
                    trader: msg.sender,
                    recipient: recipient,
                    amount: exactEthOut,
                    limit: maxTokensIn
                })
            )
        );
        tokensSpent = abi.decode(res, (uint256));
    }

    function unlockCallback(bytes calldata data) external returns (bytes memory) {
        require(msg.sender == address(poolManager), "ONLY_PM");
        CallbackData memory cb = abi.decode(data, (CallbackData));

        if (cb.mode == Mode.BuyExactEth) {
            return _buyExactEth(cb);
        }
        if (cb.mode == Mode.BuyExactTokens) {
            return _buyExactTokens(cb);
        }
        if (cb.mode == Mode.SellExactTokens) {
            return _sellExactTokens(cb);
        }
        return _sellForExactEth(cb);
    }

    function _buyExactEth(CallbackData memory cb) private returns (bytes memory) {
        // forge-lint: disable-next-line(unsafe-typecast)
        BalanceDelta delta = poolManager.swap(
            cb.key,
            SwapParams({
                zeroForOne: true,
                amountSpecified: -int256(cb.amount),
                sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1
            }),
            ""
        );
        // forge-lint: disable-next-line(unsafe-typecast)
        uint256 ethOwed = uint256(int256(-delta.amount0()));
        // forge-lint: disable-next-line(unsafe-typecast)
        uint256 tokOut = uint256(int256(delta.amount1()));
        require(tokOut >= cb.limit, "SLIPPAGE");
        poolManager.settle{value: ethOwed}();
        poolManager.take(cb.key.currency1, cb.recipient, tokOut);
        if (cb.amount > ethOwed) {
            (bool ok,) = cb.trader.call{value: cb.amount - ethOwed}("");
            require(ok, "REFUND_FAIL");
        }
        return abi.encode(tokOut);
    }

    function _buyExactTokens(CallbackData memory cb) private returns (bytes memory) {
        // forge-lint: disable-next-line(unsafe-typecast)
        BalanceDelta delta = poolManager.swap(
            cb.key,
            SwapParams({
                zeroForOne: true,
                amountSpecified: int256(cb.amount),
                sqrtPriceLimitX96: TickMath.MIN_SQRT_PRICE + 1
            }),
            ""
        );
        // forge-lint: disable-next-line(unsafe-typecast)
        uint256 ethOwed = uint256(int256(-delta.amount0()));
        // forge-lint: disable-next-line(unsafe-typecast)
        uint256 tokOut = uint256(int256(delta.amount1()));
        require(ethOwed <= cb.limit, "MAX_ETH_EXCEEDED");
        poolManager.settle{value: ethOwed}();
        poolManager.take(cb.key.currency1, cb.recipient, tokOut);
        return abi.encode(ethOwed);
    }

    function _sellExactTokens(CallbackData memory cb) private returns (bytes memory) {
        // forge-lint: disable-next-line(unsafe-typecast)
        BalanceDelta delta = poolManager.swap(
            cb.key,
            SwapParams({
                zeroForOne: false,
                amountSpecified: -int256(cb.amount),
                sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1
            }),
            ""
        );
        // forge-lint: disable-next-line(unsafe-typecast)
        uint256 tokOwed = uint256(int256(-delta.amount1()));
        // forge-lint: disable-next-line(unsafe-typecast)
        uint256 ethOut = uint256(int256(delta.amount0()));
        require(ethOut >= cb.limit, "SLIPPAGE");
        poolManager.sync(cb.key.currency1);
        require(
            IERC20(Currency.unwrap(cb.key.currency1)).transferFrom(
                cb.trader, address(poolManager), tokOwed
            ),
            "TRANSFER_FROM_FAIL"
        );
        poolManager.settle();
        poolManager.take(cb.key.currency0, cb.recipient, ethOut);
        return abi.encode(ethOut);
    }

    function _sellForExactEth(CallbackData memory cb) private returns (bytes memory) {
        // forge-lint: disable-next-line(unsafe-typecast)
        BalanceDelta delta = poolManager.swap(
            cb.key,
            SwapParams({
                zeroForOne: false,
                amountSpecified: int256(cb.amount),
                sqrtPriceLimitX96: TickMath.MAX_SQRT_PRICE - 1
            }),
            ""
        );
        // forge-lint: disable-next-line(unsafe-typecast)
        uint256 tokOwed = uint256(int256(-delta.amount1()));
        // forge-lint: disable-next-line(unsafe-typecast)
        uint256 ethOut = uint256(int256(delta.amount0()));
        require(tokOwed <= cb.limit, "MAX_TOK_EXCEEDED");
        poolManager.sync(cb.key.currency1);
        require(
            IERC20(Currency.unwrap(cb.key.currency1)).transferFrom(
                cb.trader, address(poolManager), tokOwed
            ),
            "TRANSFER_FROM_FAIL"
        );
        poolManager.settle();
        poolManager.take(cb.key.currency0, cb.recipient, ethOut);
        return abi.encode(tokOwed);
    }
}
