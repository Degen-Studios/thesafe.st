// apps/api/src/logos_tests.rs
//! Unit tests for logo processing and tokenlist generation.

use image::codecs::png::PngEncoder;
use image::{ImageEncoder, Rgba, RgbaImage};

use crate::logos::*;

fn sample_rect(w: u32, h: u32) -> RgbaImage {
    let mut img = RgbaImage::new(w, h);
    for (x, y, px) in img.enumerate_pixels_mut() {
        *px = Rgba([(x * 7 % 256) as u8, (y * 11 % 256) as u8, 128, 255]);
    }
    img
}

fn encode_png(img: &RgbaImage) -> Vec<u8> {
    let mut buf = Vec::new();
    PngEncoder::new(&mut buf)
        .write_image(
            img.as_raw(),
            img.width(),
            img.height(),
            image::ExtendedColorType::Rgba8,
        )
        .expect("encode png");
    buf
}

fn assert_256_png(bytes: &[u8]) {
    assert_eq!(&bytes[..8], b"\x89PNG\r\n\x1a\n");
    let dims = image::ImageReader::new(std::io::Cursor::new(bytes))
        .with_guessed_format()
        .expect("guessed png format")
        .into_dimensions()
        .expect("readable dimensions");
    assert_eq!(dims, (256, 256));
}

fn png_with_text_chunk(base: &[u8], keyword: &str, text: &str) -> Vec<u8> {
    fn crc32(data: &[u8]) -> u32 {
        let mut table = [0u32; 256];
        for (i, entry) in table.iter_mut().enumerate() {
            let mut c = i as u32;
            for _ in 0..8 {
                c = if c & 1 != 0 { 0xEDB8_8320 ^ (c >> 1) } else { c >> 1 };
            }
            *entry = c;
        }
        let mut crc = 0xFFFF_FFFFu32;
        for byte in data {
            crc = table[((crc ^ *byte as u32) & 0xFF) as usize] ^ (crc >> 8);
        }
        !crc
    }

    let mut payload = keyword.as_bytes().to_vec();
    payload.push(0);
    payload.extend_from_slice(text.as_bytes());

    // Chunk data is type (4 bytes) + payload; PNG length excludes the type.
    let mut chunk = b"tEXt".to_vec();
    chunk.extend_from_slice(&payload);

    let mut out = Vec::new();
    // Copy PNG signature + IHDR chunk (8 sig + 4 len + type + data + crc).
    let ihdr_len = u32::from_be_bytes([base[8], base[9], base[10], base[11]]) as usize;
    let ihdr_end = 8 + 4 + 4 + ihdr_len + 4;
    out.extend_from_slice(&base[..ihdr_end]);

    out.extend_from_slice(&((chunk.len() - 4) as u32).to_be_bytes());
    out.extend_from_slice(&chunk);
    out.extend_from_slice(&crc32(&chunk).to_be_bytes());

    out.extend_from_slice(&base[ihdr_end..]);
    out
}

fn chunk_types(png: &[u8]) -> Vec<Vec<u8>> {
    let mut types = Vec::new();
    let mut pos = 8;
    while pos + 8 <= png.len() {
        let len = u32::from_be_bytes([
            png[pos],
            png[pos + 1],
            png[pos + 2],
            png[pos + 3],
        ]) as usize;
        let end = pos + 8 + len + 4;
        if end > png.len() {
            break;
        }
        let ty = png[pos + 4..pos + 8].to_vec();
        let is_last = ty == b"IEND";
        types.push(ty);
        pos = end;
        if is_last {
            break;
        }
    }
    types
}

#[test]
fn rectangular_png_resizes_to_exact_256_square() {
    let raw = encode_png(&sample_rect(640, 480));
    let processed = process_logo_to_256_png(&raw).expect("png processed");
    assert_256_png(&processed.png_bytes);
    assert_eq!(processed.sha256_hex.len(), 64);
    assert!(processed
        .sha256_hex
        .chars()
        .all(|c| c.is_ascii_digit() || ('a'..='f').contains(&c)));
    // Deterministic: same input yields same bytes and hash.
    let again = process_logo_to_256_png(&raw).expect("png processed twice");
    assert_eq!(again.png_bytes, processed.png_bytes);
    assert_eq!(again.sha256_hex, processed.sha256_hex);
}

#[test]
fn rectangular_jpeg_resizes_to_exact_256_square() {
    let mut jpeg = Vec::new();
    image::DynamicImage::ImageRgba8(sample_rect(512, 300))
        .write_to(&mut std::io::Cursor::new(&mut jpeg), image::ImageFormat::Jpeg)
        .expect("encode jpeg");
    let processed = process_logo_to_256_png(&jpeg).expect("jpeg processed");
    assert_256_png(&processed.png_bytes);
}

#[test]
fn rectangular_webp_resizes_to_exact_256_square() {
    let mut webp = Vec::new();
    image::DynamicImage::ImageRgba8(sample_rect(300, 900))
        .write_to(&mut std::io::Cursor::new(&mut webp), image::ImageFormat::WebP)
        .expect("encode webp");
    let processed = process_logo_to_256_png(&webp).expect("webp processed");
    assert_256_png(&processed.png_bytes);
}

#[test]
fn png_text_metadata_chunk_is_stripped_from_output() {
    let base = encode_png(&sample_rect(300, 300));
    assert!(chunk_types(&base).iter().any(|t| t == b"IEND"));
    let injected = png_with_text_chunk(&base, "Comment", "secret-exif-author");
    assert!(chunk_types(&injected)
        .iter()
        .any(|t| t == b"tEXt"));

    let processed = process_logo_to_256_png(&injected).expect("injected png processed");
    for chunk in chunk_types(&processed.png_bytes) {
        assert_ne!(chunk, b"tEXt", "tEXt chunk leaked into output");
        assert_ne!(chunk, b"iTXt", "iTXt chunk leaked into output");
        assert_ne!(chunk, b"zTXt", "zTXt chunk leaked into output");
        assert_ne!(chunk, b"eXIf", "eXIf chunk leaked into output");
    }
    assert!(!processed
        .png_bytes
        .windows(b"secret-exif-author".len())
        .any(|w| w == b"secret-exif-author"));
    assert_256_png(&processed.png_bytes);
}

#[test]
fn rejects_svg_html_empty_and_garbage_input() {
    assert!(matches!(
        process_logo_to_256_png(b""),
        Err(LogoError::Empty)
    ));
    let svg = b"<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"64\" height=\"64\"></svg>";
    assert!(matches!(
        process_logo_to_256_png(svg),
        Err(LogoError::UnsupportedFormat)
    ));
    let html = b"<!doctype html><html><body>not an image</body></html>";
    assert!(matches!(
        process_logo_to_256_png(html),
        Err(LogoError::UnsupportedFormat)
    ));
    let xml = b"<?xml version=\"1.0\"?><svg/>";
    assert!(matches!(
        process_logo_to_256_png(xml),
        Err(LogoError::UnsupportedFormat)
    ));
    let garbage = vec![0xABu8; 512];
    assert!(process_logo_to_256_png(&garbage).is_err());
}

#[test]
fn rejects_payload_over_2_mib_limit() {
    // A valid small PNG padded past the raw byte cap is still rejected on size.
    let base = encode_png(&sample_rect(64, 64));
    let mut oversized = base.clone();
    oversized.extend(vec![0u8; MAX_LOGO_RAW_BYTES]);
    assert!(matches!(
        process_logo_to_256_png(&oversized),
        Err(LogoError::TooLarge)
    ));
}

#[test]
fn tokenlist_document_matches_uniswap_schema() {
    let inputs = vec![
        TokenListInput {
            chain_id: 8453,
            address: "0x5aaeb6053f3e94c9b9a09f33669435e7ef1beaed".to_string(),
            name: "Safe Token".to_string(),
            symbol: "SAFE".to_string(),
            has_logo: true,
        },
        TokenListInput {
            chain_id: 84532,
            address: "0x000000000000000000000000000000000000dead".to_string(),
            name: "No Logo Token".to_string(),
            symbol: "NLT".to_string(),
            has_logo: false,
        },
    ];
    let version = next_version(None, false);
    let (json, etag) = build_tokenlist_json(
        &inputs,
        "https://api.thesafe.st/",
        version.clone(),
        "2026-12-27T00:00:00Z",
    )
    .expect("tokenlist built");

    let value: serde_json::Value = serde_json::from_str(&json).expect("valid json");
    assert_eq!(value["name"], "TheSafe.st Verified Launches");
    assert!(chrono::DateTime::parse_from_rfc3339(value["timestamp"].as_str().unwrap())
        .is_ok());
    assert_eq!(value["version"]["major"], 1);
    assert_eq!(value["version"]["minor"], 0);
    assert_eq!(value["version"]["patch"], 0);
    assert_eq!(value["logoURI"], "https://thesafe.st/logo.svg");
    assert_eq!(
        value["keywords"],
        serde_json::json!(["thesafest", "safesupertoken", "base", "defi"])
    );

    let tokens = value["tokens"].as_array().expect("tokens array");
    assert_eq!(tokens.len(), 2);
    // EIP-55 checksummed address (canonical EIP-55 test vector).
    assert_eq!(tokens[0]["address"], "0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed");
    assert_eq!(tokens[0]["chainId"], 8453);
    assert_eq!(tokens[0]["decimals"], 18);
    assert_eq!(
        tokens[0]["logoURI"],
        "https://api.thesafe.st/api/v1/logos/8453/0x5aaeb6053f3e94c9b9a09f33669435e7ef1beaed.png"
    );
    // logoURI must be absent when has_logo is false.
    assert!(tokens[1].get("logoURI").is_none());
    assert_eq!(
        tokens[1]["address"],
        "0x000000000000000000000000000000000000dEaD"
    );

    assert!(etag.starts_with("\"sha256:") && etag.ends_with('"'));
    assert_eq!(etag.len(), "\"sha256:".len() + 32 + 1);
}

#[test]
fn next_version_bumps_are_monotonic() {
    assert_eq!(
        next_version(None, false),
        TokenListVersion { major: 1, minor: 0, patch: 0 }
    );
    assert_eq!(
        next_version(None, true),
        TokenListVersion { major: 1, minor: 0, patch: 0 }
    );
    assert_eq!(
        next_version(Some((1, 0, 0)), false),
        TokenListVersion { major: 1, minor: 0, patch: 1 }
    );
    assert_eq!(
        next_version(Some((1, 0, 0)), true),
        TokenListVersion { major: 1, minor: 1, patch: 0 }
    );
    assert_eq!(
        next_version(Some((1, 2, 3)), true),
        TokenListVersion { major: 1, minor: 3, patch: 0 }
    );
    assert_eq!(
        next_version(Some((1, 2, 3)), false),
        TokenListVersion { major: 1, minor: 2, patch: 4 }
    );
    // Monotonic across a sequence of mixed bumps.
    let mut current = None;
    let mut last = (0i32, 0i32, 0i32);
    for bump in [false, true, false, false, true] {
        let v = next_version(current, bump);
        let tuple = (v.major as i32, v.minor as i32, v.patch as i32);
        assert!((tuple.0, tuple.1, tuple.2) > last, "version must increase");
        last = tuple;
        current = Some(tuple);
    }
}

#[test]
fn logo_url_and_checksum_helpers() {
    assert_eq!(
        public_logo_url("https://api.thesafe.st", 8453, "0xabc"),
        "https://api.thesafe.st/api/v1/logos/8453/0xabc.png"
    );
    assert_eq!(
        public_logo_url("https://api.thesafe.st///", 1, "0xdef"),
        "https://api.thesafe.st/api/v1/logos/1/0xdef.png"
    );
    assert_eq!(
        checksum_address("not-an-address"),
        "not-an-address"
    );
    assert_eq!(
        checksum_address("0x5aaeb6053f3e94c9b9a09f33669435e7ef1beaed"),
        "0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed"
    );
}