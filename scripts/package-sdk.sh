#!/usr/bin/env bash
# Package the scenario SDK development environment.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"
# shellcheck source=scripts/lib/release_pack.sh
source "$ROOT/scripts/lib/release_pack.sh"

SCENARIO="${SCENARIO:-hello}"
SDK_VERSION="${RHETSIM_SDK_PACKAGE_VERSION:-0.0.2}"
OUT_DIR="$DIST_DIR"
FORCE=0
while [ $# -gt 0 ]; do
    case "$1" in
        --scenario) SCENARIO="$2"; shift 2 ;;
        --scenario=*) SCENARIO="${1#*=}"; shift ;;
        --sdk-version) SDK_VERSION="$2"; shift 2 ;;
        --sdk-version=*) SDK_VERSION="${1#*=}"; shift ;;
        --output-dir) OUT_DIR="$2"; shift 2 ;;
        --output-dir=*) OUT_DIR="${1#*=}"; shift ;;
        --force) FORCE=1; shift ;;
        --help|-h)
            echo "usage: $0 [--scenario NAME] [--sdk-version VER]"
            echo "          [--output-dir DIR] [--force]"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

require_file "$INPUTS_DIR/release.json"
require_cmd python3 tar gzip sha256sum od

version="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$INPUTS_DIR/release.json")"
state="$WORK_DIR/env-$version/state.json"
require_file "$state"
instance="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["instance"])' "$state")"
env_root="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["env_root"])' "$state")"
sysroot="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["sysroot"])' "$state")"
cli_root="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["cli"]["root"])' "$INPUTS_DIR/release.json")"
dev_platform_commit="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["env"]["dev_platform_commit"])' "$INPUTS_DIR/release.json")"
rhetsim_commit="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["cli"]["commit"])' "$INPUTS_DIR/release.json")"
cli_build_id="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["cli"]["build_id"])' "$INPUTS_DIR/release.json")"
require_dir "$env_root/env"
require_file "$cli_root/rhetsim"
require_dir "$sysroot/bin"
require_dir "$ROOT/scenarios/$SCENARIO"

epoch="$(release_epoch "$ROOT")"
created="$(release_timestamp "$epoch")"
software_commit="$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || printf 'unknown')"
pkg_name="rhetsim-$instance-env$version-sdk-$SCENARIO-v$SDK_VERSION"
pkg="$OUT_DIR/$pkg_name"
archive="$OUT_DIR/$pkg_name.tar.gz"
if [ -d "$pkg" ]; then
    [ "$FORCE" -eq 1 ] || die "package directory exists: $pkg (use --force)"
    rm -rf "$pkg"
fi
mkdir -p "$pkg/bin" "$pkg/toolchain"

cp -f "$cli_root/rhetsim" "$pkg/bin/rhetsim"
cp -a "$sysroot" "$pkg/toolchain/sysroot"
rm -f "$pkg/toolchain/sysroot/lib/musl-gcc.specs"
cp -a "$env_root/env" "$pkg/env"
cp -a "$env_root/scripts" "$pkg/scripts"
cp -a "$env_root/tools" "$pkg/tools"
if [ -d "$env_root/software" ]; then
    cp -a "$env_root/software" "$pkg/software"
fi
cp -a "$env_root/platforms" "$pkg/platforms"
cp -f "$env_root/run.sh" "$pkg/build.sh"
mkdir -p "$pkg/scenarios"
cp -a "$ROOT/scenarios/$SCENARIO" "$pkg/scenarios/$SCENARIO"
cp -f "$ROOT/LICENSE" "$pkg/LICENSE"
cp -f "$ROOT/NOTICE" "$pkg/NOTICE"

cat >"$pkg/run.sh" <<'EOF'
#!/usr/bin/env bash
# Run the SDK build recipes with the bundled simulator and reference platforms.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export RHETSIM_CLI="${RHETSIM_CLI:-$ROOT/bin/rhetsim}"
export RHETSIM_SRC="${RHETSIM_SRC:-$ROOT}"
exec "$ROOT/build.sh" "$@"
EOF
chmod 0755 "$pkg/run.sh"

cat >"$pkg/README.md" <<EOF
# RhetSim SDK $instance / $SCENARIO

- env version: \`$version\`
- SDK version: \`$SDK_VERSION\`
- instance: \`$instance\`
- scenario: \`$SCENARIO\`
- rhetsim commit: \`$rhetsim_commit\`
- dev-platform commit: \`$dev_platform_commit\`
- license: Apache-2.0 (Copyright 2026 OpenFunTech; HetWorld Community)
- attribution: see NOTICE

The bundle contains the simulator binary, the cross toolchain/sysroot, the env
definitions and build recipes, reference platforms and the scenario source.
Kernel and rootfs images are built by the scenario, not shipped here.

Build and run:

    ./run.sh create $instance
    ./run.sh build $instance

Compile the scenario:

    make -C scenarios/$SCENARIO SDK_ROOT="\$PWD" \\
        CC="\$PWD/toolchain/sysroot/bin/musl-gcc"

See manifest.json for component pins, checksums and provenance.
EOF

python3 "$ROOT/scripts/lib/write_sdk_manifest.py" \
    --root "$pkg" \
    --env-version "$version" \
    --sdk-version "$SDK_VERSION" \
    --instance "$instance" \
    --scenario "$SCENARIO" \
    --created "$created" \
    --source-date-epoch "$epoch" \
    --dev-platform-commit "$dev_platform_commit" \
    --rhetsim-commit "$rhetsim_commit" \
    --cli-build-id "$cli_build_id" \
    --software-commit "$software_commit" \
    --versions "$pkg/env/versions.toml" >/dev/null

release_normalize_tree "$pkg" "$epoch"
rm -f "$archive" "$archive.sha256"
release_make_tar "$OUT_DIR" "$pkg_name" "$epoch" "$archive"
release_write_sha256 "$archive"
log "SDK ready: $archive"
