// apps/api/src/routes/wallet.rs
//! Live on-chain holder vault, lockup ramp, TWAB tenure, and Birthday Boost cohort endpoint.

use std::str::FromStr;

use alloy::primitives::{Address, U256};
use alloy::providers::ProviderBuilder;
use axum::Json;
use axum::extract::{Path, State};
use axum::response::IntoResponse;
use chrono::Utc;
use serde::{Deserialize, Serialize};

use crate::abi::{
    BondingCurve, BoostVault, MULTICALL3_ADDRESS, Multicall3, SafeSuperHook, SafeSuperToken,
    UniswapV2Adapter, mc_call, mc_decode,
};
use crate::config::chain_meta;
use crate::db::repo::{self, normalize_hex};
use crate::routes::ApiError;
use crate::state::AppState;

const BOOST_COHORT_SECONDS: u64 = 30 * 86_400;
const MAX_BOOST_COHORTS: u64 = 13;

#[derive(Debug, Deserialize)]
pub struct WalletPath {
    pub chain_id: u64,
    pub token: String,
    pub address: String,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BoostCohortView {
    pub epoch_id: u64,
    pub cohort_balance: String,
    pub window_start: String,
    pub window_end: String,
    pub committed: bool,
    pub claimed: bool,
    pub forfeited: bool,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WalletPositionResponse {
    pub chain_id: u64,
    pub token: String,
    pub address: String,
    pub total_balance: String,
    pub free_balance: String,
    pub sellable_balance: String,
    pub locked_balance: String,
    pub unlocked_percent_bps: u64,
    pub active_bucket_count: String,
    pub lockup_period_seconds: String,
    pub tenure_seconds: String,
    pub ramp_discount_bps: u64,
    pub cto_min_age_met: bool,
    pub twab_14d: String,
    pub chain_timestamp: String,
    pub pending_curve_payout: String,
    pub pending_dex_payout: String,
    pub dex_payout_contract: Option<String>,
    pub cohorts: Vec<BoostCohortView>,
}

/// GET /api/v1/launches/{chain_id}/{token}/wallet/{address}
pub async fn get_wallet_position(
    State(state): State<AppState>,
    Path(path): Path<WalletPath>,
) -> Result<impl IntoResponse, ApiError> {
    let token_addr = Address::from_str(&path.token)
        .map_err(|_| ApiError::BadRequest("invalid token EVM address".into()))?;
    let holder_addr = Address::from_str(&path.address)
        .map_err(|_| ApiError::BadRequest("invalid wallet EVM address".into()))?;
    let chain_id_i64 = i64::try_from(path.chain_id)
        .map_err(|_| ApiError::BadRequest("invalid chain_id".into()))?;

    let token_hex = normalize_hex(&format!("{token_addr:#x}"));
    let holder_hex = normalize_hex(&format!("{holder_addr:#x}"));
    let cache_key = (path.chain_id, token_hex.clone(), holder_hex.clone());
    if let Some(cached) = state.rpc_cache.wallet_position.get(&cache_key) {
        return Ok(Json(cached));
    }

    let rpc_url = chain_meta(path.chain_id)
        .and_then(|m| m.rpc_url())
        .ok_or_else(|| ApiError::NotFound(format!("unsupported chain {}", path.chain_id)))?;

    let provider = ProviderBuilder::new().connect_http(
        rpc_url
            .parse()
            .map_err(|_| ApiError::Internal("invalid chain RPC URL".into()))?,
    );
    let mc = Multicall3::new(MULTICALL3_ADDRESS, &provider);

    // Resolve suite addresses from DB when available, otherwise directly from
    // SafeSuperToken inside batch 1 so pull-fallback ETH and boost cohorts work
    // even when DB metadata is unavailable.
    let mut boost_addr = Address::ZERO;
    let mut curve_addr = Address::ZERO;
    let mut dex_payout_addr = Address::ZERO;
    let mut is_v4_dex = true;
    let mut resolve_suite_onchain = true;

    if let Some(db) = state.db.as_ref()
        && let Some(launch) = repo::get_launch_by_token(db, chain_id_i64, &token_hex).await?
    {
        boost_addr = Address::from_str(&launch.boost_vault).unwrap_or(Address::ZERO);
        curve_addr = Address::from_str(&launch.curve).unwrap_or(Address::ZERO);
        is_v4_dex = launch.venue == 0;
        if !is_v4_dex {
            dex_payout_addr = Address::from_str(&launch.lp_adapter).unwrap_or(Address::ZERO);
        }
        // For v4 venues the hook address is resolved from the token itself in
        // batch 1 (SafeSuperToken.hook), never from a manifest guess: v1 and v1.1
        // tokens on the same chain each bind their own immutable SafeSuperHook.
        if !boost_addr.is_zero() && !curve_addr.is_zero() {
            resolve_suite_onchain = false;
        }
    }

    // Batch 1: holder balances, lockup ramp inputs, token launch timestamp, the
    // chain clock, and (when needed) suite addresses. Slot layout:
    //   0 balanceOf  1 freeBalanceOf  2 sellableBalanceOf  3 bucketCountOf
    //   4 lockupPeriod  5 tenureOf  6 launchTimestamp  7 getCurrentBlockTimestamp
    //   8..11 boostVault, curve, hook, lpAdapter (suite reads); the hook slot is
    //   included whenever resolve_suite_onchain or the launch is a v4 venue so
    //   v1 and v1.1 tokens each resolve their own immutable SafeSuperHook.
    let mut hook_slot: Option<usize> = None;
    let mut calls = Vec::with_capacity(12);
    calls.push(mc_call(
        token_addr,
        SafeSuperToken::balanceOfCall {
            account: holder_addr,
        },
    ));
    calls.push(mc_call(
        token_addr,
        SafeSuperToken::freeBalanceOfCall {
            account: holder_addr,
        },
    ));
    calls.push(mc_call(
        token_addr,
        SafeSuperToken::sellableBalanceOfCall {
            account: holder_addr,
        },
    ));
    calls.push(mc_call(
        token_addr,
        SafeSuperToken::bucketCountOfCall {
            account: holder_addr,
        },
    ));
    calls.push(mc_call(token_addr, SafeSuperToken::lockupPeriodCall));
    calls.push(mc_call(
        token_addr,
        SafeSuperToken::tenureOfCall {
            account: holder_addr,
        },
    ));
    calls.push(mc_call(token_addr, SafeSuperToken::launchTimestampCall));
    calls.push(mc_call(
        MULTICALL3_ADDRESS,
        Multicall3::getCurrentBlockTimestampCall,
    ));
    if resolve_suite_onchain {
        calls.push(mc_call(token_addr, SafeSuperToken::boostVaultCall));
        calls.push(mc_call(token_addr, SafeSuperToken::curveCall));
    }
    if resolve_suite_onchain || is_v4_dex {
        hook_slot = Some(calls.len());
        calls.push(mc_call(token_addr, SafeSuperToken::hookCall));
    }
    if resolve_suite_onchain {
        calls.push(mc_call(token_addr, SafeSuperToken::lpAdapterCall));
    }

    // A failed batch degrades to the same zero/wall-clock defaults the old
    // per-call unwrap_or fallbacks produced, so the response shape never changes.
    let batch1 = match mc.aggregate3(calls).call().await {
        Ok(res) => res,
        Err(err) => {
            tracing::warn!(error = %err, "multicall3 batch 1 failed for wallet position; using defaults");
            Vec::new()
        }
    };

    let total_balance =
        mc_decode::<SafeSuperToken::balanceOfCall>(&batch1, 0).unwrap_or_default();
    let free_balance =
        mc_decode::<SafeSuperToken::freeBalanceOfCall>(&batch1, 1).unwrap_or_default();
    let sellable_balance =
        mc_decode::<SafeSuperToken::sellableBalanceOfCall>(&batch1, 2).unwrap_or_default();
    let locked_balance = total_balance.saturating_sub(sellable_balance);
    let bucket_count =
        mc_decode::<SafeSuperToken::bucketCountOfCall>(&batch1, 3).unwrap_or_default();
    let lockup_period =
        mc_decode::<SafeSuperToken::lockupPeriodCall>(&batch1, 4).unwrap_or_default();
    let tenure = mc_decode::<SafeSuperToken::tenureOfCall>(&batch1, 5).unwrap_or_default();
    let launch_ts =
        mc_decode::<SafeSuperToken::launchTimestampCall>(&batch1, 6).unwrap_or_default();

    // Anchor all time math to the chain clock; only fall back to wall time if the
    // timestamp slot failed or its value is out of u64 range.
    let now_ts = mc_decode::<Multicall3::getCurrentBlockTimestampCall>(&batch1, 7)
        .and_then(|ts| u64::try_from(ts).ok())
        .unwrap_or_else(|| u64::try_from(Utc::now().timestamp().max(0)).unwrap_or(0));
    let start_14d = now_ts.saturating_sub(14 * 86_400);

    if resolve_suite_onchain {
        if boost_addr.is_zero() {
            boost_addr =
                mc_decode::<SafeSuperToken::boostVaultCall>(&batch1, 8).unwrap_or(Address::ZERO);
        }
        if curve_addr.is_zero() {
            curve_addr =
                mc_decode::<SafeSuperToken::curveCall>(&batch1, 9).unwrap_or(Address::ZERO);
        }
    }
    // Resolve the payout target from the token's own immutable hook first; this
    // picks the exact SafeSuperHook bound by the token's protocol version
    // (v1 or v1.1) instead of trusting a manifest default.
    if dex_payout_addr.is_zero()
        && let Some(slot) = hook_slot
        && let Some(hook_addr) = mc_decode::<SafeSuperToken::hookCall>(&batch1, slot)
        && !hook_addr.is_zero()
    {
        dex_payout_addr = hook_addr;
        is_v4_dex = true;
    } else if resolve_suite_onchain
        && dex_payout_addr.is_zero()
        && let Some(adapter_addr) = mc_decode::<SafeSuperToken::lpAdapterCall>(&batch1, 11)
        && !adapter_addr.is_zero()
    {
        dex_payout_addr = adapter_addr;
        is_v4_dex = false;
    }

    // Batch 2: CTO minimum-age check, 14-day TWAB, optional pull-fallback ETH
    // pendingPayouts on curve & active DEX contract, and Birthday Boost cohorts.
    let mut calls2 = Vec::new();
    calls2.push(mc_call(
        token_addr,
        SafeSuperToken::minAgeMetCall {
            account: holder_addr,
            snapshotTs: U256::from(now_ts),
        },
    ));
    calls2.push(mc_call(
        token_addr,
        SafeSuperToken::twabAtCall {
            account: holder_addr,
            startTs: U256::from(start_14d),
            endTs: U256::from(now_ts),
        },
    ));

    let curve_payout_slot = if !curve_addr.is_zero() {
        let slot = calls2.len();
        calls2.push(mc_call(curve_addr, BondingCurve::pendingPayoutsCall(holder_addr)));
        Some(slot)
    } else {
        None
    };

    let dex_payout_slot = if !dex_payout_addr.is_zero() {
        let slot = calls2.len();
        if is_v4_dex {
            calls2.push(mc_call(
                dex_payout_addr,
                SafeSuperHook::pendingPayoutsCall(holder_addr),
            ));
        } else {
            calls2.push(mc_call(
                dex_payout_addr,
                UniswapV2Adapter::pendingPayoutsCall(holder_addr),
            ));
        }
        Some(slot)
    } else {
        None
    };

    let cohorts_base = calls2.len();

    // Inspect all active monthly Birthday Boost cohorts across the full 13-slot
    // ring buffer (365-day anniversary lands ~13 epochs after purchase).
    let mut cohort_epochs = Vec::new();
    if !boost_addr.is_zero() && !launch_ts.is_zero() {
        let launch_u64 = u64::try_from(launch_ts).unwrap_or(0);
        let current_epoch = now_ts.saturating_sub(launch_u64) / BOOST_COHORT_SECONDS;
        let first_epoch = current_epoch.saturating_sub(MAX_BOOST_COHORTS);
        for epoch_id in first_epoch..=current_epoch {
            let epoch_u256 = U256::from(epoch_id);
            calls2.push(mc_call(
                token_addr,
                SafeSuperToken::cohortAmountOfCall {
                    account: holder_addr,
                    epochId: epoch_u256,
                },
            ));
            calls2.push(mc_call(
                boost_addr,
                BoostVault::commitsCall {
                    _0: epoch_u256,
                    _1: holder_addr,
                },
            ));
            calls2.push(mc_call(
                boost_addr,
                BoostVault::epochWindowCall { epochId: epoch_u256 },
            ));
            cohort_epochs.push(epoch_id);
        }
    }

    let batch2 = match mc.aggregate3(calls2).call().await {
        Ok(res) => res,
        Err(err) => {
            tracing::warn!(error = %err, "multicall3 batch 2 failed for wallet position; using defaults");
            Vec::new()
        }
    };

    let cto_min_age_met =
        mc_decode::<SafeSuperToken::minAgeMetCall>(&batch2, 0).unwrap_or(false);
    let twab_14d = mc_decode::<SafeSuperToken::twabAtCall>(&batch2, 1).unwrap_or_default();
    let pending_curve_payout = curve_payout_slot
        .and_then(|slot| mc_decode::<BondingCurve::pendingPayoutsCall>(&batch2, slot))
        .unwrap_or_default();
    let pending_dex_payout = dex_payout_slot
        .and_then(|slot| {
            if is_v4_dex {
                mc_decode::<SafeSuperHook::pendingPayoutsCall>(&batch2, slot)
            } else {
                mc_decode::<UniswapV2Adapter::pendingPayoutsCall>(&batch2, slot)
            }
        })
        .unwrap_or_default();

    // Unlocked percentage in bps (0..=10000)
    let unlocked_percent_bps = if total_balance.is_zero() {
        10_000
    } else {
        let scaled = sellable_balance.saturating_mul(U256::from(10_000)) / total_balance;
        u64::try_from(scaled).unwrap_or(10_000).min(10_000)
    };

    // TWAB tenure shortens the linear unlock ramp linearly up to 50% (5000 bps) at 2 * lockupPeriod.
    let two_lockup = lockup_period.saturating_mul(U256::from(2));
    let ramp_discount_bps = if two_lockup.is_zero() {
        0
    } else {
        let capped = tenure.min(two_lockup);
        let bps = capped.saturating_mul(U256::from(5_000)) / two_lockup;
        u64::try_from(bps).unwrap_or(0).min(5_000)
    };

    // Retain non-empty/committed/claimed/forfeited cohorts plus the current epoch.
    let current_epoch = cohort_epochs.last().copied().unwrap_or(0);
    let mut cohorts = Vec::new();
    for (n, epoch_id) in cohort_epochs.into_iter().enumerate() {
        let base = cohorts_base + n * 3;
        let bal =
            mc_decode::<SafeSuperToken::cohortAmountOfCall>(&batch2, base).unwrap_or_default();
        let commit = mc_decode::<BoostVault::commitsCall>(&batch2, base + 1);
        let (committed, claimed, forfeited) = match commit {
            Some(c) => (!c.commitHash.is_zero(), c.claimed, c.forfeited),
            None => (false, false, false),
        };
        if bal.is_zero() && !committed && !claimed && !forfeited && epoch_id != current_epoch {
            continue;
        }
        let (win_start, win_end) =
            mc_decode::<BoostVault::epochWindowCall>(&batch2, base + 2)
                .map(|r| (r.windowStart, r.windowEnd))
                .unwrap_or_default();
        cohorts.push(BoostCohortView {
            epoch_id,
            cohort_balance: bal.to_string(),
            window_start: win_start.to_string(),
            window_end: win_end.to_string(),
            committed,
            claimed,
            forfeited,
        });
    }

    let response = WalletPositionResponse {
        chain_id: path.chain_id,
        token: token_hex,
        address: holder_hex,
        total_balance: total_balance.to_string(),
        free_balance: free_balance.to_string(),
        sellable_balance: sellable_balance.to_string(),
        locked_balance: locked_balance.to_string(),
        unlocked_percent_bps,
        active_bucket_count: bucket_count.to_string(),
        lockup_period_seconds: lockup_period.to_string(),
        tenure_seconds: tenure.to_string(),
        ramp_discount_bps,
        cto_min_age_met,
        twab_14d: twab_14d.to_string(),
        chain_timestamp: now_ts.to_string(),
        pending_curve_payout: pending_curve_payout.to_string(),
        pending_dex_payout: pending_dex_payout.to_string(),
        dex_payout_contract: (!dex_payout_addr.is_zero())
            .then(|| normalize_hex(&format!("{dex_payout_addr:#x}"))),
        cohorts,
    };

    let json_value = serde_json::to_value(&response)
        .map_err(|err| ApiError::Internal(format!("serialize wallet response: {err}")))?;
    state
        .rpc_cache
        .wallet_position
        .insert(cache_key, json_value.clone());

    Ok(Json(json_value))
}
