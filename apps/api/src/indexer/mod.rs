// apps/api/src/indexer/mod.rs
//! Multi-chain EVM event indexer for TheSafe.st v1 suites.

pub mod handlers;
pub mod rpc_policy;
pub mod worker;

use tracing::info;

use crate::config::chain_meta;
use crate::state::AppState;

/// Spawns one background indexer worker per configured chain manifest with an active RPC URL.
pub fn spawn_indexers(state: AppState) {
    if !state.config.indexer_enabled {
        info!("indexer disabled via INDEXER_ENABLED=false");
        return;
    }

    for (&chain_id, manifest) in &state.manifests {
        let Some(meta) = chain_meta(chain_id) else {
            continue;
        };
        let Some(rpc_url) = meta.rpc_url() else {
            info!(chain_id, chain = meta.name, "skipping indexer: no RPC URL configured");
            continue;
        };

        let worker_state = state.clone();
        let worker_manifest = manifest.clone();
        tokio::spawn(async move {
            worker::run_chain_worker(worker_state, worker_manifest, rpc_url).await;
        });
    }
}
