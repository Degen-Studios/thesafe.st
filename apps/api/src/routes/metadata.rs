// apps/api/src/routes/metadata.rs
//! Token metadata (logo, socials, description), public logo serving, and the
//! Uniswap-compatible tokenlist endpoint for TheSafe.st verified launches.

use std::str::FromStr;

use alloy::primitives::{Address, Signature};
use alloy::providers::ProviderBuilder;
use axum::Json;
use axum::body::Body;
use axum::extract::{Path, State};
use axum::http::{HeaderMap, StatusCode, header};
use axum::response::{IntoResponse, Response};
use base64::Engine;
use chrono::Utc;
use sea_orm::ActiveValue;
use serde::Deserialize;
use sha2::{Digest, Sha256};

use crate::abi::CTOGovernor;
use crate::config::chain_meta;
use crate::db::entities::token_metadata;
use crate::db::repo::normalize_hex;
use crate::db::{repo, repo_metadata};
use crate::logos::{self, TokenListVersion, public_logo_url};
use crate::routes::ApiError;
use crate::routes::launches::TokenPath;
use crate::state::AppState;

pub const LOGO_CACHE_CONTROL: &str = "public, max-age=86400, stale-while-revalidate=604800";
pub const TOKENLIST_CACHE_CONTROL: &str = "public, max-age=60, stale-while-revalidate=300";

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UpsertTokenMetadataRequest {
    pub author: String,
    pub signature: String,
    /// Raw base64 or a `data:image/...;base64,...` data URL.
    #[serde(default)]
    pub logo_base64: Option<String>,
    #[serde(default)]
    pub website: String,
    #[serde(default)]
    pub x_url: String,
    #[serde(default)]
    pub telegram_url: String,
    #[serde(default)]
    pub discord_url: String,
    #[serde(default)]
    pub farcaster_url: String,
    #[serde(default)]
    pub github_url: String,
    #[serde(default)]
    pub description: String,
}

#[derive(Debug, Deserialize)]
pub struct LogoPath {
    pub chain_id: u64,
    pub token_png: String,
}

/// Validates an optional social/profile URL: empty stays empty, otherwise it
/// must be an https:// URL up to 512 chars with no whitespace or control chars.
pub fn validate_optional_https_url(field: &str, raw: &str) -> Result<String, ApiError> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Ok(String::new());
    }
    if !trimmed.starts_with("https://") || trimmed.chars().count() > 512 {
        return Err(ApiError::BadRequest(format!(
            "{field} must be an https:// URL up to 512 characters"
        )));
    }
    if trimmed.chars().any(|c| c.is_whitespace() || c.is_control()) {
        return Err(ApiError::BadRequest(format!(
            "{field} must not contain whitespace or control characters"
        )));
    }
    Ok(trimmed.to_string())
}

/// Deterministic EIP-191 personal_sign payload for token metadata updates.
/// `logo_sha256` is empty when no new logo is uploaded (existing logo preserved).
#[allow(clippy::too_many_arguments)]
pub fn token_metadata_signing_message(
    chain_id: u64,
    token_lower: &str,
    logo_sha256: &str,
    website: &str,
    x_url: &str,
    telegram_url: &str,
    discord_url: &str,
    farcaster_url: &str,
    github_url: &str,
    description: &str,
) -> String {
    format!(
        "TheSafe.st TokenMetadataV1\nchainId: {chain_id}\ntoken: {token_lower}\nlogoSha256: {logo_sha256}\nwebsite: {website}\nxUrl: {x_url}\ntelegramUrl: {telegram_url}\ndiscordUrl: {discord_url}\nfarcasterUrl: {farcaster_url}\ngithubUrl: {github_url}\ndescription: {description}"
    )
}

/// Verifies an EIP-191 personal_sign signature against the expected author.
pub fn verify_metadata_signature(
    message: &str,
    signature_hex: &str,
    expected_author: Address,
) -> Result<(), ApiError> {
    let sig = Signature::from_str(signature_hex.trim())
        .map_err(|_| ApiError::BadRequest("invalid EIP-191 hex signature".into()))?;
    let recovered = sig
        .recover_address_from_msg(message.as_bytes())
        .map_err(|_| ApiError::BadRequest("unable to recover signer from signature".into()))?;
    if recovered != expected_author {
        return Err(ApiError::BadRequest(format!(
            "signature signer mismatch (recovered {recovered:#x}, expected {expected_author:#x})"
        )));
    }
    Ok(())
}

/// Decodes raw base64 or a `data:image/...;base64,...` data URL into bytes.
pub fn decode_logo_base64(input: &str) -> Result<Vec<u8>, ApiError> {
    let trimmed = input.trim();
    let payload = if let Some(rest) = trimmed.strip_prefix("data:") {
        match rest.find(',') {
            Some(idx) => &rest[idx + 1..],
            None => return Err(ApiError::BadRequest("invalid data URL logo".into())),
        }
    } else {
        trimmed
    };
    base64::engine::general_purpose::STANDARD
        .decode(payload)
        .map_err(|_| ApiError::BadRequest("logoBase64 is not valid base64".into()))
}

fn empty_metadata_view(chain_id: u64, token_hex: &str) -> serde_json::Value {
    serde_json::json!({
        "chainId": chain_id,
        "token": token_hex,
        "hasLogo": false,
        "logoUrl": null,
        "logoSha256": null,
        "website": null,
        "xUrl": null,
        "telegramUrl": null,
        "discordUrl": null,
        "farcasterUrl": null,
        "githubUrl": null,
        "description": null,
        "published": false,
        "updatedAt": null,
    })
}

/// GET /api/v1/launches/{chain_id}/{token}/metadata
/// Returns a clean default view (200 OK) when the DB is offline or the token
/// has no published metadata row, so frontends never crash on unknown tokens.
pub async fn get_token_metadata(
    State(state): State<AppState>,
    Path(path): Path<TokenPath>,
) -> Result<impl IntoResponse, ApiError> {
    let token_addr = Address::from_str(&path.token)
        .map_err(|_| ApiError::BadRequest("invalid token EVM address".into()))?;
    let chain_id_i64 = i64::try_from(path.chain_id)
        .map_err(|_| ApiError::BadRequest("invalid chain_id".into()))?;
    let token_hex = normalize_hex(&format!("{token_addr:#x}"));

    let row = match state.db.as_ref() {
        Some(db) => repo_metadata::get_token_metadata(db, chain_id_i64, &token_hex)
            .await
            .ok()
            .flatten(),
        None => None,
    };

    let view = match row.filter(|r| r.published) {
        Some(row) => {
            let has_logo = row.logo_png.is_some();
            serde_json::json!({
                "chainId": path.chain_id,
                "token": token_hex,
                "hasLogo": has_logo,
                "logoUrl": has_logo.then(|| {
                    public_logo_url(&state.config.public_api_base_url, path.chain_id, &token_hex)
                }),
                "logoSha256": row.logo_sha256,
                "website": row.website,
                "xUrl": row.x_url,
                "telegramUrl": row.telegram_url,
                "discordUrl": row.discord_url,
                "farcasterUrl": row.farcaster_url,
                "githubUrl": row.github_url,
                "description": row.description,
                "published": true,
                "updatedAt": row.updated_at.to_rfc3339(),
            })
        }
        None => empty_metadata_view(path.chain_id, &token_hex),
    };
    Ok(Json(view))
}

/// POST /api/v1/launches/{chain_id}/{token}/metadata
/// Admin-free EIP-191 attested metadata upsert. Existing launches require the
/// active CTOGovernor owner (or the deployer when RPC is unavailable); unknown
/// tokens stage unpublished metadata that auto-publishes on TokenLaunched.
pub async fn upsert_token_metadata(
    State(state): State<AppState>,
    Path(path): Path<TokenPath>,
    Json(req): Json<UpsertTokenMetadataRequest>,
) -> Result<impl IntoResponse, ApiError> {
    let token_addr = Address::from_str(&path.token)
        .map_err(|_| ApiError::BadRequest("invalid token EVM address".into()))?;
    let author_addr = Address::from_str(&req.author)
        .map_err(|_| ApiError::BadRequest("invalid author EVM address".into()))?;
    let chain_id_i64 = i64::try_from(path.chain_id)
        .map_err(|_| ApiError::BadRequest("invalid chain_id".into()))?;

    let website = validate_optional_https_url("website", &req.website)?;
    let x_url = validate_optional_https_url("xUrl", &req.x_url)?;
    let telegram_url = validate_optional_https_url("telegramUrl", &req.telegram_url)?;
    let discord_url = validate_optional_https_url("discordUrl", &req.discord_url)?;
    let farcaster_url = validate_optional_https_url("farcasterUrl", &req.farcaster_url)?;
    let github_url = validate_optional_https_url("githubUrl", &req.github_url)?;
    let description = req.description.trim();
    if description.chars().count() > 500 {
        return Err(ApiError::BadRequest(
            "description must be at most 500 characters".into(),
        ));
    }

    let (logo, signed_logo_sha) = match req
        .logo_base64
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        Some(raw) => {
            let decoded = decode_logo_base64(raw)?;
            // Creator signs the SHA-256 of the raw uploaded file bytes (computable
            // client-side via WebCrypto before server-side 256x256 PNG re-encoding).
            let raw_sha = hex::encode(Sha256::digest(&decoded));
            let processed = logos::process_logo_to_256_png(&decoded)
                .map_err(|e| ApiError::BadRequest(format!("invalid logo upload: {e}")))?;
            (Some(processed), raw_sha)
        }
        None => (None, String::new()),
    };

    let token_hex = normalize_hex(&format!("{token_addr:#x}"));
    let author_hex = normalize_hex(&format!("{author_addr:#x}"));

    let message = token_metadata_signing_message(
        path.chain_id,
        &token_hex,
        &signed_logo_sha,
        &website,
        &x_url,
        &telegram_url,
        &discord_url,
        &farcaster_url,
        &github_url,
        description,
    );
    verify_metadata_signature(&message, &req.signature, author_addr)?;

    let db = state
        .db
        .as_ref()
        .ok_or_else(|| ApiError::ServiceUnavailable("database is not connected".into()))?;
    let existing = repo_metadata::get_token_metadata(db, chain_id_i64, &token_hex).await?;
    let launch = repo::get_launch_by_token(db, chain_id_i64, &token_hex).await?;

    let published = match &launch {
        Some(launch_row) => {
            // Prefer the live CTOGovernor owner; fall back to the recorded
            // deployer when RPC is unreachable so updates never hard-fail.
            let authorized = if let (Some(rpc_url), Ok(gov_addr)) = (
                chain_meta(path.chain_id).and_then(|m| m.rpc_url()),
                Address::from_str(&launch_row.governor),
            ) && let Ok(parsed_url) = rpc_url.parse()
            {
                let provider = ProviderBuilder::new().connect_http(parsed_url);
                match CTOGovernor::new(gov_addr, &provider)
                    .currentOwner()
                    .call()
                    .await
                {
                    Ok(current_owner) if current_owner != author_addr => {
                        return Err(ApiError::Forbidden(format!(
                            "only the active CTOGovernor currentOwner ({current_owner:#x}) may update metadata"
                        )));
                    }
                    Ok(_) => true,
                    Err(_) => author_hex == normalize_hex(&launch_row.deployer),
                }
            } else {
                author_hex == normalize_hex(&launch_row.deployer)
            };
            if !authorized {
                return Err(ApiError::Forbidden(
                    "author is not the token owner or deployer".into(),
                ));
            }
            true
        }
        None => {
            if existing.as_ref().is_some_and(|r| r.published) {
                return Err(ApiError::Forbidden(
                    "metadata for this token is already published".into(),
                ));
            }
            false
        }
    };

    // Preserve any stored logo when this request omits a new one.
    let (logo_png, logo_sha256) = match logo {
        Some(l) => (Some(l.png_bytes), Some(l.sha256_hex)),
        None => (
            existing.as_ref().and_then(|r| r.logo_png.clone()),
            existing.as_ref().and_then(|r| r.logo_sha256.clone()),
        ),
    };

    let has_logo = logo_png.is_some();
    let model = token_metadata::ActiveModel {
        chain_id: ActiveValue::Set(chain_id_i64),
        token: ActiveValue::Set(token_hex.clone()),
        uploader: ActiveValue::Set(author_hex),
        logo_png: ActiveValue::Set(logo_png),
        logo_sha256: ActiveValue::Set(logo_sha256.clone()),
        website: ActiveValue::Set((!website.is_empty()).then_some(website.clone())),
        x_url: ActiveValue::Set((!x_url.is_empty()).then_some(x_url.clone())),
        telegram_url: ActiveValue::Set((!telegram_url.is_empty()).then_some(telegram_url.clone())),
        discord_url: ActiveValue::Set((!discord_url.is_empty()).then_some(discord_url.clone())),
        farcaster_url: ActiveValue::Set((!farcaster_url.is_empty()).then_some(farcaster_url.clone())),
        github_url: ActiveValue::Set((!github_url.is_empty()).then_some(github_url.clone())),
        description: ActiveValue::Set((!description.is_empty()).then_some(description.to_string())),
        signature: ActiveValue::Set(req.signature.trim().to_string()),
        published: ActiveValue::Set(published),
        updated_at: ActiveValue::Set(Utc::now().fixed_offset()),
    };
    repo_metadata::upsert_token_metadata(db, model).await?;

    if launch.is_some() {
        logos::regenerate_tokenlist(db, &state.config.public_api_base_url, false).await?;
    }

    let logo_url = has_logo
        .then(|| public_logo_url(&state.config.public_api_base_url, path.chain_id, &token_hex));
    Ok((
        StatusCode::CREATED,
        Json(serde_json::json!({
            "chainId": path.chain_id,
            "token": token_hex,
            "published": published,
            "hasLogo": has_logo,
            "logoUrl": logo_url,
            "logoSha256": logo_sha256,
        })),
    ))
}

/// GET /api/v1/logos/{chain_id}/{token_png}
/// Serves the stored 256x256 PNG with strong ETag caching and 304 support.
pub async fn get_token_logo(
    State(state): State<AppState>,
    Path(path): Path<LogoPath>,
    headers: HeaderMap,
) -> Result<Response, ApiError> {
    let Some(stem) = path.token_png.strip_suffix(".png") else {
        return Err(ApiError::BadRequest(
            "logo path must end with the .png suffix".into(),
        ));
    };
    let token_addr = Address::from_str(stem)
        .map_err(|_| ApiError::BadRequest("invalid token EVM address in logo path".into()))?;
    let chain_id_i64 = i64::try_from(path.chain_id)
        .map_err(|_| ApiError::BadRequest("invalid chain_id".into()))?;
    let token_hex = normalize_hex(&format!("{token_addr:#x}"));

    let db = state
        .db
        .as_ref()
        .ok_or_else(|| ApiError::ServiceUnavailable("database is not connected".into()))?;
    let row = repo_metadata::get_token_metadata(db, chain_id_i64, &token_hex)
        .await?
        .filter(|r| r.published);
    let (png, sha256) = match row.and_then(|r| Some((r.logo_png?, r.logo_sha256?))) {
        Some(pair) => pair,
        None => return Err(ApiError::NotFound("logo not found".into())),
    };

    let etag = format!("\"{sha256}\"");
    let if_none_match = headers
        .get(header::IF_NONE_MATCH)
        .and_then(|v| v.to_str().ok());
    if if_none_match == Some(etag.as_str()) {
        return Response::builder()
            .status(StatusCode::NOT_MODIFIED)
            .header(header::ETAG, &etag)
            .header(header::CACHE_CONTROL, LOGO_CACHE_CONTROL)
            .body(Body::empty())
            .map_err(|_| ApiError::Internal("failed building logo response".into()));
    }

    Response::builder()
        .status(StatusCode::OK)
        .header(header::CONTENT_TYPE, "image/png")
        .header(header::CACHE_CONTROL, LOGO_CACHE_CONTROL)
        .header(header::ETAG, &etag)
        .header("x-content-type-options", "nosniff")
        .body(Body::from(png))
        .map_err(|_| ApiError::Internal("failed building logo response".into()))
}

/// GET /api/v1/tokenlist.json (and /tokenlist.json alias)
/// Serves the persisted Uniswap token list; falls back to a valid empty list
/// when the DB is offline so list consumers degrade gracefully.
pub async fn get_tokenlist(
    State(state): State<AppState>,
    headers: HeaderMap,
) -> Result<Response, ApiError> {
    let mut payload: Option<(String, String)> = None;
    if let Some(db) = state.db.as_ref() {
        match repo_metadata::get_tokenlist_state(db).await {
            Ok(Some(row)) => payload = Some((row.payload_json, row.etag)),
            Ok(None) => {
                if let Ok(row) =
                    logos::regenerate_tokenlist(db, &state.config.public_api_base_url, false).await
                {
                    payload = Some((row.payload_json, row.etag));
                }
            }
            Err(_) => {}
        }
    }

    let (json, etag) = match payload {
        Some(pair) => pair,
        None => logos::build_tokenlist_json(
            &[],
            &state.config.public_api_base_url,
            TokenListVersion {
                major: 1,
                minor: 0,
                patch: 0,
            },
            // Fixed epoch timestamp keeps the offline fallback byte-stable so
            // its ETag (and 304 revalidation) works across requests.
            "1970-01-01T00:00:00Z",
        )
        .map_err(|e| ApiError::Internal(format!("build empty tokenlist: {e}")))?,
    };

    let if_none_match = headers
        .get(header::IF_NONE_MATCH)
        .and_then(|v| v.to_str().ok());
    if if_none_match == Some(etag.as_str()) {
        return Response::builder()
            .status(StatusCode::NOT_MODIFIED)
            .header(header::ETAG, &etag)
            .header(header::CACHE_CONTROL, TOKENLIST_CACHE_CONTROL)
            .body(Body::empty())
            .map_err(|_| ApiError::Internal("failed building tokenlist response".into()));
    }

    Response::builder()
        .status(StatusCode::OK)
        .header(header::CONTENT_TYPE, "application/json; charset=utf-8")
        .header(header::CACHE_CONTROL, TOKENLIST_CACHE_CONTROL)
        .header(header::ETAG, &etag)
        .body(Body::from(json))
        .map_err(|_| ApiError::Internal("failed building tokenlist response".into()))
}

#[cfg(test)]
#[path = "metadata_tests.rs"]
mod tests;