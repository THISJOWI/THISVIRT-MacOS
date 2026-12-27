#!/bin/zsh
# Record a repeatable performance baseline on an Apple Silicon host
# (plan §18 Phase 12: "performance baselines").
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
MACOS_DIR="$(dirname "$SCRIPT_DIR")"
WORKDIR="${1:-$(mktemp -d "${TMPDIR:-/tmp}/thisvirt-perf.XXXXXX")}"

"$SCRIPT_DIR/run-creation-smoke.sh" --library "$WORKDIR" --perf 500
"$SCRIPT_DIR/run-creation-smoke.sh" --library "$WORKDIR-perf" \
    --iso "${THISVIRT_PERF_ISO:-/Users/joel/Downloads/Rocky-10.3-aarch64-minimal.iso}" \
    --validate-only --seconds 1 --disk-gb 4 --name "Perf-Baseline"
