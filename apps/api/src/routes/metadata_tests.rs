// apps/api/src/routes/metadata_tests.rs
//! Tests for token metadata routes: EIP-191 signing roundtrip, URL validation,
//! TokenLaunched event decoding, and public tokenlist/logo endpoint behavior.

use std::collections::HashMap;
use std::str::FromStr;

use alloy::primitives::{Address, B256, LogData};
use alloy::rpc::types::Log;
use alloy::sol_types::SolEvent;
use alloy::sol_types::SolValue;
use axum::body::Body;
use axum::http::{Request, StatusCode, header};
use http_body_util::BodyExt;
use tower::ServiceExt;

use crate::abi::TokenFactory;
use crate::config::AppConfig;
use crate::routes::build_router;
use crate::routes::metadata::{
    token_metadata_signing_message, validate_optional_https_url, verify_metadata_signature,
};
use crate::state::AppState;

// Deterministic EIP-191 vector signed with secp256k1 key 0x4c0883...2318
// (well-known dev key), message fields exactly as built below.
const SIG_HEX: &str = "0x83c9ad8bcf8e30d53f76195d1ae574178b2b73748c2ceef99996d14ed421d06a2d69daf3e6f5cab4def1a699455f9ce825fdf8fac68c498a20c4fc5085b3df5f1b";
const OWNER: &str = "0x2c7536e3605d9c16a7a3d7b1898e529396a65c23";
const TOKEN_LOWER: &str = "0x1111111111111111111111111111111111111111";

fn test_state() -> AppState {
    let mut cfg = AppConfig::from_env();
    cfg.database_url = "postgres://127.0.0.1:1/deadbeef".into();
    cfg.public_api_base_url = "https://api.test".into();
    AppState::from_config(None, cfg, HashMap::new(), None)
}

fn signed_message(website: &str) -> String {
    token_metadata_signing_message(
        8453,
        TOKEN_LOWER,
        "",
        website,
        "https://x.com/thesafest",
        "",
        "",
        "",
        "https://github.com/thesafest",
        "The safest token on Base.",
    )
}

#[test]
fn token_launched_event_decodes_launch_id_deployer_and_token() {
    let launch_id = B256::from([7u8; 32]);
    let deployer = Address::with_last_byte(0xaa);
    let token = Address::with_last_byte(0xbb);

    let mut topics = vec![TokenFactory::TokenLaunched::SIGNATURE_HASH];
    // bytes32 indexed launchId stays as-is; address indexed deployer is left-padded.
    topics.push(launch_id);
    let mut deployer_topic = [0u8; 32];
    deployer_topic[12..].copy_from_slice(deployer.as_slice());
    topics.push(B256::from(deployer_topic));

    let log = Log {
        inner: alloy::primitives::Log {
            address: Address::with_last_byte(0xcc),
            data: LogData::new_unchecked(topics, token.abi_encode().into()),
        },
        block_number: Some(42),
        ..Default::default()
    };

    assert_eq!(
        *log.topic0().expect("topic0 present"),
        TokenFactory::TokenLaunched::SIGNATURE_HASH
    );
    let decoded = log
        .log_decode::<TokenFactory::TokenLaunched>()
        .expect("TokenLaunched decodes");
    assert_eq!(decoded.inner.launchId, launch_id);
    assert_eq!(decoded.inner.deployer, deployer);
    assert_eq!(decoded.inner.token, token);
}

#[test]
fn metadata_signature_roundtrip_accepts_owner_and_rejects_tampered_fields() {
    let owner = Address::from_str(OWNER).unwrap();
    let message = signed_message("https://example.com");

    // Exact signed message recovers the owner address.
    verify_metadata_signature(&message, SIG_HEX, owner).unwrap();

    // Tampering with any signed field breaks recovery.
    let tampered = signed_message("https://evil.example.com");
    assert!(verify_metadata_signature(&tampered, SIG_HEX, owner).is_err());

    // Malformed signatures are rejected cleanly.
    assert!(verify_metadata_signature(&message, "0xdeadbeef", owner).is_err());
    let bogus = format!("0x{}{}{}", "11".repeat(32), "22".repeat(32), "1b");
    assert!(verify_metadata_signature(&message, &bogus, owner).is_err());
}

#[test]
fn url_validation_accepts_https_and_rejects_http_javascript_or_whitespace() {
    assert_eq!(validate_optional_https_url("website", "").unwrap(), "");
    assert_eq!(
        validate_optional_https_url("website", "  https://a.com  ").unwrap(),
        "https://a.com"
    );
    let long_ok = format!("https://a.com/{}", "x".repeat(490));
    assert!(validate_optional_https_url("website", &long_ok).is_ok());

    assert!(validate_optional_https_url("website", "http://a.com").is_err());
    assert!(validate_optional_https_url("website", "javascript:alert(1)").is_err());
    assert!(validate_optional_https_url("website", "https://a.com/x y").is_err());
    assert!(validate_optional_https_url("website", "https://a.com/\tx").is_err());
    let too_long = format!("https://a.com/{}", "x".repeat(600));
    assert!(validate_optional_https_url("website", &too_long).is_err());
}

#[tokio::test]
async fn tokenlist_endpoint_returns_uniswap_schema_cache_headers_cors_and_304() {
    let app = build_router(test_state());

    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .uri("/api/v1/tokenlist.json")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    assert_eq!(
        resp.headers()[header::CONTENT_TYPE],
        "application/json; charset=utf-8"
    );
    assert_eq!(
        resp.headers()[header::CACHE_CONTROL],
        "public, max-age=60, stale-while-revalidate=300"
    );
    assert_eq!(resp.headers()["access-control-allow-origin"], "*");
    let etag = resp
        .headers()
        .get(header::ETAG)
        .expect("etag header")
        .to_str()
        .unwrap()
        .to_string();
    assert!(etag.starts_with('"') && etag.ends_with('"') && etag.len() > 2);

    let body: serde_json::Value =
        serde_json::from_slice(resp.into_body().collect().await.unwrap().to_bytes().as_ref())
            .unwrap();
    assert!(body["name"].is_string());
    assert!(body["timestamp"].is_string());
    assert!(body["version"]["major"].is_number());
    assert!(body["version"]["minor"].is_number());
    assert!(body["version"]["patch"].is_number());
    assert!(body["logoURI"].is_string());
    assert!(body["tokens"].is_array());

    // Conditional request with the same ETag gets a 304.
    let resp304 = app
        .clone()
        .oneshot(
            Request::builder()
                .uri("/api/v1/tokenlist.json")
                .header(header::IF_NONE_MATCH, &etag)
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp304.status(), StatusCode::NOT_MODIFIED);
    assert_eq!(resp304.headers()[header::ETAG], etag);
    assert_eq!(
        resp304.headers()[header::CACHE_CONTROL],
        "public, max-age=60, stale-while-revalidate=300"
    );

    // Bare alias route also serves the list.
    let alias = app
        .oneshot(
            Request::builder()
                .uri("/tokenlist.json")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(alias.status(), StatusCode::OK);
}

#[tokio::test]
async fn logo_endpoint_rejects_non_png_suffix_and_returns_503_or_404_cleanly() {
    let app = build_router(test_state());

    let bad_suffix = app
        .clone()
        .oneshot(
            Request::builder()
                .uri("/api/v1/logos/8453/not-a-png")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(bad_suffix.status(), StatusCode::BAD_REQUEST);

    // DB offline: clean 503 rather than a panic or HTML error page.
    let offline = app
        .oneshot(
            Request::builder()
                .uri("/api/v1/logos/8453/0x0000000000000000000000000000000000000001.png")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(offline.status(), StatusCode::SERVICE_UNAVAILABLE);
}

#[tokio::test]
async fn metadata_get_endpoint_returns_clean_default_when_no_metadata_exists() {
    let app = build_router(test_state());

    let resp = app
        .oneshot(
            Request::builder()
                .uri("/api/v1/launches/8453/0x1111111111111111111111111111111111111111/metadata")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);

    let body: serde_json::Value =
        serde_json::from_slice(resp.into_body().collect().await.unwrap().to_bytes().as_ref())
            .unwrap();
    assert_eq!(body["chainId"], 8453);
    assert_eq!(
        body["token"],
        "0x1111111111111111111111111111111111111111"
    );
    assert_eq!(body["hasLogo"], false);
    assert!(body["logoUrl"].is_null());
    assert!(body["logoSha256"].is_null());
    assert_eq!(body["published"], false);
    assert!(body["updatedAt"].is_null());
}