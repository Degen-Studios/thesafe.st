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
