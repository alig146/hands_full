#!/bin/zsh
# Build (release) and run. Any flags are passed through, e.g. scripts/run.sh --preview --dry-run
set -e
cd "$(dirname "$0")/.."
swift build -c release 2>&1 | grep -E "error|warning:" || true
exec .build/release/handsfull "$@"
