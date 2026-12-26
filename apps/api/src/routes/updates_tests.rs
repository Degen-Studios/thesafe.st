// apps/api/src/routes/updates_tests.rs
use std::collections::HashMap;
use std::str::FromStr;

use alloy::primitives::Address;
use axum::body::Body;
use axum::http::{Method, Request, StatusCode, header};
use tower::ServiceExt;

use crate::config::AppConfig;
use crate::routes::build_router;
use crate::routes::updates::{
    CanonicalCreatorUpdateV1, canonical_creator_update_json, compute_creator_update_hash,
    creator_update_signing_message, verify_creator_signature,
};
use crate::state::AppState;

#[test]
fn canonical_creator_update_hash_is_deterministic_and_matches_spec_vector() {
    let token = Address::from_str("0xAb2b04B4528b6A32035ed6fa2e4b59929436ddbE").unwrap();
    let payload = CanonicalCreatorUpdateV1 {
        version: "1".into(),
        chain_id: 84532,
        token: "0xab2b04b4528b6a32035ed6fa2e4b59929436ddbe".into(),
        quarter_index: 0,
        published_at_unix: 1_798_236_000,
        title: "Q1 Liquidity & Verifier Milestone".into(),
        body: "Published standalone /verify portal and Base Sepolia safety proofs.".into(),
        channel_platform: "x".into(),
        channel_url: "https://x.com/thesafest/status/1234567890".into(),
        handle_commitment: String::new(),
        privacy_mode: false,
    };

    let json = canonical_creator_update_json(&payload).unwrap();
    assert_eq!(
        json,
        r#"{"version":"1","chainId":84532,"token":"0xab2b04b4528b6a32035ed6fa2e4b59929436ddbe","quarterIndex":0,"publishedAtUnix":1798236000,"title":"Q1 Liquidity & Verifier Milestone","body":"Published standalone /verify portal and Base Sepolia safety proofs.","channelPlatform":"x","channelUrl":"https://x.com/thesafest/status/1234567890","handleCommitment":"","privacyMode":false}"#
    );

    let hash_a = compute_creator_update_hash(84532, token, 0, &json);
    let hash_b = compute_creator_update_hash(84532, token, 0, &json);
    assert_eq!(hash_a, hash_b);
    // Exact byte-for-byte parity vector locked with apps/web/tests/unit/protocol.test.ts (viem).
    assert_eq!(
        format!("{hash_a:#x}"),
        "0xfc4d306352e9c19ec0f7dd80094b97435c414b34c3abfe8791c99074c489004d"
    );

    // Changing quarterIndex or chainId must change commitment hash (domain separation).
    let hash_other_qtr = compute_creator_update_hash(84532, token, 1, &json);
    let hash_other_chain = compute_creator_update_hash(8453, token, 0, &json);
    assert_ne!(hash_a, hash_other_qtr);
    assert_ne!(hash_a, hash_other_chain);

    // Verify signing message format starts with human-readable domain prefix.
    let msg = creator_update_signing_message(hash_a);
    assert_eq!(
        msg,
        format!("TheSafe.st CreatorUpdateV1\nupdateHash: {hash_a:#x}")
    );
}

#[test]
fn verify_creator_signature_rejects_invalid_and_mismatched_signatures() {
    let token = Address::from_str("0xAb2b04B4528b6A32035ed6fa2e4b59929436ddbE").unwrap();
    let hash = compute_creator_update_hash(84532, token, 0, "{}");
    let expected = Address::from_str("0x1111111111111111111111111111111111111111").unwrap();

    // Malformed signature rejected.
    assert!(verify_creator_signature(hash, "0xdeadbeef", expected).is_err());

    // Syntactically valid 65-byte signature that does not recover expected address is rejected.
    let bogus_sig = format!("0x{}{}{}", "11".repeat(32), "22".repeat(32), "1b");
    assert!(verify_creator_signature(hash, &bogus_sig, expected).is_err());
}

#[tokio::test]
async fn publish_update_rejects_unsafe_url_and_bad_signature_before_db() {
    let mut cfg = AppConfig::from_env();
    cfg.cors_origin = "https://thesafe.st".into();
    let state = AppState::from_config(None, cfg, HashMap::new(), None);
    let app = build_router(state);

    let body = serde_json::json!({
        "quarterIndex": 0,
        "publishedAtUnix": 1_798_236_000,
        "title": "Test Update",
        "body": "Body text",
        "channelPlatform": "x",
        "channelUrl": "javascript:alert(1)",
        "privacyMode": false,
        "author": "0x1111111111111111111111111111111111111111",
        "signature": "0x1234"
    });

    let resp = app
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/api/v1/launches/84532/0xAb2b04B4528b6A32035ed6fa2e4b59929436ddbE/updates")
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(body.to_string()))
                .unwrap(),
        )
        .await
        .unwrap();

    assert_eq!(resp.status(), StatusCode::BAD_REQUEST);
}
