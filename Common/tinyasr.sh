#!/bin/sh
# Builds TinyASR (speech recognition by Telegram, Apache 2.0) from its sources into Vendor/TinyASR.
# Needs Rust: https://rustup.rs, then `rustup target add aarch64-apple-darwin aarch64-apple-ios aarch64-apple-ios-sim`.
set -e
COMMIT=c2e03f26442ab2e4b9e14c3919a85eede2f86d84
cd "$(dirname "$0")"
OUT="$PWD/Vendor/TinyASR"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# Only the sources: the whole repository, with its models, takes 2 GB.
git clone -q --filter=blob:none --no-checkout https://github.com/dkaraush/tinyasr "$WORK/src"
git -C "$WORK/src" sparse-checkout set --no-cone /src/ /include/ /Cargo.toml /LICENSE
git -C "$WORK/src" checkout -q "$COMMIT"

export IPHONEOS_DEPLOYMENT_TARGET=26.0 MACOSX_DEPLOYMENT_TARGET=26.0 CARGO_TARGET_DIR="$WORK/target"
mkdir -p "$OUT/include"
for pair in macosx:aarch64-apple-darwin iphoneos:aarch64-apple-ios iphonesimulator:aarch64-apple-ios-sim; do
  cargo build -q --release --features c-api --lib --manifest-path "$WORK/src/Cargo.toml" --target "${pair#*:}"
  mkdir -p "$OUT/${pair%%:*}"
  cp "$WORK/target/${pair#*:}/release/libtinyasr.a" "$OUT/${pair%%:*}/"
done
cp "$WORK/src/include/tinyasr.h" "$WORK/src/include/tinylid.h" "$WORK/src/LICENSE" "$OUT/include/"
cat > "$OUT/include/module.modulemap" <<'MAP'
module TinyASR {
  header "tinyasr.h"
  header "tinylid.h"
  export *
}
MAP
echo "TinyASR is in $OUT"
