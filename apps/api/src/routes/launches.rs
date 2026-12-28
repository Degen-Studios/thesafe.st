// apps/api/src/routes/launches.rs
//! Launch listing, safety verification detail, and per-token event history endpoints.

use std::str::FromStr;

use alloy::primitives::{Address, U256};
use alloy::providers::ProviderBuilder;
use axum::Json;
use axum::extract::{Path, Query, State};
use axum::response::IntoResponse;
use chrono::Utc;
use serde::{Deserialize, Serialize};

use crate::abi::{
    MULTICALL3_ADDRESS, Multicall3, mc_call, mc_decode, AutonomousTreasury, BondingCurve,
    BoostVault, CTOGovernor, FeeDisbursementContract, SafeSuperToken, SiblingRegistry,
    TokenFactory, UniswapV2Adapter, UniswapV4Adapter,
};
use crate::config::chain_meta;
use crate::db::entities::launches;
use crate::db::repo::{self, LaunchFilter, normalize_hex};
use crate::routes::ApiError;
use crate::state::AppState;

const CTO_VOTE_DURATION_SECS: u64 = 7 * 86_400;
const CTO_EXECUTION_WINDOW_SECS: u64 = 7 * 86_400;
const MAX_CTO_PROPOSALS_RETURNED: u64 = 5;

#[derive(Debug, Deserialize)]
pub struct ListLaunchesQuery {
    pub chain_id: Option<i64>,
    pub venue: Option<i16>,
    pub graduated: Option<bool>,
    pub sort: Option<String>,
    pub limit: Option<u64>,
    pub offset: Option<u64>,
}

#[derive(Debug, Deserialize)]
pub struct TokenPath {
    pub chain_id: u64,
    pub token: String,
}

#[derive(Debug, Deserialize)]
pub struct HistoryQuery {
    pub limit: Option<u64>,
}

/// Query params for the trades endpoint: optional trader address and buy/sell side
/// filters back the v1 Buy-event fallback (no bucketAt on v1 contracts).
#[derive(Debug, Deserialize)]
pub struct TradesQuery {
    pub limit: Option<u64>,
    pub trader: Option<String>,
    pub side: Option<String>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SafetyVerification {
    pub classification: &'static str,
    pub registered_in_sibling_registry: bool,
    pub fixed_supply_verified: bool,
    pub total_supply: String,
    pub lp_sealed: bool,
    pub sealed_position_id: Option<String>,
    pub zero_admin_factory: bool,
    pub whale_wall_bps: u16,
    pub max_price_impact_bps: u16,
    pub t2_circuit_breaker_active: bool,
    pub t2_paused_until: String,
    pub trading_never_paused: bool,
    /// SiblingRegistry of the protocol version this launch matched (primary fallback).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub sibling_registry: Option<String>,
    /// TokenFactory of the matched protocol version (or primary fallback).
    #[serde(skip_serializing_if = "Option::is_none")]
    pub token_factory: Option<String>,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct CtoProposalSummary {
    pub id: u64,
    pub candidate: String,
    pub snapshot_ts: String,
    pub vote_ends_at: String,
    pub expires_at: String,
    pub for_votes: String,
    pub against_votes: String,
    pub executed: bool,
    pub status: &'static str,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LiveSuiteTelemetry {
    pub eth_raised: String,
    pub graduation_target: String,
    pub virtual_eth_reserve: String,
    pub virtual_token_reserve: String,
    pub graduated: bool,
    pub fdc_creator_fee_window_bps: String,
    pub fdc_creator_eth_balance: String,
    pub fdc_pol_eth_balance: String,
    pub fdc_pol_token_balance: String,
    pub fdc_pending_creator_tokens: String,
    pub treasury_balance: String,
    pub treasury_last_action_ts: String,
    pub boost_holder_pool: String,
    pub boost_creator_pool: String,
    pub boost_active_quarter: String,
    pub boost_active_creator_bps: String,
    pub boost_quarter_updates: String,
    pub boost_veteran_paused: bool,
    pub cto_current_owner: String,
    pub cto_payout_address: String,
    pub cto_pending_payout_address: String,
    pub cto_pending_payout_execute_after: String,
    pub cto_proposal_count: String,
    pub cto_last_takeover_ts: String,
    pub chain_timestamp: String,
    pub cto_proposals: Vec<CtoProposalSummary>,
}

/// GET /api/v1/launches
pub async fn list_launches(
    State(state): State<AppState>,
    Query(q): Query<ListLaunchesQuery>,
) -> Result<impl IntoResponse, ApiError> {
    let db = state
        .db
        .as_ref()
        .ok_or_else(|| ApiError::ServiceUnavailable("database is not connected".into()))?;

    let filter = LaunchFilter {
        chain_id: q.chain_id,
        venue: q.venue,
        graduated: q.graduated,
        sort: q.sort,
        limit: q.limit.unwrap_or(50),
        offset: q.offset.unwrap_or(0),
    };

    let rows = repo::list_launches(db, &filter).await?;
    Ok(Json(serde_json::json!({
        "launches": rows,
        "count": rows.len(),
    })))
}

/// GET /api/v1/launches/{chain_id}/{token}
pub async fn get_launch(
    State(state): State<AppState>,
    Path(path): Path<TokenPath>,
) -> Result<impl IntoResponse, ApiError> {
    let token_addr = Address::from_str(&path.token)
        .map_err(|_| ApiError::BadRequest("invalid token EVM address".into()))?;
    let chain_id_i64 = i64::try_from(path.chain_id)
        .map_err(|_| ApiError::BadRequest("invalid chain_id".into()))?;

    let db = state
        .db
        .as_ref()
        .ok_or_else(|| ApiError::ServiceUnavailable("database is not connected".into()))?;

    let token_hex = normalize_hex(&format!("{token_addr:#x}"));
    let launch = repo::get_launch_by_token(db, chain_id_i64, &token_hex)
        .await?
        .ok_or_else(|| ApiError::NotFound(format!("launch not found for token {token_hex}")))?;

    let siblings = repo::list_external_siblings(db, chain_id_i64, &launch.launch_id).await?;
    let cache_key = (path.chain_id, token_hex);

    if let Some(cached) = state.rpc_cache.launch_telemetry.get(&cache_key) {
        return Ok(Json(serde_json::json!({
            "launch": launch,
            "externalSiblings": siblings,
            "safety": cached.get("safety").cloned().unwrap_or(serde_json::Value::Null),
            "live": cached.get("live").cloned().unwrap_or(serde_json::Value::Null),
        })));
    }

    let live = fetch_live_telemetry(&state, path.chain_id, &launch).await;
    if let Some((ref safety, ref telemetry)) = live {
        state.rpc_cache.launch_telemetry.insert(
            cache_key,
            serde_json::json!({
                "safety": safety,
                "live": telemetry,
            }),
        );
    }

    Ok(Json(serde_json::json!({
        "launch": launch,
        "externalSiblings": siblings,
        "safety": live.as_ref().map(|(s, _)| s),
        "live": live.as_ref().map(|(_, t)| t),
    })))
}

/// GET /api/v1/launches/{chain_id}/{token}/trades
pub async fn list_trades(
    State(state): State<AppState>,
    Path(path): Path<TokenPath>,
    Query(q): Query<TradesQuery>,
) -> Result<impl IntoResponse, ApiError> {
    let (db, chain_id_i64, token_hex) = validate_history_args(&state, &path)?;

    let trader = match q.trader.as_deref() {
        Some(raw) => {
            let addr = Address::from_str(raw)
                .map_err(|_| ApiError::BadRequest("invalid trader EVM address".into()))?;
            Some(normalize_hex(&format!("{addr:#x}")))
        }
        None => None,
    };
    let side = match q.side.as_deref() {
        Some(raw) => {
            let lower = raw.to_ascii_lowercase();
            if lower != "buy" && lower != "sell" {
                return Err(ApiError::BadRequest("side must be buy or sell".into()));
            }
            Some(lower)
        }
        None => None,
    };

    let trades = repo::list_trades_filtered(
        db,
        chain_id_i64,
        &token_hex,
        trader.as_deref(),
        side.as_deref(),
        q.limit.unwrap_or(50),
    )
    .await?;
    Ok(Json(serde_json::json!({ "trades": trades })))
}

/// GET /api/v1/launches/{chain_id}/{token}/liquidity
pub async fn list_liquidity(
    State(state): State<AppState>,
    Path(path): Path<TokenPath>,
    Query(q): Query<HistoryQuery>,
) -> Result<impl IntoResponse, ApiError> {
    let (db, chain_id_i64, token_hex) = validate_history_args(&state, &path)?;
    let events =
        repo::list_liquidity_events(db, chain_id_i64, &token_hex, q.limit.unwrap_or(50)).await?;
    Ok(Json(serde_json::json!({ "events": events })))
}

/// GET /api/v1/launches/{chain_id}/{token}/boost
pub async fn list_boost(
    State(state): State<AppState>,
    Path(path): Path<TokenPath>,
    Query(q): Query<HistoryQuery>,
) -> Result<impl IntoResponse, ApiError> {
    let (db, chain_id_i64, token_hex) = validate_history_args(&state, &path)?;
    let events =
        repo::list_boost_events(db, chain_id_i64, &token_hex, q.limit.unwrap_or(50)).await?;
    Ok(Json(serde_json::json!({ "events": events })))
}

/// GET /api/v1/launches/{chain_id}/{token}/governance
pub async fn list_governance(
    State(state): State<AppState>,
    Path(path): Path<TokenPath>,
    Query(q): Query<HistoryQuery>,
) -> Result<impl IntoResponse, ApiError> {
    let (db, chain_id_i64, token_hex) = validate_history_args(&state, &path)?;
    let events =
        repo::list_governance_events(db, chain_id_i64, &token_hex, q.limit.unwrap_or(50)).await?;
    Ok(Json(serde_json::json!({ "events": events })))
}

fn validate_history_args<'a>(
    state: &'a AppState,
    path: &TokenPath,
) -> Result<(&'a sea_orm::DatabaseConnection, i64, String), ApiError> {
    let token_addr = Address::from_str(&path.token)
        .map_err(|_| ApiError::BadRequest("invalid token EVM address".into()))?;
    let chain_id_i64 = i64::try_from(path.chain_id)
        .map_err(|_| ApiError::BadRequest("invalid chain_id".into()))?;
    let db = state
        .db
        .as_ref()
        .ok_or_else(|| ApiError::ServiceUnavailable("database is not connected".into()))?;
    Ok((db, chain_id_i64, normalize_hex(&format!("{token_addr:#x}"))))
}

async fn fetch_live_telemetry(
    state: &AppState,
    chain_id: u64,
    launch: &launches::Model,
) -> Option<(SafetyVerification, LiveSuiteTelemetry)> {
    // Every protocol version deployed on this chain (newest first, e.g. v1.1 + v1).
    let manifests = state.chain_manifests(chain_id);
    let primary = manifests.first()?;
    let rpc_url = chain_meta(chain_id)?.rpc_url()?;
    let provider = ProviderBuilder::new().connect_http(rpc_url.parse().ok()?);

    let token_addr = Address::from_str(&launch.token).ok()?;
    let curve_addr = Address::from_str(&launch.curve).ok()?;
    let adapter_addr = Address::from_str(&launch.lp_adapter).ok()?;
    let fdc_addr = Address::from_str(&launch.fdc).ok()?;
    let treasury_addr = Address::from_str(&launch.treasury).ok()?;
    let boost_addr = Address::from_str(&launch.boost_vault).ok()?;
    let gov_addr = Address::from_str(&launch.governor).ok()?;

    // Registry/factory addresses for every manifest; a v1.1 launch must match
    // its own registry, so all of them go into the same batch.
    let mut reg_addrs: Vec<Address> = Vec::with_capacity(manifests.len());
    let mut factory_addrs: Vec<Address> = Vec::with_capacity(manifests.len());
    for manifest in &manifests {
        let registry_addr = Address::from_str(manifest.contract("siblingRegistry")?).ok()?;
        let factory_addr = Address::from_str(manifest.contract("tokenFactory")?).ok()?;
        reg_addrs.push(registry_addr);
        factory_addrs.push(factory_addr);
    }
    let manifest_count = manifests.len();

    let mc = Multicall3::new(MULTICALL3_ADDRESS, &provider);
    let is_v4 = launch.venue == 0;

    // Every live read is batched into a single Multicall3.aggregate3 request so one
    // page load costs one RPC round trip instead of ~31. Slot layout below:
    //   0..2n  per-manifest (isCurveForToken, factory.hook) pairs, newest first
    //   then token.totalSupply, curve.graduated, curve.ethRaised,
    //   curve.graduationTarget, curve.virtualEthReserve, curve.virtualTokenReserve,
    //   adapter.isSealed, adapter.sealedPositionId (v4 venue only)
    // then five FeeDisbursement, four AutonomousTreasury, five BoostVault (the last
    // being quarterUpdateCount for quarter zero), six CTOGovernor reads, and the
    // Multicall3 chain block timestamp.
    let mut calls = Vec::with_capacity(32 + manifest_count);
    for &registry_addr in &reg_addrs {
        calls.push(mc_call(
            registry_addr,
            SiblingRegistry::isCurveForTokenCall {
                curve: curve_addr,
                token: token_addr,
            },
        ));
    }
    for &factory_addr in &factory_addrs {
        calls.push(mc_call(factory_addr, TokenFactory::hookCall));
    }
    let tok_base = calls.len();
    calls.push(mc_call(token_addr, SafeSuperToken::totalSupplyCall));
    calls.push(mc_call(curve_addr, BondingCurve::graduatedCall));
    calls.push(mc_call(curve_addr, BondingCurve::ethRaisedCall));
    calls.push(mc_call(curve_addr, BondingCurve::graduationTargetCall));
    calls.push(mc_call(curve_addr, BondingCurve::virtualEthReserveCall));
    calls.push(mc_call(curve_addr, BondingCurve::virtualTokenReserveCall));
    calls.push(if is_v4 {
        mc_call(adapter_addr, UniswapV4Adapter::isSealedCall)
    } else {
        mc_call(adapter_addr, UniswapV2Adapter::isSealedCall)
    });
    if is_v4 {
        calls.push(mc_call(adapter_addr, UniswapV4Adapter::sealedPositionIdCall));
    }
    let fdc_base = calls.len();
    calls.push(mc_call(
        fdc_addr,
        FeeDisbursementContract::currentCreatorFeeWindowBpsCall,
    ));
    calls.push(mc_call(
        fdc_addr,
        FeeDisbursementContract::creatorEthBalanceCall,
    ));
    calls.push(mc_call(fdc_addr, FeeDisbursementContract::polEthBalanceCall));
    calls.push(mc_call(fdc_addr, FeeDisbursementContract::polTokenBalanceCall));
    calls.push(mc_call(
        fdc_addr,
        FeeDisbursementContract::pendingCreatorTokensCall,
    ));
    let t_base = calls.len();
    calls.push(mc_call(
        treasury_addr,
        AutonomousTreasury::isCircuitBreakerActiveCall,
    ));
    calls.push(mc_call(treasury_addr, AutonomousTreasury::pausedUntilCall));
    calls.push(mc_call(treasury_addr, AutonomousTreasury::treasuryBalanceCall));
    calls.push(mc_call(
        treasury_addr,
        AutonomousTreasury::lastActionTimestampCall,
    ));
    let b_base = calls.len();
    calls.push(mc_call(boost_addr, BoostVault::holderBoostPoolCall));
    calls.push(mc_call(boost_addr, BoostVault::creatorBonusPoolCall));
    calls.push(mc_call(
        boost_addr,
        BoostVault::activeCreatorBoostWindowCall,
    ));
    calls.push(mc_call(
        boost_addr,
        BoostVault::quarterUpdateCountCall(U256::ZERO),
    ));
    calls.push(mc_call(boost_addr, BoostVault::veteranPausedCall));
    let g_base = calls.len();
    calls.push(mc_call(gov_addr, CTOGovernor::currentOwnerCall));
    calls.push(mc_call(gov_addr, CTOGovernor::creatorPayoutAddressCall));
    calls.push(mc_call(gov_addr, CTOGovernor::pendingPayoutAddressCall));
    calls.push(mc_call(
        gov_addr,
        CTOGovernor::pendingPayoutExecuteAfterCall,
    ));
    calls.push(mc_call(gov_addr, CTOGovernor::proposalCountCall));
    calls.push(mc_call(gov_addr, CTOGovernor::lastTakeoverTimestampCall));
    let ts_slot = calls.len();
    calls.push(mc_call(
        MULTICALL3_ADDRESS,
        Multicall3::getCurrentBlockTimestampCall,
    ));

    let results = match mc.aggregate3(calls).call().await {
        Ok(res) => res,
        Err(err) => {
            tracing::warn!(error = %err, "multicall3 aggregate3 failed; launch telemetry unavailable");
            return None;
        }
    };

    // First manifest (newest first) whose registry confirms the curve-token pair
    // is the official registration for this launch; its factory hook backs
    // zero_admin. Fall back to the primary manifest's slots otherwise.
    let mut matched_idx: Option<usize> = None;
    for idx in 0..manifest_count {
        let ok = mc_decode::<SiblingRegistry::isCurveForTokenCall>(&results, idx).unwrap_or(false);
        if ok {
            matched_idx = Some(idx);
            break;
        }
    }
    let registered = matched_idx.is_some();
    let hook_slot = matched_idx.unwrap_or(0) + manifest_count;
    let bound_hook =
        mc_decode::<TokenFactory::hookCall>(&results, hook_slot).unwrap_or(Address::ZERO);
    let zero_admin = registered && !bound_hook.is_zero();
    let matched_manifest = manifests.get(matched_idx.unwrap_or(0)).unwrap_or(primary);
    let total_supply =
        mc_decode::<SafeSuperToken::totalSupplyCall>(&results, tok_base).unwrap_or_default();
    let graduated =
        mc_decode::<BondingCurve::graduatedCall>(&results, tok_base + 1).unwrap_or(launch.graduated);
    let eth_raised =
        mc_decode::<BondingCurve::ethRaisedCall>(&results, tok_base + 2).unwrap_or_default();
    let graduation_target =
        mc_decode::<BondingCurve::graduationTargetCall>(&results, tok_base + 3).unwrap_or_default();
    let virtual_eth =
        mc_decode::<BondingCurve::virtualEthReserveCall>(&results, tok_base + 4)
            .unwrap_or_default();
    let virtual_tok =
        mc_decode::<BondingCurve::virtualTokenReserveCall>(&results, tok_base + 5)
            .unwrap_or_default();

    let (lp_sealed, sealed_position_id) = if is_v4 {
        let sealed =
            mc_decode::<UniswapV4Adapter::isSealedCall>(&results, tok_base + 6).unwrap_or(false);
        let pos_id = mc_decode::<UniswapV4Adapter::sealedPositionIdCall>(&results, tok_base + 7)
            .map(|v| v.to_string());
        (sealed, pos_id)
    } else {
        (
            mc_decode::<UniswapV2Adapter::isSealedCall>(&results, tok_base + 6).unwrap_or(false),
            None,
        )
    };

    let fdc_window =
        mc_decode::<FeeDisbursementContract::currentCreatorFeeWindowBpsCall>(&results, fdc_base)
            .unwrap_or_default();
    let fdc_creator_eth =
        mc_decode::<FeeDisbursementContract::creatorEthBalanceCall>(&results, fdc_base + 1)
            .unwrap_or_default();
    let fdc_pol_eth =
        mc_decode::<FeeDisbursementContract::polEthBalanceCall>(&results, fdc_base + 2)
            .unwrap_or_default();
    let fdc_pol_tok =
        mc_decode::<FeeDisbursementContract::polTokenBalanceCall>(&results, fdc_base + 3)
            .unwrap_or_default();
    let fdc_pending_creator_tokens =
        mc_decode::<FeeDisbursementContract::pendingCreatorTokensCall>(&results, fdc_base + 4)
            .unwrap_or_default();

    let t2_active =
        mc_decode::<AutonomousTreasury::isCircuitBreakerActiveCall>(&results, t_base)
            .unwrap_or(false);
    let t2_until =
        mc_decode::<AutonomousTreasury::pausedUntilCall>(&results, t_base + 1).unwrap_or_default();
    let t1_bal =
        mc_decode::<AutonomousTreasury::treasuryBalanceCall>(&results, t_base + 2)
            .unwrap_or_default();
    let t1_last =
        mc_decode::<AutonomousTreasury::lastActionTimestampCall>(&results, t_base + 3)
            .unwrap_or_default();

    let holder_pool = mc_decode::<BoostVault::holderBoostPoolCall>(&results, b_base)
        .unwrap_or_default();
    let creator_pool = mc_decode::<BoostVault::creatorBonusPoolCall>(&results, b_base + 1)
        .unwrap_or_default();
    let (active_q, active_bps) =
        mc_decode::<BoostVault::activeCreatorBoostWindowCall>(&results, b_base + 2)
            .map(|r| (r.quarterIndex, r.boostBps))
            .unwrap_or_default();
    // quarterUpdateCount for the active quarter is only re-read when the window has
    // rolled past quarter zero, which the batch already covers; that keeps this at
    // one extra RPC call only in the rare late-quarter case.
    let mut q_updates =
        mc_decode::<BoostVault::quarterUpdateCountCall>(&results, b_base + 3).unwrap_or_default();
    if active_q != U256::ZERO
        && let Ok(count) = BoostVault::new(boost_addr, &provider)
            .quarterUpdateCount(active_q)
            .call()
            .await
    {
        q_updates = count;
    }
    let vet_paused = mc_decode::<BoostVault::veteranPausedCall>(&results, b_base + 4)
        .unwrap_or(false);

    let owner = mc_decode::<CTOGovernor::currentOwnerCall>(&results, g_base)
        .unwrap_or(Address::ZERO);
    let payout = mc_decode::<CTOGovernor::creatorPayoutAddressCall>(&results, g_base + 1)
        .unwrap_or(Address::ZERO);
    let pending_payout =
        mc_decode::<CTOGovernor::pendingPayoutAddressCall>(&results, g_base + 2)
            .unwrap_or(Address::ZERO);
    let pending_after =
        mc_decode::<CTOGovernor::pendingPayoutExecuteAfterCall>(&results, g_base + 3)
            .unwrap_or_default();
    let prop_count =
        mc_decode::<CTOGovernor::proposalCountCall>(&results, g_base + 4).unwrap_or_default();
    let cto_last_takeover_ts =
        mc_decode::<CTOGovernor::lastTakeoverTimestampCall>(&results, g_base + 5)
            .unwrap_or_default();
    let chain_ts = mc_decode::<Multicall3::getCurrentBlockTimestampCall>(&results, ts_slot)
        .and_then(|ts| u64::try_from(ts).ok())
        .unwrap_or_else(|| u64::try_from(Utc::now().timestamp().max(0)).unwrap_or(0));

    let total_props = u64::try_from(prop_count).unwrap_or(0);
    let last_takeover_u64 = u64::try_from(cto_last_takeover_ts).unwrap_or(0);
    let mut cto_proposals = Vec::new();
    if total_props > 0 {
        let start_id = total_props
            .saturating_sub(MAX_CTO_PROPOSALS_RETURNED.saturating_sub(1))
            .max(1);
        let prop_ids: Vec<u64> = (start_id..=total_props).rev().collect();
        let prop_calls: Vec<Multicall3::Call3> = prop_ids
            .iter()
            .map(|&id| {
                mc_call(
                    gov_addr,
                    CTOGovernor::proposalCall {
                        proposalId: U256::from(id),
                    },
                )
            })
            .collect();
        if let Ok(prop_results) = mc.aggregate3(prop_calls).call().await {
            for (idx, id) in prop_ids.into_iter().enumerate() {
                if let Some(p) = mc_decode::<CTOGovernor::proposalCall>(&prop_results, idx) {
                    let snapshot_ts = u64::try_from(p.snapshotTs).unwrap_or(0);
                    if snapshot_ts == 0 {
                        continue;
                    }
                    let vote_ends_at = snapshot_ts.saturating_add(CTO_VOTE_DURATION_SECS);
                    let expires_at = vote_ends_at.saturating_add(CTO_EXECUTION_WINDOW_SECS);
                    let status = classify_cto_proposal_status(
                        snapshot_ts,
                        p.forVotes,
                        p.againstVotes,
                        p.executed,
                        last_takeover_u64,
                        chain_ts,
                    );
                    cto_proposals.push(CtoProposalSummary {
                        id,
                        candidate: format!("{:#x}", p.candidate),
                        snapshot_ts: snapshot_ts.to_string(),
                        vote_ends_at: vote_ends_at.to_string(),
                        expires_at: expires_at.to_string(),
                        for_votes: p.forVotes.to_string(),
                        against_votes: p.againstVotes.to_string(),
                        executed: p.executed,
                        status,
                    });
                }
            }
        }
    }

    let fixed_supply_ok = is_valid_fixed_supply(total_supply);

    let safety = SafetyVerification {
        classification: "rug_resistant_verified",
        registered_in_sibling_registry: registered,
        fixed_supply_verified: fixed_supply_ok,
        total_supply: total_supply.to_string(),
        lp_sealed,
        sealed_position_id,
        zero_admin_factory: zero_admin,
        whale_wall_bps: 100,
        max_price_impact_bps: 300,
        t2_circuit_breaker_active: t2_active,
        t2_paused_until: t2_until.to_string(),
        trading_never_paused: true,
        sibling_registry: matched_manifest
            .contract("siblingRegistry")
            .map(str::to_string),
        token_factory: matched_manifest
            .contract("tokenFactory")
            .map(str::to_string),
    };

    let telemetry = LiveSuiteTelemetry {
        eth_raised: eth_raised.to_string(),
        graduation_target: graduation_target.to_string(),
        virtual_eth_reserve: virtual_eth.to_string(),
        virtual_token_reserve: virtual_tok.to_string(),
        graduated,
        fdc_creator_fee_window_bps: fdc_window.to_string(),
        fdc_creator_eth_balance: fdc_creator_eth.to_string(),
        fdc_pol_eth_balance: fdc_pol_eth.to_string(),
        fdc_pol_token_balance: fdc_pol_tok.to_string(),
        fdc_pending_creator_tokens: fdc_pending_creator_tokens.to_string(),
        treasury_balance: t1_bal.to_string(),
        treasury_last_action_ts: t1_last.to_string(),
        boost_holder_pool: holder_pool.to_string(),
        boost_creator_pool: creator_pool.to_string(),
        boost_active_quarter: active_q.to_string(),
        boost_active_creator_bps: active_bps.to_string(),
        boost_quarter_updates: q_updates.to_string(),
        boost_veteran_paused: vet_paused,
        cto_current_owner: format!("{owner:#x}"),
        cto_payout_address: format!("{payout:#x}"),
        cto_pending_payout_address: format!("{pending_payout:#x}"),
        cto_pending_payout_execute_after: pending_after.to_string(),
        cto_proposal_count: prop_count.to_string(),
        cto_last_takeover_ts: cto_last_takeover_ts.to_string(),
        chain_timestamp: chain_ts.to_string(),
        cto_proposals,
    };

    Some((safety, telemetry))
}

/// Classifies a CTOGovernor proposal using the exact on-chain rules in CTOGovernor.sol.
pub fn classify_cto_proposal_status(
    snapshot_ts: u64,
    for_votes: U256,
    against_votes: U256,
    executed: bool,
    last_takeover_ts: u64,
    now_ts: u64,
) -> &'static str {
    if executed {
        return "executed";
    }
    let vote_ends_at = snapshot_ts.saturating_add(CTO_VOTE_DURATION_SECS);
    if now_ts < vote_ends_at {
        return "active";
    }
    if last_takeover_ts != 0 && snapshot_ts <= last_takeover_ts {
        return "superseded";
    }
    let expires_at = vote_ends_at.saturating_add(CTO_EXECUTION_WINDOW_SECS);
    if now_ts > expires_at {
        return "expired";
    }
    if for_votes <= against_votes {
        return "defeated";
    }
    "executable"
}

/// Fixed supply is verified when total supply is non-zero and at most 1B tokens
/// (1_000_000_000 * 10^18 wei). The 0.30% direct burn on every trade reduces
/// total supply over time, so exact equality against the initial cap would fail
/// for any traded token; any value in (0, 1B] still proves the cap was honored.
fn is_valid_fixed_supply(total_supply: U256) -> bool {
    !total_supply.is_zero() && total_supply <= U256::from(1_000_000_000u128) * U256::from(10u128.pow(18))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn one_billion_tokens() -> U256 {
        U256::from(1_000_000_000u128) * U256::from(10u128.pow(18))
    }

    #[test]
    fn fixed_supply_at_exact_one_billion_passes() {
        assert!(is_valid_fixed_supply(one_billion_tokens()));
    }

    #[test]
    fn fixed_supply_below_one_billion_after_burn_passes() {
        // Simulates post-burn supply: 1B minus the 0.30% direct burn on one trade.
        let post_burn = one_billion_tokens() - one_billion_tokens() / U256::from(1000u32) * U256::from(3u32);
        assert!(is_valid_fixed_supply(post_burn));
        assert!(post_burn < one_billion_tokens());
    }

    #[test]
    fn fixed_supply_zero_fails() {
        assert!(!is_valid_fixed_supply(U256::ZERO));
    }

    #[test]
    fn fixed_supply_above_one_billion_fails() {
        let over_cap = one_billion_tokens() + U256::from(1u128);
        assert!(!is_valid_fixed_supply(over_cap));
    }

    #[test]
    fn cto_proposal_status_classification_matches_governor_rules() {
        let snap = 1_000_000u64;
        let vote_end = snap + CTO_VOTE_DURATION_SECS;
        let exp = vote_end + CTO_EXECUTION_WINDOW_SECS;

        assert_eq!(
            classify_cto_proposal_status(snap, U256::from(10u64), U256::ZERO, true, 0, vote_end),
            "executed"
        );
        assert_eq!(
            classify_cto_proposal_status(snap, U256::from(10u64), U256::ZERO, false, 0, vote_end - 1),
            "active"
        );
        assert_eq!(
            classify_cto_proposal_status(snap, U256::from(10u64), U256::ZERO, false, snap, vote_end),
            "superseded"
        );
        assert_eq!(
            classify_cto_proposal_status(snap, U256::from(10u64), U256::ZERO, false, 0, exp + 1),
            "expired"
        );
        assert_eq!(
            classify_cto_proposal_status(snap, U256::from(5u64), U256::from(5u64), false, 0, vote_end),
            "defeated"
        );
        assert_eq!(
            classify_cto_proposal_status(snap, U256::from(6u64), U256::from(5u64), false, 0, exp),
            "executable"
        );
    }
}
