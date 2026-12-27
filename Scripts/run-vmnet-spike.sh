#!/bin/zsh
# Build, sign with the vmnet + virtualization entitlements, and run the
# Phase 7 vmnet/bridged feasibility spike on an Apple Silicon host.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MACOS_DIR="$(dirname "$SCRIPT_DIR")"
PACKAGE_DIR="$MACOS_DIR/Packages/Networking"
ENTITLEMENTS="$MACOS_DIR/Resources/VmnetSpike.entitlements"

cd "$PACKAGE_DIR"
swift build --product vmnet-spike

BINARY="$(swift build --show-bin-path)/vmnet-spike"
codesign --force --sign - --entitlements "$ENTITLEMENTS" "$BINARY"

exec "$BINARY" "$@"
