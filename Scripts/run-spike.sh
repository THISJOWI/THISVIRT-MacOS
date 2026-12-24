#!/bin/zsh
# Build, ad-hoc sign with the required entitlement, and run the Linux boot
# spike (plan §18, Phase 1 exit criterion: "repeatable Linux boot spike").
#
# Usage:
#   ./Scripts/run-spike.sh --validate-only
#   ./Scripts/run-spike.sh --iso /path/to/ubuntu-arm64.iso
#
# The spike is host evidence, not a product command: keep it out of ordinary
# CI (plan §17, real virtualization tests).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MACOS_DIR="$(dirname "$SCRIPT_DIR")"
PACKAGE_DIR="$MACOS_DIR/Packages/AppleBackend"
ENTITLEMENTS="$MACOS_DIR/Resources/LinuxBootSpike.entitlements"

cd "$PACKAGE_DIR"
swift build --product linux-boot-spike

BINARY="$(swift build --show-bin-path)/linux-boot-spike"
codesign --force --sign - --entitlements "$ENTITLEMENTS" "$BINARY"

exec "$BINARY" "$@"
