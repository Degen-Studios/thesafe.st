// apps/api/src/routes/alerts_tests.rs
//! Unit and HTTP tests for EIP-191 signed unlock alert opt-in and opt-out endpoints.

use std::collections::HashMap;
use std::path::Path;
use std::str::FromStr;

use alloy::primitives::Address;
use axum::body::Body;
use axum::http::{Method, Request, StatusCode, header};
use http_body_util::BodyExt;
use tower::ServiceExt;

use crate::config::{AppConfig, ChainManifest};
use crate::routes::alerts::{
    SIGNATURE_FRESHNESS_SECONDS, unlock_alert_signing_message, validate_unlock_alert_request_at,
};
use crate::routes::build_router;
use crate::state::AppState;

// Deterministic Anvil test vectors signed via `cast wallet sign` (never real keys).
const TEST_WALLET: &str = "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266";
const TEST_TOKEN: &str = "0xa31080524c3e4ac4b8b063cdb7fe2ace60efad4d";
const TEST_TS: i64 = 1_798_333_816;
const SIG_OPT_IN: &str = "0x73ca2e454f10bd1821ea5e8f5ed374383847448098c25111f36b1c537d8696505f7b734597e65171c5ea1298383b52f59004bc3da79382de3d6579b0afd2acec1b";
const SIG_OPT_OUT: &str = "0x57586058b28a6b59490c6044b2b11c7dc16ae6cc407af2731ecb1811014fe4023aa5d5f132f5e48d851dae0b61433eb8be0a84c5bc31883e3f320dc6d0c171921b";
const SIG_WRONG_SIGNER: &str = "0x77e67c9af20636c7d63fa7a14f3c2445e1ddd532ef2924fb39c63ddb537d2d0d7d67bf25dacea4d52f206c3897f4dd2b09ade1ed8e66074fe70bc8ca820aaca61b";

fn test_state() -> AppState {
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
        rate_limit_burst: 30,
        sse_max_connections: 16,
        sse_max_per_ip: 8,
        indexer_stale_seconds: 120,
        public_api_base_url: "https://api.thesafe.st".into(),
        unlock_alerts_enabled: true,
        unlock_alert_poll_seconds: 60,
        xmtp_sender_address: Some("0x0000000000000000000000000000000000005afe".into()),
        xmtp_bridge_url: None,
        xmtp_bridge_secret: None,
        xmtp_cli_bin: None,
    };

    AppState::from_config(None, config, manifests, None)
}

#[test]
fn signing_message_format_is_deterministic() {
    let msg = unlock_alert_signing_message("opt_in", 8453, TEST_TOKEN, TEST_WALLET, TEST_TS);
    assert_eq!(
        msg,
        format!(
            "TheSafe.st UnlockAlertsV1\naction: opt_in\nchainId: 8453\ntoken: {TEST_TOKEN}\nwallet: {TEST_WALLET}\ntimestamp: {TEST_TS}"
        )
    );
}

#[test]
fn eip191_opt_in_and_opt_out_verify_and_reject_tampering() {
    let wallet = Address::from_str(TEST_WALLET).unwrap();

    // Valid opt_in and opt_out within freshness window pass.
    validate_unlock_alert_request_at("opt_in", 8453, TEST_TOKEN, wallet, TEST_TS, SIG_OPT_IN, TEST_TS + 30)
        .expect("valid opt_in signature");
    validate_unlock_alert_request_at("opt_out", 8453, TEST_TOKEN, wallet, TEST_TS, SIG_OPT_OUT, TEST_TS + 30)
        .expect("valid opt_out signature");

    // Replaying opt_in signature for opt_out fails signer recovery check.
    assert!(
        validate_unlock_alert_request_at("opt_out", 8453, TEST_TOKEN, wallet, TEST_TS, SIG_OPT_IN, TEST_TS)
            .is_err()
    );

    // Wrong signer is rejected.
    assert!(
        validate_unlock_alert_request_at(
            "opt_in",
            8453,
            TEST_TOKEN,
            wallet,
            TEST_TS,
            SIG_WRONG_SIGNER,
            TEST_TS
        )
        .is_err()
    );

    // Stale timestamp beyond 10 minutes is rejected.
    assert!(
        validate_unlock_alert_request_at(
            "opt_in",
            8453,
            TEST_TOKEN,
            wallet,
            TEST_TS,
            SIG_OPT_IN,
            TEST_TS + SIGNATURE_FRESHNESS_SECONDS + 1
        )
        .is_err()
    );

    // Unknown action is rejected.
    assert!(
        validate_unlock_alert_request_at("pause", 8453, TEST_TOKEN, wallet, TEST_TS, SIG_OPT_IN, TEST_TS)
            .is_err()
    );
}

#[tokio::test]
async fn get_alert_status_returns_opted_out_default_and_sender_metadata() {
    let app = build_router(test_state());
    let uri = format!("/api/v1/launches/8453/{TEST_TOKEN}/alerts/{TEST_WALLET}");
    let resp = app
        .oneshot(Request::builder().uri(uri).body(Body::empty()).unwrap())
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    let bytes = resp.into_body().collect().await.unwrap().to_bytes();
    let json: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
    assert_eq!(json["optedIn"], false);
    assert_eq!(json["xmtpConfigured"], false);
    assert_eq!(
        json["xmtpSenderAddress"],
        "0x0000000000000000000000000000000000005afe"
    );
    assert_eq!(json["lastNotifiedWei"], "0");
}

#[tokio::test]
async fn post_alert_preference_rejects_bad_signature_before_db() {
    let app = build_router(test_state());
    let uri = format!("/api/v1/launches/8453/{TEST_TOKEN}/alerts/{TEST_WALLET}");
    let now = chrono::Utc::now().timestamp();
    let payload = serde_json::json!({
        "action": "opt_in",
        "timestamp": now,
        "signature": "0xdeadbeef",
    });
    let resp = app
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri(uri)
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(payload.to_string()))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::BAD_REQUEST);
}
