// apps/api/src/indexer/worker.rs
//! Reorg-safe chunked log polling and SiblingRegistry sync worker for a single EVM chain.

use std::collections::{HashMap, HashSet};
use std::str::FromStr;
use std::time::Duration;

use alloy::eips::BlockNumberOrTag;
use alloy::primitives::{Address, B256, U256};
use alloy::providers::{Provider, ProviderBuilder};
use alloy::rpc::types::Filter;
use anyhow::{Context, Result};
use chrono::Utc;
use sea_orm::ActiveValue;
use serde_json::json;
use tracing::{debug, info, warn};

use crate::abi::{BondingCurve, SafeSuperToken, SiblingRegistry};
use crate::config::ChainManifest;
use crate::db::entities::launches;
use crate::db::repo::{self, normalize_hex, u256_to_bigdecimal};
use crate::db::repo_metadata;
use crate::indexer::handlers::{
    SuiteRole, fmt_addr, fmt_b256, handle_singleton_log, handle_suite_log, u256_to_i64,
};
use crate::indexer::rpc_policy::{AdaptiveRpcPolicy, RpcErrKind, classify_rpc_error};
use crate::state::{AppState, IndexerChainHealth, StreamEvent};

fn parse_addr(s: &str) -> Result<Address> {
    Address::from_str(s).with_context(|| format!("invalid EVM address: {s}"))
}

fn redact_rpc_url(raw: &str) -> String {
    let Some((scheme, rest)) = raw.split_once("://") else {
        return "<redacted>".to_string();
    };
    let authority = rest.split(['/', '?', '#']).next().unwrap_or_default();
    let host_port = authority.rsplit('@').next().unwrap_or(authority);
    if host_port.is_empty() {
        return "<redacted>".to_string();
    }
    format!("{scheme}://{host_port}")
}

fn record_indexer_success(state: &AppState, chain_id: u64, head_block: u64, last_indexed_block: u64) {
    let now = Utc::now().timestamp();
    let mut map = state
        .indexer_health
        .write()
        .unwrap_or_else(|e| e.into_inner());
    map.insert(
        chain_id,
        IndexerChainHealth {
            head_block,
            last_indexed_block,
            lag_blocks: head_block.saturating_sub(last_indexed_block),
            last_poll_unix: now,
            last_success_unix: Some(now),
            last_error: None,
        },
    );
}

fn record_indexer_error(state: &AppState, chain_id: u64, error: String) {
    let now = Utc::now().timestamp();
    let mut map = state
        .indexer_health
        .write()
        .unwrap_or_else(|e| e.into_inner());
    let entry = map.entry(chain_id).or_default();
    entry.last_poll_unix = now;
    entry.last_error = Some(error);
}

/// Runs the indexer worker for one chain. `manifests` holds every protocol
/// version deployed on that chain (newest first, e.g. v1.1 + v1); a single
/// worker polls all of them together.
pub async fn run_chain_worker(state: AppState, manifests: Vec<ChainManifest>, rpc_url: String) {
    let Some(primary) = manifests.first() else {
        warn!("chain indexer worker got an empty manifest list; nothing to do");
        return;
    };
    let chain_id = primary.chain_id;
    let poll = Duration::from_millis(state.config.poll_interval_ms.max(500));
    let catchup_delay = Duration::from_millis(350);
    let redacted_rpc = redact_rpc_url(&rpc_url);

    let parsed_url = match rpc_url.parse() {
        Ok(url) => url,
        Err(err) => {
            let msg = format!("invalid RPC URL: {err}").replace(&rpc_url, &redacted_rpc);
            record_indexer_error(&state, chain_id, msg.clone());
            warn!(chain_id, error = %msg, "chain indexer worker aborted on invalid RPC URL");
            return;
        }
    };
    let provider = ProviderBuilder::new().connect_http(parsed_url);
    let mut policy = AdaptiveRpcPolicy::new(state.config.log_chunk_size);
    // Per-SiblingRegistry sync progress, kept across poll ticks so each protocol
    // version's registry on the chain tracks its own indexed launch count.
    let mut synced_registry_counts: HashMap<Address, usize> = HashMap::new();
    info!(
        chain_id,
        manifests = manifests.len(),
        rpc = %redacted_rpc,
        log_chunk_size = policy.chunk(),
        "starting chain indexer worker"
    );

    loop {
        let delay = match poll_once(
            &state,
            &manifests,
            &provider,
            &mut policy,
            &mut synced_registry_counts,
        )
        .await
        {
            Ok(true) => {
                policy.reset_rate_limit();
                catchup_delay
            }
            Ok(false) => {
                policy.reset_rate_limit();
                poll
            }
            Err(err) => {
                let error = format!("{err:#}").replace(&rpc_url, &redacted_rpc);
                record_indexer_error(&state, chain_id, error.clone());
                match classify_rpc_error(&error) {
                    Some(RpcErrKind::RateLimit) => {
                        let backoff = policy.note_rate_limit(chain_id);
                        warn!(
                            chain_id,
                            backoff_ms = backoff.as_millis() as u64,
                            %error,
                            "indexer hit RPC rate limit; backing off"
                        );
                        backoff
                    }
                    Some(RpcErrKind::Range) => {
                        let shrank = policy.shrink_chunk();
                        warn!(
                            chain_id,
                            chunk = policy.chunk(),
                            shrank,
                            %error,
                            "indexer hit RPC range limit; retrying"
                        );
                        if shrank { catchup_delay } else { poll }
                    }
                    None => {
                        policy.reset_rate_limit();
                        warn!(chain_id, %error, "indexer poll iteration failed; retrying");
                        poll
                    }
                }
            }
        };
        tokio::time::sleep(delay).await;
    }
}

async fn poll_once<P: Provider>(
    state: &AppState,
    manifests: &[ChainManifest],
    provider: &P,
    policy: &mut AdaptiveRpcPolicy,
    synced_registry_counts: &mut HashMap<Address, usize>,
) -> Result<bool> {
    let Some(db) = state.db.as_ref() else {
        return Ok(false);
    };
    let Some(primary) = manifests.first() else {
        return Ok(false);
    };
    let chain_id = primary.chain_id;
    let chain_id_i64 = i64::try_from(chain_id)?;

    let head = provider.get_block_number().await.context("get_block_number")?;
    let safe_head = head.saturating_sub(state.config.finality_confirmations);

    // Fresh-chain cursor fallback: the earliest deployment across every protocol
    // version on this chain, so v1 launches are never skipped when a v1.1
    // manifest with a later deployed_at_block joins the chain.
    let min_deployed_at = manifests
        .iter()
        .map(|m| m.deployed_at_block)
        .min()
        .unwrap_or(0);
    let last_indexed = repo::get_last_indexed_block(db, chain_id_i64)
        .await?
        .unwrap_or_else(|| i64::try_from(min_deployed_at).unwrap_or(0).saturating_sub(1));
    let mut cursor = u64::try_from(last_indexed.max(0)).unwrap_or(0).saturating_add(1);

    // Deduplicated singleton addresses across all protocol versions, plus a
    // per-address registry router so each log is handled with its own manifest's
    // SiblingRegistry (a v1.1 launch log must not decode through the v1 registry).
    let mut singleton_addrs: Vec<Address> = Vec::new();
    let mut addr_to_registry: HashMap<Address, Address> = HashMap::new();
    let mut primary_registry: Option<Address> = None;
    let mut launch_count = 0usize;
    for manifest in manifests {
        let registry_addr = parse_addr(manifest.required_contract("siblingRegistry")?)?;
        primary_registry.get_or_insert(registry_addr);
        let hook_addr = parse_addr(manifest.required_contract("safeSuperHook")?)?;
        let factory_addr = parse_addr(manifest.required_contract("tokenFactory")?)?;
        for addr in [factory_addr, registry_addr, hook_addr] {
            if addr_to_registry.insert(addr, registry_addr).is_none() {
                singleton_addrs.push(addr);
            }
        }

        // Sync launches directly via SiblingRegistry enumeration in case public RPCs pruned logs.
        launch_count +=
            sync_registry_launches(state, provider, chain_id, registry_addr, synced_registry_counts)
                .await?;
    }
    let primary_registry = primary_registry.unwrap_or(Address::ZERO);

    // A fresh database with no registered launches has nothing to scan yet; jump the
    // cursor to the safe head instead of burning hundreds of RPC calls on empty
    // pre-launch history block by block.
    if launch_count == 0 && cursor <= safe_head {
        repo::update_last_indexed_block(db, chain_id_i64, i64::try_from(safe_head)?).await?;
        record_indexer_success(state, chain_id, head, safe_head);
        return Ok(false);
    }

    if cursor > safe_head {
        record_indexer_success(state, chain_id, head, cursor.saturating_sub(1));
        return Ok(false);
    }

    let max_blocks_per_tick = policy.chunk().saturating_mul(5);
    let tick_end = safe_head.min(cursor.saturating_add(max_blocks_per_tick).saturating_sub(1));

    while cursor <= tick_end {
        let chunk = policy.chunk();
        let to_block = tick_end.min(cursor.saturating_add(chunk).saturating_sub(1));
        debug!(chain_id, from = cursor, to = to_block, chunk, "scanning block chunk");

        // 1. Scan protocol singletons across every manifest on this chain
        let singleton_filter = Filter::new()
            .address(singleton_addrs.clone())
            .from_block(cursor)
            .to_block(to_block);
        let singleton_logs = match provider.get_logs(&singleton_filter).await {
            Ok(logs) => logs,
            Err(err) => {
                let err_str = format!("{err:#}");
                if classify_rpc_error(&err_str) == Some(RpcErrKind::Range) && policy.shrink_chunk()
                {
                    warn!(
                        chain_id,
                        from = cursor,
                        to = to_block,
                        next_chunk = policy.chunk(),
                        "singleton get_logs exceeded RPC range limit; halving chunk"
                    );
                    continue;
                }
                return Err(err).context("singleton get_logs");
            }
        };
        for log in singleton_logs {
            let registry_addr = addr_to_registry
                .get(&log.address())
                .copied()
                .unwrap_or(primary_registry);
            handle_singleton_log(state, provider, chain_id, registry_addr, &log).await?;
        }

        // 2. Scan all tracked suites on this chain
        let suites = repo::list_tracked_suites(db, chain_id_i64).await?;
        if !suites.is_empty() {
            let mut lookup: HashMap<Address, (String, SuiteRole)> = HashMap::new();
            let mut addresses: Vec<Address> = Vec::with_capacity(suites.len() * 6);
            for s in &suites {
                let entries = [
                    (&s.curve, SuiteRole::Curve),
                    (&s.lp_adapter, SuiteRole::LpAdapter),
                    (&s.fdc, SuiteRole::Fdc),
                    (&s.treasury, SuiteRole::Treasury),
                    (&s.boost_vault, SuiteRole::BoostVault),
                    (&s.governor, SuiteRole::Governor),
                ];
                for (raw_addr, role) in entries {
                    if let Ok(addr) = parse_addr(raw_addr) {
                        lookup.insert(addr, (s.token.clone(), role));
                        addresses.push(addr);
                    }
                }
            }

            // Some RPC providers omit block_timestamp on eth_getLogs results; memoize
            // resolved timestamps per chunk so repeat blocks cost one extra RPC call.
            let mut block_ts_cache: HashMap<u64, u64> = HashMap::new();
            let mut retry_smaller_chunk = false;
            for batch in addresses.chunks(120) {
                let suite_filter = Filter::new()
                    .address(batch.to_vec())
                    .from_block(cursor)
                    .to_block(to_block);
                let logs = match provider.get_logs(&suite_filter).await {
                    Ok(logs) => logs,
                    Err(err) => {
                        let err_str = format!("{err:#}");
                        if classify_rpc_error(&err_str) == Some(RpcErrKind::Range)
                            && policy.shrink_chunk()
                        {
                            warn!(
                                chain_id,
                                from = cursor,
                                to = to_block,
                                next_chunk = policy.chunk(),
                                "suite get_logs exceeded RPC range limit; halving chunk"
                            );
                            retry_smaller_chunk = true;
                            break;
                        }
                        return Err(err).context("suite get_logs");
                    }
                };
                for log in logs {
                    if let Some((token, role)) = lookup.get(&log.address()) {
                        let resolved_block_ts = match log.block_timestamp {
                            Some(ts) => ts,
                            None => {
                                resolve_block_timestamp(
                                    provider,
                                    &mut block_ts_cache,
                                    log.block_number.unwrap_or(0),
                                )
                                .await?
                            }
                        };
                        // For Curve logs the emitting address is the suite's bonding curve.
                        handle_suite_log(
                            state,
                            provider,
                            chain_id,
                            token,
                            *role,
                            log.address(),
                            &log,
                            resolved_block_ts,
                        )
                        .await?;
                    }
                }
            }
            if retry_smaller_chunk {
                continue;
            }
        }

        repo::update_last_indexed_block(db, chain_id_i64, i64::try_from(to_block)?).await?;
        record_indexer_success(state, chain_id, head, to_block);
        policy.note_clean_chunk();
        cursor = to_block.saturating_add(1);
    }

    Ok(cursor <= safe_head)
}

/// Resolves a missing log.block_timestamp from the chain, memoized per chunk so
/// many logs within the same block cost only one extra RPC call.
async fn resolve_block_timestamp<P: Provider>(
    provider: &P,
    cache: &mut HashMap<u64, u64>,
    block_num: u64,
) -> Result<u64> {
    if let Some(ts) = cache.get(&block_num) {
        return Ok(*ts);
    }
    let block = provider
        .get_block_by_number(BlockNumberOrTag::Number(block_num))
        .await
        .context("get_block_by_number")?;
    let ts = block.map(|b| b.header.timestamp).unwrap_or(0);
    cache.insert(block_num, ts);
    Ok(ts)
}

/// Enumerates one SiblingRegistry's launches into the database; returns the
/// on-chain launchCount so the caller can skip empty pre-launch history on
/// fresh databases. `synced_registry_counts` remembers how many launches each
/// registry already covered on previous ticks, so a newly added protocol
/// version's registry is never skipped just because other registries' launches
/// on the same chain are already in Postgres.
async fn sync_registry_launches<P: Provider>(
    state: &AppState,
    provider: &P,
    chain_id: u64,
    registry_addr: Address,
    synced_registry_counts: &mut HashMap<Address, usize>,
) -> Result<usize> {
    let Some(db) = state.db.as_ref() else {
        return Ok(0);
    };
    let registry = SiblingRegistry::new(registry_addr, provider);
    let count_u256 = registry
        .launchCount()
        .call()
        .await
        .context("registry.launchCount")?;
    let count = usize::try_from(count_u256).unwrap_or(0);
    if count == 0 {
        return Ok(0);
    }
    if synced_registry_counts
        .get(&registry_addr)
        .is_some_and(|n| *n >= count)
    {
        return Ok(count);
    }

    let existing = repo::list_tracked_suites(db, i64::try_from(chain_id)?).await?;
    let known_ids: HashSet<String> = existing.into_iter().map(|l| l.launch_id).collect();
    for idx in 0..count {
        let launch_id = registry.launchIdAt(U256::from(idx)).call().await?;
        let launch_id_hex = normalize_hex(&fmt_b256(launch_id));
        if known_ids.contains(&launch_id_hex) {
            continue;
        }
        hydrate_and_store_launch(state, provider, chain_id, registry_addr, launch_id, 0).await?;
    }
    synced_registry_counts.insert(registry_addr, count);
    Ok(count)
}

/// Fetches immutable suite parameters on-chain via SiblingRegistry + SafeSuperToken and stores them.
pub async fn hydrate_and_store_launch<P: Provider>(
    state: &AppState,
    provider: &P,
    chain_id: u64,
    registry_addr: Address,
    launch_id: B256,
    deployed_block: u64,
) -> Result<()> {
    let Some(db) = state.db.as_ref() else {
        return Ok(());
    };
    let registry = SiblingRegistry::new(registry_addr, provider);
    let rec = registry
        .getLaunch(launch_id)
        .call()
        .await
        .context("registry.getLaunch")?;
    if rec.token.is_zero() {
        return Ok(());
    }

    let token_contract = SafeSuperToken::new(rec.token, provider);
    let name = token_contract
        .name()
        .call()
        .await
        .unwrap_or_else(|_| "Unknown".into());
    let symbol = token_contract
        .symbol()
        .call()
        .await
        .unwrap_or_else(|_| "UNK".into());
    let lockup = token_contract.lockupPeriod().call().await.unwrap_or_default();
    let buy_fee = token_contract
        .buyCreatorFeeBps()
        .call()
        .await
        .unwrap_or_default();
    let sell_fee = token_contract
        .sellCreatorFeeBps()
        .call()
        .await
        .unwrap_or_default();
    let graduated = token_contract.graduated().call().await.unwrap_or(false);
    let v2_pair_addr = token_contract
        .v2Pair()
        .call()
        .await
        .unwrap_or(Address::ZERO);

    let curve_contract = BondingCurve::new(rec.curve, provider);
    let eth_raised = curve_contract.ethRaised().call().await.unwrap_or_default();

    let token_hex = normalize_hex(&fmt_addr(rec.token));
    let launch_id_hex = normalize_hex(&fmt_b256(launch_id));
    let chain_id_i64 = i64::try_from(chain_id)?;
    let already_known =
        repo::get_launch_by_token(db, chain_id_i64, &token_hex).await?.is_some();
    let deployer_hex = normalize_hex(&fmt_addr(rec.deployer));
    let v2_pair = if v2_pair_addr.is_zero() {
        None
    } else {
        Some(normalize_hex(&fmt_addr(v2_pair_addr)))
    };

    let model = launches::ActiveModel {
        chain_id: ActiveValue::Set(chain_id_i64),
        launch_id: ActiveValue::Set(launch_id_hex.clone()),
        token: ActiveValue::Set(token_hex.clone()),
        name: ActiveValue::Set(name.clone()),
        symbol: ActiveValue::Set(symbol.clone()),
        curve: ActiveValue::Set(normalize_hex(&fmt_addr(rec.curve))),
        lp_adapter: ActiveValue::Set(normalize_hex(&fmt_addr(rec.lpAdapter))),
        fdc: ActiveValue::Set(normalize_hex(&fmt_addr(rec.feeDisbursement))),
        treasury: ActiveValue::Set(normalize_hex(&fmt_addr(rec.treasury))),
        boost_vault: ActiveValue::Set(normalize_hex(&fmt_addr(rec.boostVault))),
        governor: ActiveValue::Set(normalize_hex(&fmt_addr(rec.governor))),
        deployer: ActiveValue::Set(deployer_hex.clone()),
        venue: ActiveValue::Set(i16::from(rec.venue)),
        preset: ActiveValue::Set(i16::from(rec.preset)),
        lockup_period: ActiveValue::Set(u256_to_i64(lockup)),
        buy_creator_fee_bps: ActiveValue::Set(i16::try_from(buy_fee).unwrap_or(0)),
        sell_creator_fee_bps: ActiveValue::Set(i16::try_from(sell_fee).unwrap_or(0)),
        graduated: ActiveValue::Set(graduated),
        graduated_at: ActiveValue::Set(None),
        v4_pool_id: ActiveValue::Set(None),
        v2_pair: ActiveValue::Set(v2_pair),
        eth_raised: ActiveValue::Set(u256_to_bigdecimal(eth_raised)),
        volume_eth: ActiveValue::Set(u256_to_bigdecimal(U256::ZERO)),
        trade_count: ActiveValue::Set(0),
        deployed_block: ActiveValue::Set(i64::try_from(deployed_block)?),
        deployed_timestamp: ActiveValue::Set(u256_to_i64(rec.timestamp)),
    };

    repo::upsert_launch(db, model).await?;

    // Auto-publish staged pre-launch metadata once the real deployer confirms it.
    let published_staged = repo_metadata::publish_staged_metadata_if_deployer_matches(
        db,
        chain_id_i64,
        &token_hex,
        &deployer_hex,
    )
    .await
    .unwrap_or(false);

    if (!already_known || published_staged)
        && let Err(err) = crate::logos::regenerate_tokenlist(
            db,
            &state.config.public_api_base_url,
            !already_known,
        )
        .await
    {
        warn!(
            chain_id,
            token = %token_hex,
            error = %err,
            "failed regenerating tokenlist after launch"
        );
    }

    // Only broadcast SSE for first sight of a launch: a TokenLaunched and a
    // LaunchRegistered event in the same tx must not double-publish.
    if !already_known {
        state
            .events
            .publish(StreamEvent {
                event_type: "launch_registered".into(),
                chain_id,
                token: Some(token_hex),
                tx_hash: None,
                block_number: deployed_block,
                payload: json!({
                    "launchId": launch_id_hex,
                    "name": name,
                    "symbol": symbol,
                    "venue": rec.venue,
                    "preset": rec.preset,
                }),
            })
            .await;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use std::collections::HashMap;
    use std::path::PathBuf;

    use crate::config::AppConfig;
    use crate::state::AppState;

    use super::{record_indexer_error, record_indexer_success, redact_rpc_url};

    #[test]
    fn redacts_rpc_paths_queries_and_credentials() {
        assert_eq!(
            redact_rpc_url("https://api.developer.coinbase.com/rpc/v1/base-sepolia/secret123?k=1"),
            "https://api.developer.coinbase.com"
        );
        assert_eq!(
            redact_rpc_url("https://user:pass@rpc.example.com:8545/v2/token"),
            "https://rpc.example.com:8545"
        );
        assert_eq!(redact_rpc_url("http://127.0.0.1:8545"), "http://127.0.0.1:8545");
        assert_eq!(redact_rpc_url("not-a-url"), "<redacted>");
    }

    #[test]
    fn indexer_health_tracks_lag_and_preserves_last_success_on_error() {
        let cfg = AppConfig {
            database_url: String::new(),
            valkey_url: String::new(),
            host: "127.0.0.1".into(),
            port: 8080,
            poll_interval_ms: 4000,
            log_chunk_size: 180,
            finality_confirmations: 2,
            cors_origin: "*".into(),
            indexer_enabled: true,
            deployments_dir: PathBuf::new(),
            rpc_cache_ttl_ms: 5000,
            rate_limit_per_min: 120,
            rate_limit_burst: 30,
            sse_max_connections: 256,
            sse_max_per_ip: 8,
            indexer_stale_seconds: 120,
            public_api_base_url: "https://api.thesafe.st".into(),
            unlock_alerts_enabled: false,
            unlock_alert_poll_seconds: 60,
            xmtp_sender_address: None,
            xmtp_bridge_url: None,
            xmtp_bridge_secret: None,
            xmtp_cli_bin: None,
        };
        let state = AppState::from_config(None, cfg, HashMap::new(), None);

        record_indexer_success(&state, 84532, 1000, 998);
        let ok_snap = state.indexer_health.read().unwrap().get(&84532).cloned().unwrap();
        assert_eq!(ok_snap.head_block, 1000);
        assert_eq!(ok_snap.last_indexed_block, 998);
        assert_eq!(ok_snap.lag_blocks, 2);
        assert!(ok_snap.last_success_unix.is_some());
        assert!(ok_snap.last_error.is_none());

        record_indexer_error(&state, 84532, "timeout".into());
        let err_snap = state.indexer_health.read().unwrap().get(&84532).cloned().unwrap();
        assert_eq!(err_snap.last_success_unix, ok_snap.last_success_unix);
        assert_eq!(err_snap.last_error.as_deref(), Some("timeout"));
    }
}
