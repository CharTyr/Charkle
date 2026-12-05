#!/usr/bin/env bash
set -euo pipefail

# Charkle Linux ARM64 & Xinchuang (Kylin/UKUI/DDE) compatibility launcher.
# WebKit2GTK 4.1 DMA-BUF compositing can cause blank windows on some ARM64 GPUs,
# VMs (UTM/Parallels/OrbStack), and Kylin desktop drivers.
if [[ -z "${CHARKLE_FORCE_DMABUF:-}" ]]; then
  ARCH="$(uname -m)"
  if [[ "$ARCH" == "aarch64" ]] || grep -qiE "kylin|uos|deepin" /etc/os-release 2>/dev/null; then
    export WEBKIT_DISABLE_DMABUF_RENDERER="${WEBKIT_DISABLE_DMABUF_RENDERER:-1}"
  fi
fi

# Prefer XWayland fallback only if explicitly requested by user
if [[ "${CHARKLE_FORCE_X11:-0}" == "1" ]]; then
  export GDK_BACKEND=x11
fi

exec /usr/bin/charkle-desktop "$@"
