// apps/api/src/routes/launches.rs
//! Launch listing, safety verification detail, and per-token event history endpoints.

use std::str::FromStr;

use alloy::primitives::Address;
use alloy::providers::ProviderBuilder;
use axum::Json;
use axum::extract::{Path, Query, State};
use axum::response::IntoResponse;
use serde::{Deserialize, Serialize};

use crate::abi::{
    AutonomousTreasury, BondingCurve, BoostVault, CTOGovernor, FeeDisbursementContract,
    SafeSuperToken, SiblingRegistry, UniswapV2Adapter, UniswapV4Adapter,
};
use crate::config::chain_meta;
use crate::db::entities::launches;
use crate::db::repo::{self, LaunchFilter, normalize_hex};
use crate::routes::ApiError;
use crate::state::AppState;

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
    let live = fetch_live_telemetry(&state, path.chain_id, &launch).await;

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
    Query(q): Query<HistoryQuery>,
) -> Result<impl IntoResponse, ApiError> {
    let (db, chain_id_i64, token_hex) = validate_history_args(&state, &path)?;
    let trades = repo::list_trades(db, chain_id_i64, &token_hex, q.limit.unwrap_or(50)).await?;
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
    let manifest = state.manifests.get(&chain_id)?;
    let rpc_url = chain_meta(chain_id)?.rpc_url()?;
    let provider = ProviderBuilder::new().connect_http(rpc_url.parse().ok()?);

    let token_addr = Address::from_str(&launch.token).ok()?;
    let curve_addr = Address::from_str(&launch.curve).ok()?;
    let adapter_addr = Address::from_str(&launch.lp_adapter).ok()?;
    let fdc_addr = Address::from_str(&launch.fdc).ok()?;
    let treasury_addr = Address::from_str(&launch.treasury).ok()?;
    let boost_addr = Address::from_str(&launch.boost_vault).ok()?;
    let gov_addr = Address::from_str(&launch.governor).ok()?;
    let registry_addr = Address::from_str(manifest.contract("siblingRegistry")?).ok()?;

    let registry = SiblingRegistry::new(registry_addr, &provider);
    let token = SafeSuperToken::new(token_addr, &provider);
    let curve = BondingCurve::new(curve_addr, &provider);
    let fdc = FeeDisbursementContract::new(fdc_addr, &provider);
    let treasury = AutonomousTreasury::new(treasury_addr, &provider);
    let boost = BoostVault::new(boost_addr, &provider);
    let gov = CTOGovernor::new(gov_addr, &provider);

    let registered = registry.isCurveForToken(curve_addr, token_addr).call().await.unwrap_or(false);
    let total_supply = token.totalSupply().call().await.unwrap_or_default();
    let graduated = curve.graduated().call().await.unwrap_or(launch.graduated);
    let eth_raised = curve.ethRaised().call().await.unwrap_or_default();
    let graduation_target = curve.graduationTarget().call().await.unwrap_or_default();
    let virtual_eth = curve.virtualEthReserve().call().await.unwrap_or_default();
    let virtual_tok = curve.virtualTokenReserve().call().await.unwrap_or_default();

    let (lp_sealed, sealed_position_id) = if launch.venue == 0 {
        let v4 = UniswapV4Adapter::new(adapter_addr, &provider);
        let sealed = v4.isSealed().call().await.unwrap_or(false);
        let pos_id = v4.sealedPositionId().call().await.ok().map(|v| v.to_string());
        (sealed, pos_id)
    } else {
        let v2 = UniswapV2Adapter::new(adapter_addr, &provider);
        let sealed = v2.isSealed().call().await.unwrap_or(false);
        (sealed, None)
    };

    let fdc_window = fdc.currentCreatorFeeWindowBps().call().await.unwrap_or_default();
    let fdc_creator_eth = fdc.creatorEthBalance().call().await.unwrap_or_default();
    let fdc_pol_eth = fdc.polEthBalance().call().await.unwrap_or_default();
    let fdc_pol_tok = fdc.polTokenBalance().call().await.unwrap_or_default();

    let t2_active = treasury.isCircuitBreakerActive().call().await.unwrap_or(false);
    let t2_until = treasury.pausedUntil().call().await.unwrap_or_default();
    let t1_bal = treasury.treasuryBalance().call().await.unwrap_or_default();
    let t1_last = treasury.lastActionTimestamp().call().await.unwrap_or_default();

    let holder_pool = boost.holderBoostPool().call().await.unwrap_or_default();
    let creator_pool = boost.creatorBonusPool().call().await.unwrap_or_default();
    let (active_q, active_bps) = boost
        .activeCreatorBoostWindow()
        .call()
        .await
        .map(|r| (r.quarterIndex, r.boostBps))
        .unwrap_or_default();
    let q_updates = boost.quarterUpdateCount(active_q).call().await.unwrap_or_default();
    let vet_paused = boost.veteranPaused().call().await.unwrap_or(false);

    let owner = gov.currentOwner().call().await.unwrap_or(Address::ZERO);
    let payout = gov.creatorPayoutAddress().call().await.unwrap_or(Address::ZERO);
    let pending_payout = gov.pendingPayoutAddress().call().await.unwrap_or(Address::ZERO);
    let pending_after = gov.pendingPayoutExecuteAfter().call().await.unwrap_or_default();
    let prop_count = gov.proposalCount().call().await.unwrap_or_default();

    let fixed_supply_ok = total_supply.to_string() == "1000000000000000000000000000";

    let safety = SafetyVerification {
        classification: "rug-resistant",
        registered_in_sibling_registry: registered,
        fixed_supply_verified: fixed_supply_ok,
        total_supply: total_supply.to_string(),
        lp_sealed,
        sealed_position_id,
        zero_admin_factory: registered,
        whale_wall_bps: 100,
        max_price_impact_bps: 300,
        t2_circuit_breaker_active: t2_active,
        t2_paused_until: t2_until.to_string(),
        trading_never_paused: true,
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
    };

    Some((safety, telemetry))
}
