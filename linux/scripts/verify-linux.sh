#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

echo "==> Checking charkle-platform-linux (ARM64/Linux)"
cargo check --manifest-path "$ROOT_DIR/linux/crates/charkle-platform-linux/Cargo.toml"
cargo test --manifest-path "$ROOT_DIR/linux/crates/charkle-platform-linux/Cargo.toml"

echo "==> Validating packaging scripts"
bash -n "$ROOT_DIR/linux/packaging/charkle-launcher.sh"
sh -n "$ROOT_DIR/linux/packaging/postinst"
sh -n "$ROOT_DIR/linux/packaging/postrm"

echo "==> Linux verification passed."
