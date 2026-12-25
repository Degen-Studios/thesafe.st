// apps/api/src/state.rs
//! Shared application state and the in-process / Valkey event bus.

use std::collections::HashMap;

use sea_orm::DatabaseConnection;
use serde::{Deserialize, Serialize};
use tokio::sync::broadcast;
use tracing::warn;

use crate::config::{AppConfig, ChainManifest};

/// Valkey / Redis pub/sub channel that carries live protocol events.
pub const EVENTS_CHANNEL: &str = "safest:events";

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
#[derive(Clone)]
pub struct EventBus {
    tx: broadcast::Sender<StreamEvent>,
    redis: Option<redis::aio::ConnectionManager>,
}

impl EventBus {
    #[must_use]
    pub fn new(capacity: usize, redis: Option<redis::aio::ConnectionManager>) -> Self {
        let (tx, _) = broadcast::channel(capacity);
        Self { tx, redis }
    }

    #[must_use]
    pub fn subscriber_count(&self) -> usize {
        self.tx.receiver_count()
    }

    #[must_use]
    pub fn subscribe(&self) -> broadcast::Receiver<StreamEvent> {
        self.tx.subscribe()
    }

    /// Publishes an event to Valkey (best-effort) and local SSE subscribers.
    pub async fn publish(&self, event: StreamEvent) {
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
    pub manifests: HashMap<u64, ChainManifest>,
    pub events: EventBus,
}
