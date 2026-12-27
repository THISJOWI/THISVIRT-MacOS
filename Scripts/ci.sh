#!/bin/zsh
# THISVIRT continuous integration (plan §18 Phase 12; §17 testing strategy).
# Runs deterministic package tests and the Xcode build/test on an Apple Silicon
# macOS host. Real virtualization/smoke scripts require hardware + entitlements
# and are recorded separately in COMPATIBILITY-REPORT.md.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MACOS_DIR="$(dirname "$SCRIPT_DIR")"
cd "$MACOS_DIR"

echo "== Toolchain =="
swift --version
xcodebuild -version

echo "== Package tests =="
for package in Domain Persistence Activity Storage AppleBackend Installation Console Networking Devices Monitoring Application; do
    echo "-- $package"
    swift test --package-path "Packages/$package"
done

echo "== Xcode project =="
xcodegen
xcodebuild -project ThisVirt.xcodeproj -scheme ThisVirt -destination 'platform=macOS' ARCHS=arm64 test

echo "CI OK"
