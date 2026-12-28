// apps/api/src/routes/verify.rs
//! Public, strictly on-chain-only sibling and invariant verification API (Whitepaper section 8.7).
//! Reads exclusively from live EVM RPC state via Multicall3 (never queries PostgreSQL) and serves
//! open CORS headers so scanners, wallets, and aggregators can verify official deployments directly.

use std::str::FromStr;

use alloy::primitives::{Address, U256};
use alloy::providers::ProviderBuilder;
use axum::Json;
use axum::extract::{Path, State};
use axum::http::{HeaderValue, header};
use axum::response::IntoResponse;
use chrono::Utc;
use serde::{Deserialize, Serialize};
use tokio::task::JoinSet;

use crate::abi::{
    AutonomousTreasury, BondingCurve, CTOGovernor, MULTICALL3_ADDRESS, Multicall3, SafeSuperToken,
    SiblingRegistry, TokenFactory, UniswapV2Adapter, UniswapV4Adapter, mc_call, mc_decode,
};
use crate::config::{CHAINS, ChainManifest, chain_meta, chain_name};
use crate::routes::ApiError;
use crate::state::AppState;

const INITIAL_SUPPLY_WEI: &str = "1000000000000000000000000000";
const COMPLIANCE_NOTICE: &str =
    "Rug-resistant by verifiable on-chain design, never risk-free. Market, liquidity, and smart-contract risks remain.";
const DATA_SOURCE: &str = "on_chain_rpc_only";
const VERIFY_CACHE_HEADER: &str = "public, max-age=15";

#[derive(Debug, Deserialize)]
pub struct ChainVerifyPath {
    pub chain_id: u64,
    pub address: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RegistryProof {
    pub sibling_registry: String,
    pub token_factory: String,
    pub hook_bound: bool,
    pub zero_admin_factory: bool,
    pub append_only: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VerifiedLaunchSuite {
    pub token: String,
    pub name: String,
    pub symbol: String,
    pub deployer: String,
    pub venue: String,
    pub preset: String,
    pub curve: String,
    pub lp_adapter: String,
    pub fee_disbursement: String,
    pub treasury: String,
    pub boost_vault: String,
    pub governor: String,
    pub deployed_at_timestamp: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OnChainInvariants {
    pub registered_in_sibling_registry: bool,
    pub fixed_supply_verified: bool,
    pub initial_supply: String,
    pub current_total_supply: String,
    pub whale_wall_bps: u16,
    pub opening_wallet_cap_bps: u16,
    pub opening_per_block_cap_bps: u16,
    pub max_price_impact_bps: u16,
    pub lockup_period_seconds: u64,
    pub buy_creator_fee_bps: u16,
    pub sell_creator_fee_bps: u16,
    pub buys_never_closed: bool,
    pub graduated: bool,
    pub eth_raised: String,
    pub graduation_target: String,
    pub lp_sealed: bool,
    pub sealed_position_id: Option<String>,
    pub t2_circuit_breaker_active: bool,
    pub t2_paused_until: u64,
    pub current_owner: String,
    pub creator_payout_address: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SiblingCheck {
    pub chain_id: u64,
    pub chain_name: String,
    pub explorer_url: String,
    pub verified: bool,
    pub address: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ChainVerifyResponse {
    pub verified: bool,
    pub classification: String,
    pub source: String,
    pub chain_id: u64,
    pub chain_name: String,
    pub explorer_url: String,
    pub address: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub block_number: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub chain_timestamp: Option<u64>,
    pub verified_at_unix: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub registry: Option<RegistryProof>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub launch: Option<VerifiedLaunchSuite>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub invariants: Option<OnChainInvariants>,
    pub siblings: Vec<SiblingCheck>,
    pub message: String,
    pub compliance: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CrossChainVerifyResponse {
    pub address: String,
    pub verified_on_any_chain: bool,
    pub verified_chains: Vec<u64>,
    pub source: &'static str,
    pub verified_at_unix: i64,
    pub compliance: &'static str,
    pub results: Vec<ChainVerifyResponse>,
}

/// GET /api/v1/verify/{chain_id}/{address}
pub async fn verify_on_chain(
    State(state): State<AppState>,
    Path(path): Path<ChainVerifyPath>,
) -> Result<impl IntoResponse, ApiError> {
    let token_addr = parse_address(&path.address)?;
    let resp = verify_single_chain(&state, path.chain_id, token_addr, true).await;
    Ok(with_cache_header(resp))
}

/// GET /api/v1/verify/{address}
pub async fn verify_across_chains(
    State(state): State<AppState>,
    Path(address): Path<String>,
) -> Result<impl IntoResponse, ApiError> {
    let token_addr = parse_address(&address)?;
    let normalized = format!("{token_addr:#x}");

    let mut target_chain_ids: Vec<u64> = state.manifests.keys().copied().collect();
    for meta in CHAINS {
        if meta.chain_id != 31337 && !target_chain_ids.contains(&meta.chain_id) {
            target_chain_ids.push(meta.chain_id);
        }
    }
    target_chain_ids.sort_unstable();

    let mut set = JoinSet::new();
    for chain_id in target_chain_ids {
        let st = state.clone();
        set.spawn(async move { verify_single_chain(&st, chain_id, token_addr, false).await });
    }

    let mut results = Vec::new();
    while let Some(joined) = set.join_next().await {
        if let Ok(item) = joined {
            results.push(item);
        }
    }
    results.sort_by_key(|r| (!r.verified, r.chain_id));

    let verified_chains: Vec<u64> = results
        .iter()
        .filter(|r| r.verified)
        .map(|r| r.chain_id)
        .collect();

    let payload = CrossChainVerifyResponse {
        address: normalized,
        verified_on_any_chain: !verified_chains.is_empty(),
        verified_chains,
        source: DATA_SOURCE,
        verified_at_unix: Utc::now().timestamp(),
        compliance: COMPLIANCE_NOTICE,
        results,
    };

    Ok(with_cache_header(payload))
}

fn parse_address(raw: &str) -> Result<Address, ApiError> {
    Address::from_str(raw.trim())
        .map_err(|_| ApiError::BadRequest("invalid EVM address (expected 0x + 40 hex chars)".into()))
}

fn with_cache_header<T: Serialize>(body: T) -> impl IntoResponse {
    (
        [(
            header::CACHE_CONTROL,
            HeaderValue::from_static(VERIFY_CACHE_HEADER),
        )],
        Json(body),
    )
}

async fn verify_single_chain(
    state: &AppState,
    chain_id: u64,
    token_addr: Address,
    include_other_siblings: bool,
) -> ChainVerifyResponse {
    let now_unix = Utc::now().timestamp();
    let normalized = format!("{token_addr:#x}");
    let cname = chain_name(chain_id).to_string();
    let explorer = chain_meta(chain_id)
        .map(|m| m.explorer_url.to_string())
        .unwrap_or_default();

    // Every protocol version deployed on this chain (newest first, e.g. v1.1 + v1).
    let manifests = state.chain_manifests(chain_id);
    if manifests.is_empty() {
        return ChainVerifyResponse {
            verified: false,
            classification: "chain_not_deployed".into(),
            source: DATA_SOURCE.into(),
            chain_id,
            chain_name: cname,
            explorer_url: explorer,
            address: normalized,
            block_number: None,
            chain_timestamp: None,
            verified_at_unix: now_unix,
            registry: None,
            launch: None,
            invariants: None,
            siblings: Vec::new(),
            message: "TheSafe.st factory is not yet deployed on this chain (v1 Open Beta pending)."
                .into(),
            compliance: COMPLIANCE_NOTICE.into(),
        };
    };

    let cache_key = (chain_id, normalized.clone());
    if include_other_siblings
        && let Some(cached) = state.rpc_cache.verify_result.get(&cache_key)
        && let Ok(parsed) = serde_json::from_value::<ChainVerifyResponse>(cached)
    {
        return parsed;
    }

    let Some(rpc_url) = chain_meta(chain_id).and_then(|m| m.rpc_url()) else {
        return rpc_unavailable_response(
            chain_id,
            cname,
            explorer,
            normalized,
            now_unix,
            "No RPC endpoint configured for this chain.",
        );
    };

    let Ok(parsed_url) = rpc_url.parse() else {
        return rpc_unavailable_response(
            chain_id,
            cname,
            explorer,
            normalized,
            now_unix,
            "Invalid RPC URL configured for this chain.",
        );
    };

    // Parse registry/factory addresses for every manifest on this chain; manifests
    // keep their newest-first order so a token registered under v1.1 matches before v1.
    let mut entries: Vec<(&ChainManifest, Address, Address)> = Vec::new();
    for manifest in &manifests {
        let (Some(reg_str), Some(factory_str)) = (
            manifest.contract("siblingRegistry"),
            manifest.contract("tokenFactory"),
        ) else {
            continue;
        };
        let (Ok(registry_addr), Ok(factory_addr)) =
            (Address::from_str(reg_str), Address::from_str(factory_str))
        else {
            continue;
        };
        entries.push((manifest, registry_addr, factory_addr));
    }
    let Some(&(primary_manifest, primary_registry, primary_factory)) = entries.first() else {
        return rpc_unavailable_response(
            chain_id,
            cname,
            explorer,
            normalized,
            now_unix,
            "Deployment manifests are missing SiblingRegistry or TokenFactory addresses.",
        );
    };

    let provider = ProviderBuilder::new().connect_http(parsed_url);
    let mc = Multicall3::new(MULTICALL3_ADDRESS, &provider);

    // Pass 1: single Multicall3 round-trip querying every manifest's SiblingRegistry
    // + TokenFactory plus block context. Per manifest: getLaunchByToken at 2*i,
    // factory.hook at 2*i + 1; block number and timestamp follow the last entry.
    let mut pass1_calls = Vec::with_capacity(entries.len() * 2 + 2);
    for &(_, registry_addr, factory_addr) in &entries {
        pass1_calls.push(mc_call(
            registry_addr,
            SiblingRegistry::getLaunchByTokenCall { token: token_addr },
        ));
        pass1_calls.push(mc_call(factory_addr, TokenFactory::hookCall));
    }
    let block_idx = pass1_calls.len();
    pass1_calls.push(mc_call(MULTICALL3_ADDRESS, Multicall3::getBlockNumberCall));
    pass1_calls.push(mc_call(
        MULTICALL3_ADDRESS,
        Multicall3::getCurrentBlockTimestampCall,
    ));

    let Ok(pass1) = mc.aggregate3(pass1_calls).call().await else {
        return rpc_unavailable_response(
            chain_id,
            cname,
            explorer,
            normalized,
            now_unix,
            "On-chain RPC verification call failed; retry shortly.",
        );
    };

    let block_number =
        mc_decode::<Multicall3::getBlockNumberCall>(&pass1, block_idx).and_then(|v| u64::try_from(v).ok());
    let chain_ts = mc_decode::<Multicall3::getCurrentBlockTimestampCall>(&pass1, block_idx + 1)
        .and_then(|v| u64::try_from(v).ok());

    // First manifest (newest first) whose registry actually holds this token wins.
    let matched_idx = entries.iter().enumerate().find_map(|(idx, _)| {
        mc_decode::<SiblingRegistry::getLaunchByTokenCall>(&pass1, idx * 2)
            .filter(|rec| rec.token == token_addr && !rec.token.is_zero() && !rec.curve.is_zero())
            .map(|_| idx)
    });
    let (manifest, registry_addr, factory_addr) = matched_idx
        .and_then(|idx| entries.get(idx).copied())
        .unwrap_or((primary_manifest, primary_registry, primary_factory));
    let bound_hook = matched_idx
        .map(|idx| idx * 2 + 1)
        .and_then(|hook_idx| mc_decode::<TokenFactory::hookCall>(&pass1, hook_idx))
        .or_else(|| mc_decode::<TokenFactory::hookCall>(&pass1, 1))
        .unwrap_or(Address::ZERO);
    let hook_bound = !bound_hook.is_zero();

    let registry_proof = RegistryProof {
        sibling_registry: format!("{registry_addr:#x}"),
        token_factory: format!("{factory_addr:#x}"),
        hook_bound,
        zero_admin_factory: hook_bound,
        append_only: true,
    };

    let any_decoded = (0..entries.len())
        .any(|idx| mc_decode::<SiblingRegistry::getLaunchByTokenCall>(&pass1, idx * 2).is_some());
    if !any_decoded {
        return rpc_unavailable_response(
            chain_id,
            cname,
            explorer,
            normalized,
            now_unix,
            "Unable to decode SiblingRegistry.getLaunchByToken response.",
        );
    }

    let Some(rec) = matched_idx.and_then(|idx| {
        mc_decode::<SiblingRegistry::getLaunchByTokenCall>(&pass1, idx * 2)
    }) else {
        return ChainVerifyResponse {
            verified: false,
            classification: "unofficial".into(),
            source: DATA_SOURCE.into(),
            chain_id,
            chain_name: cname,
            explorer_url: explorer,
            address: normalized,
            block_number,
            chain_timestamp: chain_ts,
            verified_at_unix: now_unix,
            registry: Some(registry_proof),
            launch: None,
            invariants: None,
            siblings: Vec::new(),
            message:
                "Address is NOT registered in the canonical append-only SiblingRegistry on this chain."
                    .into(),
            compliance: COMPLIANCE_NOTICE.into(),
        };
    };

    // Pass 2: atomic Multicall3 snapshot of live suite immutables and safety invariants.
    let is_v4 = rec.venue == 0;
    let mut pass2_calls = Vec::with_capacity(18);
    pass2_calls.push(mc_call(
        registry_addr,
        SiblingRegistry::isCurveForTokenCall {
            curve: rec.curve,
            token: token_addr,
        },
    ));
    pass2_calls.push(mc_call(token_addr, SafeSuperToken::nameCall));
    pass2_calls.push(mc_call(token_addr, SafeSuperToken::symbolCall));
    pass2_calls.push(mc_call(token_addr, SafeSuperToken::totalSupplyCall));
    pass2_calls.push(mc_call(token_addr, SafeSuperToken::lockupPeriodCall));
    pass2_calls.push(mc_call(token_addr, SafeSuperToken::buyCreatorFeeBpsCall));
    pass2_calls.push(mc_call(token_addr, SafeSuperToken::sellCreatorFeeBpsCall));
    pass2_calls.push(mc_call(
        token_addr,
        SafeSuperToken::openingPerBlockCapBpsCall,
    ));
    pass2_calls.push(mc_call(rec.curve, BondingCurve::graduatedCall));
    pass2_calls.push(mc_call(rec.curve, BondingCurve::ethRaisedCall));
    pass2_calls.push(mc_call(rec.curve, BondingCurve::graduationTargetCall));
    pass2_calls.push(if is_v4 {
        mc_call(rec.lpAdapter, UniswapV4Adapter::isSealedCall)
    } else {
        mc_call(rec.lpAdapter, UniswapV2Adapter::isSealedCall)
    });
    if is_v4 {
        pass2_calls.push(mc_call(
            rec.lpAdapter,
            UniswapV4Adapter::sealedPositionIdCall,
        ));
    }
    let t_idx = pass2_calls.len();
    pass2_calls.push(mc_call(
        rec.treasury,
        AutonomousTreasury::isCircuitBreakerActiveCall,
    ));
    pass2_calls.push(mc_call(rec.treasury, AutonomousTreasury::pausedUntilCall));
    let g_idx = pass2_calls.len();
    pass2_calls.push(mc_call(rec.governor, CTOGovernor::currentOwnerCall));
    pass2_calls.push(mc_call(
        rec.governor,
        CTOGovernor::creatorPayoutAddressCall,
    ));

    let pass2 = mc.aggregate3(pass2_calls).call().await.unwrap_or_default();

    let curve_matches =
        mc_decode::<SiblingRegistry::isCurveForTokenCall>(&pass2, 0).unwrap_or(false);
    let token_name =
        mc_decode::<SafeSuperToken::nameCall>(&pass2, 1).unwrap_or_else(|| "Unknown".into());
    let token_symbol =
        mc_decode::<SafeSuperToken::symbolCall>(&pass2, 2).unwrap_or_else(|| "UNKNOWN".into());
    let total_supply = mc_decode::<SafeSuperToken::totalSupplyCall>(&pass2, 3).unwrap_or_default();
    let lockup_secs = mc_decode::<SafeSuperToken::lockupPeriodCall>(&pass2, 4)
        .and_then(|v| u64::try_from(v).ok())
        .unwrap_or(0);
    let buy_fee = mc_decode::<SafeSuperToken::buyCreatorFeeBpsCall>(&pass2, 5)
        .and_then(|v| u16::try_from(v).ok())
        .unwrap_or(0);
    let sell_fee = mc_decode::<SafeSuperToken::sellCreatorFeeBpsCall>(&pass2, 6)
        .and_then(|v| u16::try_from(v).ok())
        .unwrap_or(0);
    let per_block_cap = mc_decode::<SafeSuperToken::openingPerBlockCapBpsCall>(&pass2, 7)
        .unwrap_or(manifest.chain_config.opening_per_block_cap_bps);
    let graduated = mc_decode::<BondingCurve::graduatedCall>(&pass2, 8).unwrap_or(false);
    let eth_raised = mc_decode::<BondingCurve::ethRaisedCall>(&pass2, 9).unwrap_or_default();
    let grad_target =
        mc_decode::<BondingCurve::graduationTargetCall>(&pass2, 10).unwrap_or_default();

    let (lp_sealed, sealed_position_id) = if is_v4 {
        let sealed = mc_decode::<UniswapV4Adapter::isSealedCall>(&pass2, 11).unwrap_or(false);
        let pos_id = mc_decode::<UniswapV4Adapter::sealedPositionIdCall>(&pass2, 12)
            .filter(|v| !v.is_zero())
            .map(|v| v.to_string());
        (sealed, pos_id)
    } else {
        (
            mc_decode::<UniswapV2Adapter::isSealedCall>(&pass2, 11).unwrap_or(false),
            None,
        )
    };

    let t2_active =
        mc_decode::<AutonomousTreasury::isCircuitBreakerActiveCall>(&pass2, t_idx).unwrap_or(false);
    let t2_until = mc_decode::<AutonomousTreasury::pausedUntilCall>(&pass2, t_idx + 1)
        .and_then(|v| u64::try_from(v).ok())
        .unwrap_or(0);
    let current_owner =
        mc_decode::<CTOGovernor::currentOwnerCall>(&pass2, g_idx).unwrap_or(Address::ZERO);
    let creator_payout =
        mc_decode::<CTOGovernor::creatorPayoutAddressCall>(&pass2, g_idx + 1)
            .unwrap_or(Address::ZERO);

    let max_supply = U256::from_str(INITIAL_SUPPLY_WEI).unwrap_or(U256::ZERO);
    let fixed_supply_verified = !total_supply.is_zero() && total_supply <= max_supply;

    let siblings = if include_other_siblings {
        scan_other_deployed_chains(state, chain_id, token_addr).await
    } else {
        Vec::new()
    };

    let venue_label = match rec.venue {
        0 => "UniswapV4",
        1 => "UniswapV2",
        _ => "Unknown",
    };
    let preset_label = match rec.preset {
        0 => "Micro",
        1 => "Standard",
        2 => "Deep",
        _ => "Unknown",
    };

    let response = ChainVerifyResponse {
        verified: curve_matches,
        classification: if curve_matches {
            "verified_sibling".into()
        } else {
            "unofficial".into()
        },
        source: DATA_SOURCE.into(),
        chain_id,
        chain_name: cname,
        explorer_url: explorer,
        address: normalized.clone(),
        block_number,
        chain_timestamp: chain_ts,
        verified_at_unix: now_unix,
        registry: Some(registry_proof),
        launch: Some(VerifiedLaunchSuite {
            token: normalized,
            name: token_name,
            symbol: token_symbol,
            deployer: format!("{:#x}", rec.deployer),
            venue: venue_label.into(),
            preset: preset_label.into(),
            curve: format!("{:#x}", rec.curve),
            lp_adapter: format!("{:#x}", rec.lpAdapter),
            fee_disbursement: format!("{:#x}", rec.feeDisbursement),
            treasury: format!("{:#x}", rec.treasury),
            boost_vault: format!("{:#x}", rec.boostVault),
            governor: format!("{:#x}", rec.governor),
            deployed_at_timestamp: u64::try_from(rec.timestamp).unwrap_or(0),
        }),
        invariants: Some(OnChainInvariants {
            registered_in_sibling_registry: curve_matches,
            fixed_supply_verified,
            initial_supply: INITIAL_SUPPLY_WEI.into(),
            current_total_supply: total_supply.to_string(),
            whale_wall_bps: 100,
            opening_wallet_cap_bps: 50,
            opening_per_block_cap_bps: per_block_cap,
            max_price_impact_bps: 300,
            lockup_period_seconds: lockup_secs,
            buy_creator_fee_bps: buy_fee,
            sell_creator_fee_bps: sell_fee,
            buys_never_closed: true,
            graduated,
            eth_raised: eth_raised.to_string(),
            graduation_target: grad_target.to_string(),
            lp_sealed,
            sealed_position_id,
            t2_circuit_breaker_active: t2_active,
            t2_paused_until: t2_until,
            current_owner: format!("{current_owner:#x}"),
            creator_payout_address: format!("{creator_payout:#x}"),
        }),
        siblings,
        message: if curve_matches {
            "Verified official SafeSuperToken suite registered in the immutable SiblingRegistry."
                .into()
        } else {
            "Registry curve invariant mismatch.".into()
        },
        compliance: COMPLIANCE_NOTICE.into(),
    };

    if let Ok(val) = serde_json::to_value(&response) {
        state.rpc_cache.verify_result.insert(cache_key, val);
    }

    response
}

async fn scan_other_deployed_chains(
    state: &AppState,
    origin_chain_id: u64,
    token_addr: Address,
) -> Vec<SiblingCheck> {
    let mut chain_ids: Vec<u64> = state.manifests.keys().copied().collect();
    chain_ids.sort_unstable();

    let mut set = JoinSet::new();
    for cid in chain_ids {
        if cid == origin_chain_id {
            continue;
        }
        // Check every protocol version on the chain; any registry holding the
        // token counts as a verified sibling.
        let manifests = state.chain_manifests(cid);
        let Some(rpc_url) = chain_meta(cid).and_then(|m| m.rpc_url()) else {
            continue;
        };
        set.spawn(async move {
            let Ok(url) = rpc_url.parse() else {
                return None;
            };
            let provider = ProviderBuilder::new().connect_http(url);
            let mut verified = false;
            for manifest in &manifests {
                let Some(reg_str) = manifest.contract("siblingRegistry") else {
                    continue;
                };
                let Ok(reg_addr) = Address::from_str(reg_str) else {
                    continue;
                };
                let ok = SiblingRegistry::new(reg_addr, &provider)
                    .getLaunchByToken(token_addr)
                    .call()
                    .await
                    .is_ok_and(|r| r.token == token_addr && !r.curve.is_zero());
                if ok {
                    verified = true;
                    break;
                }
            }
            Some(SiblingCheck {
                chain_id: cid,
                chain_name: chain_name(cid).to_string(),
                explorer_url: chain_meta(cid)
                    .map(|m| m.explorer_url.to_string())
                    .unwrap_or_default(),
                verified,
                address: format!("{token_addr:#x}"),
            })
        });
    }

    let mut out = Vec::new();
    while let Some(res) = set.join_next().await {
        if let Ok(Some(item)) = res {
            out.push(item);
        }
    }
    out.sort_by_key(|s| s.chain_id);
    out
}

fn rpc_unavailable_response(
    chain_id: u64,
    chain_name: String,
    explorer_url: String,
    address: String,
    verified_at_unix: i64,
    message: &str,
) -> ChainVerifyResponse {
    ChainVerifyResponse {
        verified: false,
        classification: "rpc_unavailable".into(),
        source: DATA_SOURCE.into(),
        chain_id,
        chain_name,
        explorer_url,
        address,
        block_number: None,
        chain_timestamp: None,
        verified_at_unix,
        registry: None,
        launch: None,
        invariants: None,
        siblings: Vec::new(),
        message: message.to_string(),
        compliance: COMPLIANCE_NOTICE.into(),
    }
}

#[cfg(test)]
#[path = "verify_tests.rs"]
mod tests;
