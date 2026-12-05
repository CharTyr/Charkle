#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
echo "==> [1/4] Checking Linux platform crate formatting & tests..."
cargo test --manifest-path "$ROOT_DIR/linux/crates/charkle-platform-linux/Cargo.toml"

echo "==> [2/4] Verifying Linux packaging shell scripts..."
bash -n "$ROOT_DIR/linux/packaging/charkle-launcher.sh"
bash -n "$ROOT_DIR/linux/packaging/postinst"
bash -n "$ROOT_DIR/linux/packaging/postrm"

echo "==> [3/4] Checking charkle-cli & charkle-desktop compilation on Linux..."
mkdir -p "$ROOT_DIR/windows/ui/dist"
[ -f "$ROOT_DIR/windows/ui/dist/index.html" ] || echo '<!doctype html><html><body></body></html>' > "$ROOT_DIR/windows/ui/dist/index.html"
cargo check --manifest-path "$ROOT_DIR/windows/Cargo.toml" -p charkle-cli -p charkle-desktop

echo "==> [4/4] Checking Linux packaging config JSON validity..."
python3 -c "import json; json.load(open('$ROOT_DIR/linux/packaging/tauri.linux.conf.json'))"

echo "All Linux verification checks passed."
