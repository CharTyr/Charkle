#!/usr/bin/env bash
set -euo pipefail

# Charkle Linux ARM64 & Xinchuang (Kylin/UKUI/DDE) smart hardware-acceleration launcher.
# Enables full WebKit2GTK 4.1 DMA-BUF GPU compositing when a real DRI render node is present
# on modern ARM64/x86_64 GPUs (RPi 5 V3D, RK3588 Mali/Panthor, Jetson, Asahi, Intel/AMD),
# and automatically falls back to software compositing only on known restricted environments
# (Kylin/UOS/Deepin, VMs without DRI render nodes, or explicit CHARKLE_DISABLE_DMABUF=1).
if [[ "${CHARKLE_FORCE_DMABUF:-0}" != "1" ]]; then
  DISABLE_DMABUF=0
  if [[ "${CHARKLE_DISABLE_DMABUF:-0}" == "1" ]]; then
    DISABLE_DMABUF=1
  elif grep -qiE "kylin|uos|deepin" /etc/os-release 2>/dev/null; then
    DISABLE_DMABUF=1
  elif ! ls /dev/dri/renderD* >/dev/null 2>&1; then
    DISABLE_DMABUF=1
  elif systemd-detect-virt -q 2>/dev/null; then
    DISABLE_DMABUF=1
  fi
  if [[ "$DISABLE_DMABUF" == "1" ]]; then
    export WEBKIT_DISABLE_DMABUF_RENDERER="${WEBKIT_DISABLE_DMABUF_RENDERER:-1}"
  fi
fi

# Prefer XWayland fallback only if explicitly requested by user
if [[ "${CHARKLE_FORCE_X11:-0}" == "1" ]]; then
  export GDK_BACKEND=x11
fi

exec /usr/bin/charkle-desktop "$@"
