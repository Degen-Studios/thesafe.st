// apps/api/src/db/repo.rs
//! Database bootstrap and typed SeaORM repository queries for TheSafe.st v1.

use std::str::FromStr;

use alloy::primitives::U256;
use anyhow::{Context, Result};
use chrono::Utc;
use sea_orm::sea_query::{Expr, OnConflict};
use sea_orm::prelude::BigDecimal;
use sea_orm::{
    ActiveValue, ColumnTrait, ConnectionTrait, DatabaseConnection, EntityTrait, ExprTrait,
    QueryFilter, QueryOrder, QuerySelect, TransactionTrait,
};

use crate::config::ChainManifest;
use crate::db::entities::{
    boost_events, creator_updates, external_siblings, governance_events, launches,
    liquidity_events, protocol_deployments, trades,
};

const SCHEMA_SQL: &str = include_str!("../../../../infrastructure/init-db.sql");

#[derive(Debug, Clone, Default)]
pub struct LaunchFilter {
    pub chain_id: Option<i64>,
    pub venue: Option<i16>,
    pub graduated: Option<bool>,
    pub sort: Option<String>,
    pub limit: u64,
    pub offset: u64,
}

pub fn u256_to_bigdecimal(val: U256) -> BigDecimal {
    BigDecimal::from_str(&val.to_string()).unwrap_or_else(|_| BigDecimal::from(0))
}

pub fn normalize_hex(input: &str) -> String {
    input.trim().to_ascii_lowercase()
}

/// Applies the idempotent DDL in infrastructure/init-db.sql on startup.
pub async fn bootstrap_schema(db: &DatabaseConnection) -> Result<()> {
    for raw in SCHEMA_SQL.split(';') {
        let cleaned: String = raw
            .lines()
            .filter(|line| !line.trim_start().starts_with("--"))
            .collect::<Vec<_>>()
            .join("\n");
        let stmt = cleaned.trim();
        if stmt.is_empty() {
            continue;
        }
        db.execute_unprepared(stmt)
            .await
            .with_context(|| format!("failed executing schema statement: {stmt}"))?;
    }
    Ok(())
}

/// Inserts or updates a chain's protocol deployment metadata without resetting last_indexed_block.
pub async fn upsert_deployment(
    db: &DatabaseConnection,
    manifest: &ChainManifest,
    chain_name: &str,
) -> Result<()> {
    let deployed_block = i64::try_from(manifest.deployed_at_block).unwrap_or(0);
    let initial_indexed = deployed_block.saturating_sub(1);
    let now = Utc::now().fixed_offset();

    let model = protocol_deployments::ActiveModel {
        chain_id: ActiveValue::Set(i64::try_from(manifest.chain_id)?),
        chain_name: ActiveValue::Set(chain_name.to_string()),
        token_factory: ActiveValue::Set(normalize_hex(manifest.required_contract("tokenFactory")?)),
        sibling_registry: ActiveValue::Set(normalize_hex(
            manifest.required_contract("siblingRegistry")?,
        )),
        safe_super_hook: ActiveValue::Set(normalize_hex(
            manifest.required_contract("safeSuperHook")?,
        )),
        platform_treasury: ActiveValue::Set(normalize_hex(&manifest.platform_treasury)),
        pool_manager: ActiveValue::Set(normalize_hex(&manifest.chain_config.pool_manager)),
        position_manager: ActiveValue::Set(normalize_hex(&manifest.chain_config.position_manager)),
        v2_factory: ActiveValue::Set(normalize_hex(&manifest.chain_config.v2_factory)),
        v2_router: ActiveValue::Set(normalize_hex(&manifest.chain_config.v2_router)),
        weth: ActiveValue::Set(normalize_hex(&manifest.chain_config.weth)),
        deployed_at_block: ActiveValue::Set(deployed_block),
        last_indexed_block: ActiveValue::Set(initial_indexed),
        updated_at: ActiveValue::Set(now),
    };

    protocol_deployments::Entity::insert(model)
        .on_conflict(
            OnConflict::column(protocol_deployments::Column::ChainId)
                .update_columns([
                    protocol_deployments::Column::ChainName,
                    protocol_deployments::Column::TokenFactory,
                    protocol_deployments::Column::SiblingRegistry,
                    protocol_deployments::Column::SafeSuperHook,
                    protocol_deployments::Column::PlatformTreasury,
                    protocol_deployments::Column::PoolManager,
                    protocol_deployments::Column::PositionManager,
                    protocol_deployments::Column::V2Factory,
                    protocol_deployments::Column::V2Router,
                    protocol_deployments::Column::Weth,
                    protocol_deployments::Column::DeployedAtBlock,
                    protocol_deployments::Column::UpdatedAt,
                ])
                .to_owned(),
        )
        .exec(db)
        .await?;
    Ok(())
}

pub async fn list_deployments(db: &DatabaseConnection) -> Result<Vec<protocol_deployments::Model>> {
    Ok(protocol_deployments::Entity::find()
        .order_by_asc(protocol_deployments::Column::ChainId)
        .all(db)
        .await?)
}

pub async fn get_last_indexed_block(db: &DatabaseConnection, chain_id: i64) -> Result<Option<i64>> {
    let row = protocol_deployments::Entity::find_by_id(chain_id).one(db).await?;
    Ok(row.map(|r| r.last_indexed_block))
}

pub async fn update_last_indexed_block(
    db: &DatabaseConnection,
    chain_id: i64,
    block_number: i64,
) -> Result<()> {
    protocol_deployments::Entity::update_many()
        .col_expr(
            protocol_deployments::Column::LastIndexedBlock,
            Expr::value(block_number),
        )
        .col_expr(
            protocol_deployments::Column::UpdatedAt,
            Expr::value(Utc::now().fixed_offset()),
        )
        .filter(protocol_deployments::Column::ChainId.eq(chain_id))
        .exec(db)
        .await?;
    Ok(())
}

pub async fn upsert_launch(db: &DatabaseConnection, model: launches::ActiveModel) -> Result<()> {
    launches::Entity::insert(model)
        .on_conflict(
            OnConflict::columns([launches::Column::ChainId, launches::Column::LaunchId])
                .do_nothing()
                .to_owned(),
        )
        .try_insert()
        .exec(db)
        .await?;
    Ok(())
}

pub async fn mark_launch_graduated(
    db: &DatabaseConnection,
    chain_id: i64,
    token: &str,
    graduated_at: i64,
    eth_raised: BigDecimal,
    v4_pool_id: Option<String>,
    v2_pair: Option<String>,
) -> Result<()> {
    let mut update = launches::Entity::update_many()
        .col_expr(launches::Column::Graduated, Expr::value(true))
        .col_expr(launches::Column::GraduatedAt, Expr::value(graduated_at))
        .col_expr(launches::Column::EthRaised, Expr::value(eth_raised))
        .filter(launches::Column::ChainId.eq(chain_id))
        .filter(launches::Column::Token.eq(normalize_hex(token)));

    if let Some(pool_id) = v4_pool_id {
        update = update.col_expr(launches::Column::V4PoolId, Expr::value(normalize_hex(&pool_id)));
    }
    if let Some(pair) = v2_pair {
        update = update.col_expr(launches::Column::V2Pair, Expr::value(normalize_hex(&pair)));
    }
    update.exec(db).await?;
    Ok(())
}

pub async fn set_launch_v4_pool(
    db: &DatabaseConnection,
    chain_id: i64,
    token: &str,
    pool_id: &str,
) -> Result<()> {
    launches::Entity::update_many()
        .col_expr(
            launches::Column::V4PoolId,
            Expr::value(normalize_hex(pool_id)),
        )
        .filter(launches::Column::ChainId.eq(chain_id))
        .filter(launches::Column::Token.eq(normalize_hex(token)))
        .exec(db)
        .await?;
    Ok(())
}

pub async fn set_launch_v2_pair(
    db: &DatabaseConnection,
    chain_id: i64,
    token: &str,
    pair: &str,
) -> Result<()> {
    launches::Entity::update_many()
        .col_expr(launches::Column::V2Pair, Expr::value(normalize_hex(pair)))
        .filter(launches::Column::ChainId.eq(chain_id))
        .filter(launches::Column::Token.eq(normalize_hex(token)))
        .exec(db)
        .await?;
    Ok(())
}

/// Parameters for recording a normalized bonding curve or swap trade.
pub struct NewTrade<'a> {
    pub chain_id: i64,
    pub token: &'a str,
    pub side: &'a str,
    pub trader: &'a str,
    pub eth_amount: BigDecimal,
    pub token_amount: BigDecimal,
    pub impact_bps: i64,
    pub tx_hash: &'a str,
    pub log_index: i64,
    pub block_number: i64,
    pub block_timestamp: i64,
}

/// Inserts a trade idempotently; updates launch volume and trade_count only when newly inserted.
/// eth_raised is not accumulated here: the bonding curve applies burns and fees, so the
/// exact on-chain value is read back by the indexer via set_launch_eth_raised.
pub async fn record_trade_and_update_stats(
    db: &DatabaseConnection,
    trade: NewTrade<'_>,
) -> Result<bool> {
    let token_norm = normalize_hex(trade.token);
    let txn = db.begin().await?;

    let active = trades::ActiveModel {
        id: ActiveValue::NotSet,
        chain_id: ActiveValue::Set(trade.chain_id),
        token: ActiveValue::Set(token_norm.clone()),
        side: ActiveValue::Set(trade.side.to_ascii_lowercase()),
        trader: ActiveValue::Set(normalize_hex(trade.trader)),
        eth_amount: ActiveValue::Set(trade.eth_amount.clone()),
        token_amount: ActiveValue::Set(trade.token_amount),
        impact_bps: ActiveValue::Set(trade.impact_bps),
        tx_hash: ActiveValue::Set(normalize_hex(trade.tx_hash)),
        log_index: ActiveValue::Set(trade.log_index),
        block_number: ActiveValue::Set(trade.block_number),
        block_timestamp: ActiveValue::Set(trade.block_timestamp),
    };

    let res = trades::Entity::insert(active)
        .on_conflict(
            OnConflict::columns([
                trades::Column::ChainId,
                trades::Column::TxHash,
                trades::Column::LogIndex,
            ])
            .do_nothing()
            .to_owned(),
        )
        .try_insert()
        .exec(&txn)
        .await?;

    let inserted = matches!(res, sea_orm::TryInsertResult::Inserted(_));
    if inserted {
        launches::Entity::update_many()
            .col_expr(
                launches::Column::VolumeEth,
                Expr::col(launches::Column::VolumeEth).add(Expr::value(trade.eth_amount)),
            )
            .col_expr(
                launches::Column::TradeCount,
                Expr::col(launches::Column::TradeCount).add(1),
            )
            .filter(launches::Column::ChainId.eq(trade.chain_id))
            .filter(launches::Column::Token.eq(token_norm))
            .exec(&txn)
            .await?;
    }

    txn.commit().await?;
    Ok(inserted)
}

/// Persists the exact on-chain eth_raised for a launch, read back from the
/// bonding curve after a trade so burns and fees are reflected precisely.
pub async fn set_launch_eth_raised(
    db: &DatabaseConnection,
    chain_id: i64,
    token: &str,
    eth_raised: BigDecimal,
) -> Result<()> {
    launches::Entity::update_many()
        .col_expr(launches::Column::EthRaised, Expr::value(eth_raised))
        .filter(launches::Column::ChainId.eq(chain_id))
        .filter(launches::Column::Token.eq(normalize_hex(token)))
        .exec(db)
        .await?;
    Ok(())
}

pub async fn insert_external_sibling(
    db: &DatabaseConnection,
    model: external_siblings::ActiveModel,
) -> Result<()> {
    external_siblings::Entity::insert(model)
        .on_conflict(
            OnConflict::columns([
                external_siblings::Column::ChainId,
                external_siblings::Column::LaunchId,
                external_siblings::Column::ExternalChainId,
            ])
            .do_nothing()
            .to_owned(),
        )
        .try_insert()
        .exec(db)
        .await?;
    Ok(())
}

pub async fn insert_liquidity_event(
    db: &DatabaseConnection,
    model: liquidity_events::ActiveModel,
) -> Result<bool> {
    let res = liquidity_events::Entity::insert(model)
        .on_conflict(
            OnConflict::columns([
                liquidity_events::Column::ChainId,
                liquidity_events::Column::TxHash,
                liquidity_events::Column::LogIndex,
            ])
            .do_nothing()
            .to_owned(),
        )
        .try_insert()
        .exec(db)
        .await?;
    Ok(matches!(res, sea_orm::TryInsertResult::Inserted(_)))
}

pub async fn insert_boost_event(
    db: &DatabaseConnection,
    model: boost_events::ActiveModel,
) -> Result<bool> {
    let res = boost_events::Entity::insert(model)
        .on_conflict(
            OnConflict::columns([
                boost_events::Column::ChainId,
                boost_events::Column::TxHash,
                boost_events::Column::LogIndex,
            ])
            .do_nothing()
            .to_owned(),
        )
        .try_insert()
        .exec(db)
        .await?;
    Ok(matches!(res, sea_orm::TryInsertResult::Inserted(_)))
}

pub async fn insert_governance_event(
    db: &DatabaseConnection,
    model: governance_events::ActiveModel,
) -> Result<bool> {
    let res = governance_events::Entity::insert(model)
        .on_conflict(
            OnConflict::columns([
                governance_events::Column::ChainId,
                governance_events::Column::TxHash,
                governance_events::Column::LogIndex,
            ])
            .do_nothing()
            .to_owned(),
        )
        .try_insert()
        .exec(db)
        .await?;
    Ok(matches!(res, sea_orm::TryInsertResult::Inserted(_)))
}

pub async fn list_launches(
    db: &DatabaseConnection,
    filter: &LaunchFilter,
) -> Result<Vec<launches::Model>> {
    let mut query = launches::Entity::find();
    if let Some(chain_id) = filter.chain_id {
        query = query.filter(launches::Column::ChainId.eq(chain_id));
    }
    if let Some(venue) = filter.venue {
        query = query.filter(launches::Column::Venue.eq(venue));
    }
    if let Some(graduated) = filter.graduated {
        query = query.filter(launches::Column::Graduated.eq(graduated));
    }

    query = match filter.sort.as_deref() {
        Some("volume") => query
            .order_by_desc(launches::Column::VolumeEth)
            .order_by_desc(launches::Column::DeployedBlock),
        _ => query.order_by_desc(launches::Column::DeployedBlock),
    };

    let limit = if filter.limit == 0 {
        50
    } else {
        std::cmp::min(filter.limit, 200)
    };
    Ok(query.limit(limit).offset(filter.offset).all(db).await?)
}

pub async fn list_tracked_suites(
    db: &DatabaseConnection,
    chain_id: i64,
) -> Result<Vec<launches::Model>> {
    Ok(launches::Entity::find()
        .filter(launches::Column::ChainId.eq(chain_id))
        .all(db)
        .await?)
}

pub async fn get_launch_by_token(
    db: &DatabaseConnection,
    chain_id: i64,
    token: &str,
) -> Result<Option<launches::Model>> {
    Ok(launches::Entity::find()
        .filter(launches::Column::ChainId.eq(chain_id))
        .filter(launches::Column::Token.eq(normalize_hex(token)))
        .one(db)
        .await?)
}

pub async fn list_external_siblings(
    db: &DatabaseConnection,
    chain_id: i64,
    launch_id: &str,
) -> Result<Vec<external_siblings::Model>> {
    Ok(external_siblings::Entity::find()
        .filter(external_siblings::Column::ChainId.eq(chain_id))
        .filter(external_siblings::Column::LaunchId.eq(normalize_hex(launch_id)))
        .all(db)
        .await?)
}

pub async fn list_trades(
    db: &DatabaseConnection,
    chain_id: i64,
    token: &str,
    limit: u64,
) -> Result<Vec<trades::Model>> {
    list_trades_filtered(db, chain_id, token, None, None, limit).await
}

/// Trade listing with optional trader and side filters. Used by the v1 Buy-event
/// fallback path (bucketAt does not exist on v1 contracts) to replay per-wallet
/// trade history from indexed events.
pub async fn list_trades_filtered(
    db: &DatabaseConnection,
    chain_id: i64,
    token: &str,
    trader: Option<&str>,
    side: Option<&str>,
    limit: u64,
) -> Result<Vec<trades::Model>> {
    let mut query = trades::Entity::find()
        .filter(trades::Column::ChainId.eq(chain_id))
        .filter(trades::Column::Token.eq(normalize_hex(token)));
    if let Some(trader) = trader {
        query = query.filter(trades::Column::Trader.eq(normalize_hex(trader)));
    }
    if let Some(side) = side {
        query = query.filter(trades::Column::Side.eq(side.to_ascii_lowercase()));
    }
    Ok(query
        .order_by_desc(trades::Column::BlockNumber)
        .order_by_desc(trades::Column::LogIndex)
        .limit(limit.clamp(1, 200))
        .all(db)
        .await?)
}

pub async fn list_liquidity_events(
    db: &DatabaseConnection,
    chain_id: i64,
    token: &str,
    limit: u64,
) -> Result<Vec<liquidity_events::Model>> {
    Ok(liquidity_events::Entity::find()
        .filter(liquidity_events::Column::ChainId.eq(chain_id))
        .filter(liquidity_events::Column::Token.eq(normalize_hex(token)))
        .order_by_desc(liquidity_events::Column::BlockNumber)
        .order_by_desc(liquidity_events::Column::LogIndex)
        .limit(limit.clamp(1, 200))
        .all(db)
        .await?)
}

pub async fn list_boost_events(
    db: &DatabaseConnection,
    chain_id: i64,
    token: &str,
    limit: u64,
) -> Result<Vec<boost_events::Model>> {
    Ok(boost_events::Entity::find()
        .filter(boost_events::Column::ChainId.eq(chain_id))
        .filter(boost_events::Column::Token.eq(normalize_hex(token)))
        .order_by_desc(boost_events::Column::BlockNumber)
        .order_by_desc(boost_events::Column::LogIndex)
        .limit(limit.clamp(1, 200))
        .all(db)
        .await?)
}

pub async fn list_governance_events(
    db: &DatabaseConnection,
    chain_id: i64,
    token: &str,
    limit: u64,
) -> Result<Vec<governance_events::Model>> {
    Ok(governance_events::Entity::find()
        .filter(governance_events::Column::ChainId.eq(chain_id))
        .filter(governance_events::Column::Token.eq(normalize_hex(token)))
        .order_by_desc(governance_events::Column::BlockNumber)
        .order_by_desc(governance_events::Column::LogIndex)
        .limit(limit.clamp(1, 200))
        .all(db)
        .await?)
}

pub async fn upsert_creator_update(
    db: &DatabaseConnection,
    model: creator_updates::ActiveModel,
) -> Result<()> {
    creator_updates::Entity::insert(model)
        .on_conflict(
            OnConflict::columns([
                creator_updates::Column::ChainId,
                creator_updates::Column::Token,
                creator_updates::Column::UpdateHash,
            ])
            .update_columns([creator_updates::Column::TxHash])
            .to_owned(),
        )
        .exec(db)
        .await?;
    Ok(())
}

pub async fn list_creator_updates(
    db: &DatabaseConnection,
    chain_id: i64,
    token: &str,
    limit: u64,
) -> Result<Vec<creator_updates::Model>> {
    Ok(creator_updates::Entity::find()
        .filter(creator_updates::Column::ChainId.eq(chain_id))
        .filter(creator_updates::Column::Token.eq(normalize_hex(token)))
        .order_by_desc(creator_updates::Column::PublishedAtUnix)
        .limit(limit.clamp(1, 100))
        .all(db)
        .await?)
}
