// apps/api/src/alerts_worker.rs
//! Periodic unlock alert worker: detects newly unlocked sellable balances and
//! dispatches anti-phishing XMTP direct messages through a pluggable sender.

use std::collections::HashMap;
use std::future::Future;
use std::pin::Pin;
use std::str::FromStr;
use std::time::Duration;

use alloy::primitives::{Address, U256};
use alloy::providers::ProviderBuilder;
use anyhow::{Result, anyhow};
use tracing::{debug, info, warn};

use crate::abi::{MULTICALL3_ADDRESS, Multicall3, SafeSuperToken, mc_call, mc_decode};
use crate::config::{AppConfig, chain_meta};
use crate::db::entities::unlock_alert_subscriptions;
use crate::db::repo::{self, u256_to_bigdecimal};
use crate::db::repo_alerts;
use crate::state::AppState;

/// 10^18: the decimal scale of SafeSuperToken wei amounts.
fn token_scale() -> U256 {
    U256::from(1_000_000_000_000_000_000u128)
}

/// Formats an 18-decimal token wei amount cleanly: comma-separated integer
/// part and up to 2 decimal places with trailing zeros trimmed
/// (e.g. "12,500", "1,250.5", "<0.01").
pub fn format_token_human(wei: U256) -> String {
    let scale = token_scale();
    let int_part = wei / scale;
    let frac_part = wei % scale;
    // Two-decimal truncation of the fractional part (always < 100).
    let frac2 = (frac_part * U256::from(100u32)) / scale;
    let frac2 = frac2.to::<u64>();

    if int_part.is_zero() {
        if frac_part.is_zero() {
            return "0".to_string();
        }
        if frac_part < scale / U256::from(100u32) {
            return "<0.01".to_string();
        }
        return if frac2 % 10 == 0 {
            format!("0.{}", frac2 / 10)
        } else {
            format!("0.{frac2:02}")
        };
    }

    let int_str = group_thousands(&int_part.to_string());
    if frac2 == 0 {
        int_str
    } else if frac2 % 10 == 0 {
        format!("{int_str}.{}", frac2 / 10)
    } else {
        format!("{int_str}.{frac2:02}")
    }
}

/// Inserts thousands separators into a decimal digit string.
fn group_thousands(digits: &str) -> String {
    let first_group = digits.len() % 3;
    let mut out = String::with_capacity(digits.len() + digits.len() / 3);
    for (i, ch) in digits.chars().enumerate() {
        if i > 0 && i % 3 == first_group {
            out.push(',');
        }
        out.push(ch);
    }
    out
}

/// Anti-phishing symbol scrubber: keeps ONLY ASCII alphanumeric, '-' and '_',
/// truncated to 16 chars, so a malicious symbol like "evil.com" or
/// "https://x" can never inject a URL or domain into an alert message.
/// Falls back to "TOKEN" when nothing survives.
pub fn sanitize_symbol_no_links(raw: &str) -> String {
    let cleaned: String = raw
        .chars()
        .filter(|c| c.is_ascii_alphanumeric() || *c == '-' || *c == '_')
        .take(16)
        .collect();
    if cleaned.is_empty() {
        "TOKEN".to_string()
    } else {
        cleaned
    }
}

/// Rejects any message containing http://, https://, www., :// or a
/// domain-like `<alnum>.<2+ ASCII letters>` pattern. Formatted decimals like
/// "1,250.50" have digits after the dot, not letters, so they pass cleanly.
pub fn assert_no_links(message: &str) -> Result<()> {
    let lower = message.to_ascii_lowercase();
    for needle in ["http://", "https://", "www.", "://"] {
        if lower.contains(needle) {
            return Err(anyhow!("message contains forbidden link pattern '{needle}'"));
        }
    }
    let bytes = message.as_bytes();
    for (i, &b) in bytes.iter().enumerate() {
        if b != b'.' || i == 0 {
            continue;
        }
        let prev_is_alnum = bytes[i - 1].is_ascii_alphanumeric();
        let mut j = i + 1;
        let mut alpha_run = 0;
        while j < bytes.len() && bytes[j].is_ascii_alphabetic() {
            alpha_run += 1;
            j += 1;
        }
        if prev_is_alnum && alpha_run >= 2 {
            return Err(anyhow!("message contains a domain-like pattern"));
        }
    }
    Ok(())
}

/// Builds the exact alert wording and strictly validates it contains no links.
pub fn format_unlock_message(amount_wei: U256, symbol: &str) -> Result<String> {
    let msg = format!(
        "Your {} ${} are now unlocked.",
        format_token_human(amount_wei),
        sanitize_symbol_no_links(symbol)
    );
    assert_no_links(&msg)?;
    Ok(msg)
}

/// Pluggable XMTP direct-message transport.
pub trait XmtpSender: Send + Sync {
    fn send_dm(
        &self,
        wallet: &str,
        message: &str,
    ) -> Pin<Box<dyn Future<Output = Result<()>> + Send + '_>>;
}

/// POSTs { recipient, message, senderAddress } to the companion bridge
/// (scripts/xmtp-bridge.mjs) with an optional Bearer secret.
pub struct HttpBridgeXmtpSender {
    pub bridge_url: String,
    pub sender_address: Option<String>,
    pub bridge_secret: Option<String>,
}

impl XmtpSender for HttpBridgeXmtpSender {
    fn send_dm(
        &self,
        wallet: &str,
        message: &str,
    ) -> Pin<Box<dyn Future<Output = Result<()>> + Send + '_>> {
        let client = reqwest::Client::new();
        let url = self.bridge_url.clone();
        let body = serde_json::json!({
            "recipient": wallet,
            "message": message,
            "senderAddress": self.sender_address,
        });
        let secret = self.bridge_secret.clone();
        Box::pin(async move {
            let mut req = client.post(&url).json(&body);
            if let Some(secret) = secret.as_deref() {
                req = req.bearer_auth(secret);
            }
            let resp = req
                .send()
                .await
                .map_err(|e| anyhow!("xmtp bridge request failed: {e}"))?;
            if !resp.status().is_success() {
                return Err(anyhow!("xmtp bridge returned status {}", resp.status()));
            }
            Ok(())
        })
    }
}

/// Invokes the local xmtp CLI: `conversations create-dm <wallet>` then
/// `conversation send-text <id> <message>`.
pub struct CliXmtpSender {
    pub cli_bin: String,
}

impl XmtpSender for CliXmtpSender {
    fn send_dm(
        &self,
        wallet: &str,
        message: &str,
    ) -> Pin<Box<dyn Future<Output = Result<()>> + Send + '_>> {
        let cli_bin = self.cli_bin.clone();
        let wallet = wallet.to_string();
        let message = message.to_string();
        Box::pin(async move {
            let create = tokio::process::Command::new(&cli_bin)
                .args(["conversations", "create-dm", &wallet])
                .output()
                .await
                .map_err(|e| anyhow!("failed to spawn xmtp cli: {e}"))?;
            if !create.status.success() {
                return Err(anyhow!("xmtp cli create-dm failed: {}", create.status));
            }
            let conversation_id = String::from_utf8_lossy(&create.stdout).trim().to_string();
            if conversation_id.is_empty() {
                return Err(anyhow!("xmtp cli returned an empty conversation id"));
            }
            let send = tokio::process::Command::new(&cli_bin)
                .args(["conversation", "send-text", &conversation_id, &message])
                .output()
                .await
                .map_err(|e| anyhow!("failed to spawn xmtp cli: {e}"))?;
            if !send.status.success() {
                return Err(anyhow!("xmtp cli send-text failed: {}", send.status));
            }
            Ok(())
        })
    }
}

/// Concrete transport chosen from config: HTTP bridge first, then CLI.
enum ConfiguredSender {
    Http(HttpBridgeXmtpSender),
    Cli(CliXmtpSender),
}

impl XmtpSender for ConfiguredSender {
    fn send_dm(
        &self,
        wallet: &str,
        message: &str,
    ) -> Pin<Box<dyn Future<Output = Result<()>> + Send + '_>> {
        match self {
            Self::Http(inner) => inner.send_dm(wallet, message),
            Self::Cli(inner) => inner.send_dm(wallet, message),
        }
    }
}

fn build_sender(config: &AppConfig) -> Option<ConfiguredSender> {
    if let Some(url) = &config.xmtp_bridge_url {
        return Some(ConfiguredSender::Http(HttpBridgeXmtpSender {
            bridge_url: url.clone(),
            sender_address: config.xmtp_sender_address.clone(),
            bridge_secret: config.xmtp_bridge_secret.clone(),
        }));
    }
    config.xmtp_cli_bin.clone().map(|cli_bin| {
        ConfiguredSender::Cli(CliXmtpSender {
            cli_bin,
        })
    })
}

/// One subscription evaluated by the sweep with its freshly read on-chain state.
#[derive(Debug, Clone)]
pub struct UnlockAlertCandidate {
    pub chain_id: u64,
    pub token: String,
    pub symbol: String,
    pub wallet: String,
    pub opted_in: bool,
    pub last_notified_wei: U256,
    pub current_sellable_wei: U256,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AlertDispatchOutcome {
    SkippedNotOptedIn,
    SkippedNoNewUnlock,
    Sent {
        chain_id: u64,
        token: String,
        wallet: String,
        message: String,
        new_notified_wei: U256,
    },
    Failed {
        chain_id: u64,
        token: String,
        wallet: String,
        error: String,
    },
}

/// Core sweep logic. HARD GUARD: a candidate that is not opted in is NEVER
/// messaged. Only genuinely new unlocked balance (current > last notified)
/// triggers a link-free message.
pub async fn evaluate_and_dispatch_alerts<S: XmtpSender>(
    candidates: &[UnlockAlertCandidate],
    sender: &S,
) -> Vec<AlertDispatchOutcome> {
    let mut outcomes = Vec::with_capacity(candidates.len());
    for c in candidates {
        if !c.opted_in {
            outcomes.push(AlertDispatchOutcome::SkippedNotOptedIn);
            continue;
        }
        if c.current_sellable_wei <= c.last_notified_wei {
            outcomes.push(AlertDispatchOutcome::SkippedNoNewUnlock);
            continue;
        }
        let newly_unlocked = c.current_sellable_wei - c.last_notified_wei;
        let msg = match format_unlock_message(newly_unlocked, &c.symbol) {
            Ok(msg) => msg,
            Err(err) => {
                outcomes.push(AlertDispatchOutcome::Failed {
                    chain_id: c.chain_id,
                    token: c.token.clone(),
                    wallet: c.wallet.clone(),
                    error: err.to_string(),
                });
                continue;
            }
        };
        match sender.send_dm(&c.wallet, &msg).await {
            Ok(()) => outcomes.push(AlertDispatchOutcome::Sent {
                chain_id: c.chain_id,
                token: c.token.clone(),
                wallet: c.wallet.clone(),
                message: msg,
                new_notified_wei: c.current_sellable_wei,
            }),
            Err(err) => outcomes.push(AlertDispatchOutcome::Failed {
                chain_id: c.chain_id,
                token: c.token.clone(),
                wallet: c.wallet.clone(),
                error: err.to_string(),
            }),
        }
    }
    outcomes
}

/// Spawns the periodic background worker. No-op unless unlock alerts are
/// enabled AND an XMTP transport (bridge URL or CLI binary) is configured.
pub fn spawn_unlock_alert_worker(state: AppState) {
    if !state.config.unlock_alerts_enabled {
        info!("unlock alerts disabled via UNLOCK_ALERTS_ENABLED=false");
        return;
    }
    if build_sender(&state.config).is_none() {
        info!("unlock alerts idle: no XMTP transport configured (XMTP_BRIDGE_URL or XMTP_CLI_BIN)");
        return;
    }
    let poll = Duration::from_secs(state.config.unlock_alert_poll_seconds.max(5));
    tokio::spawn(async move {
        loop {
            tokio::time::sleep(poll).await;
            run_unlock_alert_sweep(&state).await;
        }
    });
}

/// One sweep: query active subscriptions, batch-read sellable balances per
/// chain via Multicall3, evaluate, dispatch, and persist notified watermarks.
pub async fn run_unlock_alert_sweep(state: &AppState) {
    let Some(db) = state.db.as_ref() else {
        return;
    };
    let Some(sender) = build_sender(&state.config) else {
        return;
    };

    let subs = match repo_alerts::list_active_unlock_subscriptions(db).await {
        Ok(subs) => subs,
        Err(err) => {
            warn!(error = %err, "unlock alert subscription query failed");
            return;
        }
    };
    if subs.is_empty() {
        return;
    }

    let mut groups: HashMap<(i64, String), Vec<unlock_alert_subscriptions::Model>> =
        HashMap::new();
    for sub in subs {
        groups
            .entry((sub.chain_id, sub.token.clone()))
            .or_default()
            .push(sub);
    }

    let mut candidates = Vec::new();
    for ((chain_id_i64, token), rows) in groups {
        let Ok(chain_id) = u64::try_from(chain_id_i64) else {
            continue;
        };
        let Ok(token_addr) = Address::from_str(&token) else {
            continue;
        };
        let symbol = repo::get_launch_by_token(db, chain_id_i64, &token)
            .await
            .ok()
            .flatten()
            .map(|l| l.symbol)
            .unwrap_or_else(|| "TOKEN".to_string());

        let Some(rpc_url) = chain_meta(chain_id).and_then(|m| m.rpc_url()) else {
            continue;
        };
        let Ok(url) = rpc_url.parse() else {
            continue;
        };
        let provider = ProviderBuilder::new().connect_http(url);
        let mc = Multicall3::new(MULTICALL3_ADDRESS, &provider);

        let mut targets = Vec::with_capacity(rows.len());
        let mut calls = Vec::with_capacity(rows.len());
        for row in &rows {
            if let Ok(wallet) = Address::from_str(&row.wallet) {
                calls.push(mc_call(
                    token_addr,
                    SafeSuperToken::sellableBalanceOfCall { account: wallet },
                ));
                targets.push((row, wallet));
            }
        }
        if calls.is_empty() {
            continue;
        }
        let results = match mc.aggregate3(calls).call().await {
            Ok(res) => res,
            Err(err) => {
                warn!(chain_id, error = %err, "unlock alert sellable balance batch failed");
                continue;
            }
        };

        for (idx, (row, _wallet)) in targets.into_iter().enumerate() {
            let Some(current) =
                mc_decode::<SafeSuperToken::sellableBalanceOfCall>(&results, idx)
            else {
                continue;
            };
            let last_notified = row
                .last_notified_wei
                .to_plain_string()
                .parse::<U256>()
                .unwrap_or(U256::ZERO);
            candidates.push(UnlockAlertCandidate {
                chain_id,
                token: token.clone(),
                symbol: symbol.clone(),
                wallet: row.wallet.clone(),
                opted_in: row.opted_in,
                last_notified_wei: last_notified,
                current_sellable_wei: current,
            });
        }
    }

    let outcomes = evaluate_and_dispatch_alerts(&candidates, &sender).await;
    for outcome in outcomes {
        match outcome {
            AlertDispatchOutcome::Sent {
                chain_id,
                token,
                wallet,
                new_notified_wei,
                ..
            } => {
                let Ok(chain_id_i64) = i64::try_from(chain_id) else {
                    continue;
                };
                if let Err(err) = repo_alerts::mark_unlock_notified(
                    db,
                    chain_id_i64,
                    &token,
                    &wallet,
                    u256_to_bigdecimal(new_notified_wei),
                )
                .await
                {
                    warn!(error = %err, "failed to persist unlock alert watermark");
                }
            }
            AlertDispatchOutcome::Failed { wallet, error, .. } => {
                warn!(wallet, error = %error, "unlock alert dispatch failed");
            }
            _ => debug!("unlock alert candidate skipped"),
        }
    }
}

#[cfg(test)]
#[path = "alerts_worker_tests.rs"]
mod alerts_worker_tests;