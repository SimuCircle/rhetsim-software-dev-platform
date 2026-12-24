#!/usr/bin/env bash
# Publish a packaged scenario SDK to GitHub Releases.
#
# The default is a dry run that prints the gh command. Pass --execute to
# create or update the release; it requires GH_TOKEN with Contents: write on
# the target repository, a clean working tree and matching provenance.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

SCENARIO="${SCENARIO:-hello}"
SDK_VERSION="${RHETSIM_SDK_PACKAGE_VERSION:-0.0.2}"
REPO="${REPO:-SimuCircle/rhetsim-software-dev-platform}"
EXECUTE=0
while [ $# -gt 0 ]; do
    case "$1" in
        --scenario) SCENARIO="$2"; shift 2 ;;
        --scenario=*) SCENARIO="${1#*=}"; shift ;;
        --sdk-version) SDK_VERSION="$2"; shift 2 ;;
        --sdk-version=*) SDK_VERSION="${1#*=}"; shift ;;
        --repo) REPO="$2"; shift 2 ;;
        --repo=*) REPO="${1#*=}"; shift ;;
        --execute) EXECUTE=1; shift ;;
        --dry-run) EXECUTE=0; shift ;;
        --help|-h)
            echo "usage: $0 [--scenario NAME] [--sdk-version VER] [--repo OWNER/REPO] [--execute|--dry-run]"
            echo "  default is a dry run; --execute publishes the GitHub Release"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

require_file "$INPUTS_DIR/release.json"
require_cmd python3 sha256sum

json_field() {
    python3 - "$1" "$2" <<'PY'
import json
import sys

path, field = sys.argv[1:]
data = json.load(open(path))
for part in field.split("."):
    if not isinstance(data, dict) or part not in data:
        raise SystemExit(f"{path}: missing field {field}")
    data = data[part]
print(data)
PY
}

version="$(json_field "$INPUTS_DIR/release.json" version)"
# The instance is recorded in the built env state.
instance="$(json_field "$WORK_DIR/env-$version/state.json" instance)"
dev_platform_commit="$(json_field "$INPUTS_DIR/release.json" env.dev_platform_commit)"
rhetsim_commit="$(json_field "$INPUTS_DIR/release.json" cli.commit)"
cli_build_id="$(json_field "$INPUTS_DIR/release.json" cli.build_id)"

pkg_name="rhetsim-$instance-env$version-sdk-$SCENARIO-v$SDK_VERSION"
archive="$DIST_DIR/$pkg_name.tar.gz"
checksum_file="$archive.sha256"
manifest="$DIST_DIR/$pkg_name/manifest.json"
require_file "$archive"
require_file "$checksum_file"
require_file "$manifest"

expected_sha="$(awk 'NR == 1 { print $1 }' "$checksum_file")"
actual_sha="$(sha256_of "$archive")"
[ -n "$expected_sha" ] && [ "$expected_sha" = "$actual_sha" ] ||
    die "checksum mismatch for $archive (expected '$expected_sha', got '$actual_sha')"

python3 - "$manifest" "$instance" "$SCENARIO" "$SDK_VERSION" "$version" <<'PY'
import json
import sys

path, instance, scenario, sdk_version, env_version = sys.argv[1:]
manifest = json.load(open(path))
expected = {
    "instance": instance,
    "scenario": scenario,
    "sdk_version": sdk_version,
    "env_version": env_version,
}
for field, want in expected.items():
    got = manifest.get(field)
    if got != want:
        raise SystemExit(
            f"{path}: {field} {got!r} does not match expected {want!r}"
        )
if not isinstance(manifest.get("provenance"), dict):
    raise SystemExit(f"{path}: missing provenance")
PY

tag="$instance-sdk-$SCENARIO-v$SDK_VERSION"
git_head="$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || true)"
software_commit="${git_head:-unknown}"
title="RhetSim SDK $instance/$SCENARIO v$SDK_VERSION (env $version)"
notes="Scenario SDK from env $version. Provenance: software $software_commit, dev-platform $dev_platform_commit, rhetsim $rhetsim_commit (build $cli_build_id). See manifest.json for components, checksums and provenance."
cmd=(gh release create "$tag" "$archive" "$checksum_file"
     --repo "$REPO"
     --target "$software_commit"
     --title "$title"
     --notes "$notes")

if [ "$EXECUTE" -eq 0 ]; then
    log "dry run; would execute:"
    printf '  %q' "${cmd[@]}"
    printf '\n'
    log "rerun with --execute and GH_TOKEN to publish"
    exit 0
fi

require_cmd gh
[ -n "${GH_TOKEN:-}" ] || die "GH_TOKEN is required with --execute"
[ -n "$git_head" ] || die "cannot resolve git HEAD for provenance"
if [ -n "$(git -C "$ROOT" status --porcelain)" ]; then
    die "working tree is dirty; commit before publishing"
fi
manifest_commit="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["provenance"].get("software_platform_commit", ""))' "$manifest")"
[ "$manifest_commit" = "$git_head" ] ||
    die "SDK manifest software_platform_commit '$manifest_commit' does not match HEAD '$git_head'; rebuild and repackage at the current commit"

if gh release view "$tag" --repo "$REPO" >/dev/null 2>&1; then
    log "release $tag already exists in $REPO; uploading assets"
    gh release upload "$tag" "$archive" "$checksum_file" --repo "$REPO" --clobber
else
    log "publishing release $tag to $REPO"
    "${cmd[@]}"
fi
log "published release $tag"
