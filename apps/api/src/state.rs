// apps/api/src/state.rs
//! Shared application state, indexer health tracking, and the in-process / Valkey event bus.

use std::collections::HashMap;
use std::sync::{Arc, RwLock};
use std::time::Duration;

use chrono::Utc;
use sea_orm::DatabaseConnection;
use serde::{Deserialize, Serialize};
use tokio::sync::broadcast;
use tracing::warn;

use crate::cache::RpcCache;
use crate::config::{AppConfig, ChainManifest};
use crate::middleware::{RateLimiter, SseLimiter};

/// Valkey / Redis pub/sub channel that carries live protocol events.
pub const EVENTS_CHANNEL: &str = "safest:events";

/// Default upper bound on cached Multicall3 entries per cache table.
pub const DEFAULT_CACHE_MAX_ENTRIES: usize = 512;

/// Default upper bound on tracked client IP buckets in the HTTP rate limiter.
pub const DEFAULT_RATE_LIMIT_MAX_IPS: usize = 4096;

/// Per-chain indexer heartbeat and lag telemetry reported by `/health` and `/health/ready`.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct IndexerChainHealth {
    pub head_block: u64,
    pub last_indexed_block: u64,
    pub lag_blocks: u64,
    pub last_poll_unix: i64,
    pub last_success_unix: Option<i64>,
    pub last_error: Option<String>,
}

pub type IndexerHealthMap = Arc<RwLock<HashMap<u64, IndexerChainHealth>>>;

/// A single protocol event pushed to SSE subscribers and Valkey pub/sub.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StreamEvent {
    pub event_type: String,
    pub chain_id: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub token: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tx_hash: Option<String>,
    pub block_number: u64,
    pub payload: serde_json::Value,
}

/// Fan-out event hub backed by an in-process broadcast channel and optional Valkey pub/sub.
/// Automatically invalidates cached Multicall3 entries for the affected token on publish.
#[derive(Clone)]
pub struct EventBus {
    tx: broadcast::Sender<StreamEvent>,
    redis: Option<redis::aio::ConnectionManager>,
    rpc_cache: Option<RpcCache>,
}

impl EventBus {
    #[must_use]
    pub fn new(capacity: usize, redis: Option<redis::aio::ConnectionManager>) -> Self {
        Self::with_cache(capacity, redis, None)
    }

    #[must_use]
    pub fn with_cache(
        capacity: usize,
        redis: Option<redis::aio::ConnectionManager>,
        rpc_cache: Option<RpcCache>,
    ) -> Self {
        let (tx, _) = broadcast::channel(capacity);
        Self {
            tx,
            redis,
            rpc_cache,
        }
    }

    #[must_use]
    pub fn subscriber_count(&self) -> usize {
        self.tx.receiver_count()
    }

    #[must_use]
    pub fn subscribe(&self) -> broadcast::Receiver<StreamEvent> {
        self.tx.subscribe()
    }

    /// Invalidates cached token telemetry/wallet data, publishes to Valkey (best-effort),
    /// and fans out to local SSE subscribers.
    pub async fn publish(&self, event: StreamEvent) {
        if let (Some(cache), Some(token)) = (&self.rpc_cache, event.token.as_deref()) {
            cache.invalidate_token(event.chain_id, token);
        }

        if let Some(mut conn) = self.redis.clone() {
            match serde_json::to_string(&event) {
                Ok(payload) => {
                    let res: redis::RedisResult<i64> = redis::cmd("PUBLISH")
                        .arg(EVENTS_CHANNEL)
                        .arg(payload)
                        .query_async(&mut conn)
                        .await;
                    if let Err(err) = res {
                        warn!(error = %err, "valkey publish failed; falling back to local broadcast");
                    }
                }
                Err(err) => {
                    warn!(error = %err, "failed to serialize StreamEvent for valkey");
                }
            }
        }
        let _ = self.tx.send(event);
    }
}

/// Shared router and worker state. `db` is optional so offline router unit tests stay fast.
#[derive(Clone)]
pub struct AppState {
    pub db: Option<DatabaseConnection>,
    pub config: AppConfig,
    /// Primary (newest protocol version) manifest per chain.
    pub manifests: HashMap<u64, ChainManifest>,
    /// Every loaded manifest per chain, newest-first, so multi-version chains
    /// (v1 + v1.1) can be verified and indexed side by side.
    pub all_manifests: HashMap<u64, Vec<ChainManifest>>,
    pub events: EventBus,
    pub rpc_cache: RpcCache,
    pub rate_limiter: RateLimiter,
    pub sse_limiter: SseLimiter,
    pub indexer_health: IndexerHealthMap,
    pub started_at_unix: i64,
}

impl AppState {
    #[must_use]
    pub fn from_config(
        db: Option<DatabaseConnection>,
        config: AppConfig,
        manifests: HashMap<u64, ChainManifest>,
        redis: Option<redis::aio::ConnectionManager>,
    ) -> Self {
        let all_manifests = manifests
            .into_iter()
            .map(|(chain_id, manifest)| (chain_id, vec![manifest]))
            .collect();
        Self::from_config_multi(db, config, all_manifests, redis)
    }

    /// Builds state from the full multi-version manifest map, deriving the primary
    /// (newest) manifest per chain from each chain's newest-first vec.
    #[must_use]
    pub fn from_config_multi(
        db: Option<DatabaseConnection>,
        config: AppConfig,
        all_manifests: HashMap<u64, Vec<ChainManifest>>,
        redis: Option<redis::aio::ConnectionManager>,
    ) -> Self {
        let manifests = all_manifests
            .iter()
            .filter_map(|(chain_id, manifests)| {
                manifests.first().map(|m| (*chain_id, m.clone()))
            })
            .collect();
        let rpc_cache = RpcCache::new(
            Duration::from_millis(config.rpc_cache_ttl_ms),
            DEFAULT_CACHE_MAX_ENTRIES,
        );
        let rate_limiter = RateLimiter::new(
            config.rate_limit_per_min,
            config.rate_limit_burst,
            DEFAULT_RATE_LIMIT_MAX_IPS,
        );
        let sse_limiter = SseLimiter::new(config.sse_max_connections, config.sse_max_per_ip);
        let events = EventBus::with_cache(256, redis, Some(rpc_cache.clone()));
        Self {
            db,
            config,
            manifests,
            all_manifests,
            events,
            rpc_cache,
            rate_limiter,
            sse_limiter,
            indexer_health: Arc::new(RwLock::new(HashMap::new())),
            started_at_unix: Utc::now().timestamp(),
        }
    }

    /// Every manifest loaded for a chain (newest first), falling back to the
    /// primary manifest when the multi-version map has no entry.
    #[must_use]
    pub fn chain_manifests(&self, chain_id: u64) -> Vec<ChainManifest> {
        if let Some(manifests) = self.all_manifests.get(&chain_id)
            && !manifests.is_empty()
        {
            return manifests.clone();
        }
        self.manifests
            .get(&chain_id)
            .map(|m| vec![m.clone()])
            .unwrap_or_default()
    }
}
