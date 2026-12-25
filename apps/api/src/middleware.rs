// apps/api/src/middleware.rs
//! Client IP extraction, per-IP token-bucket rate limiting, SSE connection caps,
//! and strict security response headers for the Axum HTTP + SSE router.

use std::collections::HashMap;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use axum::Json;
use axum::body::Body;
use axum::extract::State;
use axum::http::{HeaderMap, HeaderName, HeaderValue, Request, StatusCode, header};
use axum::middleware::Next;
use axum::response::{IntoResponse, Response};
use serde_json::json;
use tracing::debug;

pub const X_CONTENT_TYPE_OPTIONS: &str = "nosniff";
pub const X_FRAME_OPTIONS: &str = "DENY";
pub const REFERRER_POLICY: &str = "strict-origin-when-cross-origin";
pub const PERMISSIONS_POLICY: &str = "camera=(), microphone=(), geolocation=()";

const CF_CONNECTING_IP: HeaderName = HeaderName::from_static("cf-connecting-ip");
const FLY_CLIENT_IP: HeaderName = HeaderName::from_static("fly-client-ip");
const X_FORWARDED_FOR: HeaderName = HeaderName::from_static("x-forwarded-for");

/// Extracts the client IP behind Cloudflare / Fly.io proxies.
/// Prefers `CF-Connecting-IP`, then `Fly-Client-IP`, then the leftmost `X-Forwarded-For`.
#[must_use]
pub fn extract_client_ip(headers: &HeaderMap) -> Option<String> {
    for name in [&CF_CONNECTING_IP, &FLY_CLIENT_IP, &X_FORWARDED_FOR] {
        let Some(raw) = headers.get(name).and_then(|v| v.to_str().ok()) else {
            continue;
        };
        if let Some(candidate) = raw.split(',').next().map(str::trim)
            && !candidate.is_empty()
        {
            return Some(candidate.to_string());
        }
    }
    None
}

/// Returns true for health/readiness endpoints exempt from HTTP rate limiting.
#[must_use]
pub fn is_exempt_path(path: &str) -> bool {
    matches!(path, "/health" | "/health/ready")
}

/// Outcome of a rate-limit admission check.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RateDecision {
    Allowed,
    Limited { retry_after_secs: u64 },
}

#[derive(Debug)]
struct TokenBucket {
    tokens: f64,
    last_refill: Instant,
    last_seen: Instant,
}

/// Bounded per-IP token-bucket HTTP rate limiter.
#[derive(Clone, Debug)]
pub struct RateLimiter {
    inner: Arc<Mutex<HashMap<String, TokenBucket>>>,
    per_min: u32,
    burst: u32,
    max_ips: usize,
}

impl RateLimiter {
    #[must_use]
    pub fn new(per_min: u32, burst: u32, max_ips: usize) -> Self {
        Self {
            inner: Arc::new(Mutex::new(HashMap::new())),
            per_min: per_min.max(1),
            burst: burst.max(1),
            max_ips: max_ips.max(1),
        }
    }

    #[must_use]
    pub fn check(&self, key: &str) -> RateDecision {
        let now = Instant::now();
        let refill_per_sec = f64::from(self.per_min) / 60.0;
        let burst = f64::from(self.burst);

        let mut map = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        if !map.contains_key(key) && map.len() >= self.max_ips {
            let stale_cutoff = Duration::from_secs(300);
            map.retain(|_, b| now.saturating_duration_since(b.last_seen) < stale_cutoff);
            if map.len() >= self.max_ips
                && let Some(oldest) = map
                    .iter()
                    .min_by_key(|(_, b)| b.last_seen)
                    .map(|(k, _)| k.clone())
            {
                debug!(ip = %oldest, "rate limiter evicting oldest bucket");
                map.remove(&oldest);
            }
        }

        let bucket = map.entry(key.to_string()).or_insert(TokenBucket {
            tokens: burst,
            last_refill: now,
            last_seen: now,
        });

        let elapsed = now.saturating_duration_since(bucket.last_refill).as_secs_f64();
        bucket.tokens = (bucket.tokens + elapsed * refill_per_sec).min(burst);
        bucket.last_refill = now;
        bucket.last_seen = now;

        if bucket.tokens >= 1.0 {
            bucket.tokens -= 1.0;
            RateDecision::Allowed
        } else {
            let missing = (1.0 - bucket.tokens).max(0.0);
            let wait_secs = (missing / refill_per_sec).ceil().max(1.0) as u64;
            RateDecision::Limited {
                retry_after_secs: wait_secs,
            }
        }
    }
}

/// Axum middleware enforcing per-IP HTTP rate limits on non-health routes.
pub async fn rate_limit_middleware(
    State(limiter): State<RateLimiter>,
    request: Request<Body>,
    next: Next,
) -> Response {
    if is_exempt_path(request.uri().path()) {
        return next.run(request).await;
    }

    let ip = extract_client_ip(request.headers()).unwrap_or_else(|| "unknown".to_string());
    match limiter.check(&ip) {
        RateDecision::Allowed => next.run(request).await,
        RateDecision::Limited { retry_after_secs } => {
            let mut resp = (
                StatusCode::TOO_MANY_REQUESTS,
                Json(json!({ "error": "rate limit exceeded" })),
            )
                .into_response();
            if let Ok(val) = HeaderValue::from_str(&retry_after_secs.to_string()) {
                resp.headers_mut().insert(header::RETRY_AFTER, val);
            }
            resp
        }
    }
}

/// Global and per-IP concurrent SSE stream limiter backed by RAII drop guards.
#[derive(Clone, Debug)]
pub struct SseLimiter {
    inner: Arc<SseLimiterInner>,
}

#[derive(Debug)]
struct SseLimiterInner {
    active_global: AtomicUsize,
    per_ip: Mutex<HashMap<String, usize>>,
    max_global: usize,
    max_per_ip: usize,
}

/// Releases an SSE connection slot automatically when the stream closes.
#[derive(Debug)]
pub struct SseGuard {
    inner: Arc<SseLimiterInner>,
    ip: String,
}

impl Drop for SseGuard {
    fn drop(&mut self) {
        let mut map = self.inner.per_ip.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(count) = map.get_mut(&self.ip) {
            if *count <= 1 {
                map.remove(&self.ip);
            } else {
                *count -= 1;
            }
        }
        self.inner.active_global.fetch_sub(1, Ordering::AcqRel);
    }
}

impl SseLimiter {
    #[must_use]
    pub fn new(max_global: usize, max_per_ip: usize) -> Self {
        Self {
            inner: Arc::new(SseLimiterInner {
                active_global: AtomicUsize::new(0),
                per_ip: Mutex::new(HashMap::new()),
                max_global: max_global.max(1),
                max_per_ip: max_per_ip.max(1),
            }),
        }
    }

    #[must_use]
    pub fn try_acquire(&self, ip: String) -> Option<SseGuard> {
        let mut map = self.inner.per_ip.lock().unwrap_or_else(|e| e.into_inner());
        let active_global = self.inner.active_global.load(Ordering::Acquire);
        if active_global >= self.inner.max_global {
            return None;
        }
        let ip_count = map.get(&ip).copied().unwrap_or(0);
        if ip_count >= self.inner.max_per_ip {
            return None;
        }
        map.insert(ip.clone(), ip_count + 1);
        self.inner.active_global.fetch_add(1, Ordering::AcqRel);
        Some(SseGuard {
            inner: Arc::clone(&self.inner),
            ip,
        })
    }

    #[must_use]
    pub fn active_connections(&self) -> usize {
        self.inner.active_global.load(Ordering::Acquire)
    }
}

/// Applies strict security response headers to an HTTP response header map.
pub fn apply_security_headers(headers: &mut HeaderMap) {
    headers.insert(
        header::X_CONTENT_TYPE_OPTIONS,
        HeaderValue::from_static(X_CONTENT_TYPE_OPTIONS),
    );
    headers.insert(
        header::X_FRAME_OPTIONS,
        HeaderValue::from_static(X_FRAME_OPTIONS),
    );
    headers.insert(
        header::REFERRER_POLICY,
        HeaderValue::from_static(REFERRER_POLICY),
    );
    headers.insert(
        HeaderName::from_static("permissions-policy"),
        HeaderValue::from_static(PERMISSIONS_POLICY),
    );
}

/// Axum middleware adding baseline security headers to all API responses.
pub async fn security_headers_middleware(request: Request<Body>, next: Next) -> Response {
    let mut response = next.run(request).await;
    apply_security_headers(response.headers_mut());
    response
}

#[cfg(test)]
mod tests {
    use std::str::FromStr;

    use super::*;

    fn headers_with(name: &str, value: &str) -> HeaderMap {
        let mut h = HeaderMap::new();
        h.insert(
            HeaderName::from_str(name).expect("valid header name"),
            HeaderValue::from_str(value).expect("valid header value"),
        );
        h
    }

    #[test]
    fn extracts_client_ip_with_proxy_precedence() {
        let mut h = headers_with("x-forwarded-for", "203.0.113.2, 70.41.3.18");
        assert_eq!(extract_client_ip(&h).as_deref(), Some("203.0.113.2"));

        h.insert(FLY_CLIENT_IP, HeaderValue::from_static("198.51.100.4"));
        assert_eq!(extract_client_ip(&h).as_deref(), Some("198.51.100.4"));

        h.insert(CF_CONNECTING_IP, HeaderValue::from_static("192.0.2.9"));
        assert_eq!(extract_client_ip(&h).as_deref(), Some("192.0.2.9"));
    }

    #[test]
    fn blank_or_missing_ip_headers_return_none() {
        assert_eq!(extract_client_ip(&HeaderMap::new()), None);
        let h = headers_with("x-forwarded-for", "   ");
        assert_eq!(extract_client_ip(&h), None);
    }

    #[test]
    fn token_bucket_enforces_burst_and_bounds_ips() {
        let limiter = RateLimiter::new(60, 2, 2);
        assert_eq!(limiter.check("a"), RateDecision::Allowed);
        assert_eq!(limiter.check("a"), RateDecision::Allowed);
        assert!(matches!(
            limiter.check("a"),
            RateDecision::Limited { retry_after_secs } if retry_after_secs >= 1
        ));

        assert_eq!(limiter.check("b"), RateDecision::Allowed);
        assert_eq!(limiter.check("c"), RateDecision::Allowed);
        let map = limiter.inner.lock().unwrap();
        assert!(map.len() <= 2);
    }

    #[test]
    fn sse_limiter_enforces_global_and_per_ip_caps_and_drops_cleanly() {
        let limiter = SseLimiter::new(2, 1);
        let g1 = limiter.try_acquire("1.1.1.1".into()).expect("first slot");
        assert_eq!(limiter.active_connections(), 1);
        assert!(limiter.try_acquire("1.1.1.1".into()).is_none());

        let g2 = limiter.try_acquire("2.2.2.2".into()).expect("second slot");
        assert_eq!(limiter.active_connections(), 2);
        assert!(limiter.try_acquire("3.3.3.3".into()).is_none());

        drop(g1);
        assert_eq!(limiter.active_connections(), 1);
        assert!(limiter.try_acquire("1.1.1.1".into()).is_some());
        drop(g2);
        assert_eq!(limiter.active_connections(), 0);
    }

    #[test]
    fn health_paths_exempt_and_security_headers_present() {
        assert!(is_exempt_path("/health"));
        assert!(is_exempt_path("/health/ready"));
        assert!(!is_exempt_path("/api/v1/launches"));

        let mut h = HeaderMap::new();
        apply_security_headers(&mut h);
        assert_eq!(
            h.get(header::X_CONTENT_TYPE_OPTIONS).unwrap(),
            X_CONTENT_TYPE_OPTIONS
        );
        assert_eq!(h.get(header::X_FRAME_OPTIONS).unwrap(), X_FRAME_OPTIONS);
        assert_eq!(h.get(header::REFERRER_POLICY).unwrap(), REFERRER_POLICY);
        assert_eq!(h.get("permissions-policy").unwrap(), PERMISSIONS_POLICY);
    }
}
