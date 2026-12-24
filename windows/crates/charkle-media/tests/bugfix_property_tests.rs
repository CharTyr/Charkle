//! Deterministic property-based tests for historically fixed bugs in `charkle-media`.
//! Set `CHARKLE_PBT_SEED=<u64>` to fuzz with a custom seed or reproduce any failure verbatim.

use charkle_media::artwork::{parse_css_hex_rgb, parse_hex_rgb};
use charkle_media::document_diff::tokenize_inline_atoms;
use charkle_media::resolvers::{
    canonical_dedup_key, parse_iso8601_duration, validate_social_proxy_url,
};
use charkle_media::version_stack::are_media_kinds_stack_compatible;
use charkle_media::video_auth::{
    build_http_cookie_header, format_netscape_cookies_txt, VideoCookieEntry,
};
use charkle_media::video_platform::{
    compute_bounded_upstream_range, rewrite_hls_playlist_for_proxy,
};
use charkle_media::xiaohongshu::validate_xhs_proxy_url;
use charkle_types::models::MediaKind;
use url::Url;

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

    fn range_usize(&mut self, lo: usize, hi_inclusive: usize) -> usize {
        let span = (hi_inclusive - lo) as u64 + 1;
        lo + (self.next_u64() % span) as usize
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
}

#[test]
fn prop_social_and_xhs_proxy_ssrf_guards() {
    let mut rng = SplitMix64::from_env_or(0x50C1_2001);
    for iter in 0..200 {
        let sub = rng.ascii_string(1, 8);
        let path = rng.ascii_string(1, 12);
        let bad_urls = [
            format!("http://sns-webpic-qc.xhscdn.com/{path}.jpg"),
            format!("https://{sub}xhscdn.com/{path}.jpg"),
            format!("https://xhscdn.com.{sub}.evil.com/{path}.jpg"),
            format!("https://pbs.twimg.com.{sub}.attacker.net/{path}.jpg"),
            format!("https://127.0.0.1/{path}.jpg"),
            format!("https://169.254.169.254/{path}"),
            format!("https://user:pass@sns-webpic-qc.xhscdn.com/{path}.jpg"),
            "file:///etc/passwd".to_string(),
        ];
        for raw in bad_urls {
            assert!(
                validate_xhs_proxy_url(&raw).is_err(),
                "XHS proxy allowed {raw} on iter={iter}"
            );
            assert!(
                validate_social_proxy_url(&raw).is_err(),
                "Social proxy allowed {raw} on iter={iter}"
            );
        }

        let valid_xhs = format!("https://{sub}.xhscdn.com/{path}.jpg");
        assert!(validate_xhs_proxy_url(&valid_xhs).is_ok());
        assert!(validate_social_proxy_url(&valid_xhs).is_ok());
    }
}

#[test]
fn prop_canonical_dedup_key_collapses_social_tracking_noise() {
    let mut rng = SplitMix64::from_env_or(0xDED0_2002);
    for iter in 0..160 {
        let utm = rng.ascii_string(2, 8);
        let tweet_id = format!(
            "1{}",
            rng.next_u64() % 900_000_000_000_000_000 + 100_000_000_000_000_000
        );
        let x_base = format!("https://x.com/user/status/{tweet_id}");
        let x_noisy =
            format!("https://twitter.com/user/status/{tweet_id}?s=20&t={utm}&utm_source=share#top");
        assert_eq!(
            canonical_dedup_key(&x_base),
            canonical_dedup_key(&x_noisy),
            "X canonical_dedup_key mismatch on iter={iter}"
        );

        let yt_id = rng.ascii_string(11, 11);
        let yt_base = format!("https://www.youtube.com/watch?v={yt_id}");
        let yt_short = format!(
            "https://youtu.be/{yt_id}?si={utm}&t={}",
            rng.range_usize(1, 900)
        );
        assert_eq!(
            canonical_dedup_key(&yt_base),
            canonical_dedup_key(&yt_short),
            "YouTube canonical_dedup_key mismatch on iter={iter}"
        );

        let bv = format!("BV1{}", rng.ascii_string(9, 9).replace(['-', '_'], "A"));
        let bili_base = format!("https://www.bilibili.com/video/{bv}");
        let bili_noisy =
            format!("https://www.bilibili.com/video/{bv}/?spm_id_from=333.1007&vd_source={utm}");
        assert_eq!(
            canonical_dedup_key(&bili_base),
            canonical_dedup_key(&bili_noisy),
            "Bilibili canonical_dedup_key mismatch on iter={iter}"
        );
    }
}

#[test]
fn prop_video_cookie_header_strips_controls_and_scopes_hosts() {
    let mut rng = SplitMix64::from_env_or(0xC00E_2003);
    let controls = ['\r', '\n', '\t', '\0', '\x0b', '\x0c'];

    for iter in 0..160 {
        let mut dirty_val = rng.ascii_string(4, 16);
        for _ in 0..rng.range_usize(1, 4) {
            dirty_val.push(*rng.pick(&controls));
        }
        let entries = vec![
            VideoCookieEntry {
                domain: ".bilibili.com".to_string(),
                include_subdomains: true,
                path: "/".to_string(),
                secure: true,
                expires: 0,
                name: "SESSDATA".to_string(),
                value: dirty_val,
            },
            VideoCookieEntry {
                domain: "evil.example.com".to_string(),
                include_subdomains: true,
                path: "/".to_string(),
                secure: true,
                expires: 0,
                name: "LEAK".to_string(),
                value: "secret".to_string(),
            },
        ];

        let header = build_http_cookie_header(&entries, "api.bilibili.com")
            .expect("expected bilibili cookie header");
        assert!(!header.contains('\r') && !header.contains('\n') && !header.contains('\0'));
        assert!(
            !header.contains("LEAK="),
            "cross-domain cookie leaked on iter={iter}"
        );

        let unrelated = build_http_cookie_header(&entries, "api.attacker.com");
        assert!(
            unrelated.is_none(),
            "cookie leaked to unrelated host on iter={iter}"
        );

        let netscape = format_netscape_cookies_txt(&entries);
        for line in netscape
            .lines()
            .filter(|l| !l.starts_with('#') && !l.is_empty())
        {
            assert_eq!(
                line.split('\t').count(),
                7,
                "malformed Netscape cookie line on iter={iter}"
            );
        }
    }
}

#[test]
fn prop_bounded_upstream_range_always_finite_and_capped() {
    let mut rng = SplitMix64::from_env_or(0x8A46_2004);
    for iter in 0..200 {
        let start = rng.next_u64() % 100_000_000;
        let open_ended = format!("bytes={start}-");
        let bounded = compute_bounded_upstream_range(Some(&open_ended))
            .expect("open-ended range should bound");
        let rest = bounded.strip_prefix("bytes=").expect("bytes= prefix");
        let (s_str, e_str) = rest.split_once('-').expect("start-end");
        let s: u64 = s_str.parse().expect("start u64");
        let e: u64 = e_str.parse().expect("end u64");
        assert_eq!(s, start);
        assert!(
            e >= s && (e - s) <= 8 * 1024 * 1024,
            "unbounded window on iter={iter}"
        );

        // Inverted ranges must always return None
        if start > 0 {
            let inverted = format!("bytes={start}-{}", start - 1);
            assert!(
                compute_bounded_upstream_range(Some(&inverted)).is_none(),
                "inverted range accepted on iter={iter}"
            );
        }
    }
}

#[test]
fn prop_hls_playlist_proxy_rewrite_rejects_ssrf_and_non_https() {
    let mut rng = SplitMix64::from_env_or(0x0150_2005);
    let base = Url::parse("https://cdn.example.com/live/master.m3u8").unwrap();
    for iter in 0..100 {
        let seg = rng.ascii_string(3, 10);
        let playlist = format!(
            "#EXTM3U\n#EXTINF:4.0,\nhttps://cdn.example.com/live/{seg}.ts\n#EXTINF:4.0,\nhttp://127.0.0.1:8080/evil.ts\n#EXTINF:4.0,\nhttps://169.254.169.254/meta.ts\n"
        );
        let rewritten = rewrite_hls_playlist_for_proxy(&playlist, &base, None, None);
        assert!(
            rewritten.contains("http://charkle-media.localhost/proxy-video-stream"),
            "valid HTTPS segment not proxied on iter={iter}"
        );
        assert!(
            !rewritten.contains("127.0.0.1") && !rewritten.contains("169.254.169.254"),
            "SSRF segment leaked into rewritten HLS playlist on iter={iter}"
        );
    }
}

#[test]
fn prop_iso8601_duration_stack_compat_hex_and_tokenizer() {
    let mut rng = SplitMix64::from_env_or(0x70E0_2006);
    let all_kinds = [
        MediaKind::Image,
        MediaKind::AnimatedImage,
        MediaKind::DesignFile,
        MediaKind::Video,
        MediaKind::Audio,
        MediaKind::Document,
        MediaKind::WebBookmark,
        MediaKind::Model3D,
    ];

    // MediaKind stack compatibility must be a strict equivalence relation
    for &a in &all_kinds {
        assert!(are_media_kinds_stack_compatible(a, a));
        for &b in &all_kinds {
            assert_eq!(
                are_media_kinds_stack_compatible(a, b),
                are_media_kinds_stack_compatible(b, a)
            );
            for &c in &all_kinds {
                if are_media_kinds_stack_compatible(a, b) && are_media_kinds_stack_compatible(b, c)
                {
                    assert!(are_media_kinds_stack_compatible(a, c));
                }
            }
        }
    }

    for iter in 0..160 {
        // ISO-8601 duration exact math
        let h = rng.range_usize(0, 12);
        let m = rng.range_usize(0, 59);
        let s = rng.range_usize(0, 59);
        let iso = format!("PT{h}H{m}M{s}S");
        let parsed = parse_iso8601_duration(&iso).expect("valid ISO-8601 duration");
        let expected = (h * 3600 + m * 60 + s) as f64;
        assert!(
            (parsed - expected).abs() < 1e-6,
            "duration mismatch on iter={iter}"
        );

        // Hex RGB round-trip
        let r = rng.range_usize(0, 255) as u8;
        let g = rng.range_usize(0, 255) as u8;
        let b = rng.range_usize(0, 255) as u8;
        let hex = format!("#{r:02x}{g:02X}{b:02x}");
        assert_eq!(parse_hex_rgb(&hex), Some([r, g, b]));
        assert_eq!(parse_css_hex_rgb(&hex), Some([r, g, b]));

        // Inline atom tokenizer must be a lossless partition of the original string
        let sample = format!(
            "2026-12-04 预算 ¥{}.50 设计{}测试 (v{})",
            rng.range_usize(1, 9999),
            rng.ascii_string(1, 10),
            rng.range_usize(1, 9)
        );
        let joined = tokenize_inline_atoms(&sample).concat();
        assert_eq!(
            joined, sample,
            "tokenize_inline_atoms lost characters on iter={iter}"
        );
    }
}
