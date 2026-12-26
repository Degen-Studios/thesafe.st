// apps/api/src/routes/verify_tests.rs
use std::collections::HashMap;

use axum::body::Body;
use axum::http::{Request, StatusCode, header};
use http_body_util::BodyExt;
use tower::ServiceExt;

use crate::config::AppConfig;
use crate::routes::build_router;
use crate::state::AppState;

fn test_state_with_strict_cors() -> AppState {
    let mut cfg = AppConfig::from_env();
    cfg.cors_origin = "https://thesafe.st".to_string();
    AppState::from_config(None, cfg, HashMap::new(), None)
}

#[tokio::test]
async fn verify_rejects_invalid_evm_address() {
    let app = build_router(test_state_with_strict_cors());

    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .uri("/api/v1/verify/84532/not-an-address")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::BAD_REQUEST);

    let resp2 = app
        .oneshot(
            Request::builder()
                .uri("/api/v1/verify/0x1234")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp2.status(), StatusCode::BAD_REQUEST);
}

#[tokio::test]
async fn verify_works_without_database_and_sets_open_cors_and_cache_headers() {
    let app = build_router(test_state_with_strict_cors());

    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .uri("/api/v1/verify/8453/0xAb2b04B4528b6A32035ed6fa2e4b59929436ddbE")
                .header(header::ORIGIN, "https://dexscreener.com")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();

    assert_eq!(resp.status(), StatusCode::OK);
    assert_eq!(
        resp.headers()
            .get(header::ACCESS_CONTROL_ALLOW_ORIGIN)
            .and_then(|v| v.to_str().ok()),
        Some("*")
    );
    assert_eq!(
        resp.headers()
            .get(header::CACHE_CONTROL)
            .and_then(|v| v.to_str().ok()),
        Some("public, max-age=15")
    );

    let bytes = resp.into_body().collect().await.unwrap().to_bytes();
    let json: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
    assert_eq!(json["verified"], false);
    assert_eq!(json["classification"], "chain_not_deployed");
    assert_eq!(json["source"], "on_chain_rpc_only");
    assert_eq!(json["chainId"], 8453);

    // Confirm cross-chain endpoint also works with zero DB and lists configured networks.
    let multi = app
        .oneshot(
            Request::builder()
                .uri("/api/v1/verify/0xAb2b04B4528b6A32035ed6fa2e4b59929436ddbE")
                .header(header::ORIGIN, "https://gopluslabs.io")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(multi.status(), StatusCode::OK);
    assert_eq!(
        multi
            .headers()
            .get(header::ACCESS_CONTROL_ALLOW_ORIGIN)
            .and_then(|v| v.to_str().ok()),
        Some("*")
    );
    let multi_bytes = multi.into_body().collect().await.unwrap().to_bytes();
    let multi_json: serde_json::Value = serde_json::from_slice(&multi_bytes).unwrap();
    assert_eq!(multi_json["verifiedOnAnyChain"], false);
    assert_eq!(multi_json["source"], "on_chain_rpc_only");
    assert!(multi_json["results"].as_array().is_some_and(|a| a.len() >= 3));
}

#[tokio::test]
async fn verify_openapi_spec_serves_open_cors_schema() {
    let app = build_router(test_state_with_strict_cors());

    let resp = app
        .oneshot(
            Request::builder()
                .uri("/api/v1/verify/openapi.json")
                .header(header::ORIGIN, "https://tokensniffer.com")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();

    assert_eq!(resp.status(), StatusCode::OK);
    assert_eq!(
        resp.headers()
            .get(header::ACCESS_CONTROL_ALLOW_ORIGIN)
            .and_then(|v| v.to_str().ok()),
        Some("*")
    );
    let bytes = resp.into_body().collect().await.unwrap().to_bytes();
    let spec: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
    assert_eq!(spec["openapi"], "3.1.0");
    assert!(spec["paths"]["/api/v1/verify/{chain_id}/{address}"].is_object());
    assert!(spec["paths"]["/api/v1/verify/{address}"].is_object());
}
