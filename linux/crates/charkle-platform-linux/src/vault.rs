use crate::{PlatformError, PlatformResult};
use std::collections::HashMap;
use std::fs;
use std::path::PathBuf;

const SERVICE_NAME: &str = "com.chartyr.charkle";

/// Stores a secret in the Linux Secret Service (GNOME Keyring / KWallet / UKUI Keyring).
/// Falls back to a `0600`-permissioned local vault file when no keyring daemon is running.
pub fn set_secret(account: &str, secret: &str) -> PlatformResult<()> {
    #[cfg(target_os = "linux")]
    {
        if let Ok(entry) = keyring::Entry::new(SERVICE_NAME, account) {
            if entry.set_password(secret).is_ok() {
                return Ok(());
            }
        }
    }
    write_fallback_secret(account, secret)
}

pub fn get_secret(account: &str) -> PlatformResult<Option<String>> {
    #[cfg(target_os = "linux")]
    {
        if let Ok(entry) = keyring::Entry::new(SERVICE_NAME, account) {
            match entry.get_password() {
                Ok(v) => return Ok(Some(v)),
                Err(keyring::Error::NoEntry) => {}
                Err(_) => {}
            }
        }
    }
    read_fallback_secret(account)
}

pub fn delete_secret(account: &str) -> PlatformResult<()> {
    #[cfg(target_os = "linux")]
    {
        if let Ok(entry) = keyring::Entry::new(SERVICE_NAME, account) {
            let _ = entry.delete_credential();
        }
    }
    delete_fallback_secret(account)
}

fn fallback_vault_path() -> PlatformResult<PathBuf> {
    let base = dirs::data_local_dir()
        .ok_or_else(|| PlatformError::Unsupported("XDG_DATA_HOME unavailable".into()))?;
    let dir = base.join("charkle");
    fs::create_dir_all(&dir)?;
    Ok(dir.join("vault.fallback.json"))
}

fn load_fallback_map() -> PlatformResult<HashMap<String, String>> {
    let path = fallback_vault_path()?;
    if !path.exists() {
        return Ok(HashMap::new());
    }
    let raw = fs::read_to_string(path)?;
    serde_json::from_str(&raw)
        .map_err(|e| PlatformError::DesktopService(format!("vault parse failed: {e}")))
}

fn save_fallback_map(map: &HashMap<String, String>) -> PlatformResult<()> {
    let path = fallback_vault_path()?;
    let payload = serde_json::to_string_pretty(map)
        .map_err(|e| PlatformError::DesktopService(format!("vault serialize failed: {e}")))?;
    fs::write(&path, payload)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(&path, fs::Permissions::from_mode(0o600));
    }
    Ok(())
}

fn write_fallback_secret(account: &str, secret: &str) -> PlatformResult<()> {
    let mut map = load_fallback_map()?;
    map.insert(account.to_string(), secret.to_string());
    save_fallback_map(&map)
}

fn read_fallback_secret(account: &str) -> PlatformResult<Option<String>> {
    let map = load_fallback_map()?;
    Ok(map.get(account).cloned())
}

fn delete_fallback_secret(account: &str) -> PlatformResult<()> {
    let mut map = load_fallback_map()?;
    map.remove(account);
    save_fallback_map(&map)
}
