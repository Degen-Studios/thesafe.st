// apps/api/src/cache.rs
//! Bounded in-memory TTL cache for Multicall3 RPC responses with per-token invalidation.

use std::collections::HashMap;
use std::hash::Hash;
use std::sync::{Arc, RwLock};
use std::time::{Duration, Instant};

use serde_json::Value;

#[derive(Clone, Debug)]
struct CacheEntry<V> {
    value: V,
    inserted_at: Instant,
    expires_at: Instant,
}

/// Thread-safe, bounded-capacity TTL cache.
#[derive(Clone, Debug)]
pub struct TtlCache<K, V> {
    inner: Arc<RwLock<HashMap<K, CacheEntry<V>>>>,
    ttl: Duration,
    max_entries: usize,
}

impl<K, V> TtlCache<K, V>
where
    K: Eq + Hash + Clone,
    V: Clone,
{
    #[must_use]
    pub fn new(ttl: Duration, max_entries: usize) -> Self {
        Self {
            inner: Arc::new(RwLock::new(HashMap::new())),
            ttl,
            max_entries: max_entries.max(1),
        }
    }

    #[must_use]
    pub fn get(&self, key: &K) -> Option<V> {
        if self.ttl.is_zero() {
            return None;
        }
        let now = Instant::now();
        let guard = self.inner.read().unwrap_or_else(|e| e.into_inner());
        guard
            .get(key)
            .filter(|entry| entry.expires_at > now)
            .map(|entry| entry.value.clone())
    }

    pub fn insert(&self, key: K, value: V) {
        if self.ttl.is_zero() {
            return;
        }
        let now = Instant::now();
        let expires_at = now + self.ttl;
        let mut guard = self.inner.write().unwrap_or_else(|e| e.into_inner());

        if !guard.contains_key(&key) && guard.len() >= self.max_entries {
            guard.retain(|_, entry| entry.expires_at > now);
            if guard.len() >= self.max_entries
                && let Some(oldest_key) = guard
                    .iter()
                    .min_by_key(|(_, entry)| entry.inserted_at)
                    .map(|(k, _)| k.clone())
            {
                guard.remove(&oldest_key);
            }
        }

        guard.insert(
            key,
            CacheEntry {
                value,
                inserted_at: now,
                expires_at,
            },
        );
    }

    pub fn invalidate_where<F>(&self, mut predicate: F)
    where
        F: FnMut(&K) -> bool,
    {
        let mut guard = self.inner.write().unwrap_or_else(|e| e.into_inner());
        guard.retain(|k, _| !predicate(k));
    }

    #[must_use]
    pub fn len(&self) -> usize {
        let now = Instant::now();
        let guard = self.inner.read().unwrap_or_else(|e| e.into_inner());
        guard.values().filter(|e| e.expires_at > now).count()
    }

    #[must_use]
    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }
}

/// Shared RPC read caches for live token telemetry and wallet positions.
#[derive(Clone, Debug)]
pub struct RpcCache {
    pub launch_telemetry: TtlCache<(u64, String), Value>,
    pub wallet_position: TtlCache<(u64, String, String), Value>,
    pub verify_result: TtlCache<(u64, String), Value>,
}

impl RpcCache {
    #[must_use]
    pub fn new(ttl: Duration, max_entries: usize) -> Self {
        Self {
            launch_telemetry: TtlCache::new(ttl, max_entries),
            wallet_position: TtlCache::new(ttl, max_entries),
            verify_result: TtlCache::new(ttl, max_entries),
        }
    }

    /// Evicts cached live telemetry, wallet, and verification entries for `(chain_id, token)`.
    pub fn invalidate_token(&self, chain_id: u64, token: &str) {
        let norm = token.trim().to_ascii_lowercase();
        self.launch_telemetry
            .invalidate_where(|(cid, tok)| *cid == chain_id && tok == &norm);
        self.wallet_position
            .invalidate_where(|(cid, tok, _)| *cid == chain_id && tok == &norm);
        self.verify_result
            .invalidate_where(|(cid, tok)| *cid == chain_id && tok == &norm);
    }

    #[must_use]
    pub fn total_entries(&self) -> usize {
        self.launch_telemetry.len() + self.wallet_position.len() + self.verify_result.len()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn ttl_cache_stores_and_expires() {
        let cache = TtlCache::new(Duration::from_millis(30), 8);
        cache.insert("k1".to_string(), 42u64);
        assert_eq!(cache.get(&"k1".to_string()), Some(42));
        std::thread::sleep(Duration::from_millis(45));
        assert_eq!(cache.get(&"k1".to_string()), None);
        assert!(cache.is_empty());
    }

    #[test]
    fn ttl_cache_respects_max_capacity() {
        let cache = TtlCache::new(Duration::from_secs(60), 2);
        cache.insert(1u8, "a");
        std::thread::sleep(Duration::from_millis(2));
        cache.insert(2u8, "b");
        std::thread::sleep(Duration::from_millis(2));
        cache.insert(3u8, "c");
        assert_eq!(cache.len(), 2);
        assert_eq!(cache.get(&1), None);
        assert_eq!(cache.get(&2), Some("b"));
        assert_eq!(cache.get(&3), Some("c"));
    }

    #[test]
    fn rpc_cache_invalidates_only_target_token() {
        let cache = RpcCache::new(Duration::from_secs(60), 32);
        let tok_a = "0x000000000000000000000000000000000000000a".to_string();
        let tok_b = "0x000000000000000000000000000000000000000b".to_string();
        let wallet = "0x0000000000000000000000000000000000000001".to_string();

        cache
            .launch_telemetry
            .insert((84532, tok_a.clone()), json!({"ok": 1}));
        cache
            .launch_telemetry
            .insert((84532, tok_b.clone()), json!({"ok": 2}));
        cache
            .wallet_position
            .insert((84532, tok_a.clone(), wallet.clone()), json!({"bal": "10"}));
        cache
            .wallet_position
            .insert((84532, tok_b.clone(), wallet.clone()), json!({"bal": "20"}));

        cache.invalidate_token(84532, &tok_a.to_ascii_uppercase());

        assert!(cache.launch_telemetry.get(&(84532, tok_a.clone())).is_none());
        assert!(
            cache
                .wallet_position
                .get(&(84532, tok_a, wallet.clone()))
                .is_none()
        );
        assert!(cache.launch_telemetry.get(&(84532, tok_b.clone())).is_some());
        assert!(
            cache
                .wallet_position
                .get(&(84532, tok_b, wallet))
                .is_some()
        );
        assert_eq!(cache.total_entries(), 2);
    }
}
