// apps/api/src/db/repo_metadata.rs
//! Typed SeaORM queries for token metadata and tokenlist state.

use std::collections::HashMap;

use anyhow::Result;
use chrono::Utc;
use sea_orm::sea_query::{Expr, OnConflict};
use sea_orm::{ActiveValue, ColumnTrait, DatabaseConnection, EntityTrait, QueryFilter, QueryOrder};

use crate::db::entities::{launches, token_metadata, tokenlist_state};
use crate::db::repo::normalize_hex;

/// Inserts or updates token metadata keyed by (chain_id, token).
pub async fn upsert_token_metadata(
    db: &DatabaseConnection,
    model: token_metadata::ActiveModel,
) -> Result<()> {
    token_metadata::Entity::insert(model)
        .on_conflict(
            OnConflict::columns([
                token_metadata::Column::ChainId,
                token_metadata::Column::Token,
            ])
            .update_columns([
                token_metadata::Column::Uploader,
                token_metadata::Column::LogoPng,
                token_metadata::Column::LogoSha256,
                token_metadata::Column::Website,
                token_metadata::Column::XUrl,
                token_metadata::Column::TelegramUrl,
                token_metadata::Column::DiscordUrl,
                token_metadata::Column::FarcasterUrl,
                token_metadata::Column::GithubUrl,
                token_metadata::Column::Description,
                token_metadata::Column::Signature,
                token_metadata::Column::Published,
                token_metadata::Column::UpdatedAt,
            ])
            .to_owned(),
        )
        .exec(db)
        .await?;
    Ok(())
}

pub async fn get_token_metadata(
    db: &DatabaseConnection,
    chain_id: i64,
    token: &str,
) -> Result<Option<token_metadata::Model>> {
    Ok(token_metadata::Entity::find()
        .filter(token_metadata::Column::ChainId.eq(chain_id))
        .filter(token_metadata::Column::Token.eq(normalize_hex(token)))
        .one(db)
        .await?)
}

/// Publishes staged metadata only when the row is unpublished and the deployer
/// matches the recorded uploader (case-insensitive). Returns whether it flipped.
pub async fn publish_staged_metadata_if_deployer_matches(
    db: &DatabaseConnection,
    chain_id: i64,
    token: &str,
    deployer: &str,
) -> Result<bool> {
    let Some(row) = get_token_metadata(db, chain_id, token).await? else {
        return Ok(false);
    };
    if row.published || normalize_hex(&row.uploader) != normalize_hex(deployer) {
        return Ok(false);
    }

    token_metadata::Entity::update_many()
        .col_expr(
            token_metadata::Column::Published,
            Expr::value(true),
        )
        .col_expr(
            token_metadata::Column::UpdatedAt,
            Expr::value(Utc::now().fixed_offset()),
        )
        .filter(token_metadata::Column::ChainId.eq(chain_id))
        .filter(token_metadata::Column::Token.eq(normalize_hex(token)))
        .exec(db)
        .await?;
    Ok(true)
}

/// Returns (chain_id, token) -> logo_sha256 for published rows that have a logo.
pub async fn list_published_logo_hashes(
    db: &DatabaseConnection,
) -> Result<HashMap<(i64, String), String>> {
    let rows = token_metadata::Entity::find()
        .filter(token_metadata::Column::Published.eq(true))
        .all(db)
        .await?;
    let mut out = HashMap::new();
    for row in rows {
        if row.logo_png.is_none() {
            continue;
        }
        if let Some(hash) = row.logo_sha256 {
            out.insert((row.chain_id, row.token), hash);
        }
    }
    Ok(out)
}

/// All launches in deterministic order for tokenlist generation.
pub async fn list_all_launches_ordered(
    db: &DatabaseConnection,
) -> Result<Vec<launches::Model>> {
    Ok(launches::Entity::find()
        .order_by_asc(launches::Column::ChainId)
        .order_by_asc(launches::Column::DeployedTimestamp)
        .order_by_asc(launches::Column::Token)
        .all(db)
        .await?)
}

pub async fn get_tokenlist_state(
    db: &DatabaseConnection,
) -> Result<Option<tokenlist_state::Model>> {
    Ok(tokenlist_state::Entity::find_by_id(1i16).one(db).await?)
}

/// Writes the single tokenlist_state row (id = 1), inserting on first call.
pub async fn upsert_tokenlist_state(
    db: &DatabaseConnection,
    major: i32,
    minor: i32,
    patch: i32,
    etag: &str,
    payload_json: &str,
) -> Result<tokenlist_state::Model> {
    let now = Utc::now().fixed_offset();
    let model = tokenlist_state::ActiveModel {
        id: ActiveValue::Set(1i16),
        major: ActiveValue::Set(major),
        minor: ActiveValue::Set(minor),
        patch: ActiveValue::Set(patch),
        etag: ActiveValue::Set(etag.to_string()),
        payload_json: ActiveValue::Set(payload_json.to_string()),
        updated_at: ActiveValue::Set(now),
    };

    tokenlist_state::Entity::insert(model)
        .on_conflict(
            OnConflict::column(tokenlist_state::Column::Id)
                .update_columns([
                    tokenlist_state::Column::Major,
                    tokenlist_state::Column::Minor,
                    tokenlist_state::Column::Patch,
                    tokenlist_state::Column::Etag,
                    tokenlist_state::Column::PayloadJson,
                    tokenlist_state::Column::UpdatedAt,
                ])
                .to_owned(),
        )
        .exec(db)
        .await?;

    Ok(tokenlist_state::Entity::find_by_id(1i16)
        .one(db)
        .await?
        .expect("tokenlist_state row exists after upsert"))
}