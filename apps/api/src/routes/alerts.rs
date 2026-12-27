// apps/api/src/routes/alerts.rs
//! Unlock alert subscription endpoints with EIP-191 personal_sign opt-in/opt-out.

use std::str::FromStr;

use alloy::primitives::{Address, Signature, U256};
use alloy::providers::ProviderBuilder;
use axum::Json;
use axum::extract::{Path, State};
use axum::response::IntoResponse;
use chrono::Utc;
use sea_orm::ActiveValue;
use serde::Deserialize;

use crate::abi::SafeSuperToken;
use crate::config::{AppConfig, chain_meta};
use crate::db::entities::unlock_alert_subscriptions;
use crate::db::repo::{normalize_hex, u256_to_bigdecimal};
use crate::db::repo_alerts;
use crate::routes::ApiError;
use crate::state::AppState;

/// Signatures further than this many seconds from current UTC time (either
/// direction) are rejected, so a stale opt-in signature cannot be replayed
/// after a wallet has already opted out.
pub const SIGNATURE_FRESHNESS_SECONDS: i64 = 600;

#[derive(Debug, Deserialize)]
pub struct AlertPath {
    pub chain_id: u64,
    pub token: String,
    pub address: String,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SetUnlockAlertRequest {
    pub action: String,
    pub timestamp: i64,
    pub signature: String,
}

/// Deterministic EIP-191 personal_sign payload for unlock alert preferences.
/// `action` is exactly "opt_in" or "opt_out"; `token_lower` and `wallet_lower`
/// are lowercase 0x-hex addresses.
pub fn unlock_alert_signing_message(
    action: &str,
    chain_id: u64,
    token_lower: &str,
    wallet_lower: &str,
    timestamp: i64,
) -> String {
    format!(
        "TheSafe.st UnlockAlertsV1\naction: {action}\nchainId: {chain_id}\ntoken: {token_lower}\nwallet: {wallet_lower}\ntimestamp: {timestamp}"
    )
}

/// Validates action, timestamp freshness, and the EIP-191 signature: the
/// recovered signer must strictly equal the wallet in the URL path.
pub fn validate_unlock_alert_request(
    action: &str,
    chain_id: u64,
    token_lower: &str,
    wallet: Address,
    timestamp: i64,
    signature_hex: &str,
) -> Result<(), ApiError> {
    validate_unlock_alert_request_at(
        action,
        chain_id,
        token_lower,
        wallet,
        timestamp,
        signature_hex,
        Utc::now().timestamp(),
    )
}

/// Deterministic clock-injected variant of [`validate_unlock_alert_request`].
pub fn validate_unlock_alert_request_at(
    action: &str,
    chain_id: u64,
    token_lower: &str,
    wallet: Address,
    timestamp: i64,
    signature_hex: &str,
    now_unix: i64,
) -> Result<(), ApiError> {
    if action != "opt_in" && action != "opt_out" {
        return Err(ApiError::BadRequest(
            "action must be opt_in or opt_out".into(),
        ));
    }
    if (now_unix - timestamp).abs() > SIGNATURE_FRESHNESS_SECONDS {
        return Err(ApiError::BadRequest(
            "signature timestamp outside the 10 minute freshness window".into(),
        ));
    }
    let message = unlock_alert_signing_message(
        action,
        chain_id,
        token_lower,
        &format!("{wallet:#x}"),
        timestamp,
    );
    let sig = Signature::from_str(signature_hex.trim())
        .map_err(|_| ApiError::BadRequest("invalid EIP-191 hex signature".into()))?;
    let recovered = sig
        .recover_address_from_msg(message.as_bytes())
        .map_err(|_| ApiError::BadRequest("unable to recover signer from signature".into()))?;
    if recovered != wallet {
        return Err(ApiError::BadRequest(format!(
            "signature signer mismatch (recovered {recovered:#x}, expected {wallet:#x})"
        )));
    }
    Ok(())
}

/// Reads the wallet's current sellable balance as the opt-in baseline so alerts
/// only fire for NEWLY unlocked tokens. Falls back to 0 when the RPC is
/// unreachable, which errs toward alerting rather than silently muting.
async fn read_sellable_baseline(
    chain_id: u64,
    token: Address,
    wallet: Address,
) -> U256 {
    let Some(rpc_url) = chain_meta(chain_id).and_then(|m| m.rpc_url()) else {
        return U256::ZERO;
    };
    let Ok(url) = rpc_url.parse() else {
        return U256::ZERO;
    };
    let provider = ProviderBuilder::new().connect_http(url);
    match SafeSuperToken::new(token, &provider)
        .sellableBalanceOf(wallet)
        .call()
        .await
    {
        Ok(val) => val,
        Err(err) => {
            tracing::warn!(error = %err, chain_id, "sellableBalanceOf baseline read failed; using 0");
            U256::ZERO
        }
    }
}

/// Builds the deterministic alert status payload. `optedIn` defaults to false
/// when the DB is offline or no subscription row exists.
pub fn unlock_alert_status_json(
    chain_id: u64,
    token_hex: &str,
    wallet_hex: &str,
    row: Option<&unlock_alert_subscriptions::Model>,
    config: &AppConfig,
) -> serde_json::Value {
    serde_json::json!({
        "chainId": chain_id,
        "token": token_hex,
        "wallet": wallet_hex,
        "optedIn": row.is_some_and(|r| r.opted_in),
        "xmtpSenderAddress": config.xmtp_sender_address,
        "xmtpConfigured": config.xmtp_bridge_url.is_some() || config.xmtp_cli_bin.is_some(),
        "lastNotifiedWei": row.map_or_else(
            || "0".to_string(),
            |r| r.last_notified_wei.to_plain_string(),
        ),
        "lastNotifiedAt": row.and_then(|r| r.last_notified_at.map(|t| t.to_rfc3339())),
        "updatedAt": row.map(|r| r.updated_at.to_rfc3339()),
    })
}

/// GET /api/v1/launches/{chain_id}/{token}/alerts/{address}
/// Clean defaulted 200 response when the DB is offline or no row exists.
pub async fn get_unlock_alert_status(
    State(state): State<AppState>,
    Path(path): Path<AlertPath>,
) -> Result<impl IntoResponse, ApiError> {
    let wallet = Address::from_str(&path.address)
        .map_err(|_| ApiError::BadRequest("invalid wallet EVM address".into()))?;
    let token = Address::from_str(&path.token)
        .map_err(|_| ApiError::BadRequest("invalid token EVM address".into()))?;
    let chain_id_i64 = i64::try_from(path.chain_id)
        .map_err(|_| ApiError::BadRequest("invalid chain_id".into()))?;
    let token_hex = normalize_hex(&format!("{token:#x}"));
    let wallet_hex = normalize_hex(&format!("{wallet:#x}"));

    let row = match state.db.as_ref() {
        Some(db) => repo_alerts::get_unlock_subscription(db, chain_id_i64, &token_hex, &wallet_hex)
            .await
            .ok()
            .flatten(),
        None => None,
    };

    Ok(Json(unlock_alert_status_json(
        path.chain_id,
        &token_hex,
        &wallet_hex,
        row.as_ref(),
        &state.config,
    )))
}

/// POST /api/v1/launches/{chain_id}/{token}/alerts/{address}
/// Requires a signed, fresh opt_in/opt_out action and a connected database.
pub async fn set_unlock_alert_preference(
    State(state): State<AppState>,
    Path(path): Path<AlertPath>,
    Json(req): Json<SetUnlockAlertRequest>,
) -> Result<impl IntoResponse, ApiError> {
    let wallet = Address::from_str(&path.address)
        .map_err(|_| ApiError::BadRequest("invalid wallet EVM address".into()))?;
    let token = Address::from_str(&path.token)
        .map_err(|_| ApiError::BadRequest("invalid token EVM address".into()))?;
    let chain_id_i64 = i64::try_from(path.chain_id)
        .map_err(|_| ApiError::BadRequest("invalid chain_id".into()))?;
    let token_hex = normalize_hex(&format!("{token:#x}"));
    let wallet_hex = normalize_hex(&format!("{wallet:#x}"));

    validate_unlock_alert_request(
        &req.action,
        path.chain_id,
        &token_hex,
        wallet,
        req.timestamp,
        &req.signature,
    )?;

    let db = state
        .db
        .as_ref()
        .ok_or_else(|| ApiError::ServiceUnavailable("database is not connected".into()))?;

    let existing = repo_alerts::get_unlock_subscription(db, chain_id_i64, &token_hex, &wallet_hex)
        .await?;

    let opted_in = req.action == "opt_in";
    // opt_in snapshots the current sellable balance as the alert baseline;
    // opt_out preserves any existing baseline (or 0) so re-enabling later
    // still only alerts on genuinely new unlocks.
    let last_notified_wei = if opted_in {
        u256_to_bigdecimal(read_sellable_baseline(path.chain_id, token, wallet).await)
    } else {
        existing
            .as_ref()
            .map(|r| r.last_notified_wei.clone())
            .unwrap_or_else(|| sea_orm::prelude::BigDecimal::from(0))
    };

    let now = Utc::now().fixed_offset();
    repo_alerts::upsert_unlock_subscription(
        db,
        unlock_alert_subscriptions::ActiveModel {
            chain_id: ActiveValue::Set(chain_id_i64),
            token: ActiveValue::Set(token_hex.clone()),
            wallet: ActiveValue::Set(wallet_hex.clone()),
            opted_in: ActiveValue::Set(opted_in),
            last_notified_wei: ActiveValue::Set(last_notified_wei),
            last_notified_at: ActiveValue::Set(existing.as_ref().and_then(|r| r.last_notified_at)),
            signature: ActiveValue::Set(req.signature.trim().to_string()),
            updated_at: ActiveValue::Set(now),
        },
    )
    .await?;

    let row = repo_alerts::get_unlock_subscription(db, chain_id_i64, &token_hex, &wallet_hex)
        .await?;
    Ok(Json(unlock_alert_status_json(
        path.chain_id,
        &token_hex,
        &wallet_hex,
        row.as_ref(),
        &state.config,
    )))
}

#[cfg(test)]
#[path = "alerts_tests.rs"]
mod alerts_tests;
