#!/bin/sh
# Puts llama.cpp's own build for Apple systems (MIT) into Vendor/llama.xcframework. About 80 MB; the sum is checked.
set -e
TAG=b13559
SUM=fe262ea74a7f77ff3457c9f95ac3f32adddedc377dd269048beddbf628556890
cd "$(dirname "$0")"
OUT="$PWD/Vendor/llama.xcframework"
[ -e "$OUT" ] && { echo "$OUT is already there"; exit 0; }
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

curl -fsSL --retry 3 -o "$WORK/llama.zip" "https://github.com/ggml-org/llama.cpp/releases/download/$TAG/llama-$TAG-xcframework.zip"
echo "$SUM  $WORK/llama.zip" | shasum -a 256 -c -
ditto -x -k "$WORK/llama.zip" "$WORK/out"
FOUND="$(find "$WORK/out" -type d -name llama.xcframework | head -1)"
for slice in ios-arm64 macos-arm64_x86_64; do [ -d "$FOUND/$slice/llama.framework" ] || { echo "No $slice in it"; exit 1; }; done
mkdir -p "$OUT"
ditto "$FOUND/ios-arm64" "$OUT/ios-arm64"
ditto "$FOUND/macos-arm64_x86_64" "$OUT/macos-arm64_x86_64"
echo "llama.cpp $TAG is in $OUT"
