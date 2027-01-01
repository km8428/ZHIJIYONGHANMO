#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cp "$ROOT/apps/ios/Tests/SnowLayerTests.swift" "$TMP/main.swift"
mkdir -p "$TMP/modcache"

swiftc -O -module-cache-path "$TMP/modcache" \
  "$ROOT/apps/ios/Hanmo/Ink/SnowLayer.swift" \
  "$TMP/main.swift" \
  -o "$TMP/snow_tests" \
  -framework Metal -framework CoreGraphics -framework QuartzCore -framework Foundation

"$TMP/snow_tests" --strokes "$ROOT/apps/ios/Hanmo/Samples/SampleWorks/daxue/strokes.bin" "$@"
