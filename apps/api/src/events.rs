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
