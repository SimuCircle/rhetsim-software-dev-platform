#!/usr/bin/env bash
# Build the SDK development environment from the fetched env asset.
#
# The env recipes run with RHETSIM_CLI pointing at the downloaded simulator;
# component sources and build caches can be reused from a local checkout
# (--source-cache/--shared-cache) for offline acceptance.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE="riscv-virt"
FORCE=0
SOURCE_CACHE="${RHETSIM_SOURCE_CACHE:-}"
SHARED_CACHE="${RHETSIM_SHARED_CACHE:-/home/leo/leo/workspace/rhetsim-dev-platform/workspace/shared}"
FRESH=0
SOURCE_CACHE_EXPLICIT=0
[ -n "$SOURCE_CACHE" ] && SOURCE_CACHE_EXPLICIT=1
while [ $# -gt 0 ]; do
    case "$1" in
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --force) FORCE=1; shift ;;
        --source-cache) SOURCE_CACHE="$2"; SOURCE_CACHE_EXPLICIT=1; shift 2 ;;
        --source-cache=*) SOURCE_CACHE="${1#*=}"; SOURCE_CACHE_EXPLICIT=1; shift ;;
        --shared-cache) SHARED_CACHE="$2"; shift 2 ;;
        --shared-cache=*) SHARED_CACHE="${1#*=}"; shift ;;
        --fresh) FRESH=1; shift ;;
        --help|-h)
            echo "usage: $0 [--instance NAME] [--force] [--fresh]"
            echo "          [--source-cache DIR] [--shared-cache DIR]"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

require_file "$INPUTS_DIR/release.json"
require_cmd python3 tar

version="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$INPUTS_DIR/release.json")"
cli_root="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["cli"]["root"])' "$INPUTS_DIR/release.json")"
cli_build_id="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["cli"]["build_id"])' "$INPUTS_DIR/release.json")"
env_root="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["env"]["root"])' "$INPUTS_DIR/release.json")"
cli="$cli_root/rhetsim"
require_file "$cli"
if [ -z "$SOURCE_CACHE" ]; then
    default_source_cache="/home/leo/leo/workspace/rhetsim-dev-platform/repos"
    if [ -d "$default_source_cache" ]; then
        SOURCE_CACHE="$default_source_cache"
        SOURCE_CACHE_EXPLICIT=1
    else
        SOURCE_CACHE="$WORK_DIR/sources"
    fi
fi

work="$WORK_DIR/env-$version"
if [ -d "$work" ] && [ "$FORCE" -eq 0 ]; then
    log "reusing $work (use --force to rebuild)"
else
    rm -rf "$work"
    mkdir -p "$work"
    cp -a "$env_root"/. "$work"/
    log "extracted env to $work"
fi

if [ "$FRESH" -eq 0 ]; then
    if [ -d "$SOURCE_CACHE" ] && { [ "$SOURCE_CACHE_EXPLICIT" -eq 1 ] || [ -n "$(ls -A "$SOURCE_CACHE" 2>/dev/null)" ]; }; then
        if [ ! -e "$work/repos" ]; then
            ln -s "$SOURCE_CACHE" "$work/repos"
        fi
        log "component source cache: $SOURCE_CACHE"
        if [ "$SOURCE_CACHE_EXPLICIT" -eq 0 ] &&
            ! (cd "$work" && ./run.sh verify-lock >/dev/null 2>&1); then
            log "source cache does not match pinned refs; fetching"
            (cd "$work" && ./run.sh fetch)
            (cd "$work" && ./run.sh verify-lock >/dev/null) ||
                die "source cache does not match pinned refs after fetch"
        fi
    else
        mkdir -p "$SOURCE_CACHE"
        if [ ! -e "$work/repos" ]; then
            ln -s "$SOURCE_CACHE" "$work/repos"
        fi
        log "fetching pinned component sources into $SOURCE_CACHE"
        (cd "$work" && ./run.sh fetch)
    fi
    if [ -d "$SHARED_CACHE" ]; then
        mkdir -p "$work/workspace"
        if [ ! -e "$work/workspace/shared" ]; then
            ln -s "$SHARED_CACHE" "$work/workspace/shared"
        fi
        log "shared build cache: $SHARED_CACHE"
    fi
fi

cd "$work"
./run.sh create "$INSTANCE" --no-worktrees --force >/dev/null
RHETSIM_SRC="$work" RHETSIM_CLI="$cli" RHETSIM_CLI_BUILD_ID="$cli_build_id" \
    ./run.sh build "$INSTANCE"

sysroot=""
for candidate in "$work"/workspace/shared/toolchain/rv64ima-*; do
    if [ -x "$candidate/sysroot/bin/musl-gcc" ]; then
        sysroot="$candidate/sysroot"
    fi
done
if [ -z "$sysroot" ] && [ -n "${RHETSIM_TOOLCHAIN_SYSROOT:-}" ] &&
    [ -x "$RHETSIM_TOOLCHAIN_SYSROOT/bin/musl-gcc" ]; then
    sysroot="$RHETSIM_TOOLCHAIN_SYSROOT"
fi
if [ -z "$sysroot" ] && [ -n "${NPU_CC:-}" ]; then
    candidate="$(cd "$(dirname "$NPU_CC")/.." 2>/dev/null && pwd || true)"
    if [ -n "$candidate" ] && [ -x "$candidate/bin/musl-gcc" ]; then
        sysroot="$candidate"
    fi
fi
[ -n "$sysroot" ] ||
    die "no toolchain sysroot found; build one with tools/toolchain/build-toolchain.sh"

ws="$work/workspace/instances/$INSTANCE"
require_file "$ws/bin/rhetsim"
require_file "$ws/bin/Image"
require_file "$ws/bin/initramfs.cpio"

python3 - "$work" "$version" "$INSTANCE" "$ws" "$cli" "$cli_build_id" "$sysroot" <<'PY'
import json
import sys
from pathlib import Path

work, version, instance, ws, cli, build_id, sysroot = sys.argv[1:]
payload = {
    "env_version": version,
    "instance": instance,
    "env_root": str(Path(work).resolve()),
    "instance_workspace": str(Path(ws).resolve()),
    "rhetsim_cli": str(Path(cli).resolve()),
    "rhetsim_cli_build_id": build_id,
    "sysroot": str(Path(sysroot).resolve()),
}
Path(work, "state.json").write_text(json.dumps(payload, indent=2, sort_keys=True) + "\n")
print(json.dumps(payload, indent=2, sort_keys=True))
PY
log "SDK development environment ready: $work"
