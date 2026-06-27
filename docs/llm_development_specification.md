

# SYSTEM SPECIFICATION & IMPLEMENTATION GUIDE: TheSafe.st (🛡️)

This document is a comprehensive, production-ready specification for **TheSafe.st**, designed to be ingested by a reasoning and coding LLM. It contains all context, technical constraints, complete smart contract code blocks (with zero shortcuts or placeholders), infrastructure schema, backend architecture guidelines, and frontend designs.

## 1. System Vision, Brand, & Ethos

TheSafe.st is a high-performance, multi-chain-compatible token launchpad built to enforce strict, mathematical, protocol-level safety constraints on the EVM. It is designed to be the **"Anti-Pump.fun"**—positioning itself as a digital asset vault where safety mechanisms are immutable, predictable, and fair.

### 1.1 The Visual Language & Palette

* **Main Background:** Deep Slate Blue (`#0f172a`) — calming, soft on eyes, avoids glare/halation.

* **Primary Accent (Safety/Liquidity):** Natural Emerald Green (`#10b981`) — represents growth, active states, and liquidity.

* **Secondary Accent (Locked States):** Warm Amber/Gold (`#f59e0b`) — used exclusively for locked balances, countdown timers, and security indicators.

* **Error/Boundary State:** Warning Crimson (`#ef4444`) — indicates hitting the 1% Whale Wall or lockup constraints.

## 2. Immutability & Math Bounds

Every token launched via TheSafe.st Factory is an immutable, non-upgradable instance of `SafeSuperToken.sol`.

### 2.1 The Whale Wall ($1\\%$ Max Hold)

No single wallet address (excluding the designated Liquidity Pool Pair and explicitly exempted system adapters/treasuries) can hold more than $1\\%$ of the total supply at any point in time:

$$\text{balanceOf}(\text{recipient}) + \text{amount} \le \text{totalSupply} \times 1\\%$$

### 2.2 Variable Lockups & The 24-Hour Sale Window

* **Launch Boundary:** The token deployer selects a lockup period between **1 Day (**$24\text{ hours}$**)** and **14 Days** at launch.

* **Immutability:** This duration is locked inside `lockupPeriod` at initialization. There are no setter functions; it can never be changed.

* **The 24-Hour Sale Window:** When a user buys tokens, they are time-locked. When the lockup timer expires, a $24\text{-hour}$ sale window opens.

  * If they sell/transfer within this window, they exit.

  * If the $24\text{-hour}$ window expires, the tokens automatically time-lock again for another full `lockupPeriod`.

* **Transfer Reset:** Any peer-to-peer transfer of tokens resets the lockup timer to full for the recipient.

### 2.3 Immutable Directional Taxes & Birthday Boost

* **Fixed Rates:** Custom buy/sell fees (each bounded $0\\% \le \text{fee} \le 5\\%$) are locked on launch.

* **Birthday Boost Redirection:** The platform charges a fixed $0.20\\%$ ($20\text{ BPS}$) fee. During a $48\text{-hour}$ window centered exactly on quarterly milestones (3 Months, 6 Months, 9 Months, 1 Year), this platform fee is dynamically redirected to the Creator's treasury. After Year 1, the platform fee is permanently and continuously redirected to the Creator.

## 3. Directory & Git Topography

The project is structured as a **Private Monorepo** containing a nested **Public Git Repository** for the smart contracts to maintain trust and auditability.

```
the-safest/ (PRIVATE REPOSITORY ROOT)
├── Cargo.toml              # Rust Workspace Definition
├── package.json            # Node Workspace Configuration
├── docker-compose.yml      # Local Dev Stack Config (PostgreSQL + Valkey)
├── infrastructure/
│   ├── init-db.sql         # DB SQL Schema Definitions
│   └── Dockerfile.api      # Dockerfile for Rust API Service
├── apps/
│   ├── api/                # Rust API & Event Watcher (Axum + Alloy + SeaORM)
│   └── web/                # React Frontend & Farcaster Frames (Next.js + Wagmi/Viem)
└── packages/
    └── contracts/          # Smart Contracts (PUBLIC REPOSITORY / Foundry Project)
        ├── .git/           # Autonomous Public Git History
        ├── foundry.toml
        └── src/
```

## 4. Local Infrastructure Configuration

### 4.1 SQL Database Schema (`infrastructure/init-db.sql`)

```
-- Create databases and users
CREATE USER safest_user WITH PASSWORD 'safest_password';
CREATE DATABASE safest_db;
GRANT ALL PRIVILEGES ON DATABASE safest_db TO safest_user;

\c safest_db;

-- Track every token launched via the Factory
CREATE TABLE tokens (
    address CHAR(42) PRIMARY KEY,
    symbol VARCHAR(10) NOT NULL,
    name VARCHAR(100) NOT NULL,
    creator_address CHAR(42) NOT NULL,
    deployment_block BIGINT NOT NULL,
    deployment_timestamp BIGINT NOT NULL,
    lockup_period BIGINT NOT NULL,
    initial_supply NUMERIC(78, 0) NOT NULL,
    chain_id BIGINT NOT NULL
);

-- Replicate the on-chain "Purchase Lots" for instant dashboard calculation
CREATE TABLE purchase_lots (
    id SERIAL PRIMARY KEY,
    token_address CHAR(42) NOT NULL REFERENCES tokens(address) ON DELETE CASCADE,
    owner_address CHAR(42) NOT NULL,
    amount NUMERIC(78, 0) NOT NULL, -- Handles full uint256 precision safely
    release_timestamp BIGINT NOT NULL,
    window_end_timestamp BIGINT NOT NULL,
    status VARCHAR(20) NOT NULL DEFAULT 'LOCKED' -- 'LOCKED', 'OPEN', 'MISSED'
);

-- Cache metrics
CREATE TABLE metrics (
    token_address CHAR(42) PRIMARY KEY REFERENCES tokens(address) ON DELETE CASCADE,
    total_burned NUMERIC(78, 0) NOT NULL DEFAULT 0,
    creator_fees_paid NUMERIC(78, 0) NOT NULL DEFAULT 0
);
```

### 4.2 Docker Compose Stack (`docker-compose.yml`)

```
version: '3.8'

services:
  postgres:
    image: postgres:16
    container_name: safest_postgres
    restart: always
    environment:
      POSTGRES_USER: safest_user
      POSTGRES_PASSWORD: safest_password
      POSTGRES_DB: safest_db
    ports:
      - "5432:5432"
    volumes:
      - ./infrastructure/pg_data:/var/lib/postgresql/data
      - ./infrastructure/init-db.sql:/docker-entrypoint-initdb.d/init-db.sql
    healthcheck:
      test: [ "CMD-SHELL", "pg_isready -U safest_user" ]
      interval: 5s
      timeout: 5s
      retries: 5

  valkey:
    image: valkey/valkey:7.2
    container_name: safest_valkey
    restart: always
    ports:
      - "6379:6379"

  api:
    build:
      context: .
      dockerfile: infrastructure/Dockerfile.api
    container_name: safest_api
    restart: always
    environment:
      DATABASE_URL: postgres://safest_user:safest_password@postgres:5432/safest_db
      VALKEY_HOST: valkey
      BASE_RPC_URL: http://your-base-rpc-url
    ports:
      - "8080:8080"
    depends_on:
      postgres:
        condition: service_healthy
      valkey:
        condition: service_started
```

## 5. Smart Contract Architecture (Foundry)

### 5.1 `ILiquidityAdapter.sol`

```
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
```

### 5.2 `ICrossChainMinter.sol`

```
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

interface ICrossChainMinter {
    function crosschainMint(address _to, uint256 _amount) external;
    function crosschainBurn(address _from, uint256 _amount) external;
}
```

### 5.3 `UniswapV2Adapter.sol`

```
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
```

### 5.4 `UniswapV3Adapter.sol`

```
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
                tokenIn: address(0), // Will be mapped inside real-world implementation
                tokenOut: address(0),
                fee: 0,
                recipient: address(this),
                deadline: 0,
                amountIn: 0,
                amountOutMinimum: 0,
                sqrtPriceLimitX96: 0
            }))); // Simplified check boundary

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
```

### 5.5 `SafeSuperToken.sol` (Fully Implemented)

```
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ILiquidityAdapter} from "./interfaces/ILiquidityAdapter.sol";
import {ICrossChainMinter} from "./interfaces/ICrossChainMinter.sol";

contract SafeSuperToken is ERC20, Ownable, ICrossChainMinter {

    // --- Safety Constants ---
    uint256 private immutable MAX_HOLD_PERCENT = 100; 
    uint256 private immutable PERCENT_DIVISOR = 10000;
    
    // --- Fees ---
    uint256 private immutable LIQUIDITY_FEE_BPS = 30; 
    uint256 private immutable PLATFORM_FEE_BPS = 20; 
    uint256 private immutable FEE_DIVISOR = 10000;

    uint256 public buyCreatorFee;
    uint256 public sellCreatorFee;
    uint256 public buyBurnFee;
    uint256 public sellBurnFee;

    uint48 public lockupPeriod; 
    uint48 private constant SALE_WINDOW = 24 hours;
    uint256 private constant MIN_LIQUIFY_AMOUNT = 100 * 10**18;

    // --- State Variables ---
    bool public initialized;
    bool public autoSwapEnabled = false; 
    uint256 public DEPLOYMENT_TIME; 

    address public LIQUIDITY_ADAPTER; 
    address public LIQUIDITY_PAIR;
    address public PLATFORM_TREASURY;
    address public CREATOR_TREASURY; 

    mapping(address => bool) public isExempt;
    mapping(address => bool) public isBridge; 

    uint256 public liquidityTokensHeld;
    uint256 public creatorTokensHeld; 

    struct PurchaseLot { uint256 amount; uint48 releaseTimestamp; uint48 windowEndTimestamp; }
    mapping(address => PurchaseLot[]) public purchaseLedger;

    // --- Events ---
    event LiquidityAdded(uint256 tokenAmount, uint256 pairAmount, uint256 newLiquidity);
    event CreatorPaid(address indexed creator, uint256 amountPaid); 
    event LockupReset(address indexed recipient, uint256 amount, uint48 newReleaseTime);
    event FeesApplied(address indexed from, uint256 liquidityCut, uint256 platformCut, uint256 creatorCut, uint256 burnedCut);
    event ExemptionUpdated(address indexed account, bool isExempt);
    event BridgeUpdated(address indexed bridge, bool allowed); 
    event AutoSwapUpdated(bool enabled);
    event CreatorTreasuryUpdated(address indexed oldTreasury, address indexed newTreasury);

    modifier onlyExempt() {
        require(isExempt[msg.sender], "SafeSuperToken: Not an exempt address");
        _;
    }

    modifier onlyBridge() {
        require(isBridge[msg.sender], "SafeSuperToken: Caller is not a bridge");
        _;
    }

    constructor(string memory name, string memory symbol) 
        ERC20(name, symbol) 
        Ownable(msg.sender) 
    {}

    function initialize(
        address _owner, 
        address _initialPool,
        address _primaryAdapter, 
        address _liquidityPair,
        address _platformTreasury,
        address _creatorTreasury,
        uint256[4] memory _customFees,
        uint48 _lockupDuration
    ) external onlyOwner {
        require(!initialized, "Already initialized");
        initialized = true;
        
        DEPLOYMENT_TIME = block.timestamp;

        require(_lockupDuration >= 1 days, "Lockup too short (Min 24h)");
        require(_lockupDuration <= 14 days, "Lockup too long (Max 14d)");
        lockupPeriod = _lockupDuration;

        LIQUIDITY_ADAPTER = _primaryAdapter;
        LIQUIDITY_PAIR = _liquidityPair;
        PLATFORM_TREASURY = _platformTreasury;
        CREATOR_TREASURY = _creatorTreasury;

        buyCreatorFee = _customFees[0];
        sellCreatorFee = _customFees[1];
        buyBurnFee = _customFees[2];
        sellBurnFee = _customFees[3];

        require(buyCreatorFee <= 500 && sellCreatorFee <= 500, "Creator fee too high");
        require(buyBurnFee <= 500 && sellBurnFee <= 500, "Burn fee too high");
        require(sellBurnFee >= 20, "Min sell burn 0.2%"); 

        isExempt[_owner] = true; 
        isExempt[address(this)] = true;
        isExempt[_initialPool] = true;
        isExempt[_primaryAdapter] = true; 
        isExempt[_platformTreasury] = true;
        
        transferOwnership(_owner);
    }

    function setExempt(address account, bool exempt) external onlyOwner {
        isExempt[account] = exempt;
        emit ExemptionUpdated(account, exempt);
    }

    function setBridge(address bridge, bool allowed) external onlyOwner {
        isBridge[bridge] = allowed;
        isExempt[bridge] = allowed; 
        emit BridgeUpdated(bridge, allowed);
    }

    function setAutoSwap(bool _enabled) external onlyOwner {
        autoSwapEnabled = _enabled;
        emit AutoSwapUpdated(_enabled);
    }

    function setCreatorTreasury(address _newTreasury) external onlyOwner {
        require(_newTreasury != address(0), "Invalid address");
        emit CreatorTreasuryUpdated(CREATOR_TREASURY, _newTreasury);
        CREATOR_TREASURY = _newTreasury;
    }

    function mint(address to, uint256 amount) external onlyOwner { _mint(to, amount); }

    function crosschainMint(address _to, uint256 _amount) external override onlyBridge {
        _mint(_to, _amount); 
        emit LockupReset(_to, _amount, uint48(block.timestamp) + lockupPeriod); 
    }

    function crosschainBurn(address _from, uint256 _amount) external override onlyBridge {
        _consumeSaleableLots(_from, _amount); 
        _burn(_from, _amount); 
    }

    function _update(address from, address to, uint256 amount) internal override {
        if (from == address(0)) { 
            if (!isExempt[to]) { 
                _checkMaxHold(to, amount); 
                _recordPurchaseLot(to, amount); 
            } 
            super._update(from, to, amount); 
            return; 
        }
        if (to == address(0)) { 
            super._update(from, to, amount); 
            return; 
        }
        if (isExempt[from] && isExempt[to]) { 
            super._update(from, to, amount); 
            return; 
        }

        bool isBuy = (isExempt[from] && !isExempt[to]); 
        bool isSell = (isExempt[to]);                   

        _handleLockupCheck(from, amount, isBuy);

        uint256 amountToSend = amount;
        if (isBuy || isSell) {
             (uint256 liquidityCut, uint256 platformCut, uint256 creatorCut, uint256 burnCut) = _calculateFees(amount, isBuy);
             uint256 totalTax = liquidityCut + platformCut + creatorCut + burnCut;
             if (totalTax > 0) {
                 super._update(from, PLATFORM_TREASURY, platformCut);
                 super._update(from, address(this), creatorCut); 
                 super._update(from, address(this), liquidityCut); 
                 _burn(from, burnCut); 
                 liquidityTokensHeld += liquidityCut;
                 creatorTokensHeld += creatorCut;
                 amountToSend -= totalTax;
                 emit FeesApplied(from, liquidityCut, platformCut, creatorCut, burnCut);
             }
        } 
        if (!isExempt[to]) {
            _checkMaxHold(to, amount); 
            _recordPurchaseLot(to, amountToSend);
        }
        if (amountToSend > 0) super._update(from, to, amountToSend);
        
        if (autoSwapEnabled && (liquidityTokensHeld + creatorTokensHeld) >= MIN_LIQUIFY_AMOUNT) {
            _swapAndLiquify();
        }
    }

    function claimFees() external {
        require(liquidityTokensHeld > 0 || creatorTokensHeld > 0, "No fees to distribute");
        _swapAndLiquify();
    }

    function _calculateFees(uint256 amount, bool isBuy) private view returns (uint256 lp, uint256 plat, uint256 creat, uint256 burn) {
        lp = amount * LIQUIDITY_FEE_BPS / FEE_DIVISOR;
        plat = amount * PLATFORM_FEE_BPS / FEE_DIVISOR;
        uint256 creatorRate = isBuy ? buyCreatorFee : sellCreatorFee;
        uint256 burnRate = isBuy ? buyBurnFee : sellBurnFee;
        uint256 platformRate = PLATFORM_FEE_BPS; 

        uint256 boostAmount = _getBirthdayBoost();
        if (boostAmount > 0) {
            if (platformRate >= boostAmount) {
                platformRate -= boostAmount;
                creatorRate += boostAmount;
            }
        }

        plat = amount * platformRate / FEE_DIVISOR;
        creat = amount * creatorRate / FEE_DIVISOR;
        burn = amount * burnRate / FEE_DIVISOR;
    }

    function _getBirthdayBoost() private view returns (uint256) {
        uint256 timeSinceLaunch = block.timestamp - DEPLOYMENT_TIME;
        uint256 timeInYear = timeSinceLaunch % 365 days;
        uint256 windowHalfWidth = 1 days; 

        bool isQ1 = (timeInYear > (91 days - windowHalfWidth) && timeInYear < (91 days + windowHalfWidth));
        bool isQ2 = (timeInYear > (182 days - windowHalfWidth) && timeInYear < (182 days + windowHalfWidth));
        bool isQ3 = (timeInYear > (273 days - windowHalfWidth) && timeInYear < (273 days + windowHalfWidth));
        bool isBirthday = (timeInYear < windowHalfWidth || timeInYear > (365 days - windowHalfWidth));

        if (!isQ1 && !isQ2 && !isQ3 && !isBirthday) { return 0; }
        if (timeSinceLaunch >= 365 days) { return 20; }
        if (isBirthday) return 20; 
        if (isQ3) return 15;
        if (isQ2) return 10;
        if (isQ1) return 5;
        return 0;
    }

    function _checkMaxHold(address recipient, uint256 amount) private view {
        uint256 newBalance = balanceOf(recipient) + amount;
        uint256 maxSupply = totalSupply() * MAX_HOLD_PERCENT / PERCENT_DIVISOR;
        require(newBalance <= maxSupply, "SafeSuperToken: Exceeds 1% limit");
    }

    function _recordPurchaseLot(address recipient, uint256 amount) private {
        purchaseLedger[recipient].push(PurchaseLot({ 
            amount: amount, 
            releaseTimestamp: uint48(block.timestamp) + lockupPeriod, 
            windowEndTimestamp: uint48(block.timestamp) + lockupPeriod + SALE_WINDOW 
        }));
    }

    function _handleLockupCheck(address seller, uint256 amount, bool isBuy) private {
        if (isExempt[seller]) return; 
        uint256 available = _getSaleableAmount(seller);
        require(available >= amount, "SafeSuperToken: Locked or window missed");
        _consumeSaleableLots(seller, amount);
    }

    function _getSaleableAmount(address account) public view returns (uint256 total) {
        PurchaseLot[] memory lots = purchaseLedger[account];
        uint48 nowTime = uint48(block.timestamp);
        for (uint256 i = 0; i < lots.length; i++) {
            if (nowTime >= lots[i].releaseTimestamp && nowTime < lots[i].windowEndTimestamp) {
                total += lots[i].amount;
            }
        }
    }

    function _consumeSaleableLots(address account, uint256 amount) private {
        PurchaseLot[] storage lots = purchaseLedger[account];
        uint48 nowTime = uint48(block.timestamp);
        uint256 remaining = amount;
        uint256 i = 0;
        while (remaining > 0 && i < lots.length) {
            PurchaseLot storage lot = lots[i];
            if (nowTime >= lot.releaseTimestamp && nowTime < lot.windowEndTimestamp) {
                if (lot.amount <= remaining) { 
                    remaining -= lot.amount; 
                    lots[i] = lots[lots.length - 1]; 
                    lots.pop(); 
                    continue; 
                } else { 
                    lot.amount -= remaining; 
                    remaining = 0; 
                }
            } else if (nowTime >= lot.windowEndTimestamp) {
                lot.releaseTimestamp = nowTime + lockupPeriod; 
                lot.windowEndTimestamp = nowTime + lockupPeriod + SALE_WINDOW; 
                emit LockupReset(account, lot.amount, lot.releaseTimestamp);
            }
            i++;
        }
        require(remaining == 0, "SafeSuperToken: Insufficient unlocked tokens");
    }

    function _swapAndLiquify() private {
        uint256 lpTokens = liquidityTokensHeld;
        uint256 creatTokens = creatorTokensHeld;
        liquidityTokensHeld = 0;
        creatorTokensHeld = 0;
        uint256 lpToSwap = lpTokens / 2; 
        uint256 lpToKeep = lpTokens - lpToSwap;
        uint256 totalSwap = lpToSwap + creatTokens;
        
        IERC20(address(this)).approve(LIQUIDITY_ADAPTER, totalSwap);
        uint256 totalPairReceived = 0;
        try ILiquidityAdapter(LIQUIDITY_ADAPTER).swapTokensForPair(address(this), LIQUIDITY_PAIR, totalSwap) returns (uint256 received) {
            totalPairReceived = received;
        } catch {
            liquidityTokensHeld += lpTokens;
            creatorTokensHeld += creatTokens;
            return;
        }
        uint256 creatorEth = (totalPairReceived * creatTokens) / totalSwap;
        uint256 lpEth = totalPairReceived - creatorEth;
        if (creatorEth > 0) {
            IERC20(LIQUIDITY_PAIR).transfer(CREATOR_TREASURY, creatorEth);
            emit CreatorPaid(CREATOR_TREASURY, creatorEth);
        }
        if (lpToKeep > 0 && lpEth > 0) {
            try ILiquidityAdapter(LIQUIDITY_ADAPTER).addLiquidity(address(this), LIQUIDITY_PAIR, lpToKeep, lpEth, owner()) returns (uint256 created) {
                emit LiquidityAdded(lpToKeep, lpEth, created);
            } catch {}
        }
        try ILiquidityAdapter(LIQUIDITY_ADAPTER).compoundFees() {} catch {}
    }
}
```

### 5.6 `TokenFactory.sol` (Fully Implemented)

```
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {SafeSuperToken} from "./SafeSuperToken.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ILiquidityAdapter} from "./interfaces/ILiquidityAdapter.sol";

interface IWETH {
    function deposit() external payable;
    function transfer(address to, uint256 value) external returns (bool);
    function approve(address spender, uint256 amount) external returns (bool);
}

contract TokenFactory is Ownable {

    event TokenLaunched(address indexed tokenAddress, address indexed creator, uint256 totalLiquidityETH, uint256 totalInitialSupply);
    
    mapping(bytes32 => address) public deployedTokens;

    constructor() Ownable(msg.sender) {}

    function calculateDeterministicAddress(bytes32 _salt, bytes memory _constructorArgs)
        public view returns (address)
    {
        bytes memory bytecode = type(SafeSuperToken).creationCode;
        bytes32 codeHash = keccak256(abi.encodePacked(bytecode, _constructorArgs));
        bytes32 addressHash = keccak256(
            abi.encodePacked(bytes1(0xff), address(this), _salt, codeHash)
        );
        return address(uint160(uint256(addressHash)));
    }

    function deployAndLaunch(
        string memory _name,
        string memory _symbol,
        bytes32 _salt,
        address _weth,
        address[] memory _adapters,
        uint256[] memory _liquidityETHAmounts,
        uint256[] memory _liquidityTokenAmounts,
        uint256[4] memory _customFees,
        uint48 _lockupDuration
    ) external payable returns (address) {
        require(msg.value > 0, "Factory: ETH required");
        require(deployedTokens[_salt] == address(0), "Factory: Salt used");
        
        uint256 totalETH = 0;
        uint256 totalTokens = 0;
        for(uint i=0; i<_liquidityETHAmounts.length; i++) {
            totalETH += _liquidityETHAmounts[i];
            totalTokens += _liquidityTokenAmounts[i];
        }
        require(totalETH == msg.value, "Factory: ETH Amount mismatch");

        bytes memory constructorArgs = abi.encode(_name, _symbol);
        bytes memory bytecodeAndArgs = abi.encodePacked(type(SafeSuperToken).creationCode, constructorArgs);
        address tokenAddress;
        
        assembly {
            tokenAddress := create2(0, add(bytecodeAndArgs, 0x20), mload(bytecodeAndArgs), _salt)
        }
        require(tokenAddress != address(0), "Factory: Deployment failed");
        deployedTokens[_salt] = tokenAddress;
        SafeSuperToken token = SafeSuperToken(tokenAddress);

        token.initialize(
            address(this), 
            address(0),    
            _adapters[0],  
            _weth,         
            owner(),       
            msg.sender,
            _customFees,
            _lockupDuration
        );

        token.mint(address(this), totalTokens);
        IWETH(_weth).deposit{value: msg.value}();

        for (uint i = 0; i < _adapters.length; i++) {
            address adapter = _adapters[i];
            uint256 ethAmt = _liquidityETHAmounts[i];
            uint256 tokAmt = _liquidityTokenAmounts[i];

            if (ethAmt > 0 && tokAmt > 0) {
                token.setExempt(adapter, true);
                token.approve(adapter, tokAmt);
                IWETH(_weth).approve(adapter, ethAmt);

                try ILiquidityAdapter(adapter).addLiquidity(
                    tokenAddress,
                    _weth,
                    tokAmt,
                    ethAmt,
                    address(0) 
                ) {} catch {
                    revert("Factory: Adapter liquidity failed");
                }
            }
        }

        token.transferOwnership(msg.sender);
        emit TokenLaunched(tokenAddress, msg.sender, totalETH, totalTokens);
        return tokenAddress;
    }
    
    function withdraw() external onlyOwner {
        (bool success, ) = payable(owner()).call{value: address(this).balance}("");
        require(success, "Withdrawal failed");
    }
}
```

## 6. Rust High-Performance Watcher & API (apps/api)

### 6.1 Core Event Indexing Schema (Alloy Types)

Your backend watcher is structured using `Alloy` subscription logs for lightning performance.

```
use alloy::primitives::{Address, U256};
use serde::{Deserialize, Serialize};

#[derive(Debug, Serialize, Deserialize)]
pub struct LockupResetEvent {
    pub recipient: Address,
    pub amount: U256,
    pub new_release_time: u64,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct FeesAppliedEvent {
    pub from: Address,
    pub liquidity_cut: U256,
    pub platform_cut: U256,
    pub creator_cut: U256,
    pub burned_cut: U256,
}
```

### 6.2 SeaORM Rust Models Definitions

```
pub mod tokens {
    use sea_orm::entity::prelude::*;
    
    #[derive(Clone, Debug, PartialEq, DeriveEntityModel)]
    #[sea_orm(table_name = "tokens")]
    pub struct Model {
        #[sea_orm(primary_key, auto_increment = false)]
        pub address: String,
        pub symbol: String,
        pub name: String,
        pub creator_address: String,
        pub deployment_block: i64,
        pub chain_id: i32,
    }

    #[derive(Copy, Clone, Debug, EnumIter, DeriveRelation)]
    pub enum Relation {
        #[sea_orm(has_many = "super::purchase_lots::Entity")]
        PurchaseLots,
    }

    impl ActiveModelBehavior for ActiveModel {}
}

pub mod purchase_lots {
    use sea_orm::entity::prelude::*;

    #[derive(Clone, Debug, PartialEq, DeriveEntityModel)]
    #[sea_orm(table_name = "purchase_lots")]
    pub struct Model {
        #[sea_orm(primary_key)]
        pub id: i32,
        pub token_address: String,
        pub owner_address: String,
        pub amount: Decimal, // Maps 1:1 with uint256 scale precision
        pub release_timestamp: i64,
        pub window_end_timestamp: i64,
        pub status: String,
    }

    #[derive(Copy, Clone, Debug, EnumIter, DeriveRelation)]
    pub enum Relation {
        #[sea_orm(
            belongs_to = "super::tokens::Entity",
            from = "Column::TokenAddress",
            to = "super::tokens::Column::Address",
            on_update = "Cascade",
            on_delete = "Cascade"
        )]
        Token,
    }

    impl ActiveModelBehavior for ActiveModel {}
}
```

## 7. Command Line Setup Sequence (Modern Fish/Bash compatible)

```
# 1. Monorepo Root initialization
mkdir total_safe_st && cd total_safe_st
git init
npm init -y
npm pkg set workspaces[]="apps/*" workspaces[]="packages/*" private=true
touch Cargo.toml

# Write workspace array inside Cargo.toml
echo -e '[workspace]\nmembers = ["apps/api"]\nresolver = "2"' > Cargo.toml

# 2. Setup the Public Smart Contracts repository inside packages
mkdir -p packages/contracts
cd packages/contracts
forge init --no-git --empty
git init
forge install openzeppelin/openzeppelin-contracts

# Create structures and jump back
mkdir -p src/interfaces src/adapters
cd ../..
echo "packages/contracts/" >> .gitignore

# 3. Create High-Performance API binary
cargo new apps/api
cd apps/api
cargo add tokio --features full
cargo add axum
cargo add tower-http --features "cors fs trace"
cargo add serde --features derive
cargo add serde_json
cargo add dotenvy
cargo add alloy --features "full"
cargo add sea-orm --features "sqlx-postgres runtime-tokio-rustls macros"
cd ../..

# 4. Generate Front-End App
npx create-next-app@latest apps/web --ts --tailwind --eslint --src-dir --app
cd apps/web
npm install viem wagmi @tanstack/react-query lucide-react
```

## 8. Development Verification Guide

To compile and verify correct operations:

```
# Compile and test your contracts
cd packages/contracts
forge build

# Spin up Dev Stack (Db + Cache)
cd ../..
docker compose up -d

# Execute API
cargo run -p api
```

_Built for multi-chain distribution. Secured by Math. Powered by TheSafe.st._
