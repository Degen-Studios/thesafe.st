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

/// Canonical Multicall3 deployment, identical on Base, Base Sepolia, and most EVM chains.
pub const MULTICALL3_ADDRESS: alloy::primitives::Address =
    alloy::primitives::address!("cA11bde05977b3631167028862bE2a173976CA11");

mod multicall3_abi {
    use alloy::sol;
    sol! {
        #[allow(missing_docs)]
        #[sol(rpc)]
        interface Multicall3 {
            struct Call3 {
                address target;
                bool allowFailure;
                bytes callData;
            }

            struct Result {
                bool success;
                bytes returnData;
            }

            function aggregate3(Call3[] calldata calls)
                external
                payable
                returns (Result[] memory returnData);

            function getBlockNumber() external view returns (uint256 blockNumber);
            function getCurrentBlockTimestamp() external view returns (uint256 timestamp);
        }
    }
}

/// Wrap an encoded contract read for inclusion in a `Multicall3::aggregate3` batch.
/// `allowFailure` is always set so a single reverting slot cannot sink the whole batch.
pub fn mc_call<C: alloy::sol_types::SolCall>(
    target: alloy::primitives::Address,
    call: C,
) -> Multicall3::Call3 {
    Multicall3::Call3 {
        target,
        allowFailure: true,
        callData: call.abi_encode().into(),
    }
}

/// Decode the return payload of batch slot `idx`. Returns `None` when the slot
/// reverted, is missing, or carries malformed return data, letting callers apply
/// their own per-field fallback.
pub fn mc_decode<C: alloy::sol_types::SolCall>(
    results: &[Multicall3::Result],
    idx: usize,
) -> Option<C::Return> {
    let slot = results.get(idx)?;
    if !slot.success {
        return None;
    }
    C::abi_decode_returns(&slot.returnData).ok()
}

pub use autonomous_treasury_abi::AutonomousTreasury;
pub use bonding_curve_abi::BondingCurve;
pub use boost_vault_abi::BoostVault;
pub use cto_governor_abi::CTOGovernor;
pub use fee_disbursement_abi::FeeDisbursementContract;
pub use multicall3_abi::Multicall3;
pub use safe_super_hook_abi::SafeSuperHook;
pub use safe_super_token_abi::SafeSuperToken;
pub use sibling_registry_abi::SiblingRegistry;
pub use token_factory_abi::TokenFactory;
pub use uniswap_v2_adapter_abi::UniswapV2Adapter;
pub use uniswap_v4_adapter_abi::UniswapV4Adapter;
