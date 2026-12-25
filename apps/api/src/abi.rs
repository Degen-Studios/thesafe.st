// apps/api/src/abi.rs
//! Typed Alloy contract bindings generated directly from canonical Solidity ABIs
//! in packages/contracts/abi/. Each contract sits in an isolated submodule so shared
//! library struct namespaces (SafetyConstants, ChainConfigLib) never collide.

#![allow(clippy::too_many_arguments)]

mod token_factory_abi {
    use alloy::sol;
    // TokenFactory.getDeployParams() returns an internal 26-field transient struct
    // used only during CREATE2 child construction (beyond Alloy's 24-tuple arity limit),
    // so we bind the public TokenFactory interface explicitly here.
    sol! {
        #[allow(missing_docs)]
        #[sol(rpc)]
        interface TokenFactory {
            struct PredictedSuite {
                address token;
                address curve;
                address lpAdapter;
                address feeDisbursement;
                address treasury;
                address boostVault;
                address governor;
            }

            event HookBound(address indexed hook);
            event TokenLaunched(bytes32 indexed launchId, address indexed deployer, address token);

            function hook() external view returns (address);
            function siblingRegistry() external view returns (address);
            function platformTreasury() external view returns (address);
            function deployerNonce(address deployer) external view returns (uint256);
            function predictSuite(
                address deployer,
                uint256 nonce,
                string calldata name_,
                string calldata symbol_,
                uint8 venue
            ) external view returns (bytes32 launchId, PredictedSuite memory suite);
        }
    }
}

mod sibling_registry_abi {
    use alloy::sol;
    sol!(
        #[allow(missing_docs)]
        #[sol(rpc)]
        SiblingRegistry,
        "../../packages/contracts/abi/SiblingRegistry.json"
    );
}

mod safe_super_token_abi {
    use alloy::sol;
    sol!(
        #[allow(missing_docs)]
        #[sol(rpc)]
        SafeSuperToken,
        "../../packages/contracts/abi/SafeSuperToken.json"
    );
}

mod bonding_curve_abi {
    use alloy::sol;
    sol!(
        #[allow(missing_docs)]
        #[sol(rpc)]
        BondingCurve,
        "../../packages/contracts/abi/BondingCurve.json"
    );
}

mod safe_super_hook_abi {
    use alloy::sol;
    sol!(
        #[allow(missing_docs)]
        #[sol(rpc)]
        SafeSuperHook,
        "../../packages/contracts/abi/SafeSuperHook.json"
    );
}

mod uniswap_v4_adapter_abi {
    use alloy::sol;
    sol!(
        #[allow(missing_docs)]
        #[sol(rpc)]
        UniswapV4Adapter,
        "../../packages/contracts/abi/UniswapV4Adapter.json"
    );
}

mod uniswap_v2_adapter_abi {
    use alloy::sol;
    sol!(
        #[allow(missing_docs)]
        #[sol(rpc)]
        UniswapV2Adapter,
        "../../packages/contracts/abi/UniswapV2Adapter.json"
    );
}

mod fee_disbursement_abi {
    use alloy::sol;
    sol!(
        #[allow(missing_docs)]
        #[sol(rpc)]
        FeeDisbursementContract,
        "../../packages/contracts/abi/FeeDisbursementContract.json"
    );
}

mod autonomous_treasury_abi {
    use alloy::sol;
    sol!(
        #[allow(missing_docs)]
        #[sol(rpc)]
        AutonomousTreasury,
        "../../packages/contracts/abi/AutonomousTreasury.json"
    );
}

mod boost_vault_abi {
    use alloy::sol;
    sol!(
        #[allow(missing_docs)]
        #[sol(rpc)]
        BoostVault,
        "../../packages/contracts/abi/BoostVault.json"
    );
}

mod cto_governor_abi {
    use alloy::sol;
    sol!(
        #[allow(missing_docs)]
        #[sol(rpc)]
        CTOGovernor,
        "../../packages/contracts/abi/CTOGovernor.json"
    );
}

pub use autonomous_treasury_abi::AutonomousTreasury;
pub use bonding_curve_abi::BondingCurve;
pub use boost_vault_abi::BoostVault;
pub use cto_governor_abi::CTOGovernor;
pub use fee_disbursement_abi::FeeDisbursementContract;
pub use safe_super_hook_abi::SafeSuperHook;
pub use safe_super_token_abi::SafeSuperToken;
pub use sibling_registry_abi::SiblingRegistry;
pub use token_factory_abi::TokenFactory;
pub use uniswap_v2_adapter_abi::UniswapV2Adapter;
pub use uniswap_v4_adapter_abi::UniswapV4Adapter;
