// apps/api/src/alerts_worker_tests.rs
//! Unit tests for the XMTP unlock alert worker: strict opt-in enforcement,
//! link-free anti-phishing validation, and deduplicated watermark progression.

use std::future::Future;
use std::pin::Pin;
use std::sync::Mutex;

use alloy::primitives::U256;
use anyhow::Result;

use crate::alerts_worker::{
    AlertDispatchOutcome, UnlockAlertCandidate, XmtpSender, assert_no_links,
    evaluate_and_dispatch_alerts, format_token_human, format_unlock_message,
    sanitize_symbol_no_links,
};

struct RecordingSender {
    sent: Mutex<Vec<(String, String)>>,
}

impl RecordingSender {
    fn new() -> Self {
        Self {
            sent: Mutex::new(Vec::new()),
        }
    }

    fn messages(&self) -> Vec<(String, String)> {
        self.sent.lock().unwrap().clone()
    }
}

impl XmtpSender for RecordingSender {
    fn send_dm(
        &self,
        wallet: &str,
        message: &str,
    ) -> Pin<Box<dyn Future<Output = Result<()>> + Send + '_>> {
        self.sent
            .lock()
            .unwrap()
            .push((wallet.to_string(), message.to_string()));
        Box::pin(async { Ok(()) })
    }
}

fn tokens(whole: u64) -> U256 {
    U256::from(whole) * U256::from(1_000_000_000_000_000_000u128)
}

#[test]
fn formats_human_amounts_and_exact_unlock_copy() {
    assert_eq!(format_token_human(tokens(1500)), "1,500");
    assert_eq!(
        format_token_human(tokens(1250) + U256::from(500_000_000_000_000_000u128)),
        "1,250.5"
    );
    assert_eq!(format_token_human(U256::from(1u64)), "<0.01");

    let msg = format_unlock_message(tokens(1500), "SAFEST").unwrap();
    assert_eq!(msg, "Your 1,500 $SAFEST are now unlocked.");
}

#[test]
fn anti_phishing_guard_blocks_all_links_and_sanitizes_malicious_symbols() {
    assert!(assert_no_links("Your 1,250.5 $SAFEST are now unlocked.").is_ok());
    assert!(assert_no_links("Visit https://thesafe.st now").is_err());
    assert!(assert_no_links("Visit HTTP://evil.org").is_err());
    assert!(assert_no_links("Open www.example.com").is_err());
    assert!(assert_no_links("Check thesafe.st right now").is_err());
    assert!(assert_no_links("Claim at evil.io").is_err());

    assert_eq!(sanitize_symbol_no_links("phish.com"), "phishcom");
    assert_eq!(sanitize_symbol_no_links("https://scam.io"), "httpsscamio");
    assert_eq!(sanitize_symbol_no_links("...///"), "TOKEN");

    let scrubbed = format_unlock_message(tokens(500), "evil.com/claim").unwrap();
    assert_eq!(scrubbed, "Your 500 $evilcomclaim are now unlocked.");
    assert!(assert_no_links(&scrubbed).is_ok());
}

#[tokio::test]
async fn worker_only_messages_opted_in_wallets_with_newly_unlocked_tokens() {
    let sender = RecordingSender::new();
    let candidates = vec![
        // Opted-in wallet with 1,500 newly unlocked tokens -> MUST receive message.
        UnlockAlertCandidate {
            chain_id: 8453,
            token: "0xa31080524c3e4ac4b8b063cdb7fe2ace60efad4d".into(),
            symbol: "SAFEST".into(),
            wallet: "0x1111111111111111111111111111111111111111".into(),
            opted_in: true,
            last_notified_wei: tokens(500),
            current_sellable_wei: tokens(2000),
        },
        // Non-opted-in wallet with unlocked tokens -> MUST NEVER receive message.
        UnlockAlertCandidate {
            chain_id: 8453,
            token: "0xa31080524c3e4ac4b8b063cdb7fe2ace60efad4d".into(),
            symbol: "SAFEST".into(),
            wallet: "0x2222222222222222222222222222222222222222".into(),
            opted_in: false,
            last_notified_wei: U256::ZERO,
            current_sellable_wei: tokens(5000),
        },
        // Opted-in wallet with no new unlocked tokens -> MUST NOT be re-messaged.
        UnlockAlertCandidate {
            chain_id: 8453,
            token: "0xa31080524c3e4ac4b8b063cdb7fe2ace60efad4d".into(),
            symbol: "SAFEST".into(),
            wallet: "0x3333333333333333333333333333333333333333".into(),
            opted_in: true,
            last_notified_wei: tokens(1000),
            current_sellable_wei: tokens(1000),
        },
    ];

    let outcomes = evaluate_and_dispatch_alerts(&candidates, &sender).await;
    assert_eq!(outcomes.len(), 3);
    assert_eq!(
        outcomes[0],
        AlertDispatchOutcome::Sent {
            chain_id: 8453,
            token: "0xa31080524c3e4ac4b8b063cdb7fe2ace60efad4d".into(),
            wallet: "0x1111111111111111111111111111111111111111".into(),
            message: "Your 1,500 $SAFEST are now unlocked.".into(),
            new_notified_wei: tokens(2000),
        }
    );
    assert_eq!(outcomes[1], AlertDispatchOutcome::SkippedNotOptedIn);
    assert_eq!(outcomes[2], AlertDispatchOutcome::SkippedNoNewUnlock);

    let sent = sender.messages();
    assert_eq!(sent.len(), 1);
    assert_eq!(sent[0].0, "0x1111111111111111111111111111111111111111");
    assert_eq!(sent[0].1, "Your 1,500 $SAFEST are now unlocked.");
}
