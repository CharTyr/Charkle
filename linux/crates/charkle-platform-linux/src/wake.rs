use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum PowerEvent {
    WillSleep,
    DidWake,
}

/// Subscribes to `systemd-logind` `PrepareForSleep(bool)` signals over the system D-Bus.
/// Emits `PowerEvent::WillSleep` when `active == true` and `PowerEvent::DidWake` when `active == false`.
#[cfg(target_os = "linux")]
pub async fn listen_power_events<F>(mut on_event: F) -> crate::PlatformResult<()>
where
    F: FnMut(PowerEvent) + Send + 'static,
{
    use zbus::export::futures_util::StreamExt;

    let conn = zbus::Connection::system()
        .await
        .map_err(|e| crate::PlatformError::DesktopService(format!("system dbus failed: {e}")))?;

    let proxy = zbus::Proxy::new(
        &conn,
        "org.freedesktop.login1",
        "/org/freedesktop/login1",
        "org.freedesktop.login1.Manager",
    )
    .await
    .map_err(|e| crate::PlatformError::DesktopService(format!("login1 proxy failed: {e}")))?;

    let mut stream = proxy
        .receive_signal("PrepareForSleep")
        .await
        .map_err(|e| crate::PlatformError::DesktopService(format!("signal subscribe failed: {e}")))?;

    while let Some(msg) = stream.next().await {
        if let Ok(going_to_sleep) = msg.body().deserialize::<bool>() {
            on_event(if going_to_sleep {
                PowerEvent::WillSleep
            } else {
                PowerEvent::DidWake
            });
        }
    }
    Ok(())
}

#[cfg(not(target_os = "linux"))]
pub async fn listen_power_events<F>(_on_event: F) -> crate::PlatformResult<()>
where
    F: FnMut(PowerEvent) + Send + 'static,
{
    Ok(())
}
