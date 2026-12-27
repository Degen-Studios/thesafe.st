// apps/api/src/lib.rs
//! Library exports for the TheSafe.st v1 indexer and REST/SSE API.

pub mod abi;
pub mod alerts_worker;
pub mod cache;
pub mod config;
pub mod db;
pub mod indexer;
pub mod logos;
pub mod middleware;
pub mod routes;
pub mod state;

#[cfg(test)]
mod tests {
    use std::collections::HashMap;
    use std::path::Path;

    use axum::body::Body;
    use axum::http::{Request, StatusCode, header};
    use http_body_util::BodyExt;
    use tower::ServiceExt;

    use crate::config::{AppConfig, ChainManifest};
    use crate::middleware::{
        PERMISSIONS_POLICY, REFERRER_POLICY, X_CONTENT_TYPE_OPTIONS, X_FRAME_OPTIONS,
    };
    use crate::routes::build_router;
    use crate::state::{AppState, EventBus, StreamEvent};

    fn test_state_with_limits(burst: u32, sse_per_ip: usize) -> AppState {
        let manifest_path = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../packages/contracts/deployments/84532.json");
        let manifest = ChainManifest::load(&manifest_path).expect("load 84532 manifest");
        let mut manifests = HashMap::new();
        manifests.insert(manifest.chain_id, manifest);

        let config = AppConfig {
            database_url: String::new(),
            valkey_url: String::new(),
            host: "127.0.0.1".into(),
            port: 8080,
            poll_interval_ms: 4000,
            log_chunk_size: 2000,
            finality_confirmations: 2,
            cors_origin: "*".into(),
            indexer_enabled: false,
            deployments_dir: Path::new("../../packages/contracts/deployments").to_path_buf(),
            rpc_cache_ttl_ms: 5000,
            rate_limit_per_min: 120,
            rate_limit_burst: burst,
            sse_max_connections: 16,
            sse_max_per_ip: sse_per_ip,
            indexer_stale_seconds: 120,
            public_api_base_url: "https://api.thesafe.st".into(),
            unlock_alerts_enabled: false,
            unlock_alert_poll_seconds: 60,
            xmtp_sender_address: None,
            xmtp_bridge_url: None,
            xmtp_bridge_secret: None,
            xmtp_cli_bin: None,
        };

        AppState::from_config(None, config, manifests, None)
    }

    fn test_state() -> AppState {
        test_state_with_limits(30, 8)
    }

    #[tokio::test]
    async fn health_endpoint_reports_loaded_chains_and_security_headers() {
        let app = build_router(test_state());
        let resp = app
            .oneshot(Request::builder().uri("/health").body(Body::empty()).unwrap())
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::OK);
        assert_eq!(
            resp.headers().get(header::X_CONTENT_TYPE_OPTIONS).unwrap(),
            X_CONTENT_TYPE_OPTIONS
        );
        assert_eq!(
            resp.headers().get(header::X_FRAME_OPTIONS).unwrap(),
            X_FRAME_OPTIONS
        );
        assert_eq!(
            resp.headers().get(header::REFERRER_POLICY).unwrap(),
            REFERRER_POLICY
        );
        assert_eq!(
            resp.headers().get("permissions-policy").unwrap(),
            PERMISSIONS_POLICY
        );

        let bytes = resp.into_body().collect().await.unwrap().to_bytes();
        let json: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
        assert_eq!(json["status"], "degraded");
        assert_eq!(json["database"], "offline");
        assert_eq!(json["chainsLoaded"], 1);
        assert_eq!(json["cacheEntries"], 0);
        assert_eq!(json["sseConnections"], 0);
        assert_eq!(json["indexerHealth"].as_array().unwrap().len(), 1);
    }

    #[tokio::test]
    async fn health_ready_returns_503_when_db_offline() {
        let app = build_router(test_state());
        let resp = app
            .oneshot(
                Request::builder()
                    .uri("/health/ready")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::SERVICE_UNAVAILABLE);
    }

    #[tokio::test]
    async fn chains_endpoint_exposes_base_sepolia_manifest() {
        let app = build_router(test_state());
        let resp = app
            .oneshot(
                Request::builder()
                    .uri("/api/v1/chains")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::OK);
        let bytes = resp.into_body().collect().await.unwrap().to_bytes();
        let json: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
        let chains = json["chains"].as_array().expect("chains array");
        let sepolia = chains
            .iter()
            .find(|c| c["chainId"] == 84532)
            .expect("Base Sepolia present");
        assert_eq!(sepolia["deployed"], true);
        assert_eq!(sepolia["v4Enabled"], true);
        assert_eq!(sepolia["v2Enabled"], false);
        assert_eq!(
            sepolia["tokenFactory"],
            "0x5a01D9602F6387f870D19af430e1CB9faA013048"
        );
    }

    #[tokio::test]
    async fn launches_returns_503_when_db_offline() {
        let app = build_router(test_state());
        let resp = app
            .oneshot(
                Request::builder()
                    .uri("/api/v1/launches")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::SERVICE_UNAVAILABLE);
    }

    #[tokio::test]
    async fn rate_limiter_throttles_burst_but_exempts_health() {
        let state = test_state_with_limits(2, 8);
        let app = build_router(state);

        for expected in [StatusCode::OK, StatusCode::OK, StatusCode::TOO_MANY_REQUESTS] {
            let resp = app
                .clone()
                .oneshot(
                    Request::builder()
                        .uri("/api/v1/chains")
                        .header("cf-connecting-ip", "203.0.113.42")
                        .body(Body::empty())
                        .unwrap(),
                )
                .await
                .unwrap();
            assert_eq!(resp.status(), expected);
            if expected == StatusCode::TOO_MANY_REQUESTS {
                assert!(resp.headers().contains_key(header::RETRY_AFTER));
                assert_eq!(
                    resp.headers().get(header::X_CONTENT_TYPE_OPTIONS).unwrap(),
                    X_CONTENT_TYPE_OPTIONS
                );
            }
        }

        // Health probes stay exempt for the same IP even while rate-limited.
        let health_resp = app
            .oneshot(
                Request::builder()
                    .uri("/health")
                    .header("cf-connecting-ip", "203.0.113.42")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(health_resp.status(), StatusCode::OK);
    }

    #[tokio::test]
    async fn sse_limiter_caps_per_ip_and_releases_on_drop() {
        let state = test_state_with_limits(30, 1);
        let app = build_router(state.clone());

        let first = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri("/api/v1/events/stream")
                    .header("fly-client-ip", "198.51.100.7")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(first.status(), StatusCode::OK);
        assert_eq!(state.sse_limiter.active_connections(), 1);

        let second = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri("/api/v1/events/stream")
                    .header("fly-client-ip", "198.51.100.7")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(second.status(), StatusCode::TOO_MANY_REQUESTS);

        drop(first);
        assert_eq!(state.sse_limiter.active_connections(), 0);
    }

    #[tokio::test]
    async fn event_bus_fans_out_locally_and_invalidates_rpc_cache() {
        let state = test_state();
        let token = "0x0000000000000000000000000000000000000001";
        state
            .rpc_cache
            .launch_telemetry
            .insert((84532, token.to_string()), serde_json::json!({"cached": true}));
        assert_eq!(state.rpc_cache.total_entries(), 1);

        let mut rx = state.events.subscribe();
        let ev = StreamEvent {
            event_type: "trade".into(),
            chain_id: 84532,
            token: Some(token.into()),
            tx_hash: None,
            block_number: 100,
            payload: serde_json::json!({ "side": "buy" }),
        };
        state.events.publish(ev.clone()).await;
        let received = rx.recv().await.expect("received event");
        assert_eq!(received, ev);
        assert_eq!(state.rpc_cache.total_entries(), 0);

        let bare_bus = EventBus::new(4, None);
        assert_eq!(bare_bus.subscriber_count(), 0);
    }
}
