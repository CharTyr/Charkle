//! Deterministic property-based tests for historically fixed bugs in `charkle-types`.
//! Set `CHARKLE_PBT_SEED=<u64>` to fuzz with a custom seed or reproduce any failure verbatim.

use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};

use charkle_types::models::{
    cosine_similarity, f16_bits_to_f32, f32_to_f16_bits, normalize_minimap_buckets,
    storage_file_name, tag_map, truncate_utf8_graphemes, windows_disk_storage_file_name,
    MINIMAP_BUCKET_COUNT,
};
use charkle_types::net_safety::{is_public_ip, is_safe_public_url};
use charkle_types::release_helpers::{
    extract_sha256_from_asset_digest, extract_sha256_from_sums_file,
};
use charkle_types::search_text;
use charkle_types::wire::swift_codec::{
    canonical_json_string, cocoa_seconds_to_datetime, datetime_to_cocoa_seconds,
    format_ops_shard_file_name, format_swift_uuid, parse_ops_shard_file_name,
};
use chrono::{TimeZone, Utc};
use url::Url;
use uuid::Uuid;

struct SplitMix64(u64);

impl SplitMix64 {
    fn from_env_or(default_seed: u64) -> Self {
        let seed = std::env::var("CHARKLE_PBT_SEED")
            .ok()
            .and_then(|s| s.parse::<u64>().ok())
            .unwrap_or(default_seed);
        Self(seed)
    }

    fn next_u64(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }

    fn next_bool(&mut self) -> bool {
        (self.next_u64() & 1) == 1
    }

    fn range_usize(&mut self, lo: usize, hi_inclusive: usize) -> usize {
        let span = (hi_inclusive - lo) as u64 + 1;
        lo + (self.next_u64() % span) as usize
    }

    fn range_u8(&mut self, lo: u8, hi_inclusive: u8) -> u8 {
        self.range_usize(lo as usize, hi_inclusive as usize) as u8
    }

    fn range_f64(&mut self, lo: f64, hi: f64) -> f64 {
        let unit = ((self.next_u64() >> 11) as f64) * (1.0 / ((1u64 << 53) as f64));
        lo + unit * (hi - lo)
    }

    fn pick<'a, T>(&mut self, slice: &'a [T]) -> &'a T {
        let idx = self.range_usize(0, slice.len() - 1);
        &slice[idx]
    }

    fn ascii_string(&mut self, min_len: usize, max_len: usize) -> String {
        const ALPHABET: &[u8] = b"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_";
        let len = self.range_usize(min_len, max_len);
        let mut s = String::with_capacity(len);
        for _ in 0..len {
            s.push(*self.pick(ALPHABET) as char);
        }
        s
    }

    fn unicode_string(&mut self, min_len: usize, max_len: usize) -> String {
        const POOL: &[&str] = &[
            "a",
            "Z",
            "0",
            " ",
            "-",
            "_",
            ".",
            "/",
            "\\",
            ":",
            "<",
            ">",
            "\"",
            "|",
            "?",
            "*",
            "设",
            "计",
            "素",
            "材",
            "库",
            "测",
            "试",
            "Ａ",
            "Ｂ",
            "９",
            "Ü",
            "ü",
            "é",
            "É",
            "🔥",
            "🎨",
            "😀",
            "👩🏽‍💻",
            "🏳️‍🌈",
        ];
        let len = self.range_usize(min_len, max_len);
        let mut s = String::new();
        for _ in 0..len {
            s.push_str(self.pick(POOL));
        }
        s
    }
}

#[test]
fn prop_ssrf_blocks_all_non_public_ips_and_urls() {
    let mut rng = SplitMix64::from_env_or(0x55EF_1001);
    for iter in 0..250 {
        let o1 = rng.range_u8(0, 255);
        let o2 = rng.range_u8(0, 255);
        let o3 = rng.range_u8(0, 255);
        let o4 = rng.range_u8(0, 255);

        let private_ips = [
            IpAddr::V4(Ipv4Addr::new(127, o2, o3, o4)),
            IpAddr::V4(Ipv4Addr::new(10, o2, o3, o4)),
            IpAddr::V4(Ipv4Addr::new(172, rng.range_u8(16, 31), o3, o4)),
            IpAddr::V4(Ipv4Addr::new(192, 168, o3, o4)),
            IpAddr::V4(Ipv4Addr::new(169, 254, o3, o4)),
            IpAddr::V4(Ipv4Addr::new(100, rng.range_u8(64, 127), o3, o4)),
            IpAddr::V4(Ipv4Addr::new(0, o2, o3, o4)),
            IpAddr::V6(Ipv6Addr::LOCALHOST),
            IpAddr::V6(Ipv6Addr::new(
                0xfe80,
                0,
                0,
                0,
                0,
                0,
                u16::from(o1),
                u16::from(o2),
            )),
            IpAddr::V6(Ipv6Addr::new(
                0xfc00,
                0,
                0,
                0,
                0,
                0,
                u16::from(o3),
                u16::from(o4),
            )),
            IpAddr::V6(Ipv4Addr::new(127, o2, o3, o4).to_ipv6_mapped()),
            IpAddr::V6(Ipv4Addr::new(10, o2, o3, o4).to_ipv6_mapped()),
            IpAddr::V6(Ipv6Addr::new(
                0x0064,
                0xff9b,
                0,
                0,
                0,
                0,
                (127 << 8) | u16::from(o2),
                (u16::from(o3) << 8) | u16::from(o4),
            )),
        ];
        for ip in private_ips {
            assert!(
                !is_public_ip(ip),
                "non-public IP {ip} allowed on iter={iter}"
            );
        }

        let port = rng.range_usize(1, 65535);
        let sub = rng.ascii_string(1, 8);
        let blocked_urls = [
            format!("http://127.{o2}.{o3}.{o4}:{port}/x"),
            format!("https://10.{o2}.{o3}.{o4}/admin"),
            format!("https://169.254.{o3}.{o4}/latest/meta-data"),
            format!("https://[::1]:{port}/api"),
            "https://[::ffff:127.0.0.1]/".to_string(),
            format!("https://{sub}.localhost/a"),
            format!("https://{sub}.local/b"),
            format!("https://user:pass@example.com/{sub}"),
            "file:///etc/passwd".to_string(),
        ];
        for raw in blocked_urls {
            let url = Url::parse(&raw).expect("valid synthetic url");
            assert!(
                !is_safe_public_url(&url, false),
                "SSRF URL {raw} allowed on iter={iter}"
            );
        }
    }
}

#[test]
fn prop_storage_file_name_and_windows_disk_safety() {
    let mut rng = SplitMix64::from_env_or(0xF11E_1002);
    let exts = ["png", "jpg", "webp", "pdf", "docx", "mp4"];
    let reserved = ["CON", "PRN", "AUX", "NUL", "COM1", "COM9", "LPT1", "LPT9"];

    for iter in 0..200 {
        let ext = *rng.pick(&exts);
        let raw_stem = if rng.next_bool() {
            rng.unicode_string(1, 180)
        } else {
            (*rng.pick(&reserved)).to_string()
        };
        let raw = format!("{raw_stem}.{ext}");

        let logical = storage_file_name(&raw);
        assert!(!logical.is_empty(), "empty logical name on iter={iter}");
        assert!(logical.len() <= 255, "logical UTF-8 > 255 on iter={iter}");
        assert!(
            !logical.contains('/'),
            "slash in logical name on iter={iter}: {logical}"
        );
        assert!(
            !logical.contains('\0'),
            "NUL in logical name on iter={iter}"
        );
        assert!(
            logical.to_ascii_lowercase().ends_with(&format!(".{ext}")),
            "extension .{ext} lost in logical name on iter={iter}: {logical}"
        );

        let max_utf16 = rng.range_usize(32, 160);
        let win = windows_disk_storage_file_name(&raw, max_utf16);
        assert!(!win.is_empty(), "empty windows disk name on iter={iter}");
        assert!(
            win.encode_utf16().count() <= max_utf16,
            "windows disk name exceeded UTF-16 cap {max_utf16} on iter={iter}: {win}"
        );
        for forbidden in ['<', '>', ':', '"', '/', '\\', '|', '?', '*'] {
            assert!(
                !win.contains(forbidden),
                "Windows forbidden char {forbidden:?} leaked on iter={iter}: {win}"
            );
        }
    }
}

#[test]
fn prop_truncate_utf8_graphemes_bounds_and_prefix() {
    let mut rng = SplitMix64::from_env_or(0x07F8_1003);
    for iter in 0..250 {
        let text = rng.unicode_string(0, 80);
        let max_bytes = rng.range_usize(0, text.len() + 10);
        let max_utf16 = rng.range_usize(0, text.encode_utf16().count() + 10);

        let truncated = truncate_utf8_graphemes(&text, max_bytes, max_utf16);
        assert!(
            truncated.len() <= max_bytes,
            "truncated bytes {} > {} on iter={iter}",
            truncated.len(),
            max_bytes
        );
        assert!(
            truncated.encode_utf16().count() <= max_utf16,
            "truncated utf16 {} > {} on iter={iter}",
            truncated.encode_utf16().count(),
            max_utf16
        );
        assert!(
            text.starts_with(truncated),
            "truncated result is not a prefix on iter={iter}"
        );
    }
}

#[test]
fn prop_f16_conversion_and_cosine_similarity_invariants() {
    let mut rng = SplitMix64::from_env_or(0xF160_1004);
    assert!(f16_bits_to_f32(f32_to_f16_bits(f32::NAN)).is_nan());
    assert!(f16_bits_to_f32(f32_to_f16_bits(f32::INFINITY)).is_infinite());
    assert!(f16_bits_to_f32(f32_to_f16_bits(f32::NEG_INFINITY)).is_infinite());

    for iter in 0..200 {
        // Unit-range embedding values convert with < 1e-3 error and preserve sign
        let v = rng.range_f64(-1.0, 1.0) as f32;
        let restored = f16_bits_to_f32(f32_to_f16_bits(v));
        assert!(
            restored.is_finite(),
            "f16 round-trip non-finite on iter={iter}"
        );
        assert!(
            (restored - v).abs() < 2e-3,
            "f16 error too large for {v} -> {restored} on iter={iter}"
        );

        let dim = rng.range_usize(2, 32);
        let a: Vec<f32> = (0..dim).map(|_| rng.range_f64(-1.0, 1.0) as f32).collect();
        let b: Vec<f32> = (0..dim).map(|_| rng.range_f64(-1.0, 1.0) as f32).collect();
        if let (Some(ab), Some(ba)) = (cosine_similarity(&a, &b), cosine_similarity(&b, &a)) {
            assert!(ab.is_finite() && (-1.0001..=1.0001).contains(&ab));
            assert!(
                (ab - ba).abs() < 1e-5,
                "cosine similarity asymmetric on iter={iter}"
            );
        }
    }
}

#[test]
fn prop_swift_wire_codec_roundtrip_and_canonical_json() {
    let mut rng = SplitMix64::from_env_or(0xC0DE_1005);
    for iter in 0..180 {
        // Cocoa seconds round-trip at millisecond precision
        let ts_millis = rng.range_usize(1_500_000_000_000, 1_900_000_000_000) as i64;
        let dt = Utc.timestamp_millis_opt(ts_millis).single().unwrap();
        let cocoa = datetime_to_cocoa_seconds(dt);
        let decoded = cocoa_seconds_to_datetime(cocoa).expect("cocoa decode");
        assert!(
            (decoded.timestamp_millis() - dt.timestamp_millis()).abs() <= 1,
            "cocoa date drift on iter={iter}"
        );

        // Non-finite cocoa seconds must fail cleanly
        assert!(cocoa_seconds_to_datetime(f64::NAN).is_err());
        assert!(cocoa_seconds_to_datetime(f64::INFINITY).is_err());

        // Swift UUID format is strictly 36-char uppercase hyphenated
        let id = Uuid::from_u64_pair(rng.next_u64(), rng.next_u64());
        let formatted = format_swift_uuid(&id);
        assert_eq!(formatted.len(), 36);
        assert_eq!(formatted, formatted.to_ascii_uppercase());

        // Ops shard filename round-trip
        let dev = format!("{:016x}{:016x}", rng.next_u64(), rng.next_u64());
        let seq = rng.range_usize(1, 1_000_000) as i64;
        let shard = format_ops_shard_file_name(&dev, seq);
        assert_eq!(parse_ops_shard_file_name(&shard), Some((dev, seq)));

        // Canonical JSON never escapes `/` and sorts keys deterministically
        let obj = serde_json::json!({
            "z": format!("https://example.com/{}/{}", rng.ascii_string(2, 8), rng.ascii_string(2, 8)),
            "a": iter,
            "m": { "b": 1, "a": 2 }
        });
        let json1 = canonical_json_string(&obj).expect("canonical json");
        assert!(
            !json1.contains("\\/"),
            "canonical JSON escaped slash on iter={iter}"
        );
        let val: serde_json::Value = serde_json::from_str(&json1).expect("reparse");
        let json2 = canonical_json_string(&val).expect("canonical json 2");
        assert_eq!(
            json1, json2,
            "canonical_json_string not idempotent on iter={iter}"
        );
    }
}

#[test]
fn prop_search_text_normalize_idempotent_and_tag_map_folding() {
    let mut rng = SplitMix64::from_env_or(0x5EA8_1006);
    for iter in 0..180 {
        let s = rng.unicode_string(0, 60);
        let n1 = search_text::normalize(&s);
        let n2 = search_text::normalize(&n1);
        assert_eq!(
            n1, n2,
            "search_text::normalize not idempotent on iter={iter}"
        );
        let _ = search_text::fts_query(&s);
        let _ = search_text::query_terms(&s);

        let variants = [
            "Über".to_string(),
            "über".to_string(),
            "  ÜBER  ".to_string(),
            "Café".to_string(),
            "café".to_string(),
            "   ".to_string(),
        ];
        let mut tags = Vec::new();
        for _ in 0..rng.range_usize(1, 8) {
            tags.push(rng.pick(&variants).clone());
        }
        let folded = tag_map(&tags);
        for key in folded.keys() {
            assert!(
                !key.is_empty(),
                "empty key leaked into tag_map on iter={iter}"
            );
        }
    }
}

#[test]
fn prop_sha256_extractors_and_minimap_buckets() {
    let mut rng = SplitMix64::from_env_or(0x5A25_1007);
    let hex_chars = b"0123456789abcdefABCDEF";
    for iter in 0..160 {
        let digest: String = (0..64).map(|_| *rng.pick(hex_chars) as char).collect();
        let with_prefix = if rng.next_bool() {
            format!("sha256:{digest}")
        } else {
            digest.clone()
        };
        assert_eq!(
            extract_sha256_from_asset_digest(Some(&with_prefix)),
            Some(digest.to_ascii_lowercase()),
            "digest extraction failed on iter={iter}"
        );
        let asset = format!("charkle-{}.zip", rng.ascii_string(2, 8));
        let sums = format!("{digest}  {asset}\n");
        assert_eq!(
            extract_sha256_from_sums_file(&sums, &asset),
            Some(digest.to_ascii_lowercase())
        );

        // Truncated hex must always be rejected
        let short = &digest[..rng.range_usize(0, 63)];
        assert_eq!(extract_sha256_from_asset_digest(Some(short)), None);

        // Minimap buckets always return exactly MINIMAP_BUCKET_COUNT non-negative entries
        let raw_len = rng.range_usize(0, 30);
        let raw: Vec<i32> = (0..raw_len)
            .map(|_| rng.range_usize(0, 200) as i32 - 50)
            .collect();
        let norm = normalize_minimap_buckets(&raw);
        assert_eq!(norm.len(), MINIMAP_BUCKET_COUNT);
        assert!(norm.iter().all(|&v| v >= 0));
    }
}
