// packages/contracts/src/core/SafeSuperToken.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";

import {SafetyConstants} from "../libraries/SafetyConstants.sol";
import {BlockNumberLib} from "../libraries/BlockNumberLib.sol";
import {LotLedgerLib} from "../libraries/LotLedgerLib.sol";
import {TwabLib} from "../libraries/TwabLib.sol";
import {ISafeSuperToken} from "../interfaces/ISafeSuperToken.sol";
import {ITokenFactory} from "../interfaces/ITokenFactory.sol";
import {IBoostVault} from "../interfaces/IBoostVault.sol";

/// @title SafeSuperToken
/// @notice Fixed-supply, rug-resistant ERC-20 token for TheSafe.st v1 launches.
///         Uses a zero-argument constructor reading staged DeployParams from
///         TokenFactory transient storage so CREATE2 initcode stays identical
///         across Base and Robinhood Chain. Total supply (1,000,000,000e18) is
///         minted once in the constructor to the BondingCurve; there is zero
///         post-launch mint capability in v1.
contract SafeSuperToken is ERC20, ISafeSuperToken {
    using LotLedgerLib for LotLedgerLib.WalletLedger;
    using TwabLib for TwabLib.TwabState;

    // ------------------------------------------------------------------
    // Errors
    // ------------------------------------------------------------------

    /// @notice Thrown when a caller lacks protocol authorization.
    error Unauthorized();
    /// @notice Thrown when graduation is notified more than once.
    error AlreadyGraduated();
    /// @notice Thrown when a required address parameter is zero.
    error ZeroAddress();
    /// @notice Thrown when a user directly transfers tokens to a protected protocol contract.
    error DirectTransferToProtocolAddress();
    /// @notice Thrown when a wallet attempts more than one buy per block during opening phase.
    error OneBuyPerBlockInOpeningPhase();
    /// @notice Thrown when a single buy exceeds the 0.25% opening-phase tx cap.
    error OpeningTxCapExceeded();
    /// @notice Thrown when aggregate block buys exceed the chain-tuned per-block cap.
    error OpeningBlockCapExceeded();
    /// @notice Thrown when a wallet balance would exceed the opening (0.5%) or W1 (1%) cap.
    error WalletCapExceeded();

    // ------------------------------------------------------------------
    // Metadata storage (loaded once in zero-arg constructor)
    // ------------------------------------------------------------------

    string private _tokenName;
    string private _tokenSymbol;

    // ------------------------------------------------------------------
    // Immutable suite and chain wiring
    // ------------------------------------------------------------------

    address public immutable factory;
    address public immutable curve;
    address public immutable lpAdapter;
    address public immutable feeDisbursement;
    address public immutable treasury;
    address public immutable boostVault;
    address public immutable governor;
    address public immutable poolManager;
    address public immutable positionManager;
    address public immutable hook;
    address public immutable v2Router;

    uint256 public immutable lockupPeriod;
    uint256 public immutable launchTimestamp;
    uint256 public immutable buyCreatorFeeBps;
    uint256 public immutable sellCreatorFeeBps;
    uint8 public immutable venue;
    uint8 public immutable curvePreset;
    uint16 public immutable openingPerBlockCapBps;

    // ------------------------------------------------------------------
    // Mutable launch and wallet state
    // ------------------------------------------------------------------

    bool public graduated;
    address public v2Pair;

    uint256 private _v2EscrowTotal;
    uint256 private _v2EscrowCreator;

    mapping(address => LotLedgerLib.WalletLedger) private _ledgers;
    mapping(address => TwabLib.TwabState) private _twabs;
    mapping(address => uint256) public lastBuyBlock;
    mapping(uint256 => uint256) public blockBuyVolume;

    // ------------------------------------------------------------------
    // Constructor (zero arguments for cross-chain CREATE2 parity)
    // ------------------------------------------------------------------

    constructor() ERC20("", "") {
        SafetyConstants.DeployParams memory p = ITokenFactory(msg.sender).getDeployParams();

        _tokenName = p.name;
        _tokenSymbol = p.symbol;

        factory = p.factory;
        curve = p.curve;
        lpAdapter = p.lpAdapter;
        feeDisbursement = p.feeDisbursement;
        treasury = p.treasury;
        boostVault = p.boostVault;
        governor = p.governor;
        poolManager = p.poolManager;
        positionManager = p.positionManager;
        hook = p.hook;
        v2Router = p.v2Router;
        if (p.venue == SafetyConstants.VenueType.UniswapV2) {
            v2Pair = p.v2Pair;
        }

        lockupPeriod = p.lockupPeriod;
        launchTimestamp = block.timestamp;
        buyCreatorFeeBps = uint256(p.buyCreatorFeeBps);
        sellCreatorFeeBps = uint256(p.sellCreatorFeeBps);
        venue = uint8(p.venue);
        curvePreset = uint8(p.preset);
        openingPerBlockCapBps = p.openingPerBlockCapBps;

        // Single constructor mint of fixed v1 supply. No other _mint exists.
        _mint(p.curve, SafetyConstants.TOTAL_SUPPLY);
    }

    // ------------------------------------------------------------------
    // ERC-20 metadata & ISafeSuperToken bridge overrides
    // ------------------------------------------------------------------

    function name() public view override returns (string memory) {
        return _tokenName;
    }

    function symbol() public view override returns (string memory) {
        return _tokenSymbol;
    }

    function totalSupply() public view override(ERC20, ISafeSuperToken) returns (uint256) {
        return super.totalSupply();
    }

    function balanceOf(address account)
        public
        view
        override(ERC20, ISafeSuperToken)
        returns (uint256)
    {
        return super.balanceOf(account);
    }

    function transfer(address to, uint256 value)
        public
        override(ERC20, ISafeSuperToken)
        returns (bool)
    {
        return super.transfer(to, value);
    }

    function transferFrom(address from, address to, uint256 value)
        public
        override(ERC20, ISafeSuperToken)
        returns (bool)
    {
        return super.transferFrom(from, to, value);
    }

    // ------------------------------------------------------------------
    // Protocol-only actions
    // ------------------------------------------------------------------

    /// @inheritdoc ISafeSuperToken
    function burnFromProtocol(uint256 amount) external {
        if (
            msg.sender != curve
                && msg.sender != hook
                && msg.sender != treasury
                && msg.sender != lpAdapter
                && msg.sender != feeDisbursement
        ) {
            revert Unauthorized();
        }
        _burn(msg.sender, amount);
    }

    /// @inheritdoc ISafeSuperToken
    function notifyGraduation(address dexVenue) external {
        if (msg.sender != curve) revert Unauthorized();
        if (graduated) revert AlreadyGraduated();
        graduated = true;
        if (venue == uint8(SafetyConstants.VenueType.UniswapV2)) {
            if (dexVenue == address(0)) revert ZeroAddress();
            v2Pair = dexVenue;
        }
    }

    /// @inheritdoc ISafeSuperToken
    function consumeV2Escrow() external returns (uint256 total, uint256 creator) {
        if (msg.sender != lpAdapter) revert Unauthorized();
        total = _v2EscrowTotal;
        creator = _v2EscrowCreator;
        _v2EscrowTotal = 0;
        _v2EscrowCreator = 0;
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    /// @inheritdoc ISafeSuperToken
    function isExempt(address account) public view returns (bool) {
        if (
            account == curve || account == lpAdapter || account == feeDisbursement
                || account == treasury || account == boostVault || account == governor
                || account == SafetyConstants.DEAD_ADDRESS
        ) {
            return true;
        }
        if (venue == uint8(SafetyConstants.VenueType.UniswapV4)) {
            return account == poolManager || account == positionManager || account == hook;
        }
        return v2Pair != address(0) && account == v2Pair;
    }

    /// @inheritdoc ISafeSuperToken
    function freeBalanceOf(address account) external view returns (uint256) {
        return _ledgers[account].freeBalance;
    }

    /// @inheritdoc ISafeSuperToken
    function sellableBalanceOf(address account) external view returns (uint256) {
        if (isExempt(account)) return balanceOf(account);

        LotLedgerLib.WalletLedger storage ledger = _ledgers[account];
        uint256 now_ = block.timestamp;
        uint256 tenure = _twabs[account].tenureAt(now_);
        uint256 effectiveRamp = TwabLib.computeEffectiveRampDuration(lockupPeriod, tenure);

        uint256 sellable = ledger.freeBalance;
        uint256 len = ledger.buckets.length;
        for (uint256 i = 0; i < len; i++) {
            LotLedgerLib.LotBucket storage bucket = ledger.buckets[i];
            uint256 unlockStart = uint256(bucket.startTs) + lockupPeriod;
            uint256 unlockEnd = unlockStart + effectiveRamp;
            if (now_ >= unlockEnd) {
                sellable += uint256(bucket.amount);
            } else if (now_ > unlockStart) {
                sellable += (uint256(bucket.amount) * (now_ - unlockStart)) / effectiveRamp;
            }
        }
        return sellable;
    }

    /// @inheritdoc ISafeSuperToken
    function twabAt(address account, uint256 startTs, uint256 endTs)
        external
        view
        returns (uint256)
    {
        return _twabs[account].twabAt(startTs, endTs);
    }

    /// @inheritdoc ISafeSuperToken
    function minAgeMet(address account, uint256 snapshotTs) external view returns (bool) {
        return _twabs[account].minAgeMet(snapshotTs, SafetyConstants.CTO_MIN_HOLDING_AGE);
    }

    /// @inheritdoc ISafeSuperToken
    function cohortAmountOf(address account, uint256 epochId) external view returns (uint256) {
        return _ledgers[account].getCohortAmount(epochId);
    }

    /// @inheritdoc ISafeSuperToken
    function currentBlock() external view returns (uint256) {
        return BlockNumberLib.currentBlock();
    }

    /// @notice Returns the number of active daily lot buckets for an account.
    function bucketCountOf(address account) external view returns (uint256) {
        return _ledgers[account].buckets.length;
    }

    /// @notice Returns the passive TWAB tenure (seconds) for an account.
    function tenureOf(address account) external view returns (uint256) {
        return _twabs[account].tenureAt(block.timestamp);
    }

    // ------------------------------------------------------------------
    // Core transfer hook
    // ------------------------------------------------------------------

    function _update(address from, address to, uint256 value) internal override {
        if (from == address(0) || to == address(0) || from == to) {
            super._update(from, to, value);
            return;
        }

        _enforceDirectTransferGuard(from, to);

        bool fromExempt = isExempt(from);
        bool toExempt = isExempt(to);
        if (fromExempt && toExempt) {
            super._update(from, to, value);
            return;
        }

        // Any transfer from an exempt protocol/DEX address to a non-exempt wallet is
        // treated as a buy so intermediaries (e.g., PositionManager.SWEEP) cannot bypass
        // lockups or opening-phase caps.
        bool isBuy = fromExempt && !toExempt;
        bool isSell = !fromExempt && toExempt;

        uint256 balBefore = fromExempt ? 0 : balanceOf(from);

        // Enforce outflow lot lockup/ramp before mutating balances (CEI).
        LotLedgerLib.ConsumeResult memory consumeRes;
        if (!fromExempt) {
            consumeRes = _consumeOutflow(from, value);
        }

        uint256 netAmount = _applyV2EscrowIfNeeded(from, to, value, isBuy, isSell);

        bool inOpening = block.timestamp < launchTimestamp + SafetyConstants.OPENING_PHASE_DURATION;
        if (isBuy) {
            _enforceBuyCapsAndRecord(to, netAmount, inOpening);
            super._update(from, to, netAmount);
            _twabs[to].update(block.timestamp, balanceOf(to));
            return;
        }

        if (isSell) {
            super._update(from, to, netAmount);
            _finalizeOutflow(from, balBefore, consumeRes);
            return;
        }

        // P2P transfer or non-trade exempt interaction.
        if (!toExempt) {
            uint256 capBps = inOpening
                ? SafetyConstants.OPENING_MAX_WALLET_BPS
                : SafetyConstants.WHALE_WALL_BPS;
            uint256 cap = (SafetyConstants.TOTAL_SUPPLY * capBps) / SafetyConstants.BPS_DENOMINATOR;
            if (balanceOf(to) + netAmount > cap) revert WalletCapExceeded();
            _ledgers[to].recordUnlockedTransferIn(netAmount);
        }

        super._update(from, to, netAmount);

        if (!fromExempt) {
            _finalizeOutflow(from, balBefore, consumeRes);
        }
        if (!toExempt) {
            _twabs[to].update(block.timestamp, balanceOf(to));
        }
    }

    // ------------------------------------------------------------------
    // Internal helpers
    // ------------------------------------------------------------------

    /// @dev Blocks direct user token transfers to protected protocol addresses (Whitepaper 8.5)
    ///      and blocks pre-graduation transfers into a V2 pair to prevent pair squatting.
    function _enforceDirectTransferGuard(address from, address to) private view {
        if (to == curve && msg.sender != curve) revert DirectTransferToProtocolAddress();
        if (!graduated && v2Pair != address(0) && to == v2Pair && from != curve) {
            revert DirectTransferToProtocolAddress();
        }
        if (to == boostVault || to == governor) revert DirectTransferToProtocolAddress();
        if (
            to == treasury
                && from != poolManager
                && from != v2Router
                && (v2Pair == address(0) || from != v2Pair)
                && msg.sender != treasury
        ) {
            revert DirectTransferToProtocolAddress();
        }
        if (
            to == lpAdapter
                && from != curve
                && from != feeDisbursement
                && from != poolManager
                && from != positionManager
                && from != v2Router
                && msg.sender != lpAdapter
        ) {
            revert DirectTransferToProtocolAddress();
        }
        if (
            to == feeDisbursement
                && from != lpAdapter
                && from != curve
                && from != poolManager
                && from != positionManager
                && from != v2Router
                && (v2Pair == address(0) || from != v2Pair)
                && msg.sender != feeDisbursement
        ) {
            revert DirectTransferToProtocolAddress();
        }
        if (to == hook && from != poolManager && msg.sender != hook) {
            revert DirectTransferToProtocolAddress();
        }
    }

    /// @dev Applies V2 fee-on-transfer direct burn and escrow to lpAdapter with zero swaps.
    function _applyV2EscrowIfNeeded(
        address from,
        address to,
        uint256 value,
        bool isBuy,
        bool isSell
    ) private returns (uint256 netAmount) {
        if (
            !graduated
                || venue != uint8(SafetyConstants.VenueType.UniswapV2)
                || v2Pair == address(0)
                || (!isBuy && !isSell)
                || (from != v2Pair && to != v2Pair)
        ) {
            return value;
        }

        uint256 burnFee = (value * SafetyConstants.BURN_FEE_BPS) / SafetyConstants.BPS_DENOMINATOR;
        uint256 creatorBps = isBuy ? buyCreatorFeeBps : sellCreatorFeeBps;
        uint256 ethFeeBps = SafetyConstants.PLATFORM_FEE_BPS
            + SafetyConstants.LIQUIDITY_FEE_BPS
            + SafetyConstants.HOLDER_BOOST_FEE_BPS
            + creatorBps;
        uint256 escrowFee = (value * ethFeeBps) / SafetyConstants.BPS_DENOMINATOR;
        uint256 creatorPortion = (value * creatorBps) / SafetyConstants.BPS_DENOMINATOR;
        if (creatorPortion > escrowFee) creatorPortion = escrowFee;

        netAmount = value - burnFee - escrowFee;
        if (burnFee > 0) {
            super._update(from, address(0), burnFee);
        }
        if (escrowFee > 0) {
            super._update(from, lpAdapter, escrowFee);
            _v2EscrowTotal += escrowFee;
            _v2EscrowCreator += creatorPortion;
        }
    }

    /// @dev Enforces opening-phase caps or permanent 1% W1 whale wall and records the buy lot.
    function _enforceBuyCapsAndRecord(address buyer, uint256 netAmount, bool inOpening) private {
        if (inOpening) {
            uint256 blk = BlockNumberLib.currentBlock();
            if (lastBuyBlock[buyer] == blk) revert OneBuyPerBlockInOpeningPhase();
            lastBuyBlock[buyer] = blk;

            uint256 maxTx = (SafetyConstants.TOTAL_SUPPLY * SafetyConstants.OPENING_MAX_TX_BPS)
                / SafetyConstants.BPS_DENOMINATOR;
            if (netAmount > maxTx) revert OpeningTxCapExceeded();

            uint256 maxBlk = (SafetyConstants.TOTAL_SUPPLY * uint256(openingPerBlockCapBps))
                / SafetyConstants.BPS_DENOMINATOR;
            if (blockBuyVolume[blk] + netAmount > maxBlk) revert OpeningBlockCapExceeded();
            blockBuyVolume[blk] += netAmount;

            uint256 maxWalletOpen = (
                SafetyConstants.TOTAL_SUPPLY * SafetyConstants.OPENING_MAX_WALLET_BPS
            ) / SafetyConstants.BPS_DENOMINATOR;
            if (balanceOf(buyer) + netAmount > maxWalletOpen) revert WalletCapExceeded();
        } else {
            uint256 maxWallet = (SafetyConstants.TOTAL_SUPPLY * SafetyConstants.WHALE_WALL_BPS)
                / SafetyConstants.BPS_DENOMINATOR;
            if (balanceOf(buyer) + netAmount > maxWallet) revert WalletCapExceeded();
        }

        _ledgers[buyer].recordBuy(block.timestamp, launchTimestamp, netAmount);
    }

    /// @dev Coalesces matured lots and consumes `amount` under the tenure-adjusted unlock ramp.
    function _consumeOutflow(address account, uint256 amount)
        private
        returns (LotLedgerLib.ConsumeResult memory res)
    {
        uint256 now_ = block.timestamp;
        uint256 tenure = _twabs[account].tenureAt(now_);
        uint256 effectiveRamp = TwabLib.computeEffectiveRampDuration(lockupPeriod, tenure);

        LotLedgerLib.SellableResult memory sr =
            _ledgers[account].coalesceAndComputeSellable(now_, lockupPeriod, effectiveRamp);

        (uint256 winStart, uint256 winEnd) = _openBoostWindow(now_);
        res = _ledgers[account].consumeForSell(
            amount, sr.sellable, now_, lockupPeriod, effectiveRamp, winStart, winEnd
        );
    }

    /// @dev Updates TWAB, resets tenure proportionally on trims, and notifies BoostVault forfeits.
    function _finalizeOutflow(
        address account,
        uint256 balBefore,
        LotLedgerLib.ConsumeResult memory cr
    ) private {
        uint256 balAfter = balanceOf(account);
        _twabs[account].update(block.timestamp, balAfter);
        _twabs[account].proportionalReset(balBefore, balAfter);

        for (uint256 i = 0; i < cr.forfeitCount; i++) {
            IBoostVault(boostVault).forfeitCohort(account, cr.forfeitCohortIds[i]);
        }
    }

    /// @dev Computes the currently open 48h Birthday Boost claim window, or (0, 0) if none.
    function _openBoostWindow(uint256 now_)
        private
        view
        returns (uint256 winStart, uint256 winEnd)
    {
        uint256 firstOpen = launchTimestamp
            + SafetyConstants.BOOST_COHORT_DURATION
            + SafetyConstants.BOOST_ANNIVERSARY;
        if (now_ < firstOpen) return (0, 0);

        uint256 epochIdx = (now_ - firstOpen) / SafetyConstants.BOOST_COHORT_DURATION;
        uint256 start = firstOpen + epochIdx * SafetyConstants.BOOST_COHORT_DURATION;
        uint256 end = start + SafetyConstants.BOOST_CLAIM_WINDOW;
        if (now_ < end) {
            return (start, end);
        }
        return (0, 0);
    }
}
