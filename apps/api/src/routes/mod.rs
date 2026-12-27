// apps/api/src/routes/mod.rs
//! Axum 0.8 router assembly, health & chain endpoints, and unified JSON error responses.

pub mod alerts;
pub mod launches;
pub mod metadata;
pub mod stream;
pub mod updates;
pub mod verify;
pub mod verify_spec;
pub mod wallet;

use std::fmt;

use axum::extract::State;
use axum::http::{HeaderValue, Method, StatusCode, header};
use axum::middleware;
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::{Json, Router};
use chrono::Utc;
use serde::Serialize;
use tower_http::cors::{Any, CorsLayer};
use tower_http::trace::TraceLayer;

use crate::config::{CHAINS, chain_meta, chain_name};
use crate::db::repo;
use crate::middleware::{rate_limit_middleware, security_headers_middleware};
use crate::state::AppState;

/// Builds the complete TheSafe.st v1 HTTP + SSE router.
pub fn build_router(state: AppState) -> Router {
    let cors = build_cors(&state.config.cors_origin);
    let public_verify_cors = CorsLayer::new()
        .allow_methods([Method::GET, Method::OPTIONS])
        .allow_headers([
            header::CONTENT_TYPE,
            header::ACCEPT,
            header::CACHE_CONTROL,
            header::IF_NONE_MATCH,
        ])
        .allow_origin(Any);
    let rate_limiter = state.rate_limiter.clone();

    let public_verify_router = Router::new()
        .route(
            "/api/v1/verify/openapi.json",
            get(verify_spec::verify_openapi_spec),
        )
        .route(
            "/api/v1/verify/{chain_id}/{address}",
            get(verify::verify_on_chain),
        )
        .route("/api/v1/verify/{address}", get(verify::verify_across_chains))
        .route("/api/v1/tokenlist.json", get(metadata::get_tokenlist))
        .route("/tokenlist.json", get(metadata::get_tokenlist))
        .route(
            "/api/v1/logos/{chain_id}/{token_png}",
            get(metadata::get_token_logo),
        )
        .route("/logos/{chain_id}/{token_png}", get(metadata::get_token_logo))
        .layer(public_verify_cors);

    let app_router = Router::new()
        .route("/health", get(health))
        .route("/health/ready", get(health_ready))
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
        .route(
            "/api/v1/launches/{chain_id}/{token}/updates",
            get(updates::list_updates).post(updates::publish_update),
        )
        .route(
            "/api/v1/launches/{chain_id}/{token}/alerts/{address}",
            get(alerts::get_unlock_alert_status).post(alerts::set_unlock_alert_preference),
        )
        .route(
            "/api/v1/launches/{chain_id}/{token}/metadata",
            get(metadata::get_token_metadata)
                .post(metadata::upsert_token_metadata)
                .layer(axum::extract::DefaultBodyLimit::max(4 * 1024 * 1024)),
        )
        .route("/api/v1/events/stream", get(stream::stream_events))
        .layer(cors);

    app_router
        .merge(public_verify_router)
        .layer(middleware::from_fn_with_state(
            rate_limiter,
            rate_limit_middleware,
        ))
        .layer(middleware::from_fn(security_headers_middleware))
        .layer(TraceLayer::new_for_http())
        .with_state(state)
}

fn build_cors(origin: &str) -> CorsLayer {
    let base = CorsLayer::new()
        .allow_methods([Method::GET, Method::POST, Method::OPTIONS])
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
    Forbidden(String),
    NotFound(String),
    ServiceUnavailable(String),
    Internal(String),
}

impl ApiError {
    const fn status(&self) -> StatusCode {
        match self {
            Self::BadRequest(_) => StatusCode::BAD_REQUEST,
            Self::Forbidden(_) => StatusCode::FORBIDDEN,
            Self::NotFound(_) => StatusCode::NOT_FOUND,
            Self::ServiceUnavailable(_) => StatusCode::SERVICE_UNAVAILABLE,
            Self::Internal(_) => StatusCode::INTERNAL_SERVER_ERROR,
        }
    }

    fn message(&self) -> &str {
        match self {
            Self::BadRequest(m)
            | Self::Forbidden(m)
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
struct IndexerHealthView {
    chain_id: u64,
    name: String,
    head_block: u64,
    last_indexed_block: u64,
    lag_blocks: u64,
    last_poll_unix: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    last_success_unix: Option<i64>,
    stale: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    last_error: Option<String>,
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
    sse_connections: usize,
    cache_entries: usize,
    indexer_health: Vec<IndexerHealthView>,
}

async fn evaluate_health(state: &AppState) -> (bool, bool, HealthResponse) {
    let db_ok = match state.db.as_ref() {
        Some(db) => db.ping().await.is_ok(),
        None => false,
    };
    let db_status = if db_ok { "connected" } else { "offline" };

    let now_unix = Utc::now().timestamp();
    let stale_limit = i64::try_from(state.config.indexer_stale_seconds).unwrap_or(120);
    let snapshot = state
        .indexer_health
        .read()
        .unwrap_or_else(|e| e.into_inner())
        .clone();

    let mut chain_ids: Vec<u64> = state.manifests.keys().copied().collect();
    chain_ids.sort_unstable();

    let mut any_stale = false;
    let mut indexer_health = Vec::with_capacity(chain_ids.len());
    for chain_id in chain_ids {
        let entry = snapshot.get(&chain_id).cloned().unwrap_or_default();
        let active_chain = state.config.indexer_enabled
            && db_ok
            && chain_meta(chain_id).and_then(|m| m.rpc_url()).is_some();
        let stale = if !active_chain {
            false
        } else if let Some(last_ok) = entry.last_success_unix {
            now_unix.saturating_sub(last_ok) > stale_limit
        } else {
            now_unix.saturating_sub(state.started_at_unix) > stale_limit
        };
        if stale {
            any_stale = true;
        }
        indexer_health.push(IndexerHealthView {
            chain_id,
            name: chain_name(chain_id).to_string(),
            head_block: entry.head_block,
            last_indexed_block: entry.last_indexed_block,
            lag_blocks: entry.lag_blocks,
            last_poll_unix: entry.last_poll_unix,
            last_success_unix: entry.last_success_unix,
            stale,
            last_error: entry.last_error,
        });
    }

    let status = if db_ok && !any_stale {
        "ok"
    } else {
        "degraded"
    };

    let body = HealthResponse {
        status,
        service: "safest-api",
        version: env!("CARGO_PKG_VERSION"),
        database: db_status,
        chains_loaded: state.manifests.len(),
        sse_subscribers: state.events.subscriber_count(),
        sse_connections: state.sse_limiter.active_connections(),
        cache_entries: state.rpc_cache.total_entries(),
        indexer_health,
    };
    (db_ok, any_stale, body)
}

async fn health(State(state): State<AppState>) -> impl IntoResponse {
    let (_, _, body) = evaluate_health(&state).await;
    (StatusCode::OK, Json(body))
}

async fn health_ready(State(state): State<AppState>) -> impl IntoResponse {
    let (db_ok, any_stale, body) = evaluate_health(&state).await;
    let status = if db_ok && !any_stale {
        StatusCode::OK
    } else {
        StatusCode::SERVICE_UNAVAILABLE
    };
    (status, Json(body))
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
