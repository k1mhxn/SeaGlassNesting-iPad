#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR=$(cd "$(dirname "$0")/.." && pwd)
BUILD_DIR="$ROOT_DIR/build"
APP_PATH=$(find "$BUILD_DIR/DeviceDerivedData/Build/Products/Release-iphoneos" -maxdepth 1 -type d -name '*.app' -print -quit)

if [[ -z "${APP_PATH:-}" ]]; then
  echo "Release .app was not found." >&2
  exit 1
fi

rm -rf "$BUILD_DIR/Payload"
mkdir -p "$BUILD_DIR/Payload"
ditto "$APP_PATH" "$BUILD_DIR/Payload/$(basename "$APP_PATH")"

cd "$BUILD_DIR"
rm -f SeaGlassNesting-unsigned.ipa SeaGlassNesting-unsigned.ipa.sha256
/usr/bin/zip -qry SeaGlassNesting-unsigned.ipa Payload
shasum -a 256 SeaGlassNesting-unsigned.ipa > SeaGlassNesting-unsigned.ipa.sha256

echo "Created $BUILD_DIR/SeaGlassNesting-unsigned.ipa"

