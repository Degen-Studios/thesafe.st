// packages/contracts/src/core/TokenFactory.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";

import {IHooks} from "@uniswap/v4-core/src/interfaces/IHooks.sol";
import {Hooks} from "@uniswap/v4-core/src/libraries/Hooks.sol";

import {SafetyConstants} from "../libraries/SafetyConstants.sol";
import {ChainConfigLib} from "../libraries/ChainConfigLib.sol";
import {ITokenFactory} from "../interfaces/ITokenFactory.sol";
import {IBondingCurve} from "../interfaces/IBondingCurve.sol";
import {ISafeSuperHook} from "../interfaces/ISafeSuperHook.sol";
import {ISiblingRegistry} from "../interfaces/ISiblingRegistry.sol";
import {IUniswapV2FactoryMinimal} from "../interfaces/IUniswapV2Minimal.sol";
import {SiblingRegistry} from "./SiblingRegistry.sol";
import {
    TokenDeployer,
    CurveDeployer,
    AdapterDeployer,
    TreasuryDeployer,
    GovernanceDeployer
} from "./SuiteDeployers.sol";

/// @title TokenFactory
/// @notice Immutable, zero-admin factory for launching TheSafe.st SafeSuperToken v1.1
///         suites (Whitepaper sections 8.0, 8.2, 8.7).
///
///         Launch scope: single-chain launches only until an audited bridge exists.
///         A future unbridged dual-chain model would fall back to 500M tokens per
///         chain; v1 tokens and their deployments are untouched by v1.1.
///
///         Key invariants:
///         - Chain admission and DEX infrastructure resolve strictly from
///           ChainConfigLib on `block.chainid` (zero owner power to admit chains).
///         - No chain-specific DEX address appears in constructor arguments, so
///           TokenFactory, SiblingRegistry, and every launched suite deploy to
///           identical CREATE2 addresses across Base (8453) and Robinhood Chain (4663).
///         - After the one-time `bindHook` bootstrap step binds the mined
///           SafeSuperHook singleton, zero admin surface remains anywhere in the
///           factory or in any launched suite.
contract TokenFactory is ITokenFactory, ReentrancyGuardTransient {
    // ------------------------------------------------------------------
    // Errors
    // ------------------------------------------------------------------

    /// @notice Thrown when a required address is zero.
    error ZeroAddress();
    /// @notice Thrown when a caller is not the one-time bootstrapper.
    error Unauthorized();
    /// @notice Thrown when bindHook is called after the singleton hook is bound.
    error HookAlreadyBound();
    /// @notice Thrown when launching before the singleton hook is bound.
    error HookNotBound();
    /// @notice Thrown when the candidate hook fails SiblingRegistry or flag checks.
    error InvalidHook();
    /// @notice Thrown when getDeployParams is called outside an active launchToken call.
    error NoActiveDeployment();
    /// @notice Thrown when token name or symbol is empty or exceeds bounds.
    error InvalidMetadata();
    /// @notice Thrown when lockupPeriod falls outside [3 days, 14 days].
    error InvalidLockupPeriod();
    /// @notice Thrown when buy or sell creator fee exceeds 200 bps.
    error InvalidCreatorFee();
    /// @notice Thrown when the selected DEX venue has zero infrastructure on this chain.
    error VenueNotSupportedOnChain();
    /// @notice Thrown if any CREATE2 deployed address disagrees with its predicted address.
    error AddressMismatch();

    // ------------------------------------------------------------------
    // Events
    // ------------------------------------------------------------------

    /// @notice Emitted once when the immutable chain-singleton SafeSuperHook is bound.
    event HookBound(address indexed hook);

    // ------------------------------------------------------------------
    // Types
    // ------------------------------------------------------------------

    /// @notice Deterministic predicted addresses of a 7-contract launch suite.
    struct SuiteAddresses {
        address token;
        address curve;
        address lpAdapter;
        address feeDisbursement;
        address treasury;
        address boostVault;
        address governor;
    }

    // ------------------------------------------------------------------
    // Constants
    // ------------------------------------------------------------------

    bytes32 private constant REGISTRY_SALT = keccak256("safest.v1.1.sibling-registry");
    bytes32 private constant SALT_TAG_TOKEN = keccak256("TOKEN");
    bytes32 private constant SALT_TAG_CURVE = keccak256("CURVE");
    bytes32 private constant SALT_TAG_ADAPTER = keccak256("ADAPTER");
    bytes32 private constant SALT_TAG_FDC = keccak256("FDC");
    bytes32 private constant SALT_TAG_TREASURY = keccak256("TREASURY");
    bytes32 private constant SALT_TAG_BOOST = keccak256("BOOST");
    bytes32 private constant SALT_TAG_GOVERNOR = keccak256("GOVERNOR");

    // Transient slot marking an active launchToken staging window.
    bytes32 private constant STAGED_FLAG_SLOT =
        0x5a7f8e9d1c2b3a4f5e6d7c8b9a0f1e2d3c4b5a6f7e8d9c0b1a2f3e4d5c6b7a89;

    // ------------------------------------------------------------------
    // Immutable configuration
    // ------------------------------------------------------------------

    address public immutable platformTreasury;
    address public immutable siblingRegistry;
    address public immutable tokenDeployer;
    address public immutable curveDeployer;
    address public immutable adapterDeployer;
    address public immutable treasuryDeployer;
    address public immutable governanceDeployer;
    address private immutable _bootstrapper;

    // ------------------------------------------------------------------
    // State
    // ------------------------------------------------------------------

    /// @notice Bound chain-singleton SafeSuperHook (set once via bindHook, then immutable).
    address public hook;

    /// @notice Monotonic per-deployer launch nonce for deterministic launchId derivation.
    mapping(address => uint256) public deployerNonce;

    /// @dev Ephemeral staging buffer populated ONLY during launchToken and deleted before return.
    SafetyConstants.DeployParams private _stagedParams;

    // ------------------------------------------------------------------
    // Constructor (identical across Base 8453 and Robinhood Chain 4663)
    // ------------------------------------------------------------------

    constructor(
        address platformTreasury_,
        address tokenDeployer_,
        address curveDeployer_,
        address adapterDeployer_,
        address treasuryDeployer_,
        address governanceDeployer_,
        address bootstrapper_
    ) {
        if (
            platformTreasury_ == address(0) || tokenDeployer_ == address(0)
                || curveDeployer_ == address(0) || adapterDeployer_ == address(0)
                || treasuryDeployer_ == address(0) || governanceDeployer_ == address(0)
                || bootstrapper_ == address(0)
        ) {
            revert ZeroAddress();
        }

        platformTreasury = platformTreasury_;
        tokenDeployer = tokenDeployer_;
        curveDeployer = curveDeployer_;
        adapterDeployer = adapterDeployer_;
        treasuryDeployer = treasuryDeployer_;
        governanceDeployer = governanceDeployer_;
        _bootstrapper = bootstrapper_;

        // Deploy the append-only, factory-only SiblingRegistry deterministically.
        siblingRegistry = address(new SiblingRegistry{salt: REGISTRY_SALT}());
    }

    // ------------------------------------------------------------------
    // One-time bootstrap hook binding (zero admin afterward)
    // ------------------------------------------------------------------

    /// @notice Binds the mined chain-singleton SafeSuperHook once after deployment.
    ///         Verifies exact hook permission flags (0x30CC) and SiblingRegistry binding.
    ///         Permanently disabled after first successful call.
    /// @param hook_ The deployed SafeSuperHook singleton address.
    function bindHook(address hook_) external {
        if (hook != address(0)) revert HookAlreadyBound();
        if (msg.sender != _bootstrapper) revert Unauthorized();
        if (hook_ == address(0)) revert ZeroAddress();
        if (ISafeSuperHook(hook_).siblingRegistry() != siblingRegistry) revert InvalidHook();

        Hooks.Permissions memory expected = Hooks.Permissions({
            beforeInitialize: true,
            afterInitialize: true,
            beforeAddLiquidity: false,
            afterAddLiquidity: false,
            beforeRemoveLiquidity: false,
            afterRemoveLiquidity: false,
            beforeSwap: true,
            afterSwap: true,
            beforeDonate: false,
            afterDonate: false,
            beforeSwapReturnDelta: true,
            afterSwapReturnDelta: true,
            afterAddLiquidityReturnDelta: false,
            afterRemoveLiquidityReturnDelta: false
        });
        Hooks.validateHookPermissions(IHooks(hook_), expected);

        hook = hook_;
        emit HookBound(hook_);
    }

    // ------------------------------------------------------------------
    // Anvil-only test config injection (reverts on every live chain)
    // ------------------------------------------------------------------

    /// @notice Injects mock DEX addresses on Anvil (chainId 31337) for local tests.
    ///         Reverts TestInjectionOnlyOnAnvil on Base, Robinhood Chain, and all live chains.
    function setTestConfig(ChainConfigLib.ChainConfig calldata cfg) external {
        ChainConfigLib.setTestConfig(cfg);
    }

    // ------------------------------------------------------------------
    // Launch entrypoint
    // ------------------------------------------------------------------

    /// @inheritdoc ITokenFactory
    function launchToken(SafetyConstants.LaunchParams calldata params)
        external
        payable
        nonReentrant
    {
        if (hook == address(0)) revert HookNotBound();
        _validateLaunchParams(params);

        ChainConfigLib.ChainConfig memory cfg = ChainConfigLib.current();
        _validateVenueOnChain(params.venue, cfg);

        uint256 nonce = deployerNonce[msg.sender]++;
        bytes32 launchId = keccak256(abi.encode(msg.sender, nonce, params.name, params.symbol));
        SuiteAddresses memory pred = _predictSuite(launchId, params.venue);

        _stageDeployParams(params, cfg, pred);
        _deploySuite(launchId, params.venue, pred);
        _clearStagedParams();

        SafetyConstants.LaunchRecord memory rec = SafetyConstants.LaunchRecord({
            token: pred.token,
            curve: pred.curve,
            lpAdapter: pred.lpAdapter,
            feeDisbursement: pred.feeDisbursement,
            treasury: pred.treasury,
            boostVault: pred.boostVault,
            governor: pred.governor,
            deployer: msg.sender,
            venue: params.venue,
            preset: params.preset,
            timestamp: block.timestamp
        });
        ISiblingRegistry(siblingRegistry).registerLaunch(launchId, rec);

        emit TokenLaunched(launchId, msg.sender, pred.token);

        if (msg.value > 0) {
            uint256 tokensOut = IBondingCurve(pred.curve).buyFor{value: msg.value}(msg.sender, 1);
            // Enforce positive output on optional atomic launch buy.
            if (tokensOut == 0) revert AddressMismatch();
        }
    }

    /// @inheritdoc ITokenFactory
    function getDeployParams() external view returns (SafetyConstants.DeployParams memory) {
        uint256 active;
        assembly {
            active := tload(STAGED_FLAG_SLOT)
        }
        if (active == 0) revert NoActiveDeployment();
        return _stagedParams;
    }

    // ------------------------------------------------------------------
    // Deterministic suite address prediction
    // ------------------------------------------------------------------

    /// @notice Predicts the exact launchId and all 7 deterministic CREATE2 addresses
    ///         for a future launch on any admitted chain sharing this factory address.
    function predictSuite(
        address deployer,
        uint256 nonce,
        string calldata name_,
        string calldata symbol_,
        SafetyConstants.VenueType venue
    ) external view returns (bytes32 launchId, SuiteAddresses memory suite) {
        launchId = keccak256(abi.encode(deployer, nonce, name_, symbol_));
        suite = _predictSuite(launchId, venue);
    }

    // ------------------------------------------------------------------
    // Internal helpers
    // ------------------------------------------------------------------

    function _validateLaunchParams(SafetyConstants.LaunchParams calldata params) private pure {
        uint256 nameLen = bytes(params.name).length;
        uint256 symbolLen = bytes(params.symbol).length;
        if (nameLen == 0 || nameLen > 64 || symbolLen == 0 || symbolLen > 32) {
            revert InvalidMetadata();
        }
        if (
            params.lockupPeriod < SafetyConstants.MIN_LOCKUP
                || params.lockupPeriod > SafetyConstants.MAX_LOCKUP
        ) {
            revert InvalidLockupPeriod();
        }
        if (
            params.buyCreatorFeeBps > SafetyConstants.MAX_CREATOR_FEE_BPS
                || params.sellCreatorFeeBps > SafetyConstants.MAX_CREATOR_FEE_BPS
        ) {
            revert InvalidCreatorFee();
        }
        if (params.creatorPayoutAddress == address(0)) revert ZeroAddress();
    }

    function _validateVenueOnChain(
        SafetyConstants.VenueType venue,
        ChainConfigLib.ChainConfig memory cfg
    ) private pure {
        if (venue == SafetyConstants.VenueType.UniswapV4) {
            if (cfg.poolManager == address(0) || cfg.positionManager == address(0)) {
                revert VenueNotSupportedOnChain();
            }
        } else {
            if (cfg.v2Factory == address(0) || cfg.v2Router == address(0) || cfg.weth == address(0))
            {
                revert VenueNotSupportedOnChain();
            }
        }
    }

    function _predictSuite(bytes32 launchId, SafetyConstants.VenueType venue)
        private
        view
        returns (SuiteAddresses memory suite)
    {
        suite.token = TokenDeployer(tokenDeployer).predict(
            address(this), _childSalt(launchId, SALT_TAG_TOKEN)
        );
        suite.curve = CurveDeployer(curveDeployer).predict(
            address(this), _childSalt(launchId, SALT_TAG_CURVE)
        );
        suite.lpAdapter = AdapterDeployer(adapterDeployer).predict(
            address(this), _childSalt(launchId, SALT_TAG_ADAPTER), venue
        );
        suite.feeDisbursement = TreasuryDeployer(treasuryDeployer).predictFdc(
            address(this), _childSalt(launchId, SALT_TAG_FDC)
        );
        suite.treasury = TreasuryDeployer(treasuryDeployer).predictTreasury(
            address(this), _childSalt(launchId, SALT_TAG_TREASURY)
        );
        suite.boostVault = GovernanceDeployer(governanceDeployer).predictBoostVault(
            address(this), _childSalt(launchId, SALT_TAG_BOOST)
        );
        suite.governor = GovernanceDeployer(governanceDeployer).predictGovernor(
            address(this), _childSalt(launchId, SALT_TAG_GOVERNOR)
        );
    }

    function _stageDeployParams(
        SafetyConstants.LaunchParams calldata params,
        ChainConfigLib.ChainConfig memory cfg,
        SuiteAddresses memory pred
    ) private {
        address v2Pair = address(0);
        if (params.venue == SafetyConstants.VenueType.UniswapV2) {
            v2Pair = IUniswapV2FactoryMinimal(cfg.v2Factory).getPair(pred.token, cfg.weth);
            if (v2Pair == address(0)) {
                v2Pair = IUniswapV2FactoryMinimal(cfg.v2Factory).createPair(pred.token, cfg.weth);
            }
        }
        _stagedParams = SafetyConstants.DeployParams({
            name: params.name,
            symbol: params.symbol,
            factory: address(this),
            deployer: msg.sender,
            token: pred.token,
            curve: pred.curve,
            lpAdapter: pred.lpAdapter,
            feeDisbursement: pred.feeDisbursement,
            treasury: pred.treasury,
            platformTreasury: platformTreasury,
            boostVault: pred.boostVault,
            governor: pred.governor,
            poolManager: cfg.poolManager,
            positionManager: cfg.positionManager,
            hook: hook,
            v2Factory: cfg.v2Factory,
            v2Router: cfg.v2Router,
            v2Pair: v2Pair,
            weth: cfg.weth,
            chainId: block.chainid,
            openingPerBlockCapBps: cfg.openingPerBlockCapBps,
            lockupPeriod: params.lockupPeriod,
            buyCreatorFeeBps: params.buyCreatorFeeBps,
            sellCreatorFeeBps: params.sellCreatorFeeBps,
            preset: params.preset,
            venue: params.venue,
            creatorPayoutAddress: params.creatorPayoutAddress
        });
        assembly {
            tstore(STAGED_FLAG_SLOT, 1)
        }
    }

    function _deploySuite(
        bytes32 launchId,
        SafetyConstants.VenueType venue,
        SuiteAddresses memory pred
    ) private {
        if (
            GovernanceDeployer(governanceDeployer).deployGovernor(
                _childSalt(launchId, SALT_TAG_GOVERNOR)
            ) != pred.governor
        ) revert AddressMismatch();

        if (
            GovernanceDeployer(governanceDeployer).deployBoostVault(
                _childSalt(launchId, SALT_TAG_BOOST)
            ) != pred.boostVault
        ) revert AddressMismatch();

        if (
            TreasuryDeployer(treasuryDeployer).deployTreasury(
                _childSalt(launchId, SALT_TAG_TREASURY)
            ) != pred.treasury
        ) revert AddressMismatch();

        if (
            TreasuryDeployer(treasuryDeployer).deployFdc(_childSalt(launchId, SALT_TAG_FDC))
                != pred.feeDisbursement
        ) revert AddressMismatch();

        if (
            AdapterDeployer(adapterDeployer).deploy(
                _childSalt(launchId, SALT_TAG_ADAPTER), venue
            ) != pred.lpAdapter
        ) revert AddressMismatch();

        if (
            CurveDeployer(curveDeployer).deploy(_childSalt(launchId, SALT_TAG_CURVE))
                != pred.curve
        ) revert AddressMismatch();

        if (
            TokenDeployer(tokenDeployer).deploy(_childSalt(launchId, SALT_TAG_TOKEN))
                != pred.token
        ) revert AddressMismatch();
    }

    function _clearStagedParams() private {
        assembly {
            tstore(STAGED_FLAG_SLOT, 0)
        }
        delete _stagedParams;
    }

    function _childSalt(bytes32 launchId, bytes32 tag) private pure returns (bytes32) {
        return keccak256(abi.encode(launchId, tag));
    }
}
