//! Encrypted video platform session store (`Bilibili`, `YouTube`, `Douyin`),
//! Netscape cookie serialization, and RAII ephemeral cookie file management.
//!
//! Security contract:
//! - Session cookies are persisted exclusively in `SecretVault` (`WinCredentialVault` DPAPI +
//!   Windows Credential Manager on Windows) — never as permanent plaintext files on disk.
//! - When an external tool such as `yt-dlp` requires `--cookies <path>`, `EphemeralCookieFile`
//!   writes a single-use file into staging and zeroes + removes it immediately on `Drop`.

use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use chrono::Utc;
use reqwest::Client;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use url::Url;
use uuid::Uuid;

use crate::douyin::DouyinURLParser;
use crate::error::{CoreError, CoreResult};
use crate::models::core::SocialPlatform;
use crate::traits::SecretVault;
use crate::video_platform::{VideoPlatformReference, VideoPlatformURLParser, STREAM_BROWSER_UA};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum VideoAuthPlatform {
    Bilibili,
    Youtube,
    Douyin,
}

impl VideoAuthPlatform {
    pub const ALL: [Self; 3] = [Self::Bilibili, Self::Youtube, Self::Douyin];

    pub fn vault_key(self) -> &'static str {
        match self {
            Self::Bilibili => "video.auth.session.bilibili.v1",
            Self::Youtube => "video.auth.session.youtube.v1",
            Self::Douyin => "video.auth.session.douyin.v1",
        }
    }

    pub fn display_name(self) -> &'static str {
        match self {
            Self::Bilibili => "Bilibili",
            Self::Youtube => "YouTube",
            Self::Douyin => "抖音",
        }
    }

    pub fn login_url(self) -> &'static str {
        match self {
            Self::Bilibili => "https://passport.bilibili.com/login",
            Self::Youtube => {
                "https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fwww.youtube.com%2F"
            }
            Self::Douyin => "https://www.douyin.com/",
        }
    }

    pub fn cookie_query_urls(self) -> &'static [&'static str] {
        match self {
            Self::Bilibili => &[
                "https://www.bilibili.com/",
                "https://api.bilibili.com/",
                "https://passport.bilibili.com/",
            ],
            Self::Youtube => &[
                "https://www.youtube.com/",
                "https://accounts.google.com/",
                "https://www.google.com/",
            ],
            Self::Douyin => &["https://www.douyin.com/", "https://www.iesdouyin.com/"],
        }
    }

    pub fn from_social_platform(platform: &SocialPlatform) -> Option<Self> {
        match platform {
            SocialPlatform::Bilibili => Some(Self::Bilibili),
            SocialPlatform::Youtube => Some(Self::Youtube),
            SocialPlatform::Douyin => Some(Self::Douyin),
            _ => None,
        }
    }

    pub fn detect_from_url(url: &Url) -> Option<Self> {
        if let Some(vref) = VideoPlatformURLParser::parse(url) {
            return match vref {
                VideoPlatformReference::Bilibili { .. } => Some(Self::Bilibili),
                VideoPlatformReference::Youtube { .. } => Some(Self::Youtube),
            };
        }
        if DouyinURLParser::parse(url).is_some()
            || DouyinURLParser::is_douyin_media_host(url.host_str())
        {
            return Some(Self::Douyin);
        }
        let host = url.host_str()?.to_ascii_lowercase();
        if host == "bilibili.com" || host.ends_with(".bilibili.com") {
            return Some(Self::Bilibili);
        }
        if host == "youtube.com" || host.ends_with(".youtube.com") || host == "youtu.be" {
            return Some(Self::Youtube);
        }
        if host == "douyin.com" || host.ends_with(".douyin.com") {
            return Some(Self::Douyin);
        }
        None
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoCookieEntry {
    pub domain: String,
    pub include_subdomains: bool,
    pub path: String,
    pub secure: bool,
    /// Unix expiration timestamp in seconds (`0` for session cookies).
    pub expires: i64,
    pub name: String,
    pub value: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoPlatformAccountStatus {
    pub platform: VideoAuthPlatform,
    pub signed_in: bool,
    pub display_name: Option<String>,
    pub handle: Option<String>,
    pub avatar_url: Option<String>,
    pub is_vip: bool,
    pub vip_label: Option<String>,
    pub cookie_count: usize,
    pub updated_at: Option<String>,
}

impl VideoPlatformAccountStatus {
    pub fn signed_out(platform: VideoAuthPlatform) -> Self {
        Self {
            platform,
            signed_in: false,
            display_name: None,
            handle: None,
            avatar_url: None,
            is_vip: false,
            vip_label: None,
            cookie_count: 0,
            updated_at: None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StoredVideoPlatformSession {
    pub status: VideoPlatformAccountStatus,
    pub cookies: Vec<VideoCookieEntry>,
}

fn sanitize_cookie_token(raw: &str) -> String {
    raw.chars().filter(|&c| !c.is_control()).collect()
}

/// Checks whether a set of extracted cookies contains real authenticated session credentials
/// for the given video platform (as opposed to anonymous visitor/tracking cookies).
pub fn has_authenticated_cookies(
    platform: VideoAuthPlatform,
    cookies: &[VideoCookieEntry],
) -> bool {
    let now_unix = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0);
    let has_non_empty = |target: &str| {
        cookies.iter().any(|c| {
            c.name == target
                && !c.value.trim().is_empty()
                && (c.expires <= 0 || c.expires >= now_unix)
        })
    };
    match platform {
        VideoAuthPlatform::Bilibili => has_non_empty("SESSDATA"),
        VideoAuthPlatform::Youtube => {
            has_non_empty("__Secure-3PSID")
                || has_non_empty("__Secure-1PSID")
                || has_non_empty("SAPISID")
                || has_non_empty("__Secure-3PAPISID")
                || has_non_empty("SID")
        }
        VideoAuthPlatform::Douyin => {
            has_non_empty("sessionid")
                || has_non_empty("sessionid_ss")
                || has_non_empty("sid_guard")
                || has_non_empty("uid_tt")
                || has_non_empty("uid_tt_ss")
        }
    }
}

fn cookie_domain_matches_host(entry: &VideoCookieEntry, host: &str) -> bool {
    let raw_domain = entry.domain.trim();
    let allow_subdomains = entry.include_subdomains || raw_domain.starts_with('.');
    let clean_domain = raw_domain.trim_start_matches('.').to_ascii_lowercase();
    let clean_host = host.trim().to_ascii_lowercase();
    if clean_domain.is_empty() || clean_host.is_empty() {
        return false;
    }
    if clean_host == clean_domain {
        return true;
    }
    allow_subdomains
        && clean_host.len() > clean_domain.len()
        && clean_host.ends_with(&clean_domain)
        && clean_host.as_bytes()[clean_host.len() - clean_domain.len() - 1] == b'.'
}

/// Builds an in-memory HTTP `Cookie` request header for an HTTPS `host`, respecting host-only vs.
/// domain-wide scoping, omitting expired entries, and stripping any control characters.
pub fn build_http_cookie_header(cookies: &[VideoCookieEntry], host: &str) -> Option<String> {
    let now_unix = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0);
    let mut pairs = Vec::new();
    let mut seen_names = std::collections::HashSet::new();

    for entry in cookies {
        if entry.expires > 0 && entry.expires < now_unix {
            continue;
        }
        if !cookie_domain_matches_host(entry, host) {
            continue;
        }
        // Only send root-scoped or broad-path cookies when calling arbitrary endpoints on `host`.
        let path_trimmed = entry.path.trim();
        if !path_trimmed.is_empty() && path_trimmed != "/" {
            continue;
        }
        let name = sanitize_cookie_token(&entry.name);
        let value = sanitize_cookie_token(&entry.value);
        if name.is_empty()
            || value.is_empty()
            || name.contains(';')
            || name.contains('=')
            || value.contains(';')
        {
            continue;
        }
        if seen_names.insert(name.clone()) {
            pairs.push(format!("{name}={value}"));
        }
    }

    (!pairs.is_empty()).then(|| pairs.join("; "))
}

/// Serializes cookie entries into standard Netscape `cookies.txt` format compatible with `yt-dlp`.
pub fn format_netscape_cookies_txt(cookies: &[VideoCookieEntry]) -> String {
    let mut out =
        String::from("# Netscape HTTP Cookie File\n# Generated transiently by Charkle\n\n");
    for entry in cookies {
        let domain = sanitize_cookie_token(entry.domain.trim())
            .trim_start_matches('#')
            .to_string();
        let name = sanitize_cookie_token(entry.name.trim());
        let value = sanitize_cookie_token(entry.value.trim());
        if domain.is_empty() || domain.contains(char::is_whitespace) || name.is_empty() {
            continue;
        }
        let path_raw = sanitize_cookie_token(entry.path.trim());
        let path = if path_raw.is_empty() {
            "/".to_string()
        } else {
            path_raw
        };
        let include_subdomains = if entry.include_subdomains || domain.starts_with('.') {
            "TRUE"
        } else {
            "FALSE"
        };
        let secure = if entry.secure { "TRUE" } else { "FALSE" };
        let expires = entry.expires.max(0);
        out.push_str(&format!(
            "{domain}\t{include_subdomains}\t{path}\t{secure}\t{expires}\t{name}\t{value}\n"
        ));
    }
    out
}

/// Single-use Netscape cookie file stored in staging for the lifetime of one `yt-dlp` subprocess.
/// Automatically zeroes and deletes the file on `Drop`.
pub struct EphemeralCookieFile {
    path: PathBuf,
}

impl EphemeralCookieFile {
    pub fn create(staging_dir: &Path, cookies: &[VideoCookieEntry]) -> CoreResult<Self> {
        fs::create_dir_all(staging_dir)?;
        let path = staging_dir.join(format!("charkle-ck-{}.txt", Uuid::new_v4().simple()));
        let payload = format_netscape_cookies_txt(cookies);
        let mut opts = OpenOptions::new();
        opts.create_new(true).write(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            opts.mode(0o600);
        }
        let mut file = opts.open(&path)?;
        file.write_all(payload.as_bytes())?;
        file.flush()?;
        Ok(Self { path })
    }

    pub fn path(&self) -> &Path {
        &self.path
    }
}

fn zero_and_remove_cookie_file(path: &Path) {
    if let Ok(meta) = fs::metadata(path) {
        if let Ok(mut file) = OpenOptions::new().write(true).open(path) {
            let len = meta.len().min(256 * 1024) as usize;
            let _ = file.write_all(&vec![0u8; len]);
            let _ = file.flush();
        }
    }
    let _ = fs::remove_file(path);
}

impl Drop for EphemeralCookieFile {
    fn drop(&mut self) {
        zero_and_remove_cookie_file(&self.path);
    }
}

/// Zeroes and removes any leftover `charkle-ck-*.txt` files in `staging_dir` that may have been
/// orphaned by an abnormal process termination or crash while a subprocess was running.
pub fn sweep_stale_ephemeral_cookie_files(staging_dir: &Path) -> usize {
    let Ok(entries) = fs::read_dir(staging_dir) else {
        return 0;
    };
    let mut swept = 0usize;
    for entry in entries.flatten() {
        let path = entry.path();
        let Some(name) = path.file_name().and_then(|n| n.to_str()) else {
            continue;
        };
        if name.starts_with("charkle-ck-") && name.ends_with(".txt") && path.is_file() {
            zero_and_remove_cookie_file(&path);
            swept += 1;
        }
    }
    swept
}

/// Three-state outcome of verifying Bilibili session cookies against `/x/web-interface/nav`,
/// separating explicit server-side expiry/revocation from transient network errors.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum BilibiliSessionVerifyOutcome {
    Authenticated(VideoPlatformAccountStatus),
    Unauthenticated,
    NetworkError,
}

/// Verifies Bilibili cookies live against `/x/web-interface/nav`, distinguishing expired/revoked
/// sessions (`Unauthenticated`) from transient connectivity failures (`NetworkError`).
pub async fn verify_bilibili_session_account_detailed(
    cookies: &[VideoCookieEntry],
) -> BilibiliSessionVerifyOutcome {
    let Some(cookie_header) = build_http_cookie_header(cookies, "api.bilibili.com") else {
        return BilibiliSessionVerifyOutcome::Unauthenticated;
    };
    let Ok(client) = Client::builder()
        .timeout(Duration::from_secs(10))
        .user_agent(STREAM_BROWSER_UA)
        .dns_resolver(crate::net_safety::public_dns_resolver())
        .redirect(crate::net_safety::same_origin_no_downgrade_redirect_policy(
            4,
        ))
        .build()
    else {
        return BilibiliSessionVerifyOutcome::NetworkError;
    };
    let Ok(mut resp) = client
        .get("https://api.bilibili.com/x/web-interface/nav")
        .header("Referer", "https://www.bilibili.com/")
        .header("Cookie", cookie_header)
        .send()
        .await
    else {
        return BilibiliSessionVerifyOutcome::NetworkError;
    };
    if !resp.status().is_success() {
        return BilibiliSessionVerifyOutcome::NetworkError;
    }
    let Ok(root) = crate::net_safety::read_bounded_json::<Value>(&mut resp, 512 * 1024).await
    else {
        return BilibiliSessionVerifyOutcome::NetworkError;
    };
    match root.get("code").and_then(Value::as_i64) {
        Some(-101) => return BilibiliSessionVerifyOutcome::Unauthenticated,
        Some(0) => {}
        _ => return BilibiliSessionVerifyOutcome::NetworkError,
    }
    let Some(data) = root.get("data").and_then(Value::as_object) else {
        return BilibiliSessionVerifyOutcome::NetworkError;
    };
    if data.get("isLogin").and_then(Value::as_bool) != Some(true) {
        return BilibiliSessionVerifyOutcome::Unauthenticated;
    }

    let uname = data
        .get("uname")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string);
    let mid = data.get("mid").and_then(Value::as_i64).filter(|&m| m > 0);
    let face = data
        .get("face")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(|s| {
            if let Some(rest) = s.strip_prefix("http://") {
                format!("https://{rest}")
            } else {
                s.to_string()
            }
        });
    let is_vip = data.get("vipStatus").and_then(Value::as_i64) == Some(1);
    let vip_label = if is_vip {
        data.get("vip")
            .and_then(|v| v.get("label"))
            .and_then(|l| l.get("text"))
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_string)
            .or_else(|| Some("大会员".to_string()))
    } else {
        None
    };

    BilibiliSessionVerifyOutcome::Authenticated(VideoPlatformAccountStatus {
        platform: VideoAuthPlatform::Bilibili,
        signed_in: true,
        display_name: uname.or_else(|| Some("Bilibili 账号".to_string())),
        handle: mid.map(|m| format!("UID {m}")),
        avatar_url: face,
        is_vip,
        vip_label,
        cookie_count: cookies.len(),
        updated_at: Some(Utc::now().to_rfc3339()),
    })
}

/// Verifies Bilibili cookies live against `/x/web-interface/nav` to fetch username, avatar,
/// and VIP (`大会员`) status.
pub async fn verify_bilibili_session_account(
    cookies: &[VideoCookieEntry],
) -> Option<VideoPlatformAccountStatus> {
    match verify_bilibili_session_account_detailed(cookies).await {
        BilibiliSessionVerifyOutcome::Authenticated(status) => Some(status),
        BilibiliSessionVerifyOutcome::Unauthenticated
        | BilibiliSessionVerifyOutcome::NetworkError => None,
    }
}

/// Builds a `VideoPlatformAccountStatus` from extracted cookies, enriching Bilibili with live
/// account & VIP details when reachable and rejecting explicitly expired/revoked Bilibili cookies.
pub async fn build_verified_account_status(
    platform: VideoAuthPlatform,
    cookies: &[VideoCookieEntry],
    hint_display_name: Option<String>,
) -> VideoPlatformAccountStatus {
    if !has_authenticated_cookies(platform, cookies) {
        return VideoPlatformAccountStatus::signed_out(platform);
    }

    if platform == VideoAuthPlatform::Bilibili {
        match verify_bilibili_session_account_detailed(cookies).await {
            BilibiliSessionVerifyOutcome::Authenticated(live) => return live,
            BilibiliSessionVerifyOutcome::Unauthenticated => {
                return VideoPlatformAccountStatus::signed_out(platform);
            }
            BilibiliSessionVerifyOutcome::NetworkError => {}
        }
    }

    let default_name = match platform {
        VideoAuthPlatform::Bilibili => "Bilibili 账号",
        VideoAuthPlatform::Youtube => "YouTube / Google 账号",
        VideoAuthPlatform::Douyin => "抖音账号",
    };

    let dede_uid = if platform == VideoAuthPlatform::Bilibili {
        cookies
            .iter()
            .find(|c| c.name == "DedeUserID" && !c.value.trim().is_empty())
            .map(|c| format!("UID {}", c.value.trim()))
    } else {
        None
    };

    VideoPlatformAccountStatus {
        platform,
        signed_in: true,
        display_name: hint_display_name
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
            .or_else(|| Some(default_name.to_string())),
        handle: dede_uid,
        avatar_url: None,
        is_vip: false,
        vip_label: None,
        cookie_count: cookies.len(),
        updated_at: Some(Utc::now().to_rfc3339()),
    }
}

/// Persists video platform login sessions exclusively via `SecretVault` (DPAPI on Windows).
#[derive(Clone)]
pub struct VideoAuthVaultStore {
    vault: Arc<dyn SecretVault>,
}

impl VideoAuthVaultStore {
    pub fn new(vault: Arc<dyn SecretVault>) -> Self {
        Self { vault }
    }

    pub async fn load_session(
        &self,
        platform: VideoAuthPlatform,
    ) -> CoreResult<Option<StoredVideoPlatformSession>> {
        let raw = self
            .vault
            .get_secret(platform.vault_key())
            .await
            .map_err(CoreError::InvalidOperation)?;
        let Some(json_str) = raw.filter(|s| !s.trim().is_empty()) else {
            return Ok(None);
        };
        let session: StoredVideoPlatformSession = serde_json::from_str(&json_str)
            .map_err(|e| CoreError::InvalidPayload(format!("视频平台登录凭据解析失败：{e}")))?;
        if !session.status.signed_in || !has_authenticated_cookies(platform, &session.cookies) {
            return Ok(None);
        }
        Ok(Some(session))
    }

    pub async fn save_session(&self, session: &StoredVideoPlatformSession) -> CoreResult<()> {
        let now_unix = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_secs() as i64)
            .unwrap_or(0);
        let mut pruned = session.clone();
        pruned
            .cookies
            .retain(|c| c.expires <= 0 || c.expires >= now_unix);
        pruned.status.cookie_count = pruned.cookies.len();
        let json_str = serde_json::to_string(&pruned)
            .map_err(|e| CoreError::InvalidPayload(format!("序列化视频平台登录凭据失败：{e}")))?;
        self.vault
            .set_secret(pruned.status.platform.vault_key(), &json_str)
            .await
            .map_err(CoreError::InvalidOperation)
    }

    pub async fn clear_session(&self, platform: VideoAuthPlatform) -> CoreResult<()> {
        self.vault
            .delete_secret(platform.vault_key())
            .await
            .map_err(CoreError::InvalidOperation)
    }

    pub async fn list_statuses(&self) -> Vec<VideoPlatformAccountStatus> {
        let mut out = Vec::with_capacity(VideoAuthPlatform::ALL.len());
        for platform in VideoAuthPlatform::ALL {
            let status = match self.load_session(platform).await {
                Ok(Some(sess)) => sess.status,
                _ => VideoPlatformAccountStatus::signed_out(platform),
            };
            out.push(status);
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::traits::InMemorySecretVault;

    fn sample_bili_cookies() -> Vec<VideoCookieEntry> {
        vec![
            VideoCookieEntry {
                domain: ".bilibili.com".to_string(),
                include_subdomains: true,
                path: "/".to_string(),
                secure: true,
                expires: 4_102_444_800,
                name: "SESSDATA".to_string(),
                value: "test_sessdata_token".to_string(),
            },
            VideoCookieEntry {
                domain: ".bilibili.com".to_string(),
                include_subdomains: true,
                path: "/".to_string(),
                secure: false,
                expires: 4_102_444_800,
                name: "DedeUserID".to_string(),
                value: "42001".to_string(),
            },
        ]
    }

    #[test]
    fn formats_netscape_cookies_and_builds_scoped_http_header() {
        let cookies = sample_bili_cookies();
        assert!(has_authenticated_cookies(
            VideoAuthPlatform::Bilibili,
            &cookies
        ));
        assert!(!has_authenticated_cookies(
            VideoAuthPlatform::Youtube,
            &cookies
        ));

        let txt = format_netscape_cookies_txt(&cookies);
        assert!(txt.starts_with("# Netscape HTTP Cookie File"));
        assert!(
            txt.contains(".bilibili.com\tTRUE\t/\tTRUE\t4102444800\tSESSDATA\ttest_sessdata_token")
        );

        let hdr = build_http_cookie_header(&cookies, "api.bilibili.com").expect("cookie header");
        assert!(hdr.contains("SESSDATA=test_sessdata_token"));
        assert!(hdr.contains("DedeUserID=42001"));
        assert!(build_http_cookie_header(&cookies, "example.com").is_none());
    }

    #[test]
    fn ephemeral_cookie_file_deletes_itself_on_drop() {
        let tmp = tempfile::tempdir().expect("tempdir");
        let path_copy;
        {
            let ef = EphemeralCookieFile::create(tmp.path(), &sample_bili_cookies())
                .expect("create ephemeral cookie file");
            path_copy = ef.path().to_path_buf();
            assert!(path_copy.is_file());
            let content = fs::read_to_string(&path_copy).expect("read");
            assert!(content.contains("SESSDATA"));
        }
        assert!(
            !path_copy.exists(),
            "ephemeral cookie file must be removed on drop"
        );
    }

    #[tokio::test]
    async fn vault_store_round_trips_and_clears_platform_sessions() {
        let vault = Arc::new(InMemorySecretVault::new());
        let store = VideoAuthVaultStore::new(vault);
        let cookies = sample_bili_cookies();
        let session = StoredVideoPlatformSession {
            status: VideoPlatformAccountStatus {
                platform: VideoAuthPlatform::Bilibili,
                signed_in: true,
                display_name: Some("测试创作者".to_string()),
                handle: Some("UID 42001".to_string()),
                avatar_url: None,
                is_vip: true,
                vip_label: Some("年度大会员".to_string()),
                cookie_count: cookies.len(),
                updated_at: Some("2026-11-28T00:00:00Z".to_string()),
            },
            cookies,
        };

        store.save_session(&session).await.expect("save");
        let loaded = store
            .load_session(VideoAuthPlatform::Bilibili)
            .await
            .expect("load")
            .expect("present");
        assert_eq!(loaded.status.display_name.as_deref(), Some("测试创作者"));
        assert!(loaded.status.is_vip);

        let statuses = store.list_statuses().await;
        assert_eq!(statuses.len(), 3);
        assert!(statuses[0].signed_in);
        assert!(!statuses[1].signed_in);

        store
            .clear_session(VideoAuthPlatform::Bilibili)
            .await
            .expect("clear");
        assert!(store
            .load_session(VideoAuthPlatform::Bilibili)
            .await
            .expect("load after clear")
            .is_none());
    }
}
