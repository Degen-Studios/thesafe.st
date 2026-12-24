// packages/contracts/test/mocks/MockUniswapV2.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {
    IUniswapV2FactoryMinimal,
    IUniswapV2PairMinimal,
    IUniswapV2Router02Minimal
} from "../../src/interfaces/IUniswapV2Minimal.sol";

/// @title MockWETH
/// @notice Minimal WETH9 mock for local Foundry V2 and PositionManager tests.
contract MockWETH is ERC20 {
    constructor() ERC20("Wrapped Ether", "WETH") {}

    receive() external payable {
        deposit();
    }

    function deposit() public payable {
        _mint(msg.sender, msg.value);
    }

    function withdraw(uint256 wad) external {
        _burn(msg.sender, wad);
        (bool ok,) = msg.sender.call{value: wad}("");
        require(ok, "WETH withdraw failed");
    }
}

/// @title MockUniswapV2Pair
/// @notice Constant-product V2 pair supporting fee-on-transfer ERC-20 tokens.
contract MockUniswapV2Pair is ERC20, IUniswapV2PairMinimal {
    uint256 private constant MINIMUM_LIQUIDITY = 1000;

    address public immutable token0;
    address public immutable token1;

    uint112 private _reserve0;
    uint112 private _reserve1;
    uint32 private _blockTimestampLast;

    constructor(address token0_, address token1_) ERC20("Mock V2 LP", "MV2-LP") {
        token0 = token0_;
        token1 = token1_;
    }

    function totalSupply() public view override(ERC20, IUniswapV2PairMinimal) returns (uint256) {
        return super.totalSupply();
    }

    function balanceOf(address account)
        public
        view
        override(ERC20, IUniswapV2PairMinimal)
        returns (uint256)
    {
        return super.balanceOf(account);
    }

    function transfer(address to, uint256 value)
        public
        override(ERC20, IUniswapV2PairMinimal)
        returns (bool)
    {
        return super.transfer(to, value);
    }

    function getReserves()
        external
        view
        returns (uint112 reserve0, uint112 reserve1, uint32 blockTimestampLast)
    {
        return (_reserve0, _reserve1, _blockTimestampLast);
    }

    function mint(address to) external returns (uint256 liquidity) {
        uint256 bal0 = IERC20(token0).balanceOf(address(this));
        uint256 bal1 = IERC20(token1).balanceOf(address(this));
        uint256 amount0 = bal0 - _reserve0;
        uint256 amount1 = bal1 - _reserve1;

        uint256 _totalSupply = totalSupply();
        if (_totalSupply == 0) {
            liquidity = Math.sqrt(amount0 * amount1) - MINIMUM_LIQUIDITY;
            _mint(address(0x0000000000000000000000000000000000000001), MINIMUM_LIQUIDITY);
        } else {
            liquidity = Math.min((amount0 * _totalSupply) / _reserve0, (amount1 * _totalSupply) / _reserve1);
        }
        require(liquidity > 0, "INSUFFICIENT_LIQUIDITY_MINTED");
        _mint(to, liquidity);
        _update(bal0, bal1);
    }

    function swap(uint256 amount0Out, uint256 amount1Out, address to, bytes calldata) external {
        require(amount0Out > 0 || amount1Out > 0, "INSUFFICIENT_OUTPUT_AMOUNT");
        uint112 r0 = _reserve0;
        uint112 r1 = _reserve1;
        require(amount0Out < r0 && amount1Out < r1, "INSUFFICIENT_LIQUIDITY");

        if (amount0Out > 0) require(IERC20(token0).transfer(to, amount0Out), "T0_FAIL");
        if (amount1Out > 0) require(IERC20(token1).transfer(to, amount1Out), "T1_FAIL");

        uint256 bal0 = IERC20(token0).balanceOf(address(this));
        uint256 bal1 = IERC20(token1).balanceOf(address(this));

        uint256 amount0In = bal0 > r0 - amount0Out ? bal0 - (r0 - amount0Out) : 0;
        uint256 amount1In = bal1 > r1 - amount1Out ? bal1 - (r1 - amount1Out) : 0;
        require(amount0In > 0 || amount1In > 0, "INSUFFICIENT_INPUT_AMOUNT");

        uint256 bal0Adj = bal0 * 1000 - amount0In * 3;
        uint256 bal1Adj = bal1 * 1000 - amount1In * 3;
        require(bal0Adj * bal1Adj >= uint256(r0) * uint256(r1) * 1_000_000, "K");

        _update(bal0, bal1);
    }

    function _update(uint256 bal0, uint256 bal1) private {
        // forge-lint: disable-next-line(unsafe-typecast)
        _reserve0 = uint112(bal0);
        // forge-lint: disable-next-line(unsafe-typecast)
        _reserve1 = uint112(bal1);
        // forge-lint: disable-next-line(unsafe-typecast)
        _blockTimestampLast = uint32(block.timestamp);
    }
}

/// @title MockUniswapV2Factory
/// @notice Minimal V2 factory creating MockUniswapV2Pair instances.
contract MockUniswapV2Factory is IUniswapV2FactoryMinimal {
    mapping(address => mapping(address => address)) public getPair;

    function feeTo() external pure returns (address) {
        return address(0);
    }

    function createPair(address tokenA, address tokenB) external returns (address pair) {
        require(tokenA != tokenB, "IDENTICAL");
        (address t0, address t1) = tokenA < tokenB ? (tokenA, tokenB) : (tokenB, tokenA);
        require(t0 != address(0), "ZERO");
        require(getPair[t0][t1] == address(0), "PAIR_EXISTS");
        pair = address(new MockUniswapV2Pair(t0, t1));
        getPair[t0][t1] = pair;
        getPair[t1][t0] = pair;
    }
}

/// @title MockUniswapV2Router02
/// @notice Minimal UniswapV2Router02 mock supporting fee-on-transfer swaps and ETH liquidity.
contract MockUniswapV2Router02 is IUniswapV2Router02Minimal {
    address public immutable factory;
    address public immutable weth;

    function WETH() external view returns (address) {
        return weth;
    }

    constructor(address factory_, address weth_) {
        factory = factory_;
        weth = weth_;
    }

    receive() external payable {}

    function addLiquidityETH(
        address token,
        uint256 amountTokenDesired,
        uint256 amountTokenMin,
        uint256 amountETHMin,
        address to,
        uint256 deadline
    ) external payable returns (uint256 amountToken, uint256 amountETH, uint256 liquidity) {
        require(block.timestamp <= deadline, "EXPIRED");
        address pair = IUniswapV2FactoryMinimal(factory).getPair(token, weth);
        if (pair == address(0)) {
            pair = IUniswapV2FactoryMinimal(factory).createPair(token, weth);
        }

        (uint256 reserveToken, uint256 reserveEth) = _reserves(pair, token);
        if (reserveToken == 0 && reserveEth == 0) {
            amountToken = amountTokenDesired;
            amountETH = msg.value;
        } else {
            uint256 ethOptimal = (amountTokenDesired * reserveEth) / reserveToken;
            if (ethOptimal <= msg.value) {
                require(ethOptimal >= amountETHMin, "INSUFFICIENT_ETH");
                amountToken = amountTokenDesired;
                amountETH = ethOptimal;
            } else {
                uint256 tokenOptimal = (msg.value * reserveToken) / reserveEth;
                require(tokenOptimal <= amountTokenDesired && tokenOptimal >= amountTokenMin, "INSUFFICIENT_TOKEN");
                amountToken = tokenOptimal;
                amountETH = msg.value;
            }
        }

        require(IERC20(token).transferFrom(msg.sender, pair, amountToken), "TRANSFER_FROM_FAIL");
        MockWETH(payable(weth)).deposit{value: amountETH}();
        require(IERC20(weth).transfer(pair, amountETH), "WETH_SEND_FAIL");
        liquidity = MockUniswapV2Pair(pair).mint(to);

        if (msg.value > amountETH) {
            (bool ok,) = msg.sender.call{value: msg.value - amountETH}("");
            require(ok, "REFUND_FAIL");
        }
    }

    function swapExactETHForTokensSupportingFeeOnTransferTokens(
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external payable {
        require(block.timestamp <= deadline, "EXPIRED");
        require(path.length == 2 && path[0] == weth, "INVALID_PATH");
        address pair = IUniswapV2FactoryMinimal(factory).getPair(path[0], path[1]);
        require(pair != address(0), "NO_PAIR");

        uint256 balBefore = IERC20(path[1]).balanceOf(to);
        MockWETH(payable(weth)).deposit{value: msg.value}();
        require(IERC20(weth).transfer(pair, msg.value), "WETH_TRANSFER_FAIL");

        _swapSingle(pair, path[0], path[1], to);

        uint256 received = IERC20(path[1]).balanceOf(to) - balBefore;
        require(received >= amountOutMin, "INSUFFICIENT_OUTPUT");
    }

    function swapExactTokensForETHSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external {
        require(block.timestamp <= deadline, "EXPIRED");
        require(path.length == 2 && path[1] == weth, "INVALID_PATH");
        address pair = IUniswapV2FactoryMinimal(factory).getPair(path[0], path[1]);
        require(pair != address(0), "NO_PAIR");

        require(IERC20(path[0]).transferFrom(msg.sender, pair, amountIn), "TOKEN_TRANSFER_FAIL");
        _swapSingle(pair, path[0], path[1], address(this));

        uint256 wethOut = IERC20(weth).balanceOf(address(this));
        require(wethOut >= amountOutMin, "INSUFFICIENT_OUTPUT");
        MockWETH(payable(weth)).withdraw(wethOut);
        (bool ok,) = to.call{value: wethOut}("");
        require(ok, "ETH_OUT_FAIL");
    }

    function getAmountsOut(uint256 amountIn, address[] calldata path)
        external
        view
        returns (uint256[] memory amounts)
    {
        require(path.length == 2, "INVALID_PATH");
        address pair = IUniswapV2FactoryMinimal(factory).getPair(path[0], path[1]);
        require(pair != address(0), "NO_PAIR");
        (uint256 rIn, uint256 rOut) = _reserves(pair, path[0]);
        amounts = new uint256[](2);
        amounts[0] = amountIn;
        amounts[1] = _getAmountOut(amountIn, rIn, rOut);
    }

    function _swapSingle(address pair, address tokenIn, address tokenOut, address to) private {
        (uint256 rIn, uint256 rOut) = _reserves(pair, tokenIn);
        uint256 actualIn = IERC20(tokenIn).balanceOf(pair) - rIn;
        uint256 amountOut = _getAmountOut(actualIn, rIn, rOut);
        (uint256 a0Out, uint256 a1Out) =
            tokenIn < tokenOut ? (uint256(0), amountOut) : (amountOut, uint256(0));
        MockUniswapV2Pair(pair).swap(a0Out, a1Out, to, "");
    }

    function _reserves(address pair, address tokenA)
        private
        view
        returns (uint256 rA, uint256 rB)
    {
        (uint112 r0, uint112 r1,) = MockUniswapV2Pair(pair).getReserves();
        (rA, rB) = tokenA == MockUniswapV2Pair(pair).token0()
            ? (uint256(r0), uint256(r1))
            : (uint256(r1), uint256(r0));
    }

    function _getAmountOut(uint256 amountIn, uint256 rIn, uint256 rOut)
        private
        pure
        returns (uint256)
    {
        uint256 inWithFee = amountIn * 997;
        return (inWithFee * rOut) / (rIn * 1000 + inWithFee);
    }
}
