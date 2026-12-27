// apps/api/src/indexer/handlers.rs
//! Typed Alloy log decoders and persistence handlers for protocol singletons and launch suites.

use alloy::primitives::{Address, B256, U256};
use alloy::providers::Provider;
use alloy::rpc::types::Log;
use alloy::sol_types::SolEvent;
use anyhow::Result;
use sea_orm::{ActiveValue, DatabaseConnection};
use serde_json::json;

use crate::abi::{
    AutonomousTreasury, BondingCurve, BoostVault, CTOGovernor, FeeDisbursementContract,
    SafeSuperHook, SiblingRegistry, TokenFactory, UniswapV2Adapter, UniswapV4Adapter,
};
use crate::db::entities::{boost_events, external_siblings, governance_events, liquidity_events};
use crate::db::repo::{self, NewTrade, normalize_hex, u256_to_bigdecimal};
use crate::indexer::worker::hydrate_and_store_launch;
use crate::state::{AppState, StreamEvent};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SuiteRole {
    Curve,
    LpAdapter,
    Fdc,
    Treasury,
    BoostVault,
    Governor,
}

pub fn fmt_addr(addr: Address) -> String {
    format!("{addr:#x}")
}

pub fn fmt_b256(val: B256) -> String {
    format!("{val:#x}")
}

pub fn u256_to_i64(v: U256) -> i64 {
    i64::try_from(v).unwrap_or(i64::MAX)
}

pub async fn handle_singleton_log<P: Provider>(
    state: &AppState,
    provider: &P,
    chain_id: u64,
    registry_addr: Address,
    log: &Log,
) -> Result<()> {
    let Some(db) = state.db.as_ref() else {
        return Ok(());
    };
    let Some(topic0) = log.topic0() else {
        return Ok(());
    };
    let block_num = log.block_number.unwrap_or(0);
    let tx_hash = log.transaction_hash.map(fmt_b256).unwrap_or_default();

    if *topic0 == TokenFactory::TokenLaunched::SIGNATURE_HASH
        && let Ok(decoded) = log.log_decode::<TokenFactory::TokenLaunched>()
    {
        hydrate_and_store_launch(
            state,
            provider,
            chain_id,
            registry_addr,
            decoded.inner.launchId,
            block_num,
        )
        .await?;
    } else if *topic0 == SiblingRegistry::LaunchRegistered::SIGNATURE_HASH
        && let Ok(decoded) = log.log_decode::<SiblingRegistry::LaunchRegistered>()
    {
        hydrate_and_store_launch(
            state,
            provider,
            chain_id,
            registry_addr,
            decoded.inner.launchId,
            block_num,
        )
        .await?;
    } else if *topic0 == SiblingRegistry::ExternalSiblingRecorded::SIGNATURE_HASH
        && let Ok(decoded) = log.log_decode::<SiblingRegistry::ExternalSiblingRecorded>()
    {
        let e = decoded.inner;
        let model = external_siblings::ActiveModel {
            chain_id: ActiveValue::Set(i64::try_from(chain_id)?),
            launch_id: ActiveValue::Set(normalize_hex(&fmt_b256(e.launchId))),
            external_chain_id: ActiveValue::Set(u256_to_i64(e.externalChainId)),
            external_mint: ActiveValue::Set(normalize_hex(&fmt_b256(e.externalMint))),
            tx_hash: ActiveValue::Set(normalize_hex(&tx_hash)),
            block_number: ActiveValue::Set(i64::try_from(block_num)?),
        };
        repo::insert_external_sibling(db, model).await?;
    } else if *topic0 == SafeSuperHook::PoolRegistered::SIGNATURE_HASH
        && let Ok(decoded) = log.log_decode::<SafeSuperHook::PoolRegistered>()
    {
        let e = decoded.inner;
        let token_hex = normalize_hex(&fmt_addr(e.token));
        let pool_hex = normalize_hex(&fmt_b256(e.poolId));
        repo::set_launch_v4_pool(db, i64::try_from(chain_id)?, &token_hex, &pool_hex).await?;
        state
            .events
            .publish(StreamEvent {
                event_type: "pool_registered".into(),
                chain_id,
                token: Some(token_hex),
                tx_hash: Some(tx_hash),
                block_number: block_num,
                payload: json!({ "poolId": pool_hex }),
            })
            .await;
    }
    Ok(())
}

#[allow(clippy::too_many_arguments)]
pub async fn handle_suite_log<P: Provider>(
    state: &AppState,
    provider: &P,
    chain_id: u64,
    token: &str,
    role: SuiteRole,
    curve_addr: Address,
    log: &Log,
    resolved_block_ts: u64,
) -> Result<()> {
    let Some(topic0) = log.topic0() else {
        return Ok(());
    };
    let meta = LogMeta {
        chain_id,
        chain_id_i64: i64::try_from(chain_id)?,
        token,
        block_num: log.block_number.unwrap_or(0),
        block_num_i64: i64::try_from(log.block_number.unwrap_or(0))?,
        log_index: i64::try_from(log.log_index.unwrap_or(0))?,
        block_ts: i64::try_from(resolved_block_ts)?,
        tx_hash: normalize_hex(&log.transaction_hash.map(fmt_b256).unwrap_or_default()),
    };

    match role {
        SuiteRole::Curve => {
            handle_curve_log(state, provider, curve_addr, &meta, topic0, log).await?
        }
        SuiteRole::LpAdapter => handle_adapter_log(state, &meta, topic0, log).await?,
        SuiteRole::Fdc => handle_fdc_log(state, &meta, topic0, log).await?,
        SuiteRole::Treasury => handle_treasury_log(state, &meta, topic0, log).await?,
        SuiteRole::BoostVault => handle_boost_log(state, &meta, topic0, log).await?,
        SuiteRole::Governor => handle_gov_log(state, &meta, topic0, log).await?,
    }
    Ok(())
}

struct LogMeta<'a> {
    chain_id: u64,
    chain_id_i64: i64,
    token: &'a str,
    block_num: u64,
    block_num_i64: i64,
    log_index: i64,
    block_ts: i64,
    tx_hash: String,
}

async fn handle_curve_log<P: Provider>(
    state: &AppState,
    provider: &P,
    curve_addr: Address,
    meta: &LogMeta<'_>,
    topic0: &B256,
    log: &Log,
) -> Result<()> {
    let Some(db) = state.db.as_ref() else {
        return Ok(());
    };
    if *topic0 == BondingCurve::BuyExecuted::SIGNATURE_HASH
        && let Ok(d) = log.log_decode::<BondingCurve::BuyExecuted>()
    {
        let e = d.inner;
        let trader = fmt_addr(e.buyer);
        let inserted = repo::record_trade_and_update_stats(
            db,
            NewTrade {
                chain_id: meta.chain_id_i64,
                token: meta.token,
                side: "buy",
                trader: &trader,
                eth_amount: u256_to_bigdecimal(e.ethIn),
                token_amount: u256_to_bigdecimal(e.tokensOut),
                impact_bps: u256_to_i64(e.impactBps),
                tx_hash: &meta.tx_hash,
                log_index: meta.log_index,
                block_number: meta.block_num_i64,
                block_timestamp: meta.block_ts,
            },
        )
        .await?;
        refresh_curve_eth_raised(db, provider, curve_addr, meta).await?;
        if inserted {
            state
                .events
                .publish(StreamEvent {
                    event_type: "trade".into(),
                    chain_id: meta.chain_id,
                    token: Some(meta.token.to_string()),
                    tx_hash: Some(meta.tx_hash.clone()),
                    block_number: meta.block_num,
                    payload: json!({
                        "side": "buy",
                        "trader": trader,
                        "ethAmount": e.ethIn.to_string(),
                        "tokenAmount": e.tokensOut.to_string(),
                        "impactBps": e.impactBps.to_string(),
                    }),
                })
                .await;
        }
    } else if *topic0 == BondingCurve::SellExecuted::SIGNATURE_HASH
        && let Ok(d) = log.log_decode::<BondingCurve::SellExecuted>()
    {
        let e = d.inner;
        let trader = fmt_addr(e.seller);
        let inserted = repo::record_trade_and_update_stats(
            db,
            NewTrade {
                chain_id: meta.chain_id_i64,
                token: meta.token,
                side: "sell",
                trader: &trader,
                eth_amount: u256_to_bigdecimal(e.ethOut),
                token_amount: u256_to_bigdecimal(e.tokensIn),
                impact_bps: u256_to_i64(e.impactBps),
                tx_hash: &meta.tx_hash,
                log_index: meta.log_index,
                block_number: meta.block_num_i64,
                block_timestamp: meta.block_ts,
            },
        )
        .await?;
        refresh_curve_eth_raised(db, provider, curve_addr, meta).await?;
        if inserted {
            state
                .events
                .publish(StreamEvent {
                    event_type: "trade".into(),
                    chain_id: meta.chain_id,
                    token: Some(meta.token.to_string()),
                    tx_hash: Some(meta.tx_hash.clone()),
                    block_number: meta.block_num,
                    payload: json!({
                        "side": "sell",
                        "trader": trader,
                        "ethAmount": e.ethOut.to_string(),
                        "tokenAmount": e.tokensIn.to_string(),
                        "impactBps": e.impactBps.to_string(),
                    }),
                })
                .await;
        }
    } else if *topic0 == BondingCurve::Graduated::SIGNATURE_HASH
        && let Ok(d) = log.log_decode::<BondingCurve::Graduated>()
    {
        let e = d.inner;
        repo::mark_launch_graduated(
            db,
            meta.chain_id_i64,
            meta.token,
            meta.block_ts,
            u256_to_bigdecimal(e.ethRaised),
            None,
            None,
        )
        .await?;
        state
            .events
            .publish(StreamEvent {
                event_type: "graduated".into(),
                chain_id: meta.chain_id,
                token: Some(meta.token.to_string()),
                tx_hash: Some(meta.tx_hash.clone()),
                block_number: meta.block_num,
                payload: json!({
                    "ethRaised": e.ethRaised.to_string(),
                    "sqrtPriceX96": e.sqrtPriceX96.to_string(),
                }),
            })
            .await;
    }
    Ok(())
}

/// Reads the authoritative eth_raised from the bonding curve and persists it.
/// The curve burns 0.30% directly on trades, so accumulated off-chain totals
/// drift; a failed read is skipped and retried on the next poll.
async fn refresh_curve_eth_raised<P: Provider>(
    db: &DatabaseConnection,
    provider: &P,
    curve_addr: Address,
    meta: &LogMeta<'_>,
) -> Result<()> {
    if let Ok(raised) = BondingCurve::new(curve_addr, provider).ethRaised().call().await {
        repo::set_launch_eth_raised(
            db,
            meta.chain_id_i64,
            meta.token,
            u256_to_bigdecimal(raised),
        )
        .await?;
    }
    Ok(())
}

async fn handle_adapter_log(
    state: &AppState,
    meta: &LogMeta<'_>,
    topic0: &B256,
    log: &Log,
) -> Result<()> {
    if *topic0 == UniswapV4Adapter::PositionSealed::SIGNATURE_HASH
        && let Ok(d) = log.log_decode::<UniswapV4Adapter::PositionSealed>()
    {
        let e = d.inner;
        store_liq(
            state,
            meta,
            "v4_adapter",
            "PositionSealed",
            json!({ "positionId": e.positionId.to_string(), "liquidity": e.liquidity.to_string() }),
        )
        .await?;
    } else if *topic0 == UniswapV2Adapter::PairSealed::SIGNATURE_HASH
        && let Ok(d) = log.log_decode::<UniswapV2Adapter::PairSealed>()
    {
        let e = d.inner;
        let pair_hex = normalize_hex(&fmt_addr(e.pair));
        if let Some(db) = state.db.as_ref() {
            repo::set_launch_v2_pair(db, meta.chain_id_i64, meta.token, &pair_hex).await?;
        }
        store_liq(
            state,
            meta,
            "v2_adapter",
            "PairSealed",
            json!({ "pair": pair_hex, "burnedLp": e.burnedLp.to_string() }),
        )
        .await?;
    } else if *topic0 == UniswapV2Adapter::EscrowedFeesClaimed::SIGNATURE_HASH
        && let Ok(d) = log.log_decode::<UniswapV2Adapter::EscrowedFeesClaimed>()
    {
        let e = d.inner;
        store_liq(
            state,
            meta,
            "v2_adapter",
            "EscrowedFeesClaimed",
            json!({
                "tokensSwapped": e.tokensSwapped.to_string(),
                "ethDistributed": e.ethDistributed.to_string(),
            }),
        )
        .await?;
    }
    Ok(())
}

async fn handle_fdc_log(
    state: &AppState,
    meta: &LogMeta<'_>,
    topic0: &B256,
    log: &Log,
) -> Result<()> {
    if *topic0 == FeeDisbursementContract::FeesCollected::SIGNATURE_HASH
        && let Ok(d) = log.log_decode::<FeeDisbursementContract::FeesCollected>()
    {
        let e = d.inner;
        store_liq(
            state,
            meta,
            "fdc",
            "FeesCollected",
            json!({
                "ethToCreator": e.ethToCreator.to_string(),
                "ethToPol": e.ethToPol.to_string(),
                "tokenToPol": e.tokenToPol.to_string(),
            }),
        )
        .await?;
    } else if *topic0 == FeeDisbursementContract::SealedLiquidityAdded::SIGNATURE_HASH
        && let Ok(d) = log.log_decode::<FeeDisbursementContract::SealedLiquidityAdded>()
    {
        let e = d.inner;
        store_liq(
            state,
            meta,
            "fdc",
            "SealedLiquidityAdded",
            json!({
                "ethAdded": e.ethAdded.to_string(),
                "tokensAdded": e.tokensAdded.to_string(),
                "liquidityAdded": e.liquidityAdded.to_string(),
            }),
        )
        .await?;
    } else if *topic0 == FeeDisbursementContract::PolFromTreasury::SIGNATURE_HASH
        && let Ok(d) = log.log_decode::<FeeDisbursementContract::PolFromTreasury>()
    {
        store_liq(
            state,
            meta,
            "fdc",
            "PolFromTreasury",
            json!({ "ethAmount": d.inner.ethAmount.to_string() }),
        )
        .await?;
    } else if *topic0 == FeeDisbursementContract::GraduationRecorded::SIGNATURE_HASH
        && let Ok(d) = log.log_decode::<FeeDisbursementContract::GraduationRecorded>()
    {
        store_liq(
            state,
            meta,
            "fdc",
            "GraduationRecorded",
            json!({ "timestamp": d.inner.timestamp.to_string() }),
        )
        .await?;
    }
    Ok(())
}

async fn handle_treasury_log(
    state: &AppState,
    meta: &LogMeta<'_>,
    topic0: &B256,
    log: &Log,
) -> Result<()> {
    if *topic0 == AutonomousTreasury::TreasuryActionExecuted::SIGNATURE_HASH
        && let Ok(d) = log.log_decode::<AutonomousTreasury::TreasuryActionExecuted>()
    {
        let e = d.inner;
        store_liq(
            state,
            meta,
            "treasury",
            "TreasuryActionExecuted",
            json!({
                "ethSpent": e.ethSpent.to_string(),
                "tokensBurned": e.tokensBurned.to_string(),
                "ethToLp": e.ethToLp.to_string(),
            }),
        )
        .await?;
    } else if *topic0 == AutonomousTreasury::CircuitBreakerLatched::SIGNATURE_HASH
        && let Ok(d) = log.log_decode::<AutonomousTreasury::CircuitBreakerLatched>()
    {
        store_liq(
            state,
            meta,
            "treasury",
            "CircuitBreakerLatched",
            json!({ "pausedUntil": d.inner.pausedUntil.to_string() }),
        )
        .await?;
    }
    Ok(())
}

async fn store_liq(
    state: &AppState,
    meta: &LogMeta<'_>,
    source: &str,
    event_type: &str,
    payload: serde_json::Value,
) -> Result<()> {
    let Some(db) = state.db.as_ref() else {
        return Ok(());
    };
    let model = liquidity_events::ActiveModel {
        id: ActiveValue::NotSet,
        chain_id: ActiveValue::Set(meta.chain_id_i64),
        token: ActiveValue::Set(meta.token.to_string()),
        source: ActiveValue::Set(source.to_string()),
        event_type: ActiveValue::Set(event_type.to_string()),
        payload: ActiveValue::Set(payload.clone()),
        tx_hash: ActiveValue::Set(meta.tx_hash.clone()),
        log_index: ActiveValue::Set(meta.log_index),
        block_number: ActiveValue::Set(meta.block_num_i64),
        block_timestamp: ActiveValue::Set(meta.block_ts),
    };
    if repo::insert_liquidity_event(db, model).await? {
        state
            .events
            .publish(StreamEvent {
                event_type: event_type.to_string(),
                chain_id: meta.chain_id,
                token: Some(meta.token.to_string()),
                tx_hash: Some(meta.tx_hash.clone()),
                block_number: meta.block_num,
                payload,
            })
            .await;
    }
    Ok(())
}

async fn handle_boost_log(
    state: &AppState,
    meta: &LogMeta<'_>,
    topic0: &B256,
    log: &Log,
) -> Result<()> {
    let Some(db) = state.db.as_ref() else {
        return Ok(());
    };
    let parsed = if *topic0 == BoostVault::HolderBoostCommitted::SIGNATURE_HASH {
        log.log_decode::<BoostVault::HolderBoostCommitted>()
            .ok()
            .map(|d| {
                let e = d.inner;
                (
                    "HolderBoostCommitted",
                    Some(normalize_hex(&fmt_addr(e.holder))),
                    Some(u256_to_i64(e.epochId)),
                    None,
                    json!({ "holder": fmt_addr(e.holder), "epochId": e.epochId.to_string(), "commitHash": fmt_b256(e.commitHash) }),
                )
            })
    } else if *topic0 == BoostVault::HolderBoostRevealed::SIGNATURE_HASH {
        log.log_decode::<BoostVault::HolderBoostRevealed>()
            .ok()
            .map(|d| {
                let e = d.inner;
                (
                    "HolderBoostRevealed",
                    Some(normalize_hex(&fmt_addr(e.holder))),
                    Some(u256_to_i64(e.epochId)),
                    Some(u256_to_bigdecimal(e.amount)),
                    json!({ "holder": fmt_addr(e.holder), "epochId": e.epochId.to_string(), "amount": e.amount.to_string() }),
                )
            })
    } else if *topic0 == BoostVault::CohortForfeited::SIGNATURE_HASH {
        log.log_decode::<BoostVault::CohortForfeited>().ok().map(|d| {
            let e = d.inner;
            (
                "CohortForfeited",
                Some(normalize_hex(&fmt_addr(e.holder))),
                Some(u256_to_i64(e.epochId)),
                Some(u256_to_bigdecimal(e.amount)),
                json!({ "holder": fmt_addr(e.holder), "epochId": e.epochId.to_string(), "amount": e.amount.to_string() }),
            )
        })
    } else if *topic0 == BoostVault::EpochSwept::SIGNATURE_HASH {
        log.log_decode::<BoostVault::EpochSwept>().ok().map(|d| {
            let e = d.inner;
            (
                "EpochSwept",
                None,
                Some(u256_to_i64(e.epochId)),
                Some(u256_to_bigdecimal(e.amount)),
                json!({ "epochId": e.epochId.to_string(), "amount": e.amount.to_string() }),
            )
        })
    } else if *topic0 == BoostVault::CreatorUpdatePosted::SIGNATURE_HASH {
        log.log_decode::<BoostVault::CreatorUpdatePosted>()
            .ok()
            .map(|d| {
                let e = d.inner;
                (
                    "CreatorUpdatePosted",
                    Some(normalize_hex(&fmt_addr(e.creator))),
                    None,
                    None,
                    json!({ "creator": fmt_addr(e.creator), "contentHash": fmt_b256(e.contentHash) }),
                )
            })
    } else if *topic0 == BoostVault::CreatorBonusVested::SIGNATURE_HASH {
        log.log_decode::<BoostVault::CreatorBonusVested>()
            .ok()
            .map(|d| {
                let e = d.inner;
                (
                    "CreatorBonusVested",
                    None,
                    Some(u256_to_i64(e.quarterIndex)),
                    Some(u256_to_bigdecimal(e.amount)),
                    json!({ "quarterIndex": e.quarterIndex.to_string(), "amount": e.amount.to_string() }),
                )
            })
    } else {
        None
    };

    if let Some((event_type, actor, epoch_or_quarter, amount, payload)) = parsed {
        let model = boost_events::ActiveModel {
            id: ActiveValue::NotSet,
            chain_id: ActiveValue::Set(meta.chain_id_i64),
            token: ActiveValue::Set(meta.token.to_string()),
            event_type: ActiveValue::Set(event_type.to_string()),
            actor: ActiveValue::Set(actor),
            epoch_or_quarter: ActiveValue::Set(epoch_or_quarter),
            amount: ActiveValue::Set(amount),
            payload: ActiveValue::Set(payload.clone()),
            tx_hash: ActiveValue::Set(meta.tx_hash.clone()),
            log_index: ActiveValue::Set(meta.log_index),
            block_number: ActiveValue::Set(meta.block_num_i64),
            block_timestamp: ActiveValue::Set(meta.block_ts),
        };
        if repo::insert_boost_event(db, model).await? {
            state
                .events
                .publish(StreamEvent {
                    event_type: event_type.to_string(),
                    chain_id: meta.chain_id,
                    token: Some(meta.token.to_string()),
                    tx_hash: Some(meta.tx_hash.clone()),
                    block_number: meta.block_num,
                    payload,
                })
                .await;
        }
    }
    Ok(())
}

async fn handle_gov_log(
    state: &AppState,
    meta: &LogMeta<'_>,
    topic0: &B256,
    log: &Log,
) -> Result<()> {
    let Some(db) = state.db.as_ref() else {
        return Ok(());
    };
    let parsed = if *topic0 == CTOGovernor::ProposalCreated::SIGNATURE_HASH {
        log.log_decode::<CTOGovernor::ProposalCreated>().ok().map(|d| {
            let e = d.inner;
            (
                "ProposalCreated",
                Some(u256_to_i64(e.proposalId)),
                Some(normalize_hex(&fmt_addr(e.candidate))),
                json!({ "proposalId": e.proposalId.to_string(), "candidate": fmt_addr(e.candidate), "snapshotTs": e.snapshotTs.to_string() }),
            )
        })
    } else if *topic0 == CTOGovernor::VoteCast::SIGNATURE_HASH {
        log.log_decode::<CTOGovernor::VoteCast>().ok().map(|d| {
            let e = d.inner;
            (
                "VoteCast",
                Some(u256_to_i64(e.proposalId)),
                Some(normalize_hex(&fmt_addr(e.voter))),
                json!({ "proposalId": e.proposalId.to_string(), "voter": fmt_addr(e.voter), "support": e.support, "weight": e.weight.to_string() }),
            )
        })
    } else if *topic0 == CTOGovernor::ProposalExecuted::SIGNATURE_HASH {
        log.log_decode::<CTOGovernor::ProposalExecuted>()
            .ok()
            .map(|d| {
                let e = d.inner;
                (
                    "ProposalExecuted",
                    Some(u256_to_i64(e.proposalId)),
                    Some(normalize_hex(&fmt_addr(e.newOwner))),
                    json!({ "proposalId": e.proposalId.to_string(), "newOwner": fmt_addr(e.newOwner) }),
                )
            })
    } else if *topic0 == CTOGovernor::PayoutUpdateQueued::SIGNATURE_HASH {
        log.log_decode::<CTOGovernor::PayoutUpdateQueued>()
            .ok()
            .map(|d| {
                let e = d.inner;
                (
                    "PayoutUpdateQueued",
                    None,
                    Some(normalize_hex(&fmt_addr(e.newAddress))),
                    json!({ "newAddress": fmt_addr(e.newAddress), "executeAfter": e.executeAfter.to_string() }),
                )
            })
    } else if *topic0 == CTOGovernor::PayoutUpdateExecuted::SIGNATURE_HASH {
        log.log_decode::<CTOGovernor::PayoutUpdateExecuted>()
            .ok()
            .map(|d| {
                let e = d.inner;
                (
                    "PayoutUpdateExecuted",
                    None,
                    Some(normalize_hex(&fmt_addr(e.newAddress))),
                    json!({ "newAddress": fmt_addr(e.newAddress) }),
                )
            })
    } else {
        None
    };

    if let Some((event_type, proposal_id, actor, payload)) = parsed {
        let model = governance_events::ActiveModel {
            id: ActiveValue::NotSet,
            chain_id: ActiveValue::Set(meta.chain_id_i64),
            token: ActiveValue::Set(meta.token.to_string()),
            event_type: ActiveValue::Set(event_type.to_string()),
            proposal_id: ActiveValue::Set(proposal_id),
            actor: ActiveValue::Set(actor),
            payload: ActiveValue::Set(payload.clone()),
            tx_hash: ActiveValue::Set(meta.tx_hash.clone()),
            log_index: ActiveValue::Set(meta.log_index),
            block_number: ActiveValue::Set(meta.block_num_i64),
            block_timestamp: ActiveValue::Set(meta.block_ts),
        };
        if repo::insert_governance_event(db, model).await? {
            state
                .events
                .publish(StreamEvent {
                    event_type: event_type.to_string(),
                    chain_id: meta.chain_id,
                    token: Some(meta.token.to_string()),
                    tx_hash: Some(meta.tx_hash.clone()),
                    block_number: meta.block_num,
                    payload,
                })
                .await;
        }
    }
    Ok(())
}
