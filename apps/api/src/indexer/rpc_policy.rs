// apps/api/src/indexer/rpc_policy.rs
//! Adaptive RPC chunk sizing and rate-limit backoff policy for multi-chain log indexing.

use std::time::Duration;

pub const MIN_LOG_CHUNK_SIZE: u64 = 10;
const CHUNK_RECOVERY_CLEAN_STREAK: u32 = 4;
const RATE_LIMIT_BASE_MS: u64 = 1_000;
const RATE_LIMIT_MAX_MS: u64 = 30_000;
const RATE_LIMIT_JITTER_MS: u64 = 500;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RpcErrKind {
    RateLimit,
    Range,
}

/// Classifies RPC transport/JSON-RPC errors into rate-limit vs block-range categories.
/// Rate-limit checks run first so errors like Base `-32011: request limit reached`
/// trigger time backoff instead of needlessly shrinking the log block chunk.
pub fn classify_rpc_error(message: &str) -> Option<RpcErrKind> {
    let lower = message.to_ascii_lowercase();
    let is_rate_limit = [
        "429",
        "-32011",
        "too many requests",
        "rate limit",
        "rate-limit",
        "request limit reached",
        "throttl",
        "slow down",
        "quota exceeded",
        "compute units per second",
    ]
    .iter()
    .any(|needle| lower.contains(needle));
    if is_rate_limit {
        return Some(RpcErrKind::RateLimit);
    }

    let is_range = [
        "block range",
        "exceed range",
        "range is too large",
        "max block range",
        "exceeds max",
        "query returned more than",
        "more than 10000",
        "too many results",
        "log response size",
        "limit exceeded",
        "-32005",
        "eth_getlogs is limited",
    ]
    .iter()
    .any(|needle| lower.contains(needle));
    if is_range {
        return Some(RpcErrKind::Range);
    }

    None
}

#[derive(Debug, Clone)]
pub struct AdaptiveRpcPolicy {
    configured_chunk: u64,
    current_chunk: u64,
    clean_chunks: u32,
    rate_limit_streak: u32,
}

impl AdaptiveRpcPolicy {
    pub fn new(configured_chunk: u64) -> Self {
        let base = configured_chunk.max(MIN_LOG_CHUNK_SIZE);
        Self {
            configured_chunk: base,
            current_chunk: base,
            clean_chunks: 0,
            rate_limit_streak: 0,
        }
    }

    pub const fn chunk(&self) -> u64 {
        self.current_chunk
    }

    /// Multiplicative decrease on RPC range-limit rejection; returns true if the chunk shrank.
    pub fn shrink_chunk(&mut self) -> bool {
        self.clean_chunks = 0;
        let next = (self.current_chunk / 2).max(MIN_LOG_CHUNK_SIZE);
        if next < self.current_chunk {
            self.current_chunk = next;
            return true;
        }
        false
    }

    /// Additive recovery toward configured chunk after consecutive clean chunks.
    pub fn note_clean_chunk(&mut self) {
        self.clean_chunks = self.clean_chunks.saturating_add(1);
        if self.clean_chunks >= CHUNK_RECOVERY_CLEAN_STREAK {
            self.clean_chunks = 0;
            if self.current_chunk < self.configured_chunk {
                let step = (self.current_chunk / 4).max(MIN_LOG_CHUNK_SIZE);
                self.current_chunk = self
                    .current_chunk
                    .saturating_add(step)
                    .min(self.configured_chunk);
            }
        }
    }

    pub fn reset_rate_limit(&mut self) {
        self.rate_limit_streak = 0;
    }

    /// Bounded exponential backoff with deterministic per-chain jitter so multi-chain
    /// workers (Base 8453, Robinhood 4663, Base Sepolia 84532) never synchronize retries.
    pub fn note_rate_limit(&mut self, chain_id: u64) -> Duration {
        self.rate_limit_streak = self.rate_limit_streak.saturating_add(1).min(6);
        let shift = self.rate_limit_streak.saturating_sub(1);
        let base_ms = RATE_LIMIT_BASE_MS
            .saturating_mul(1u64 << shift)
            .min(RATE_LIMIT_MAX_MS);
        let jitter_ms = chain_id
            .wrapping_mul(2_654_435_761)
            .wrapping_add(u64::from(self.rate_limit_streak).wrapping_mul(137))
            % RATE_LIMIT_JITTER_MS;
        Duration::from_millis(base_ms.saturating_add(jitter_ms))
    }
}

#[cfg(test)]
mod tests {
    use std::time::Duration;

    use super::{
        AdaptiveRpcPolicy, MIN_LOG_CHUNK_SIZE, RATE_LIMIT_BASE_MS, RATE_LIMIT_JITTER_MS,
        RATE_LIMIT_MAX_MS, RpcErrKind, classify_rpc_error,
    };

    #[test]
    fn classifies_mainnet_rate_limit_and_range_errors() {
        assert_eq!(
            classify_rpc_error("server returned code -32011: request limit reached"),
            Some(RpcErrKind::RateLimit)
        );
        assert_eq!(
            classify_rpc_error("HTTP status client error (429 Too Many Requests)"),
            Some(RpcErrKind::RateLimit)
        );
        assert_eq!(
            classify_rpc_error("query returned more than 10000 results"),
            Some(RpcErrKind::Range)
        );
        assert_eq!(
            classify_rpc_error("eth_getLogs block range exceeds max allowed"),
            Some(RpcErrKind::Range)
        );
        assert_eq!(classify_rpc_error("connection reset by peer"), None);
    }

    #[test]
    fn adaptive_policy_halves_chunk_to_floor_and_recovers_gently() {
        let mut policy = AdaptiveRpcPolicy::new(160);
        assert_eq!(policy.chunk(), 160);
        assert!(policy.shrink_chunk());
        assert_eq!(policy.chunk(), 80);
        assert!(policy.shrink_chunk());
        assert_eq!(policy.chunk(), 40);
        assert!(policy.shrink_chunk());
        assert_eq!(policy.chunk(), 20);
        assert!(policy.shrink_chunk());
        assert_eq!(policy.chunk(), MIN_LOG_CHUNK_SIZE);
        assert!(!policy.shrink_chunk());

        for _ in 0..3 {
            policy.note_clean_chunk();
            assert_eq!(policy.chunk(), MIN_LOG_CHUNK_SIZE);
        }
        policy.note_clean_chunk();
        assert_eq!(policy.chunk(), 20);

        for _ in 0..64 {
            policy.note_clean_chunk();
        }
        assert_eq!(policy.chunk(), 160);
    }

    #[test]
    fn rate_limit_backoff_is_exponential_capped_and_chain_jittered() {
        let mut base = AdaptiveRpcPolicy::new(180);
        let mut robinhood = AdaptiveRpcPolicy::new(180);

        let d1 = base.note_rate_limit(8453);
        let d2 = base.note_rate_limit(8453);
        assert!(d1 >= Duration::from_millis(RATE_LIMIT_BASE_MS));
        assert!(d2 > d1);

        let rh1 = robinhood.note_rate_limit(4663);
        assert_ne!(d1, rh1);

        let mut capped = d2;
        for _ in 0..10 {
            capped = base.note_rate_limit(8453);
        }
        assert!(capped <= Duration::from_millis(RATE_LIMIT_MAX_MS + RATE_LIMIT_JITTER_MS));

        base.reset_rate_limit();
        let after_reset = base.note_rate_limit(8453);
        assert_eq!(after_reset, d1);
    }
}
