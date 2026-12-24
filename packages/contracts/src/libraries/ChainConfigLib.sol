// packages/contracts/src/libraries/ChainConfigLib.sol
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title ChainConfigLib
/// @notice Immutable chain-admission registry (Whitepaper sections 8.0 and 8.2).
///         Admitted chains are hard-coded and switched strictly on block.chainid.
///         There is NO owner, role, or admin path to admit a new chain, override
///         addresses, or change caps on any live chain. The only injection path is
///         the Anvil-only (chain id 31337) deterministic test-config slot, which
///         exists purely so local Foundry tests can wire real deployed mocks and
///         grants zero power on every admitted production chain.
library ChainConfigLib {
    // ------------------------------------------------------------------
    // Admitted chain ids
    // ------------------------------------------------------------------

    /// @notice Base Mainnet.
    uint256 internal constant BASE_MAINNET = 8453;
    /// @notice Robinhood Chain (Arbitrum Nitro based).
    uint256 internal constant ROBINHOOD_CHAIN = 4663;
    /// @notice Base Sepolia testnet.
    uint256 internal constant BASE_SEPOLIA = 84532;
    /// @notice Local Foundry Anvil.
    uint256 internal constant ANVIL_LOCAL = 31337;

    // ------------------------------------------------------------------
    // Errors
    // ------------------------------------------------------------------

    /// @notice Thrown when executing on a chain that is not admitted.
    error ChainNotAdmitted();
    /// @notice Thrown when reading 31337 config before tests inject it.
    error TestConfigNotSet();
    /// @notice Thrown when injected test config words hold out-of-range values.
    error InvalidTestConfig();
    /// @notice Thrown when attempting test injection outside Anvil (31337).
    error TestInjectionOnlyOnAnvil();

    // ------------------------------------------------------------------
    // Types
    // ------------------------------------------------------------------

    /// @notice Chain-admitted DEX infrastructure configuration.
    struct ChainConfig {
        // Uniswap V4 singleton PoolManager.
        address poolManager;
        // Uniswap V4 PositionManager (mint, modify, sealed custody entrypoints).
        address positionManager;
        // Uniswap V2 style factory for the fallback venue.
        address v2Factory;
        // Uniswap V2 style router for the fallback venue.
        address v2Router;
        // Canonical wrapped ETH.
        address weth;
        // Per-block opening-phase buy cap in bps of supply (chain tuned).
        uint16 openingPerBlockCapBps;
    }

    // ------------------------------------------------------------------
    // Canonical addresses
    // ------------------------------------------------------------------

    // Base Mainnet (8453) Uniswap V4 and V2 deployments.
    address internal constant BASE_POOL_MANAGER = 0x498581fF718922c3f8e6A244956aF099B2652b2b;
    address internal constant BASE_POSITION_MANAGER = 0x7C5f5A4bBd8fD63184577525326123B519429bDc;
    address internal constant BASE_V2_FACTORY = 0x8909Dc15e40173Ff4699343b6eB8132c65e18eC6;
    address internal constant BASE_V2_ROUTER = 0x4752ba5DBc23f44D87826276BF6Fd6b1C372aD24;
    address internal constant BASE_WETH = 0x4200000000000000000000000000000000000006;

    // Robinhood Chain (4663) Uniswap V4 deployments.
    address internal constant ROBINHOOD_POOL_MANAGER = 0x8366a39CC670B4001A1121B8F6A443A643e40951;
    address internal constant ROBINHOOD_POSITION_MANAGER = 0x58daec3116aae6D93017bAAea7749052E8a04fA7;

    // Base Sepolia (84532) Uniswap V4 deployments (labs-supported).
    address internal constant BASE_SEPOLIA_POOL_MANAGER = 0x05E73354cFDd6745C338b50BcFDfA3Aa6fA03408;
    address internal constant BASE_SEPOLIA_POSITION_MANAGER = 0x4B2C77d209D3405F41a037Ec6c77F7F5b8e2ca80;
    address internal constant BASE_SEPOLIA_WETH = 0x4200000000000000000000000000000000000006;

    // ------------------------------------------------------------------
    // Anvil-only test-config storage
    // ------------------------------------------------------------------

    // Deterministic slot layout for local test injection. Each address occupies
    // one full storage slot; the cap occupies TEST_CONFIG_SLOT + 5. These slots
    // are read ONLY when block.chainid == 31337 and can never affect live chains.
    // The slot is an ASCII-namespaced constant ("safest.chainconfig") chosen to
    // avoid colliding with ordinary contract storage layouts.
    bytes32 internal constant TEST_CONFIG_SLOT =
        0x7361666573742e636861696e636f6e6669670000000000000000000000000000;

    /// @notice Injects DEX config for local Foundry tests. Callable by anyone,
    ///         but reverts on every chain except Anvil (31337), so it grants no
    ///         power on Base, Robinhood Chain, or any other admitted chain.
    ///         Writes persist in storage so tests can inject during setUp and
    ///         read across later transactions.
    /// @param cfg The config to write into the deterministic test slots.
    function setTestConfig(ChainConfig calldata cfg) internal {
        if (block.chainid != ANVIL_LOCAL) revert TestInjectionOnlyOnAnvil();
        // Copy calldata members into locals: inline assembly cannot resolve
        // calldata struct member access directly.
        address poolManager = cfg.poolManager;
        address positionManager = cfg.positionManager;
        address v2Factory = cfg.v2Factory;
        address v2Router = cfg.v2Router;
        address weth = cfg.weth;
        uint256 cap = cfg.openingPerBlockCapBps;
        bytes32 slot = TEST_CONFIG_SLOT;
        assembly {
            sstore(slot, poolManager)
            sstore(add(slot, 1), positionManager)
            sstore(add(slot, 2), v2Factory)
            sstore(add(slot, 3), v2Router)
            sstore(add(slot, 4), weth)
            sstore(add(slot, 5), cap)
        }
    }

    // ------------------------------------------------------------------
    // Chain admission
    // ------------------------------------------------------------------

    /// @notice Returns true when the given chain id is admitted for launches.
    function isAdmitted(uint256 chainId) internal pure returns (bool) {
        return
            chainId == BASE_MAINNET
                || chainId == ROBINHOOD_CHAIN
                || chainId == BASE_SEPOLIA
                || chainId == ANVIL_LOCAL;
    }

    /// @notice Returns the admission config for the current chain, switching
    ///         strictly on block.chainid. Reverts ChainNotAdmitted otherwise.
    function current() internal view returns (ChainConfig memory cfg) {
        cfg = get(block.chainid);
    }

    /// @notice Returns the admission config for an explicit chain id.
    /// @param chainId Chain id to resolve.
    /// @return cfg The chain configuration.
    function get(uint256 chainId) internal view returns (ChainConfig memory cfg) {
        if (chainId == BASE_MAINNET) {
            // Base Mainnet: 0.5% of supply per ~2s block during the opening phase.
            cfg = ChainConfig({
                poolManager: BASE_POOL_MANAGER,
                positionManager: BASE_POSITION_MANAGER,
                v2Factory: BASE_V2_FACTORY,
                v2Router: BASE_V2_ROUTER,
                weth: BASE_WETH,
                openingPerBlockCapBps: 50
            });
        } else if (chainId == ROBINHOOD_CHAIN) {
            // Robinhood Chain: tuned for Arbitrum Nitro ~0.25s blocks (0.15%/block).
            // PLACEHOLDER: no canonical Uniswap V2 deployment exists on Robinhood
            // Chain yet, so v2Factory, v2Router and weth are zero placeholders.
            // The V4 venue is primary on this chain; the V2 fallback venue must
            // not be used on 4663 until real deployments are admitted here.
            cfg = ChainConfig({
                poolManager: ROBINHOOD_POOL_MANAGER,
                positionManager: ROBINHOOD_POSITION_MANAGER,
                v2Factory: address(0), // PLACEHOLDER: no V2 factory on Robinhood Chain
                v2Router: address(0), // PLACEHOLDER: no V2 router on Robinhood Chain
                weth: address(0), // PLACEHOLDER: no canonical WETH on Robinhood Chain
                openingPerBlockCapBps: 15
            });
        } else if (chainId == BASE_SEPOLIA) {
            // Base Sepolia: same per-block cap as Base Mainnet for parity testing.
            // PLACEHOLDER: zero V2 entries because no canonical V2 deployment is
            // admitted on Base Sepolia; test V2 flows on Anvil (31337) instead.
            cfg = ChainConfig({
                poolManager: BASE_SEPOLIA_POOL_MANAGER,
                positionManager: BASE_SEPOLIA_POSITION_MANAGER,
                v2Factory: address(0), // PLACEHOLDER: no admitted V2 factory on Base Sepolia
                v2Router: address(0), // PLACEHOLDER: no admitted V2 router on Base Sepolia
                weth: BASE_SEPOLIA_WETH,
                openingPerBlockCapBps: 50
            });
        } else if (chainId == ANVIL_LOCAL) {
            cfg = _loadTestConfig();
        } else {
            revert ChainNotAdmitted();
        }
    }

    /// @dev Loads the deterministic Anvil test config. Reverts TestConfigNotSet
    ///      until tests inject real deployed mock addresses via setTestConfig.
    function _loadTestConfig() private view returns (ChainConfig memory cfg) {
        bytes32 slot = TEST_CONFIG_SLOT;
        uint256 poolManager;
        uint256 positionManager;
        uint256 v2Factory;
        uint256 v2Router;
        uint256 weth;
        uint256 cap;
        assembly {
            poolManager := sload(slot)
            positionManager := sload(add(slot, 1))
            v2Factory := sload(add(slot, 2))
            v2Router := sload(add(slot, 3))
            weth := sload(add(slot, 4))
            cap := sload(add(slot, 5))
        }
        if (poolManager == 0 && positionManager == 0 && weth == 0) revert TestConfigNotSet();
        cfg = ChainConfig({
            // Storage slots were written from full addresses by setTestConfig,
            // so the narrow casts below cannot truncate.
            poolManager: _toAddress(poolManager),
            positionManager: _toAddress(positionManager),
            v2Factory: _toAddress(v2Factory),
            v2Router: _toAddress(v2Router),
            weth: _toAddress(weth),
            openingPerBlockCapBps: _toCapBps(cap)
        });
    }

    /// @dev Narrows a raw storage word into an address. The word was written by
    ///      setTestConfig from a full address, so no bits are lost.
    function _toAddress(uint256 word) private pure returns (address) {
        if (word > type(uint160).max) revert InvalidTestConfig();
        // casting to 'uint160' is safe because word is bounded by the check
        // above (test slots were written from full addresses).
        // forge-lint: disable-next-line(unsafe-typecast)
        return address(uint160(word));
    }

    /// @dev Narrows a raw storage word into the per-block cap bps field. The
    ///      word was written by setTestConfig from a uint16 cap.
    function _toCapBps(uint256 word) private pure returns (uint16) {
        if (word > type(uint16).max) revert InvalidTestConfig();
        // casting to 'uint16' is safe because word is bounded by the check
        // above (the slot was written from a uint16 cap).
        // forge-lint: disable-next-line(unsafe-typecast)
        return uint16(word);
    }
}