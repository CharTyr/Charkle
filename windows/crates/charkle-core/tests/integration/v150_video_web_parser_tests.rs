//! Unit tests for Charkle v1.5.0 video bookmarking (YouTube/Bilibili),
//! 5-layer universal web bookmark parser, and extractable link media detection.

use charkle_core::media::{
    MediaArtwork, SocialPostURLParser, VideoPlatformReference, VideoPlatformResolver,
    VideoPlatformURLParser, WebBookmarkResolver, XPostURLParser,
};
use charkle_core::models::core::{
    AssetRecord, AssetRichMetadata, MediaKind, SocialMediaAttachment, SocialMediaAttachmentKind,
    SocialPlatform, SocialPostMetadata, WebPageRichMetadata,
};
use image::{DynamicImage, Rgba, RgbaImage};
use url::Url;

#[test]
fn parses_youtube_and_bilibili_urls_and_share_copy() {
    let cases = [
        (
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=42s",
            SocialPlatform::Youtube,
            "yt:dQw4w9WgXcQ",
        ),
        (
            "https://youtu.be/dQw4w9WgXcQ?si=abc",
            SocialPlatform::Youtube,
            "yt:dQw4w9WgXcQ",
        ),
        (
            "https://www.youtube.com/shorts/abcdefghijk",
            SocialPlatform::Youtube,
            "yt:abcdefghijk",
        ),
        (
            "https://www.bilibili.com/video/BV1GJ411x7h7/?p=2",
            SocialPlatform::Bilibili,
            "bili:BV1GJ411x7h7:p2",
        ),
        (
            "https://www.bilibili.com/video/av170001",
            SocialPlatform::Bilibili,
            "bili:av170001",
        ),
        (
            "https://b23.tv/abc123X",
            SocialPlatform::Bilibili,
            "bili:short:abc123X",
        ),
    ];

    for (raw, expected_platform, expected_dedup) in cases {
        let u = Url::parse(raw).unwrap();
        let vref = VideoPlatformURLParser::parse(&u).expect(raw);
        assert_eq!(vref.platform(), expected_platform, "url={raw}");
        assert_eq!(vref.dedup_key(), expected_dedup, "url={raw}");

        let sref = SocialPostURLParser::parse(&u).expect(raw);
        assert_eq!(sref.platform(), expected_platform);
        assert_eq!(sref.dedup_key(), expected_dedup);
    }

    // Embedded Bilibili share copy
    let share = "【一个超赞的设计教程】 https://b23.tv/XyZ9870 复制打开";
    let extracted = SocialPostURLParser::extract_post_url(share).expect("extract b23.tv");
    assert_eq!(extracted.as_str(), "https://b23.tv/XyZ9870");
}

#[test]
fn bilibili_wbi_signing_and_proxy_allowlist_work() {
    let mut params = std::collections::BTreeMap::new();
    params.insert("bvid".to_string(), "BV1GJ411x7h7".to_string());
    params.insert("cid".to_string(), "12345".to_string());
    let signed = VideoPlatformResolver::sign_bilibili_wbi(
        &params,
        "7cd084941338484aae1ad9425b84077c",
        "4932caff0ff746eab6f01bf08b70ac45",
        1_700_000_000,
    );
    assert!(signed
        .iter()
        .any(|(k, v)| k == "bvid" && v == "BV1GJ411x7h7"));
    assert!(signed.iter().any(|(k, v)| k == "cid" && v == "12345"));
    assert!(signed.iter().any(|(k, v)| k == "wts" && v == "1700000000"));
    let rid = signed
        .iter()
        .find(|(k, _)| k == "w_rid")
        .map(|(_, v)| v.as_str())
        .expect("w_rid present");
    assert_eq!(rid.len(), 32);
    assert!(rid.bytes().all(|b| b.is_ascii_hexdigit()));

    assert!(XPostURLParser::is_allowed_social_proxy_host(Some(
        "i0.hdslb.com"
    )));
    assert!(XPostURLParser::is_allowed_social_proxy_host(Some(
        "i.ytimg.com"
    )));
    assert!(XPostURLParser::is_allowed_social_proxy_host(Some(
        "yt3.ggpht.com"
    )));
}

#[test]
fn extracts_timestamp_chapters_and_renders_16x9_video_card() {
    let desc =
        "Intro\n00:00 Opening Setup\n02:15 Key Lighting Breakdown\n1:05:30 Color Grading\nThanks!";
    let chapters = VideoPlatformResolver::extract_timestamp_chapters(desc);
    assert_eq!(chapters.len(), 3);
    assert_eq!(chapters[0], "00:00 Opening Setup");
    assert_eq!(chapters[1], "02:15 Key Lighting Breakdown");
    assert_eq!(chapters[2], "1:05:30 Color Grading");

    let meta = SocialPostMetadata {
        platform: SocialPlatform::Bilibili,
        author_name: "光影实验室".to_string(),
        author_handle: "UP 10086".to_string(),
        author_avatar_url: None,
        published_at_text: Some("2026-11-26".to_string()),
        body_text: "完整灯光拆解".to_string(),
        quoted_author: None,
        quoted_text: None,
        article_title: Some("室内电影布光 3 步法".to_string()),
        media_urls: vec!["https://i0.hdslb.com/bfs/archive/cover.jpg".to_string()],
        media_thumbnail_urls: vec!["https://i0.hdslb.com/bfs/archive/cover.jpg".to_string()],
        attachments: vec![SocialMediaAttachment::new(
            SocialMediaAttachmentKind::Video,
            "https://www.bilibili.com/video/BV1GJ411x7h7",
            Some("https://i0.hdslb.com/bfs/archive/cover.jpg".to_string()),
        )],
        has_video: true,
        video_url: None,
        reply_count: Some(180),
        repost_count: Some(420),
        like_count: Some(12_300),
        view_count: Some(185_000),
        original_url: "https://www.bilibili.com/video/BV1GJ411x7h7".to_string(),
        media_fetch_failed: false,
        video_duration_seconds: Some(754.0),
        video_summary: Some("讲解主光、轮廓光与环境补光的比例控制。".to_string()),
        video_outline: chapters,
        video_id: Some("BV1GJ411x7h7".to_string()),
        video_cid: Some(987_654),
    };
    assert_eq!(meta.formatted_video_duration().as_deref(), Some("12:34"));
    assert!(meta.has_video_summary_content());

    let cover = DynamicImage::ImageRgba8(RgbaImage::from_pixel(1280, 720, Rgba([28, 52, 92, 255])));
    let card = MediaArtwork::social_post_card_with_avatar(&meta, Some(&cover), None);
    assert_eq!((card.width(), card.height()), (1280, 720));

    let vref = VideoPlatformReference::Bilibili {
        bvid: Some("BV1GJ411x7h7".to_string()),
        aid: None,
        short_url: None,
        page: None,
        canonical_url: Url::parse("https://www.bilibili.com/video/BV1GJ411x7h7").unwrap(),
    };
    assert_eq!(
        vref.canonical_url().as_str(),
        "https://www.bilibili.com/video/BV1GJ411x7h7"
    );
}

#[test]
fn universal_web_parser_extracts_json_ld_iso8601_oembed_videos_lazy_images_and_lead_paragraphs() {
    let html = r#"<!doctype html>
<html>
<head>
  <title>Ignored Fallback Title</title>
  <link rel="alternate" type="application/json+oembed" href="/oembed.json?url=demo">
  <link rel="canonical" href="https://studio.example.com/reel/lighting">
  <script type="application/ld+json">
  {
    "@context": "https://schema.org",
    "@graph": [
      {
        "@type": "VideoObject",
        "name": "Cinematic Volumetric Lighting Study",
        "description": "Deep breakdown of volumetric scattering and subtle color contrast.",
        "author": { "@type": "Person", "name": "Maya Lin" },
        "publisher": { "@type": "Organization", "name": "Studio Example" },
        "uploadDate": "2026-11-20T10:30:00Z",
        "duration": "PT1H2M5S",
        "contentUrl": "https://cdn.example.com/videos/volumetric.mp4",
        "thumbnailUrl": ["https://cdn.example.com/posters/volumetric.jpg"]
      }
    ]
  }
  </script>
</head>
<body>
  <article>
    <video poster="/posters/fallback.jpg">
      <source src="/media/reel.mp4" type="video/mp4">
    </video>
    <img data-original="/images/still-01.webp" width="1200" height="800" />
    <img src="/images/pixel.gif" width="1" height="1" />
    <p>This first readable paragraph explains how practical key fixtures shape architectural depth across dark surfaces.</p>
  </article>
</body>
</html>"#;

    let base = Url::parse("https://studio.example.com/reel/lighting").unwrap();
    let parsed = WebBookmarkResolver::parse_html_rich(html, Some(&base));

    assert_eq!(
        parsed.title.as_deref(),
        Some("Cinematic Volumetric Lighting Study")
    );
    assert_eq!(parsed.author_name.as_deref(), Some("Maya Lin"));
    assert_eq!(parsed.site_name.as_deref(), Some("Studio Example"));
    assert_eq!(
        parsed.published_at_text.as_deref(),
        Some("2026-11-20T10:30:00Z")
    );
    assert_eq!(parsed.duration_seconds, Some(3725.0));
    assert!(parsed.is_video_page);
    assert_eq!(
        parsed.oembed_url.as_deref(),
        Some("https://studio.example.com/oembed.json?url=demo")
    );
    assert!(parsed
        .video_candidates
        .contains(&"https://cdn.example.com/videos/volumetric.mp4".to_string()));
    assert!(parsed
        .video_candidates
        .contains(&"https://studio.example.com/media/reel.mp4".to_string()));
    assert!(parsed
        .image_candidates
        .contains(&"https://studio.example.com/images/still-01.webp".to_string()));
    assert!(!parsed
        .image_candidates
        .iter()
        .any(|u| u.contains("pixel.gif")));
}

#[test]
fn asset_extractable_link_attachments_covers_social_video_and_rich_webpages() {
    let mut web_asset = AssetRecord::new("Design Essay", "essay.url");
    web_asset.media_kind = MediaKind::WebBookmark;
    web_asset.rich_metadata = Some(AssetRichMetadata {
        web_page: Some(WebPageRichMetadata {
            site_name: Some("Studio Journal".to_string()),
            author_name: Some("Aria".to_string()),
            published_at_text: Some("2026-11-25".to_string()),
            summary: Some("Visual rhythm notes.".to_string()),
            attachments: vec![
                SocialMediaAttachment::new(
                    SocialMediaAttachmentKind::Video,
                    "https://cdn.example.com/clip.mp4",
                    Some("https://cdn.example.com/hero.jpg".to_string()),
                ),
                SocialMediaAttachment::new(
                    SocialMediaAttachmentKind::Photo,
                    "https://cdn.example.com/still.png",
                    None,
                ),
            ],
            has_video: true,
            duration_seconds: Some(95.0),
            canonical_url: Some("https://cdn.example.com/essay".to_string()),
        }),
        ..AssetRichMetadata::default()
    });

    let atts = web_asset.extractable_link_attachments();
    assert_eq!(atts.len(), 2);
    assert_eq!(atts[0].kind, SocialMediaAttachmentKind::Video);
    assert_eq!(atts[1].kind, SocialMediaAttachmentKind::Photo);
}

#[test]
fn parses_bilibili_tracking_query_bvid_and_known_video_sites() {
    let tracked = Url::parse(
        "https://www.bilibili.com/video/BV14i1Ez8Ejb/?spm_id_from=333.1007.top_right_bar_window_default_collection.content.click&vd_source=2f4a6384300e501a531ad8a044d02080",
    )
    .unwrap();
    let vref = VideoPlatformURLParser::parse(&tracked).expect("parse tracked Bilibili URL");
    assert_eq!(vref.platform(), SocialPlatform::Bilibili);
    assert_eq!(vref.dedup_key(), "bili:BV14i1Ez8Ejb");
    assert_eq!(
        vref.canonical_url().as_str(),
        "https://www.bilibili.com/video/BV14i1Ez8Ejb"
    );

    // Lowercase `bv` prefix and `?bvid=` list/watchlater URLs
    let lower_bv = Url::parse("https://www.bilibili.com/video/bv14i1Ez8Ejb").unwrap();
    assert_eq!(
        VideoPlatformURLParser::parse(&lower_bv)
            .expect("lowercase bv")
            .dedup_key(),
        "bili:BV14i1Ez8Ejb"
    );
    let list_url =
        Url::parse("https://www.bilibili.com/list/watchlater?bvid=BV14i1Ez8Ejb&p=2").unwrap();
    let list_ref = VideoPlatformURLParser::parse(&list_url).expect("parse ?bvid=");
    assert_eq!(list_ref.dedup_key(), "bili:BV14i1Ez8Ejb:p2");

    // Dedicated generic video watch pages are auto-recognized as video sites
    for video_site in [
        "https://vimeo.com/123456789",
        "https://www.dailymotion.com/video/x8abcde",
        "https://www.bilibili.com/bangumi/play/ep123456",
        "https://www.twitch.tv/videos/987654321",
        "https://www.nicovideo.jp/watch/sm9",
        "https://www.acfun.cn/v/ac12345678",
        "https://v.qq.com/x/cover/mzc00200abc123/z0041xyz.html",
        "https://www.iqiyi.com/v_19rr7abcde.html",
        "https://v.youku.com/v_show/id_XNjA0MjAw.html",
        "https://www.tiktok.com/@creator/video/7321098765432109876",
    ] {
        let u = Url::parse(video_site).unwrap();
        assert!(
            VideoPlatformURLParser::is_known_video_site_url(&u),
            "expected video site match for {video_site}"
        );
    }
    assert!(!VideoPlatformURLParser::is_known_video_site_url(
        &Url::parse("https://example.com/blog/typography-guide").unwrap()
    ));

    // Title suffix cleanup
    assert_eq!(
        VideoPlatformResolver::strip_video_site_title_suffix(
            SocialPlatform::Bilibili,
            "After Effect PV文字教学#19 type shit文字插件_哔哩哔哩_bilibili",
        ),
        "After Effect PV文字教学#19 type shit文字插件"
    );
    assert_eq!(
        VideoPlatformResolver::strip_video_site_title_suffix(
            SocialPlatform::Youtube,
            "Kinetic Type Breakdown - YouTube",
        ),
        "Kinetic Type Breakdown"
    );
}

#[test]
fn bilibili_html_and_gzip_fallback_and_structural_fallback_never_drop_video_identity() {
    use flate2::write::GzEncoder;
    use flate2::Compression;
    use std::io::Write;

    let state_html = r#"<!doctype html><html><head>
        <title>After Effect PV文字教学#19 type shit文字插件_哔哩哔哩_bilibili</title>
        <meta itemprop="image" content="//i0.hdslb.com/bfs/archive/sample_cover.jpg">
        <script>window.__INITIAL_STATE__={"videoData":{"bvid":"BV14i1Ez8Ejb","aid":117684133961351,"cid":555666,"duration":365,"title":"After Effect PV文字教学#19 type shit文字插件","desc":"00:00 前言\n00:55 文字动画","pic":"http://i0.hdslb.com/bfs/archive/sample_cover.jpg","pubdate":1795773600,"owner":{"name":"MotionLab","mid":42001,"face":"http://i0.hdslb.com/bfs/face/avatar.jpg"},"stat":{"view":12000,"like":980,"reply":45,"share":120}}};(function(){})();</script>
        </head><body></body></html>"#;

    // 1. Gzip-encoded Bilibili HTML decodes transparently even without HTTP auto-decompression
    let mut enc = GzEncoder::new(Vec::new(), Compression::default());
    enc.write_all(state_html.as_bytes()).unwrap();
    let gz_bytes = enc.finish().unwrap();
    let decoded = WebBookmarkResolver::decode_html(&gz_bytes, Some("text/html; charset=utf-8"));
    assert!(decoded.contains("BV14i1Ez8Ejb"));

    let parsed_web = WebBookmarkResolver::parse_html_rich(
        &decoded,
        Some(&Url::parse("https://www.bilibili.com/video/BV14i1Ez8Ejb/").unwrap()),
    );
    assert!(parsed_web.is_video_page);
    assert!(parsed_web
        .image_candidates
        .iter()
        .any(|u| u.contains("i0.hdslb.com/bfs/archive/sample_cover.jpg")));

    // 2. Tier 2 `__INITIAL_STATE__` parser extracts full metadata + HTTPS cover + duration
    let info = VideoPlatformResolver::parse_bilibili_html_fallback(
        &decoded,
        Some("BV14i1Ez8Ejb"),
        None,
        None,
    )
    .expect("parse __INITIAL_STATE__");
    assert_eq!(info.bvid, "BV14i1Ez8Ejb");
    assert_eq!(info.cid, 555_666);
    assert_eq!(info.title, "After Effect PV文字教学#19 type shit文字插件");
    assert_eq!(info.owner_name, "MotionLab");
    assert_eq!(info.duration_seconds, 365.0);
    assert_eq!(
        info.cover_url.as_ref().map(Url::as_str),
        Some("https://i0.hdslb.com/bfs/archive/sample_cover.jpg")
    );

    // 3. Tier 2 meta-only HTML fallback (when `__INITIAL_STATE__` is absent)
    let meta_only_html = r#"<!doctype html><html><head>
        <title>After Effect PV文字教学#19 type shit文字插件_哔哩哔哩_bilibili</title>
        <meta itemprop="image" content="//i0.hdslb.com/bfs/archive/meta_cover.jpg">
        <meta itemprop="description" content="AE 动效文字教程">
        </head><body></body></html>"#;
    let meta_info = VideoPlatformResolver::parse_bilibili_html_fallback(
        meta_only_html,
        Some("BV14i1Ez8Ejb"),
        None,
        None,
    )
    .expect("parse meta-only HTML");
    assert_eq!(
        meta_info.title,
        "After Effect PV文字教学#19 type shit文字插件"
    );
    assert_eq!(
        meta_info.cover_url.as_ref().map(Url::as_str),
        Some("https://i0.hdslb.com/bfs/archive/meta_cover.jpg")
    );

    // 4. Tier 3 structural fallback preserves Bilibili platform, video ID & cleaned title
    let vref = VideoPlatformURLParser::parse(
        &Url::parse("https://www.bilibili.com/video/BV14i1Ez8Ejb/?spm_id_from=abc").unwrap(),
    )
    .unwrap();
    let fallback = VideoPlatformResolver::build_fallback_post(
        &vref,
        Some("After Effect PV文字教学#19 type shit文字插件_哔哩哔哩_bilibili"),
    );
    assert_eq!(fallback.metadata.platform, SocialPlatform::Bilibili);
    assert!(fallback.metadata.has_video);
    assert_eq!(fallback.metadata.video_id.as_deref(), Some("BV14i1Ez8Ejb"));
    assert_eq!(
        fallback.metadata.article_title.as_deref(),
        Some("After Effect PV文字教学#19 type shit文字插件")
    );
    assert!(fallback.primary_media_download_url.is_none());
}

#[test]
fn video_kind_filter_includes_local_videos_and_online_video_bookmarks() {
    use charkle_core::db::LibraryDatabase;
    use charkle_core::models::core::FilterCriteria;
    use tempfile::tempdir;

    let tmp = tempdir().unwrap();
    let db = LibraryDatabase::open(&tmp.path().join("Library.sqlite3")).unwrap();

    let mut local_video = AssetRecord::new("Local Clip", "clip.mp4");
    local_video.media_kind = MediaKind::Video;

    let mut bili_video = AssetRecord::new("AE 文字插件教程", "ae.md");
    bili_video.media_kind = MediaKind::WebBookmark;
    bili_video.rich_metadata = Some(AssetRichMetadata {
        social_post: Some(SocialPostMetadata {
            platform: SocialPlatform::Bilibili,
            author_name: "MotionLab".to_string(),
            author_handle: "UP 1".to_string(),
            author_avatar_url: None,
            published_at_text: None,
            body_text: String::new(),
            quoted_author: None,
            quoted_text: None,
            article_title: Some("AE 文字插件教程".to_string()),
            media_urls: Vec::new(),
            media_thumbnail_urls: Vec::new(),
            attachments: Vec::new(),
            has_video: true,
            video_url: Some("https://www.bilibili.com/video/BV14i1Ez8Ejb".to_string()),
            reply_count: None,
            repost_count: None,
            like_count: None,
            view_count: None,
            original_url: "https://www.bilibili.com/video/BV14i1Ez8Ejb".to_string(),
            media_fetch_failed: false,
            video_duration_seconds: Some(365.0),
            video_summary: None,
            video_outline: Vec::new(),
            video_id: Some("BV14i1Ez8Ejb".to_string()),
            video_cid: None,
        }),
        ..AssetRichMetadata::default()
    });

    let mut vimeo_web = AssetRecord::new("Vimeo Reel", "vimeo.url");
    vimeo_web.media_kind = MediaKind::WebBookmark;
    vimeo_web.rich_metadata = Some(AssetRichMetadata {
        web_page: Some(WebPageRichMetadata {
            site_name: Some("Vimeo".to_string()),
            author_name: None,
            published_at_text: None,
            summary: None,
            attachments: Vec::new(),
            has_video: true,
            duration_seconds: Some(120.0),
            canonical_url: Some("https://vimeo.com/123456789".to_string()),
        }),
        ..AssetRichMetadata::default()
    });

    let mut plain_web = AssetRecord::new("Typography Article", "article.url");
    plain_web.media_kind = MediaKind::WebBookmark;

    let mut douyin_photo = AssetRecord::new("Douyin Gallery", "dy_note.md");
    douyin_photo.media_kind = MediaKind::WebBookmark;
    douyin_photo.rich_metadata = Some(AssetRichMetadata {
        social_post: Some(SocialPostMetadata {
            platform: SocialPlatform::Douyin,
            author_name: "Designer".to_string(),
            author_handle: "designer".to_string(),
            author_avatar_url: None,
            published_at_text: None,
            body_text: "Photo set".to_string(),
            quoted_author: None,
            quoted_text: None,
            article_title: None,
            media_urls: Vec::new(),
            media_thumbnail_urls: Vec::new(),
            attachments: Vec::new(),
            has_video: false,
            video_url: None,
            reply_count: None,
            repost_count: None,
            like_count: None,
            view_count: None,
            original_url: "https://www.douyin.com/note/7321098765432109876".to_string(),
            media_fetch_failed: false,
            video_duration_seconds: None,
            video_summary: None,
            video_outline: Vec::new(),
            video_id: None,
            video_cid: None,
        }),
        ..AssetRichMetadata::default()
    });

    for item in [
        &local_video,
        &bili_video,
        &vimeo_web,
        &plain_web,
        &douyin_photo,
    ] {
        db.save_asset_locally(item, false).unwrap();
    }

    let video_filter = FilterCriteria {
        kinds: [MediaKind::Video].into_iter().collect(),
        ..FilterCriteria::default()
    };
    let filtered = db.fetch_assets(&video_filter, None).unwrap();
    let ids: Vec<_> = filtered.iter().map(|a| a.id).collect();
    assert!(
        ids.contains(&local_video.id),
        "must include local MP4 video"
    );
    assert!(
        ids.contains(&bili_video.id),
        "must include Bilibili video bookmark"
    );
    assert!(
        ids.contains(&vimeo_web.id),
        "must include generic video webpage"
    );
    assert!(
        !ids.contains(&plain_web.id),
        "must exclude non-video webpage"
    );
    assert!(
        !ids.contains(&douyin_photo.id),
        "must exclude non-video Douyin photo note"
    );
}
