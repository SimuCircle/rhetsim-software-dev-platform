#!/usr/bin/env bash
# Consumer-side CI: download released assets from GitHub and run the full
# fetch -> build -> scenario -> package -> verify -> dry-run loop.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
exec "$ROOT/scripts/tests/local-loop.sh" --refresh --from-github "$@"
