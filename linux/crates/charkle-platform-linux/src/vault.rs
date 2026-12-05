//! Linux secure credential storage via FreeDesktop Secret Service (`keyring`) with
//! owner-only (`0600`) fallback JSON file for headless / minimal desktop environments.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::Mutex;

use async_trait::async_trait;
use charkle_types::traits::SecretVault;

const SERVICE_NAME: &str = "app.charkle.linux";

#[derive(Debug)]
pub struct LinuxSecretVault {
    service: String,
    fallback_lock: Mutex<()>,
}

impl Default for LinuxSecretVault {
    fn default() -> Self {
        Self::with_service(SERVICE_NAME)
    }
}

impl LinuxSecretVault {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn with_service(service: impl Into<String>) -> Self {
        Self {
            service: service.into(),
            fallback_lock: Mutex::new(()),
        }
    }

    fn fallback_path(&self) -> PathBuf {
        dirs::config_dir()
            .unwrap_or_else(std::env::temp_dir)
            .join("charkle")
            .join("secrets.fallback.json")
    }

    fn read_fallback_map(&self) -> HashMap<String, String> {
        let path = self.fallback_path();
        std::fs::read_to_string(path)
            .ok()
            .and_then(|raw| serde_json::from_str(&raw).ok())
            .unwrap_or_default()
    }

    fn write_fallback_map(&self, map: &HashMap<String, String>) -> Result<(), String> {
        let path = self.fallback_path();
        if let Some(parent) = path.parent() {
            std::fs::create_dir_all(parent).map_err(|e| e.to_string())?;
        }
        let body = serde_json::to_string_pretty(map).map_err(|e| e.to_string())?;
        std::fs::write(&path, body).map_err(|e| e.to_string())?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let _ = std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600));
        }
        Ok(())
    }

    fn get_sync(&self, key: &str) -> Result<Option<String>, String> {
        #[cfg(target_os = "linux")]
        {
            if let Ok(entry) = keyring::Entry::new(&self.service, key) {
                match entry.get_password() {
                    Ok(secret) => return Ok(Some(secret)),
                    Err(keyring::Error::NoEntry) => {}
                    Err(_) => {}
                }
            }
        }
        let _guard = self.fallback_lock.lock().map_err(|_| "vault lock poisoned")?;
        Ok(self.read_fallback_map().get(key).cloned())
    }

    fn set_sync(&self, key: &str, value: &str) -> Result<(), String> {
        #[cfg(target_os = "linux")]
        {
            if let Ok(entry) = keyring::Entry::new(&self.service, key) {
                if entry.set_password(value).is_ok() {
                    return Ok(());
                }
            }
        }
        let _guard = self.fallback_lock.lock().map_err(|_| "vault lock poisoned")?;
        let mut map = self.read_fallback_map();
        map.insert(key.to_string(), value.to_string());
        self.write_fallback_map(&map)
    }

    fn delete_sync(&self, key: &str) -> Result<(), String> {
        #[cfg(target_os = "linux")]
        {
            if let Ok(entry) = keyring::Entry::new(&self.service, key) {
                let _ = entry.delete_credential();
            }
        }
        let _guard = self.fallback_lock.lock().map_err(|_| "vault lock poisoned")?;
        let mut map = self.read_fallback_map();
        if map.remove(key).is_some() {
            self.write_fallback_map(&map)?;
        }
        Ok(())
    }
}

#[async_trait]
impl SecretVault for LinuxSecretVault {
    async fn get_secret(&self, key: &str) -> Result<Option<String>, String> {
        self.get_sync(key)
    }

    async fn set_secret(&self, key: &str, value: &str) -> Result<(), String> {
        self.set_sync(key, value)
    }

    async fn delete_secret(&self, key: &str) -> Result<(), String> {
        self.delete_sync(key)
    }
}
