// apps/api/src/routes/mod.rs
//! Axum 0.8 router assembly, health & chain endpoints, and unified JSON error responses.

pub mod launches;
pub mod stream;
pub mod wallet;

use std::fmt;

use axum::extract::State;
use axum::http::{HeaderValue, Method, StatusCode, header};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::{Json, Router};
use serde::Serialize;
use tower_http::cors::{Any, CorsLayer};
use tower_http::trace::TraceLayer;

use crate::config::{CHAINS, chain_meta};
use crate::db::repo;
use crate::state::AppState;

/// Builds the complete TheSafe.st v1 HTTP + SSE router.
pub fn build_router(state: AppState) -> Router {
    let cors = build_cors(&state.config.cors_origin);

    Router::new()
        .route("/health", get(health))
        .route("/api/v1/chains", get(list_chains))
        .route("/api/v1/launches", get(launches::list_launches))
        .route(
            "/api/v1/launches/{chain_id}/{token}",
            get(launches::get_launch),
        )
        .route(
            "/api/v1/launches/{chain_id}/{token}/wallet/{address}",
            get(wallet::get_wallet_position),
        )
        .route(
            "/api/v1/launches/{chain_id}/{token}/trades",
            get(launches::list_trades),
        )
        .route(
            "/api/v1/launches/{chain_id}/{token}/liquidity",
            get(launches::list_liquidity),
        )
        .route(
            "/api/v1/launches/{chain_id}/{token}/boost",
            get(launches::list_boost),
        )
        .route(
            "/api/v1/launches/{chain_id}/{token}/governance",
            get(launches::list_governance),
        )
        .route("/api/v1/events/stream", get(stream::stream_events))
        .layer(cors)
        .layer(TraceLayer::new_for_http())
        .with_state(state)
}

fn build_cors(origin: &str) -> CorsLayer {
    let base = CorsLayer::new()
        .allow_methods([Method::GET, Method::OPTIONS])
        .allow_headers([header::CONTENT_TYPE, header::ACCEPT, header::CACHE_CONTROL]);

    if origin.trim() == "*" {
        return base.allow_origin(Any);
    }

    let origins: Vec<HeaderValue> = origin
        .split(',')
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .filter_map(|s| HeaderValue::from_str(s).ok())
        .collect();

    if origins.is_empty() {
        base.allow_origin(Any)
    } else {
        base.allow_origin(origins)
    }
}

/// Shared JSON error response across all API handlers.
#[derive(Debug)]
pub enum ApiError {
    BadRequest(String),
    NotFound(String),
    ServiceUnavailable(String),
    Internal(String),
}

impl ApiError {
    const fn status(&self) -> StatusCode {
        match self {
            Self::BadRequest(_) => StatusCode::BAD_REQUEST,
            Self::NotFound(_) => StatusCode::NOT_FOUND,
            Self::ServiceUnavailable(_) => StatusCode::SERVICE_UNAVAILABLE,
            Self::Internal(_) => StatusCode::INTERNAL_SERVER_ERROR,
        }
    }

    fn message(&self) -> &str {
        match self {
            Self::BadRequest(m)
            | Self::NotFound(m)
            | Self::ServiceUnavailable(m)
            | Self::Internal(m) => m.as_str(),
        }
    }
}

impl fmt::Display for ApiError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.message())
    }
}

impl std::error::Error for ApiError {}

impl From<anyhow::Error> for ApiError {
    fn from(err: anyhow::Error) -> Self {
        Self::Internal(err.to_string())
    }
}

impl IntoResponse for ApiError {
    fn into_response(self) -> Response {
        (
            self.status(),
            Json(serde_json::json!({ "error": self.message() })),
        )
            .into_response()
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct HealthResponse {
    status: &'static str,
    service: &'static str,
    version: &'static str,
    database: &'static str,
    chains_loaded: usize,
    sse_subscribers: usize,
}

async fn health(State(state): State<AppState>) -> impl IntoResponse {
    let db_status = if state.db.is_some() {
        "connected"
    } else {
        "offline"
    };
    (
        StatusCode::OK,
        Json(HealthResponse {
            status: "ok",
            service: "safest-api",
            version: env!("CARGO_PKG_VERSION"),
            database: db_status,
            chains_loaded: state.manifests.len(),
            sse_subscribers: state.events.subscriber_count(),
        }),
    )
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ChainSummary {
    chain_id: u64,
    name: String,
    explorer_url: String,
    deployed: bool,
    v4_enabled: bool,
    v2_enabled: bool,
    opening_per_block_cap_bps: Option<u16>,
    token_factory: Option<String>,
    sibling_registry: Option<String>,
    safe_super_hook: Option<String>,
    deployed_at_block: Option<u64>,
    last_indexed_block: Option<i64>,
}

const ZERO_ADDR: &str = "0x0000000000000000000000000000000000000000";

async fn list_chains(State(state): State<AppState>) -> Result<impl IntoResponse, ApiError> {
    let indexed_blocks: std::collections::HashMap<u64, i64> = match state.db.as_ref() {
        Some(db) => repo::list_deployments(db)
            .await
            .unwrap_or_default()
            .into_iter()
            .filter_map(|d| u64::try_from(d.chain_id).ok().map(|id| (id, d.last_indexed_block)))
            .collect(),
        None => std::collections::HashMap::new(),
    };

    let mut chains = Vec::with_capacity(CHAINS.len());
    for meta in CHAINS {
        let manifest = state.manifests.get(&meta.chain_id);
        let v4_enabled = manifest.is_some_and(|m| {
            !m.chain_config.pool_manager.eq_ignore_ascii_case(ZERO_ADDR)
        });
        let v2_enabled = manifest.is_some_and(|m| {
            !m.chain_config.v2_factory.eq_ignore_ascii_case(ZERO_ADDR)
        });
        chains.push(ChainSummary {
            chain_id: meta.chain_id,
            name: meta.name.to_string(),
            explorer_url: meta.explorer_url.to_string(),
            deployed: manifest.is_some(),
            v4_enabled,
            v2_enabled,
            opening_per_block_cap_bps: manifest.map(|m| m.chain_config.opening_per_block_cap_bps),
            token_factory: manifest.and_then(|m| m.contract("tokenFactory").map(str::to_string)),
            sibling_registry: manifest
                .and_then(|m| m.contract("siblingRegistry").map(str::to_string)),
            safe_super_hook: manifest.and_then(|m| m.contract("safeSuperHook").map(str::to_string)),
            deployed_at_block: manifest.map(|m| m.deployed_at_block),
            last_indexed_block: indexed_blocks.get(&meta.chain_id).copied(),
        });
    }

    // Include any extra manifest whose chain ID is not in static CHAINS.
    for (&chain_id, manifest) in &state.manifests {
        if chain_meta(chain_id).is_some() {
            continue;
        }
        chains.push(ChainSummary {
            chain_id,
            name: format!("Chain {chain_id}"),
            explorer_url: String::new(),
            deployed: true,
            v4_enabled: !manifest.chain_config.pool_manager.eq_ignore_ascii_case(ZERO_ADDR),
            v2_enabled: !manifest.chain_config.v2_factory.eq_ignore_ascii_case(ZERO_ADDR),
            opening_per_block_cap_bps: Some(manifest.chain_config.opening_per_block_cap_bps),
            token_factory: manifest.contract("tokenFactory").map(str::to_string),
            sibling_registry: manifest.contract("siblingRegistry").map(str::to_string),
            safe_super_hook: manifest.contract("safeSuperHook").map(str::to_string),
            deployed_at_block: Some(manifest.deployed_at_block),
            last_indexed_block: indexed_blocks.get(&chain_id).copied(),
        });
    }

    Ok(Json(serde_json::json!({ "chains": chains })))
}
