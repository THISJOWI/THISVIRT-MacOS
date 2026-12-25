#!/bin/zsh
# Build, ad-hoc sign with the required virtualization entitlement, and run the
# Phase 3 creation smoke runner against a real Apple Silicon host.
#
# Usage:
#   ./Scripts/run-creation-smoke.sh --library /tmp/thisvirt-smoke --iso /path/to/arm64.iso
#   ./Scripts/run-creation-smoke.sh --library /tmp/thisvirt-smoke --iso /path/to/arm64.iso --validate-only
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MACOS_DIR="$(dirname "$SCRIPT_DIR")"
PACKAGE_DIR="$MACOS_DIR/Packages/Application"
ENTITLEMENTS="$MACOS_DIR/Resources/LinuxBootSpike.entitlements"

cd "$PACKAGE_DIR"
swift build --product vm-creation-smoke

BINARY="$(swift build --show-bin-path)/vm-creation-smoke"
codesign --force --sign - --entitlements "$ENTITLEMENTS" "$BINARY"

exec "$BINARY" "$@"
