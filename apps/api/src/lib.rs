// apps/api/src/lib.rs
//! Library exports for the TheSafe.st v1 indexer and REST/SSE API.

pub mod abi;
pub mod config;
pub mod db;
pub mod indexer;
pub mod routes;
pub mod state;

#[cfg(test)]
mod tests {
    use std::collections::HashMap;
    use std::path::Path;

    use axum::body::Body;
    use axum::http::{Request, StatusCode};
    use http_body_util::BodyExt;
    use tower::ServiceExt;

    use crate::config::{AppConfig, ChainManifest};
    use crate::routes::build_router;
    use crate::state::{AppState, EventBus, StreamEvent};

    fn test_state() -> AppState {
        let manifest_path = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../packages/contracts/deployments/84532.json");
        let manifest = ChainManifest::load(&manifest_path).expect("load 84532 manifest");
        let mut manifests = HashMap::new();
        manifests.insert(manifest.chain_id, manifest);

        AppState {
            db: None,
            config: AppConfig {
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
            },
            manifests,
            events: EventBus::new(16, None),
        }
    }

    #[tokio::test]
    async fn health_endpoint_reports_loaded_chains() {
        let app = build_router(test_state());
        let resp = app
            .oneshot(Request::builder().uri("/health").body(Body::empty()).unwrap())
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::OK);
        let bytes = resp.into_body().collect().await.unwrap().to_bytes();
        let json: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
        assert_eq!(json["status"], "ok");
        assert_eq!(json["chainsLoaded"], 1);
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
            "0x3369A8109B6c3A660271176EE621f04634372564"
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
    async fn event_bus_fans_out_locally() {
        let bus = EventBus::new(8, None);
        let mut rx = bus.subscribe();
        let ev = StreamEvent {
            event_type: "trade".into(),
            chain_id: 84532,
            token: Some("0x0000000000000000000000000000000000000001".into()),
            tx_hash: None,
            block_number: 100,
            payload: serde_json::json!({ "side": "buy" }),
        };
        bus.publish(ev.clone()).await;
        let received = rx.recv().await.expect("received event");
        assert_eq!(received, ev);
    }
}
