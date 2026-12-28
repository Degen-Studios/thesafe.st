// apps/api/src/indexer/mod.rs
//! Multi-chain EVM event indexer for TheSafe.st suites (v1 and v1.1 side by side).

pub mod handlers;
pub mod rpc_policy;
pub mod worker;

use tracing::info;

use crate::config::chain_meta;
use crate::state::AppState;

/// Spawns one background indexer worker per configured chain. Each worker receives
/// every manifest loaded for that chain (newest first) so multi-version chains such
/// as v1 + v1.1 are indexed by a single worker.
pub fn spawn_indexers(state: AppState) {
    if !state.config.indexer_enabled {
        info!("indexer disabled via INDEXER_ENABLED=false");
        return;
    }

    for (chain_id, manifests) in &state.all_manifests {
        let Some(meta) = chain_meta(*chain_id) else {
            continue;
        };
        let Some(rpc_url) = meta.rpc_url() else {
            info!(chain_id, chain = meta.name, "skipping indexer: no RPC URL configured");
            continue;
        };

        let worker_state = state.clone();
        let worker_manifests = manifests.clone();
        tokio::spawn(async move {
            worker::run_chain_worker(worker_state, worker_manifests, rpc_url).await;
        });
    }
}
