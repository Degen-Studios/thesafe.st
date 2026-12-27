// apps/api/src/logos.rs
//! Logo processing (256x256 PNG with all metadata stripped) and Uniswap
//! Token Lists schema generation for TheSafe.st verified launches.

use anyhow::{Context, Result};
use chrono::Utc;
use sea_orm::DatabaseConnection;
use serde::Serialize;
use sha2::{Digest, Sha256};

use crate::db::entities::tokenlist_state;
use crate::db::repo_metadata;

pub const MAX_LOGO_RAW_BYTES: usize = 2 * 1024 * 1024;
pub const MAX_LOGO_INPUT_DIM: u32 = 4096;
pub const LOGO_DIM: u32 = 256;

#[derive(Debug, thiserror::Error)]
pub enum LogoError {
    #[error("empty input")]
    Empty,
    #[error("logo exceeds 2 MiB limit")]
    TooLarge,
    #[error("unsupported image format")]
    UnsupportedFormat,
    #[error("invalid image dimensions")]
    InvalidDimensions,
    #[error("decode failed: {0}")]
    DecodeFailed(String),
    #[error("encode failed: {0}")]
    EncodeFailed(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProcessedLogo {
    pub png_bytes: Vec<u8>,
    pub sha256_hex: String,
}

fn sha256_hex(bytes: &[u8]) -> String {
    let digest = Sha256::digest(bytes);
    hex::encode(digest)
}

/// Validates, center-crops, resizes and re-encodes raw logo bytes into a clean
/// 256x256 RGBA PNG with every ancillary metadata chunk removed.
pub fn process_logo_to_256_png(raw: &[u8]) -> Result<ProcessedLogo, LogoError> {
    if raw.is_empty() {
        return Err(LogoError::Empty);
    }
    if raw.len() > MAX_LOGO_RAW_BYTES {
        return Err(LogoError::TooLarge);
    }

    // Reject SVG/HTML/XML markup smuggled in as uploads.
    let trimmed = raw
        .iter()
        .copied()
        .skip_while(|b| b.is_ascii_whitespace())
        .take_while(|b| !b.is_ascii_whitespace())
        .collect::<Vec<u8>>();
    let head = String::from_utf8_lossy(&trimmed).to_ascii_lowercase();
    if head.starts_with('<')
        || head.starts_with("<?xml")
        || head.starts_with("<!doctype")
        || head.starts_with("<html")
    {
        return Err(LogoError::UnsupportedFormat);
    }

    let fmt = image::guess_format(raw).map_err(|_| LogoError::UnsupportedFormat)?;
    if !matches!(fmt, image::ImageFormat::Png | image::ImageFormat::Jpeg | image::ImageFormat::WebP)
    {
        return Err(LogoError::UnsupportedFormat);
    }

    let (width, height) = image::ImageReader::with_format(std::io::Cursor::new(raw), fmt)
        .into_dimensions()
        .map_err(|e| LogoError::DecodeFailed(e.to_string()))?;
    if width == 0
        || height == 0
        || width > MAX_LOGO_INPUT_DIM
        || height > MAX_LOGO_INPUT_DIM
    {
        return Err(LogoError::InvalidDimensions);
    }

    let img = image::load_from_memory_with_format(raw, fmt)
        .map_err(|e| LogoError::DecodeFailed(e.to_string()))?
        .to_rgba8();

    let side = width.min(height);
    let left = (width - side) / 2;
    let top = (height - side) / 2;
    let cropped = image::imageops::crop_imm(&img, left, top, side, side).to_image();
    let resized = image::imageops::resize(
        &cropped,
        LOGO_DIM,
        LOGO_DIM,
        image::imageops::FilterType::Lanczos3,
    );

    let mut buf: Vec<u8> = Vec::new();
    use image::codecs::png::PngEncoder;
    use image::ImageEncoder;
    PngEncoder::new(&mut buf)
        .write_image(
            resized.as_raw(),
            LOGO_DIM,
            LOGO_DIM,
            image::ExtendedColorType::Rgba8,
        )
        .map_err(|e| LogoError::EncodeFailed(e.to_string()))?;

    Ok(ProcessedLogo {
        sha256_hex: sha256_hex(&buf),
        png_bytes: buf,
    })
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct TokenListVersion {
    pub major: u32,
    pub minor: u32,
    pub patch: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TokenListEntry {
    pub chain_id: u64,
    pub address: String,
    pub name: String,
    pub symbol: String,
    pub decimals: u8,
    #[serde(rename = "logoURI", skip_serializing_if = "Option::is_none")]
    pub logo_uri: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct TokenListDocument {
    pub name: String,
    pub timestamp: String,
    pub version: TokenListVersion,
    #[serde(rename = "logoURI")]
    pub logo_uri: String,
    pub keywords: Vec<String>,
    pub tokens: Vec<TokenListEntry>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TokenListInput {
    pub chain_id: u64,
    pub address: String,
    pub name: String,
    pub symbol: String,
    pub has_logo: bool,
}

pub fn public_logo_url(public_base_url: &str, chain_id: u64, token_lower: &str) -> String {
    let base = public_base_url.trim_end_matches('/');
    format!("{base}/api/v1/logos/{chain_id}/{token_lower}.png")
}

/// Formats an address as EIP-55 checksummed, falling back to the raw string.
pub fn checksum_address(raw: &str) -> String {
    use std::str::FromStr;
    alloy::primitives::Address::from_str(raw)
        .map(|a| a.to_checksum(None))
        .unwrap_or_else(|_| raw.to_string())
}

pub fn next_version(current: Option<(i32, i32, i32)>, bump_minor: bool) -> TokenListVersion {
    let to_u32 = |v: i32| v.max(0) as u32;
    match current {
        None => TokenListVersion {
            major: 1,
            minor: 0,
            patch: 0,
        },
        Some((major, minor, patch)) => {
            if bump_minor {
                TokenListVersion {
                    major: to_u32(major),
                    minor: to_u32(minor) + 1,
                    patch: 0,
                }
            } else {
                TokenListVersion {
                    major: to_u32(major),
                    minor: to_u32(minor),
                    patch: to_u32(patch) + 1,
                }
            }
        }
    }
}

/// Builds the tokenlist JSON and its etag from launch inputs.
pub fn build_tokenlist_json(
    inputs: &[TokenListInput],
    public_base_url: &str,
    version: TokenListVersion,
    timestamp_iso: &str,
) -> Result<(String, String)> {
    let mut tokens = Vec::with_capacity(inputs.len());
    for input in inputs {
        let token_lower = input.address.trim().to_ascii_lowercase();
        let logo_uri = input
            .has_logo
            .then(|| public_logo_url(public_base_url, input.chain_id, &token_lower));
        tokens.push(TokenListEntry {
            chain_id: input.chain_id,
            address: checksum_address(&input.address),
            name: input.name.clone(),
            symbol: input.symbol.clone(),
            decimals: 18,
            logo_uri,
        });
    }

    let document = TokenListDocument {
        name: "TheSafe.st Verified Launches".to_string(),
        timestamp: timestamp_iso.to_string(),
        version,
        logo_uri: "https://thesafe.st/logo.svg".to_string(),
        keywords: vec![
            "thesafest".to_string(),
            "safesupertoken".to_string(),
            "base".to_string(),
            "defi".to_string(),
        ],
        tokens,
    };

    let json = serde_json::to_string_pretty(&document)
        .context("serialize tokenlist document")?;
    let etag = format!("\"sha256:{}\"", &sha256_hex(json.as_bytes())[..32]);
    Ok((json, etag))
}

/// Recomputes the tokenlist from launches + published logos and persists it.
pub async fn regenerate_tokenlist(
    db: &DatabaseConnection,
    public_base_url: &str,
    bump_minor: bool,
) -> Result<tokenlist_state::Model> {
    let launches = repo_metadata::list_all_launches_ordered(db).await?;
    let logo_hashes = repo_metadata::list_published_logo_hashes(db).await?;
    let current = repo_metadata::get_tokenlist_state(db).await?;
    let current_tuple = current
        .as_ref()
        .map(|s| (s.major, s.minor, s.patch));
    let version = next_version(current_tuple, bump_minor);
    let timestamp_iso = Utc::now().to_rfc3339_opts(chrono::SecondsFormat::Secs, true);

    let inputs: Vec<TokenListInput> = launches
        .iter()
        .map(|launch| {
            let token_lower = launch.token.trim().to_ascii_lowercase();
            TokenListInput {
                chain_id: u64::try_from(launch.chain_id).unwrap_or_default(),
                address: launch.token.clone(),
                name: launch.name.clone(),
                symbol: launch.symbol.clone(),
                has_logo: logo_hashes.contains_key(&(launch.chain_id, token_lower.clone())),
            }
        })
        .collect();

    let (json, etag) =
        build_tokenlist_json(&inputs, public_base_url, version.clone(), &timestamp_iso)?;

    repo_metadata::upsert_tokenlist_state(
        db,
        version.major as i32,
        version.minor as i32,
        version.patch as i32,
        &etag,
        &json,
    )
    .await
}

#[cfg(test)]
#[path = "logos_tests.rs"]
mod tests;