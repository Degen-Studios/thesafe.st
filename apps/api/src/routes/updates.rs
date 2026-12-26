// apps/api/src/routes/updates.rs
//! Verifiable Creator Updates & Social Attestation archive (Whitepaper section 7.5).
//! Integrates directly with the immutable BoostVault.postUpdate(bytes32) commitment slot
//! without modifying any v1.0.0-rc1 smart contract.

use std::collections::{HashMap, HashSet};
use std::str::FromStr;

use alloy::primitives::{Address, B256, Signature, U256, keccak256};
use alloy::providers::ProviderBuilder;
use alloy::sol_types::SolValue;
use axum::Json;
use axum::extract::{Path, Query, State};
use axum::http::StatusCode;
use axum::response::IntoResponse;
use chrono::Utc;
use sea_orm::ActiveValue;
use serde::{Deserialize, Serialize};

use crate::abi::CTOGovernor;
use crate::config::chain_meta;
use crate::db::entities::creator_updates;
use crate::db::repo::{self, normalize_hex};
use crate::routes::ApiError;
use crate::routes::launches::{HistoryQuery, TokenPath};
use crate::state::AppState;

const DOMAIN_LABEL: &[u8] = b"TheSafestCreatorUpdateV1";
const ALLOWED_PLATFORMS: &[&str] = &["x", "farcaster", "telegram", "github", "website"];

/// Fixed-field-order canonical payload hashed into BoostVault.postUpdate(bytes32).
/// Rust serde_json serializes struct fields strictly in declaration order, matching the
/// TypeScript serializer in apps/web/src/lib/protocol/creatorUpdate.ts byte-for-byte.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct CanonicalCreatorUpdateV1 {
    pub version: String,
    pub chain_id: u64,
    pub token: String,
    pub quarter_index: u64,
    pub published_at_unix: i64,
    pub title: String,
    pub body: String,
    pub channel_platform: String,
    pub channel_url: String,
    pub handle_commitment: String,
    pub privacy_mode: bool,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PublishCreatorUpdateRequest {
    pub quarter_index: u64,
    pub published_at_unix: i64,
    pub title: String,
    pub body: String,
    #[serde(default)]
    pub channel_platform: String,
    #[serde(default)]
    pub channel_url: String,
    #[serde(default)]
    pub handle_commitment: String,
    #[serde(default)]
    pub privacy_mode: bool,
    pub author: String,
    pub signature: String,
    #[serde(default)]
    pub tx_hash: Option<String>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CreatorUpdateView {
    pub chain_id: u64,
    pub token: String,
    pub quarter_index: u64,
    pub update_hash: String,
    pub author: Option<String>,
    pub title: Option<String>,
    pub body: Option<String>,
    pub channel_platform: Option<String>,
    pub channel_url: Option<String>,
    pub handle_commitment: Option<String>,
    pub privacy_mode: bool,
    pub published_at_unix: i64,
    pub on_chain_anchored: bool,
    pub tx_hash: Option<String>,
    pub block_number: Option<i64>,
    pub has_offchain_metadata: bool,
}

/// Serializes the canonical JSON string for CreatorUpdateV1 with deterministic key order.
pub fn canonical_creator_update_json(payload: &CanonicalCreatorUpdateV1) -> Result<String, ApiError> {
    serde_json::to_string(payload)
        .map_err(|e| ApiError::Internal(format!("failed to serialize canonical update: {e}")))
}

/// Computes the exact BoostVault.postUpdate(bytes32) commitment hash specified in section 7.5:
/// keccak256(abi.encode(keccak256("TheSafestCreatorUpdateV1"), uint256(chainId), address(token),
/// uint256(quarterIndex), keccak256(canonicalJsonBytes))).
pub fn compute_creator_update_hash(
    chain_id: u64,
    token: Address,
    quarter_index: u64,
    canonical_json: &str,
) -> B256 {
    let domain_hash = keccak256(DOMAIN_LABEL);
    let json_hash = keccak256(canonical_json.as_bytes());
    let encoded = (
        domain_hash,
        U256::from(chain_id),
        token,
        U256::from(quarter_index),
        json_hash,
    )
        .abi_encode_params();
    keccak256(encoded)
}

/// Human-readable EIP-191 personal_sign message attested by the creator wallet.
pub fn creator_update_signing_message(update_hash: B256) -> String {
    format!("TheSafe.st CreatorUpdateV1\nupdateHash: {update_hash:#x}")
}

/// Verifies an EIP-191 personal_sign signature against the expected author address.
pub fn verify_creator_signature(
    update_hash: B256,
    signature_hex: &str,
    expected_author: Address,
) -> Result<(), ApiError> {
    let sig = Signature::from_str(signature_hex.trim())
        .map_err(|_| ApiError::BadRequest("invalid EIP-191 hex signature".into()))?;
    let msg = creator_update_signing_message(update_hash);
    let recovered = sig
        .recover_address_from_msg(msg.as_bytes())
        .map_err(|_| ApiError::BadRequest("unable to recover signer from signature".into()))?;
    if recovered != expected_author {
        return Err(ApiError::BadRequest(format!(
            "signature signer mismatch (recovered {recovered:#x}, expected {expected_author:#x})"
        )));
    }
    Ok(())
}

/// GET /api/v1/launches/{chain_id}/{token}/updates
pub async fn list_updates(
    State(state): State<AppState>,
    Path(path): Path<TokenPath>,
    Query(q): Query<HistoryQuery>,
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
    let limit = q.limit.unwrap_or(50).clamp(1, 100);

    let stored = repo::list_creator_updates(db, chain_id_i64, &token_hex, limit).await?;
    let boost_evts = repo::list_boost_events(db, chain_id_i64, &token_hex, 200).await?;

    // Map on-chain CreatorUpdatePosted hashes -> (tx_hash, block_number, block_timestamp, quarter)
    let mut anchored: HashMap<String, (String, i64, i64, u64)> = HashMap::new();
    for ev in boost_evts {
        if ev.event_type != "CreatorUpdatePosted" {
            continue;
        }
        let Some(hash) = ev
            .payload
            .get("updateHash")
            .and_then(|v| v.as_str())
            .map(normalize_hex)
        else {
            continue;
        };
        let qtr = ev
            .epoch_or_quarter
            .and_then(|v| u64::try_from(v).ok())
            .unwrap_or(0);
        anchored.insert(hash, (ev.tx_hash, ev.block_number, ev.block_timestamp, qtr));
    }

    let mut seen_hashes: HashSet<String> = HashSet::new();
    let mut out = Vec::with_capacity(stored.len() + anchored.len());

    for row in stored {
        let hash_norm = normalize_hex(&row.update_hash);
        seen_hashes.insert(hash_norm.clone());
        let anchor = anchored.get(&hash_norm);
        out.push(CreatorUpdateView {
            chain_id: path.chain_id,
            token: row.token,
            quarter_index: u64::try_from(row.quarter_index).unwrap_or(0),
            update_hash: hash_norm,
            author: Some(row.author),
            title: Some(row.title),
            body: Some(row.body),
            channel_platform: row.channel_platform,
            channel_url: row.channel_url,
            handle_commitment: row.handle_commitment,
            privacy_mode: row.privacy_mode,
            published_at_unix: row.published_at_unix,
            on_chain_anchored: anchor.is_some(),
            tx_hash: anchor.map(|a| a.0.clone()).or(row.tx_hash),
            block_number: anchor.map(|a| a.1),
            has_offchain_metadata: true,
        });
    }

    // Also include sovereign direct on-chain CreatorUpdatePosted entries with no off-chain note.
    for (hash_norm, (tx_hash, block_number, block_ts, qtr)) in anchored {
        if seen_hashes.contains(&hash_norm) {
            continue;
        }
        out.push(CreatorUpdateView {
            chain_id: path.chain_id,
            token: token_hex.clone(),
            quarter_index: qtr,
            update_hash: hash_norm,
            author: None,
            title: None,
            body: None,
            channel_platform: None,
            channel_url: None,
            handle_commitment: None,
            privacy_mode: false,
            published_at_unix: block_ts,
            on_chain_anchored: true,
            tx_hash: Some(tx_hash),
            block_number: Some(block_number),
            has_offchain_metadata: false,
        });
    }

    out.sort_by_key(|a| std::cmp::Reverse(a.published_at_unix));
    Ok(Json(serde_json::json!({ "updates": out })))
}

/// POST /api/v1/launches/{chain_id}/{token}/updates
pub async fn publish_update(
    State(state): State<AppState>,
    Path(path): Path<TokenPath>,
    Json(req): Json<PublishCreatorUpdateRequest>,
) -> Result<impl IntoResponse, ApiError> {
    let token_addr = Address::from_str(&path.token)
        .map_err(|_| ApiError::BadRequest("invalid token EVM address".into()))?;
    let author_addr = Address::from_str(&req.author)
        .map_err(|_| ApiError::BadRequest("invalid author EVM address".into()))?;
    let chain_id_i64 = i64::try_from(path.chain_id)
        .map_err(|_| ApiError::BadRequest("invalid chain_id".into()))?;

    let title = req.title.trim();
    let body = req.body.trim();
    if title.is_empty() || title.len() > 140 {
        return Err(ApiError::BadRequest(
            "title must be between 1 and 140 characters".into(),
        ));
    }
    if body.is_empty() || body.len() > 4000 {
        return Err(ApiError::BadRequest(
            "body must be between 1 and 4000 characters".into(),
        ));
    }

    let platform = req.channel_platform.trim().to_ascii_lowercase();
    if !platform.is_empty() && !ALLOWED_PLATFORMS.contains(&platform.as_str()) {
        return Err(ApiError::BadRequest(
            "channelPlatform must be one of: x, farcaster, telegram, github, website".into(),
        ));
    }

    let raw_url = req.channel_url.trim();
    let channel_url = if req.privacy_mode || raw_url.is_empty() {
        String::new()
    } else if raw_url.starts_with("https://") && raw_url.len() <= 512 {
        raw_url.to_string()
    } else {
        return Err(ApiError::BadRequest(
            "channelUrl must be an https:// URL up to 512 characters".into(),
        ));
    };

    let handle_commitment = req.handle_commitment.trim().to_ascii_lowercase();
    if !handle_commitment.is_empty() && B256::from_str(&handle_commitment).is_err() {
        return Err(ApiError::BadRequest(
            "handleCommitment must be a 32-byte 0x hex string".into(),
        ));
    }

    let tx_hash = match req.tx_hash.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
        Some(raw) => {
            let parsed = B256::from_str(raw)
                .map_err(|_| ApiError::BadRequest("txHash must be a 32-byte 0x hex hash".into()))?;
            Some(format!("{parsed:#x}"))
        }
        None => None,
    };

    let token_hex = normalize_hex(&format!("{token_addr:#x}"));
    let author_hex = normalize_hex(&format!("{author_addr:#x}"));

    let canonical = CanonicalCreatorUpdateV1 {
        version: "1".to_string(),
        chain_id: path.chain_id,
        token: token_hex.clone(),
        quarter_index: req.quarter_index,
        published_at_unix: req.published_at_unix,
        title: title.to_string(),
        body: body.to_string(),
        channel_platform: platform.clone(),
        channel_url: channel_url.clone(),
        handle_commitment: handle_commitment.clone(),
        privacy_mode: req.privacy_mode,
    };

    let canonical_json = canonical_creator_update_json(&canonical)?;
    let update_hash =
        compute_creator_update_hash(path.chain_id, token_addr, req.quarter_index, &canonical_json);
    verify_creator_signature(update_hash, &req.signature, author_addr)?;

    let db = state
        .db
        .as_ref()
        .ok_or_else(|| ApiError::ServiceUnavailable("database is not connected".into()))?;

    let launch = repo::get_launch_by_token(db, chain_id_i64, &token_hex)
        .await?
        .ok_or_else(|| ApiError::NotFound(format!("launch not found for token {token_hex}")))?;

    // Verify against live CTOGovernor.currentOwner() when RPC is reachable so only the
    // active token owner can attach off-chain update metadata for a suite.
    if let (Some(rpc_url), Ok(gov_addr)) = (
        chain_meta(path.chain_id).and_then(|m| m.rpc_url()),
        Address::from_str(&launch.governor),
    ) && let Ok(parsed_url) = rpc_url.parse()
    {
        let provider = ProviderBuilder::new().connect_http(parsed_url);
        if let Ok(current_owner) = CTOGovernor::new(gov_addr, &provider)
            .currentOwner()
            .call()
            .await
            && current_owner != author_addr
        {
            return Err(ApiError::Forbidden(format!(
                "only the active CTOGovernor currentOwner ({current_owner:#x}) may publish updates"
            )));
        }
    }

    let update_hash_hex = format!("{update_hash:#x}");
    let model = creator_updates::ActiveModel {
        chain_id: ActiveValue::Set(chain_id_i64),
        token: ActiveValue::Set(token_hex),
        quarter_index: ActiveValue::Set(i64::try_from(req.quarter_index).unwrap_or(0)),
        update_hash: ActiveValue::Set(update_hash_hex.clone()),
        author: ActiveValue::Set(author_hex.clone()),
        title: ActiveValue::Set(canonical.title),
        body: ActiveValue::Set(canonical.body),
        channel_platform: ActiveValue::Set((!platform.is_empty()).then_some(platform)),
        channel_url: ActiveValue::Set((!channel_url.is_empty()).then_some(channel_url)),
        handle_commitment: ActiveValue::Set(
            (!handle_commitment.is_empty()).then_some(handle_commitment),
        ),
        privacy_mode: ActiveValue::Set(req.privacy_mode),
        canonical_json: ActiveValue::Set(canonical_json.clone()),
        signature: ActiveValue::Set(req.signature.trim().to_string()),
        tx_hash: ActiveValue::Set(tx_hash),
        published_at_unix: ActiveValue::Set(req.published_at_unix),
        created_at: ActiveValue::Set(Utc::now().fixed_offset()),
    };

    repo::upsert_creator_update(db, model).await?;

    Ok((
        StatusCode::CREATED,
        Json(serde_json::json!({
            "updateHash": update_hash_hex,
            "canonicalJson": canonical_json,
            "author": author_hex,
            "verified": true,
        })),
    ))
}

#[cfg(test)]
#[path = "updates_tests.rs"]
mod tests;
