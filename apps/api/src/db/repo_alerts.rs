// apps/api/src/db/repo_alerts.rs
//! SeaORM repository for unlock alert subscriptions (unlock notification opt-ins).

use anyhow::Result;
use chrono::Utc;
use sea_orm::prelude::BigDecimal;
use sea_orm::sea_query::{Expr, OnConflict};
use sea_orm::{ColumnTrait, DatabaseConnection, EntityTrait, QueryFilter};

use crate::db::entities::unlock_alert_subscriptions;
use crate::db::repo::normalize_hex;

/// Inserts or updates a subscription keyed by (chain_id, token, wallet).
/// On conflict, refreshes opted_in, last_notified_wei, signature and updated_at.
pub async fn upsert_unlock_subscription(
    db: &DatabaseConnection,
    model: unlock_alert_subscriptions::ActiveModel,
) -> Result<()> {
    unlock_alert_subscriptions::Entity::insert(model)
        .on_conflict(
            OnConflict::columns([
                unlock_alert_subscriptions::Column::ChainId,
                unlock_alert_subscriptions::Column::Token,
                unlock_alert_subscriptions::Column::Wallet,
            ])
            .update_columns([
                unlock_alert_subscriptions::Column::OptedIn,
                unlock_alert_subscriptions::Column::LastNotifiedWei,
                unlock_alert_subscriptions::Column::Signature,
                unlock_alert_subscriptions::Column::UpdatedAt,
            ])
            .to_owned(),
        )
        .exec(db)
        .await?;
    Ok(())
}

pub async fn get_unlock_subscription(
    db: &DatabaseConnection,
    chain_id: i64,
    token: &str,
    wallet: &str,
) -> Result<Option<unlock_alert_subscriptions::Model>> {
    Ok(unlock_alert_subscriptions::Entity::find()
        .filter(unlock_alert_subscriptions::Column::ChainId.eq(chain_id))
        .filter(unlock_alert_subscriptions::Column::Token.eq(normalize_hex(token)))
        .filter(unlock_alert_subscriptions::Column::Wallet.eq(normalize_hex(wallet)))
        .one(db)
        .await?)
}

/// Returns only opted-in subscriptions. This filter is strict on purpose:
/// opted-out wallets must NEVER be selected for messaging.
pub async fn list_active_unlock_subscriptions(
    db: &DatabaseConnection,
) -> Result<Vec<unlock_alert_subscriptions::Model>> {
    Ok(unlock_alert_subscriptions::Entity::find()
        .filter(unlock_alert_subscriptions::Column::OptedIn.eq(true))
        .all(db)
        .await?)
}

/// Records a successful dispatch: bumps last_notified_wei and stamps
/// last_notified_at, but only while the subscription is still opted in.
pub async fn mark_unlock_notified(
    db: &DatabaseConnection,
    chain_id: i64,
    token: &str,
    wallet: &str,
    notified_wei: BigDecimal,
) -> Result<()> {
    let now = Utc::now().fixed_offset();
    unlock_alert_subscriptions::Entity::update_many()
        .col_expr(
            unlock_alert_subscriptions::Column::LastNotifiedWei,
            Expr::value(notified_wei),
        )
        .col_expr(unlock_alert_subscriptions::Column::LastNotifiedAt, Expr::value(now))
        .filter(unlock_alert_subscriptions::Column::ChainId.eq(chain_id))
        .filter(unlock_alert_subscriptions::Column::Token.eq(normalize_hex(token)))
        .filter(unlock_alert_subscriptions::Column::Wallet.eq(normalize_hex(wallet)))
        .filter(unlock_alert_subscriptions::Column::OptedIn.eq(true))
        .exec(db)
        .await?;
    Ok(())
}