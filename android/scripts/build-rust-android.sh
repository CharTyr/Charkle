#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FFI_DIR="$ROOT_DIR/rust/charkle-android-ffi"
JNI_LIBS_DIR="$ROOT_DIR/app/src/main/jniLibs"
KOTLIN_OUT_DIR="$ROOT_DIR/app/src/main/java"

export PATH="$HOME/.cargo/bin:$HOME/.local/bin:$PATH"

if [[ -z "${ANDROID_NDK_HOME:-}" ]]; then
  SDK_ROOT="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
  NDK_DIR="$(ls -d "$SDK_ROOT/ndk/"* 2>/dev/null | sort -V | tail -n 1 || true)"
  if [[ -z "$NDK_DIR" ]]; then
    echo "ERROR: ANDROID_NDK_HOME not set and no NDK found under $SDK_ROOT/ndk" >&2
    exit 1
  fi
  export ANDROID_NDK_HOME="$NDK_DIR"
fi

PROFILE="${CHARKLE_RUST_PROFILE:-release}"
DEFAULT_ABIS="$(tr '\n' ' ' < "$ROOT_DIR/gradle/native-abis.txt")"
read -r -a TARGET_ABIS <<< "${CHARKLE_ANDROID_ABIS:-$DEFAULT_ABIS}"
if [[ ${#TARGET_ABIS[@]} -eq 0 ]]; then
  echo "ERROR: CHARKLE_ANDROID_ABIS must contain at least one supported ABI" >&2
  exit 1
fi
for abi in "${TARGET_ABIS[@]}"; do
  if ! grep -Fxq -- "$abi" "$ROOT_DIR/gradle/native-abis.txt"; then
    echo "ERROR: unsupported Android ABI: $abi" >&2
    exit 1
  fi
done

echo "==> Building charkle-android-ffi ($PROFILE) for ABIs: ${TARGET_ABIS[*]}"
echo "    ANDROID_NDK_HOME=$ANDROID_NDK_HOME"

mkdir -p "$JNI_LIBS_DIR" "$KOTLIN_OUT_DIR"

CARGO_NDK_ARGS=(-o "$JNI_LIBS_DIR" --platform 26)
for abi in "${TARGET_ABIS[@]}"; do
  CARGO_NDK_ARGS+=(-t "$abi")
done

pushd "$FFI_DIR" >/dev/null
if [[ "$PROFILE" == "release" ]]; then
  cargo ndk "${CARGO_NDK_ARGS[@]}" build --locked --release
else
  cargo ndk "${CARGO_NDK_ARGS[@]}" build --locked
fi
FIRST_LIB="$JNI_LIBS_DIR/${TARGET_ABIS[0]}/libcharkle_android_ffi.so"

echo "==> Generating UniFFI Kotlin bindings from $FIRST_LIB"
cargo run --locked --bin uniffi-bindgen -- generate \
  --library "$FIRST_LIB" \
  --language kotlin \
  --no-format \
  --out-dir "$KOTLIN_OUT_DIR"
popd >/dev/null

NDK_STRIP="$(ls "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/"*/bin/llvm-strip 2>/dev/null | head -n 1 || true)"
if [[ -n "$NDK_STRIP" ]]; then
  STRIP_MODE=--strip-debug
  if [[ "$PROFILE" == "release" ]]; then
    STRIP_MODE=--strip-unneeded
  fi
  echo "==> Stripping packaged native libraries after UniFFI generation"
  for abi in "${TARGET_ABIS[@]}"; do
    "$NDK_STRIP" "$STRIP_MODE" "$JNI_LIBS_DIR/$abi/libcharkle_android_ffi.so"
  done
fi

echo "==> Done! Native libs:"
ls -lh "$JNI_LIBS_DIR"/*/libcharkle_android_ffi.so
