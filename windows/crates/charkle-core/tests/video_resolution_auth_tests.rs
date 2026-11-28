use std::sync::Arc;

use charkle_core::media::{
    build_http_cookie_header, format_netscape_cookies_txt, has_authenticated_cookies,
    parse_bilibili_quality_options, parse_youtube_innertube_quality_options,
    parse_yt_dlp_json_quality_options, EphemeralCookieFile, StoredVideoPlatformSession,
    VideoAuthPlatform, VideoAuthVaultStore, VideoCookieEntry, VideoPlatformAccountStatus,
};
use charkle_core::traits::InMemorySecretVault;
use serde_json::json;

#[test]
fn bilibili_playurl_parser_marks_login_and_vip_gates_across_auth_states() {
    let guest_payload = json!({
        "code": 0,
        "data": {
            "accept_quality": [120, 116, 112, 80, 64, 32, 16],
            "accept_description": [
                "超清 4K",
                "高清 1080P60",
                "高清 1080P+",
                "高清 1080P",
                "高清 720P",
                "清晰 480P",
                "流畅 360P"
            ],
            "dash": {
                "duration": 180,
                "video": [
                    { "id": 64, "codecid": 7, "width": 1280, "height": 720, "frameRate": "30", "bandwidth": 1500000, "codecs": "avc1.640028" },
                    { "id": 32, "codecid": 7, "width": 854, "height": 480, "frameRate": "30", "bandwidth": 750000, "codecs": "avc1.64001f" }
                ],
                "audio": [
                    { "id": 30280, "bandwidth": 192000 }
                ]
            }
        }
    });

    // 1. Guest (unauthenticated): 1080P+ and 4K are marked requires_login; 720P/480P are open.
    let guest_opts =
        parse_bilibili_quality_options(&guest_payload, Some(180.0), false, false, true);
    let q120 = guest_opts
        .iter()
        .find(|o| o.bilibili_qn == Some(120))
        .expect("4K");
    let q80 = guest_opts
        .iter()
        .find(|o| o.bilibili_qn == Some(80))
        .expect("1080P");
    let q64 = guest_opts
        .iter()
        .find(|o| o.bilibili_qn == Some(64))
        .expect("720P");
    assert!(q120.requires_login);
    assert!(q120.requires_vip);
    assert!(q80.requires_login);
    assert!(!q80.requires_vip);
    assert!(!q64.requires_login);
    assert!(q64.is_progressive);
    assert!(q64.file_size_bytes.unwrap_or(0) > 10_000_000);

    // 2. Signed-in regular user: 1080P (qn=80) appears in dash.video -> unlocked, H.264 preferred over AV1.
    let authed_payload = json!({
        "code": 0,
        "data": {
            "accept_quality": [120, 80, 64, 32],
            "accept_description": ["超清 4K", "高清 1080P", "高清 720P", "清晰 480P"],
            "dash": {
                "duration": 180,
                "video": [
                    { "id": 80, "codecid": 13, "width": 1920, "height": 1080, "frameRate": "30", "bandwidth": 2400000, "codecs": "av01.0.08M.08" },
                    { "id": 80, "codecid": 7, "width": 1920, "height": 1080, "frameRate": "30", "bandwidth": 3000000, "codecs": "avc1.640028" },
                    { "id": 64, "codecid": 7, "width": 1280, "height": 720, "frameRate": "30", "bandwidth": 1500000, "codecs": "avc1.640028" }
                ],
                "audio": [
                    { "id": 30280, "bandwidth": 192000 }
                ]
            }
        }
    });
    let authed_opts =
        parse_bilibili_quality_options(&authed_payload, Some(180.0), true, false, true);
    let authed_1080 = authed_opts
        .iter()
        .find(|o| o.bilibili_qn == Some(80))
        .expect("1080P");
    let authed_4k = authed_opts
        .iter()
        .find(|o| o.bilibili_qn == Some(120))
        .expect("4K");
    assert!(!authed_1080.requires_login);
    assert!(!authed_1080.requires_vip);
    assert_eq!(authed_1080.codec.as_deref(), Some("H.264"));
    assert!(authed_1080.requires_ffmpeg);
    assert!(!authed_4k.requires_login);
    assert!(authed_4k.requires_vip);

    // 3. Signed-in VIP user: 4K appears in dash.video -> completely unlocked.
    let vip_payload = json!({
        "code": 0,
        "data": {
            "accept_quality": [120, 80],
            "accept_description": ["超清 4K", "高清 1080P"],
            "dash": {
                "duration": 120,
                "video": [
                    { "id": 120, "codecid": 12, "width": 3840, "height": 2160, "frameRate": "60", "bandwidth": 12000000, "codecs": "hev1.1.6.L150.90" },
                    { "id": 80, "codecid": 7, "width": 1920, "height": 1080, "frameRate": "30", "bandwidth": 3200000, "codecs": "avc1.640028" }
                ],
                "audio": [
                    { "id": 30280, "bandwidth": 192000 }
                ]
            }
        }
    });
    let vip_opts = parse_bilibili_quality_options(&vip_payload, Some(120.0), true, true, true);
    let vip_4k = vip_opts
        .iter()
        .find(|o| o.bilibili_qn == Some(120))
        .expect("4K");
    assert!(!vip_4k.requires_login);
    assert!(!vip_4k.requires_vip);
    assert_eq!(vip_4k.height, 2160);
    assert_eq!(vip_4k.fps, Some(60));
    assert_eq!(vip_4k.codec.as_deref(), Some("HEVC"));
}

#[test]
fn yt_dlp_json_parser_deduplicates_buckets_and_adds_audio_size() {
    let payload = json!({
        "duration": 200.0,
        "formats": [
            { "format_id": "140", "ext": "m4a", "vcodec": "none", "acodec": "mp4a.40.2", "filesize": 3200000 },
            { "format_id": "18", "ext": "mp4", "width": 640, "height": 360, "fps": 30, "vcodec": "avc1.42001E", "acodec": "mp4a.40.2", "filesize": 12000000 },
            { "format_id": "22", "ext": "mp4", "width": 1280, "height": 720, "fps": 30, "vcodec": "avc1.64001F", "acodec": "mp4a.40.2", "filesize": 32000000 },
            { "format_id": "299", "ext": "mp4", "width": 1920, "height": 1080, "fps": 60, "vcodec": "avc1.64002a", "acodec": "none", "filesize": 78000000, "tbr": 3200.0 },
            { "format_id": "399", "ext": "mp4", "width": 1920, "height": 1080, "fps": 30, "vcodec": "av01.0.08M.08", "acodec": "none", "filesize": 45000000, "tbr": 1800.0 },
            { "format_id": "313", "ext": "webm", "width": 3840, "height": 2160, "fps": 60, "vcodec": "vp9", "acodec": "none", "filesize": 220000000, "tbr": 8800.0 }
        ]
    });

    let opts =
        parse_yt_dlp_json_quality_options(&payload, Some(VideoAuthPlatform::Youtube), true, true);
    let heights: Vec<u32> = opts.iter().map(|o| o.height).collect();
    assert_eq!(heights, vec![2160, 1080, 720, 360]);

    let q2160 = &opts[0];
    assert_eq!(q2160.label, "4K 超清 60帧");
    assert_eq!(q2160.codec.as_deref(), Some("VP9"));
    assert_eq!(q2160.file_size_bytes, Some(223_200_000));
    assert!(q2160.requires_ffmpeg);

    let q1080 = &opts[1];
    assert_eq!(q1080.codec.as_deref(), Some("H.264"));
    assert_eq!(q1080.fps, Some(60));
    assert_eq!(q1080.file_size_bytes, Some(81_200_000));

    let q720 = &opts[2];
    assert!(q720.is_progressive);
    assert!(!q720.requires_ffmpeg);
}

#[test]
fn youtube_innertube_parser_distinguishes_direct_and_engine_required_tiers() {
    let payload = json!({
        "streamingData": {
            "formats": [
                { "width": 640, "height": 360, "fps": 30, "mimeType": "video/mp4; codecs=\"avc1.42001E, mp4a.40.2\"", "contentLength": "9000000" }
            ],
            "adaptiveFormats": [
                { "width": 1920, "height": 1080, "fps": 60, "mimeType": "video/mp4; codecs=\"avc1.64002a\"", "contentLength": "60000000" },
                { "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"", "contentLength": "4000000" }
            ]
        }
    });

    let opts = parse_youtube_innertube_quality_options(&payload, false, false);
    assert_eq!(opts.len(), 2);
    assert_eq!(opts[0].height, 1080);
    assert!(opts[0].requires_yt_dlp);
    assert!(opts[0].requires_ffmpeg);
    assert_eq!(opts[0].file_size_bytes, Some(64_000_000));
    assert_eq!(opts[1].height, 360);
    assert!(opts[1].is_progressive);
    assert!(!opts[1].requires_yt_dlp);
}

#[tokio::test]
async fn video_auth_vault_and_ephemeral_cookies_sanitize_and_cleanup() {
    let vault = Arc::new(InMemorySecretVault::new());
    let store = VideoAuthVaultStore::new(vault);
    let cookies = vec![VideoCookieEntry {
        domain: ".youtube.com".to_string(),
        include_subdomains: true,
        path: "/".to_string(),
        secure: true,
        expires: 4_102_444_800,
        name: "__Secure-3PSID".to_string(),
        value: "valid_yt_token\r\nInjected: bad".to_string(),
    }];

    assert!(has_authenticated_cookies(
        VideoAuthPlatform::Youtube,
        &cookies
    ));
    let txt = format_netscape_cookies_txt(&cookies);
    assert!(!txt.contains("\r\nInjected"));
    assert!(txt.contains("__Secure-3PSID\tvalid_yt_tokenInjected: bad"));

    let hdr = build_http_cookie_header(&cookies, "www.youtube.com").expect("header");
    assert!(!hdr.contains('\r'));
    assert!(!hdr.contains('\n'));

    let session = StoredVideoPlatformSession {
        status: VideoPlatformAccountStatus {
            platform: VideoAuthPlatform::Youtube,
            signed_in: true,
            display_name: Some("Studio YT".to_string()),
            handle: None,
            avatar_url: None,
            is_vip: false,
            vip_label: None,
            cookie_count: cookies.len(),
            updated_at: Some("2026-11-28T00:00:00Z".to_string()),
        },
        cookies: cookies.clone(),
    };
    store.save_session(&session).await.expect("save");
    let loaded = store
        .load_session(VideoAuthPlatform::Youtube)
        .await
        .expect("load")
        .expect("present");
    assert_eq!(loaded.status.display_name.as_deref(), Some("Studio YT"));

    let tmp = tempfile::tempdir().expect("tempdir");
    let leaked_path;
    {
        let ef = EphemeralCookieFile::create(tmp.path(), &cookies).expect("create");
        leaked_path = ef.path().to_path_buf();
        assert!(leaked_path.is_file());
    }
    assert!(!leaked_path.exists());
}
