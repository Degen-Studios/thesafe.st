// apps/api/src/main.rs
//! Binary entrypoint for the TheSafe.st v1 Rust Event Indexer and Axum API.

use std::net::SocketAddr;

use anyhow::Context;
use sea_orm::Database;
use tracing::{info, warn};
use tracing_subscriber::EnvFilter;

use safest_api::alerts_worker;
use safest_api::config::{AppConfig, chain_name};
use safest_api::db::repo;
use safest_api::indexer::spawn_indexers;
use safest_api::routes::build_router;
use safest_api::state::AppState;

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    let _ = dotenvy::dotenv();
    tracing_subscriber::fmt()
        .with_env_filter(
            EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| EnvFilter::new("safest_api=info,tower_http=info")),
        )
        .init();

    let config = AppConfig::from_env();
    let all_manifests = config.load_all_manifests().unwrap_or_else(|err| {
        warn!(error = %err, dir = %config.deployments_dir.display(), "no deployment manifests loaded");
        std::collections::HashMap::new()
    });
    let chain_count = all_manifests.len();
    let manifest_count: usize = all_manifests.values().map(Vec::len).sum();
    info!(
        chains = chain_count,
        manifests = manifest_count,
        "loaded deployment manifests"
    );

    let db = match Database::connect(&config.database_url).await {
        Ok(conn) => {
            repo::bootstrap_schema(&conn)
                .await
                .context("database schema bootstrap failed")?;
            for (chain_id, manifests) in &all_manifests {
                // The newest manifest per chain is the canonical protocol deployment row.
                if let Some(primary) = manifests.first() {
                    repo::upsert_deployment(&conn, primary, chain_name(*chain_id)).await?;
                }
            }
            info!("connected to PostgreSQL and synchronized protocol_deployments");
            Some(conn)
        }
        Err(err) => {
            warn!(error = %err, "PostgreSQL unavailable at startup; starting in degraded read-only mode");
            None
        }
    };

    let redis_conn = match redis::Client::open(config.valkey_url.as_str()) {
        Ok(client) => match redis::aio::ConnectionManager::new(client).await {
            Ok(mgr) => {
                info!("connected to Valkey pub/sub");
                Some(mgr)
            }
            Err(err) => {
                warn!(error = %err, "Valkey unavailable; using in-process SSE broadcast only");
                None
            }
        },
        Err(err) => {
            warn!(error = %err, "invalid VALKEY_URL; using in-process SSE broadcast only");
            None
        }
    };

    let state = AppState::from_config_multi(db, config.clone(), all_manifests, redis_conn);

    if state.db.is_some() {
        spawn_indexers(state.clone());
        alerts_worker::spawn_unlock_alert_worker(state.clone());
    }

    let app = build_router(state);
    let addr: SocketAddr = format!("{}:{}", config.host, config.port)
        .parse()
        .context("invalid HOST:PORT bind address")?;
    let listener = tokio::net::TcpListener::bind(addr).await?;
    info!(%addr, "TheSafe.st v1 API listening");
    axum::serve(listener, app).await?;
    Ok(())
}
