#!/usr/bin/env bash
# Local SDK loop: fetch release assets -> build env -> run scenario ->
# package the SDK -> verify the packaged bundle -> dry-run or publish.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

REFRESH=0
SKIP_BUILD=0
PUBLISH=0
STEP_TIMEOUT="${SDK_LOOP_STEP_TIMEOUT:-3600}"
VERSION=""
FROM_GITHUB=0
CLI_REPO=""
ENV_REPO=""
RELEASE_BASE_URL=""
RHETSIM_TARBALL=""
ENV_TARBALL=""
while [ $# -gt 0 ]; do
    case "$1" in
        --refresh) REFRESH=1; shift ;;
        --skip-build) SKIP_BUILD=1; shift ;;
        --publish) PUBLISH=1; shift ;;
        --step-timeout) STEP_TIMEOUT="$2"; shift 2 ;;
        --step-timeout=*) STEP_TIMEOUT="${1#*=}"; shift ;;
        --version) VERSION="$2"; shift 2 ;;
        --version=*) VERSION="${1#*=}"; shift ;;
        --from-github) FROM_GITHUB=1; shift ;;
        --cli-repo) CLI_REPO="$2"; shift 2 ;;
        --cli-repo=*) CLI_REPO="${1#*=}"; shift ;;
        --env-repo) ENV_REPO="$2"; shift 2 ;;
        --env-repo=*) ENV_REPO="${1#*=}"; shift ;;
        --release-base-url) RELEASE_BASE_URL="$2"; shift 2 ;;
        --release-base-url=*) RELEASE_BASE_URL="${1#*=}"; shift ;;
        --rhetsim-tarball) RHETSIM_TARBALL="$2"; shift 2 ;;
        --rhetsim-tarball=*) RHETSIM_TARBALL="${1#*=}"; shift ;;
        --env-tarball) ENV_TARBALL="$2"; shift 2 ;;
        --env-tarball=*) ENV_TARBALL="${1#*=}"; shift ;;
        --help|-h)
            echo "usage: $0 [--refresh] [--skip-build] [--publish] [--step-timeout SEC]"
            echo "          [--version VER] [--from-github] [--cli-repo OWNER/REPO]"
            echo "          [--env-repo OWNER/REPO] [--release-base-url URL]"
            echo "          [--rhetsim-tarball PATH] [--env-tarball PATH]"
            echo "  --publish publishes the packaged SDK instead of the dry run"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

require_cmd python3 tar gzip sha256sum od cmp timeout make file cpio
report_dir="$LOGS_DIR/local-loop"
rm -rf "$report_dir"
mkdir -p "$report_dir"
steps_file="$report_dir/steps.tsv"
: >"$steps_file"

failed=0
run_step() {
    local name="$1"
    shift
    log "local-loop $name: $*"
    local start rc seconds status
    start="$(date +%s)"
    set +e
    timeout "$STEP_TIMEOUT" "$@" >"$report_dir/$name.log" 2>&1
    rc=$?
    set -e
    seconds=$(( $(date +%s) - start ))
    status="passed"
    if [ "$rc" -ne 0 ]; then
        status="failed"
        failed=1
    fi
    printf '%s\t%s\t%s\n' "$name" "$status" "$seconds" >>"$steps_file"
    log "local-loop $name: $status (${seconds}s, log $report_dir/$name.log)"
}

if [ "$REFRESH" -eq 1 ] || [ ! -f "$INPUTS_DIR/release.json" ]; then
    fetch_args=(--force)
    [ -n "$VERSION" ] && fetch_args+=(--version "$VERSION")
    [ "$FROM_GITHUB" -eq 1 ] && fetch_args+=(--from-github)
    [ -n "$CLI_REPO" ] && fetch_args+=(--cli-repo "$CLI_REPO")
    [ -n "$ENV_REPO" ] && fetch_args+=(--env-repo "$ENV_REPO")
    [ -n "$RELEASE_BASE_URL" ] && fetch_args+=(--release-base-url "$RELEASE_BASE_URL")
    [ -n "$RHETSIM_TARBALL" ] && fetch_args+=(--rhetsim-tarball "$RHETSIM_TARBALL")
    [ -n "$ENV_TARBALL" ] && fetch_args+=(--env-tarball "$ENV_TARBALL")
    run_step fetch "$ROOT/scripts/fetch-release.sh" "${fetch_args[@]}"
else
    printf 'fetch\tpassed\t0\n' >>"$steps_file"
fi

if [ "$failed" -eq 0 ] && [ "$SKIP_BUILD" -eq 0 ]; then
    run_step build_env "$ROOT/scripts/build-env.sh" --force
    run_step scenario "$ROOT/scripts/build-scenario.sh" --timeout "$STEP_TIMEOUT"
fi
if [ "$failed" -eq 0 ]; then
    run_step package "$ROOT/scripts/package-sdk.sh" --force
fi

if [ "$failed" -eq 0 ]; then
    version="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$INPUTS_DIR/release.json")"
    instance="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["instance"])' "$WORK_DIR/env-$version/state.json")"
    sdk_version="${RHETSIM_SDK_PACKAGE_VERSION:-0.0.2}"
    pkg_name="rhetsim-$instance-env$version-sdk-hello-v$sdk_version"
    archive="$DIST_DIR/$pkg_name.tar.gz"
    extract="$report_dir/extract"
    run_step verify bash -c '
        set -euo pipefail
        archive="$1"; extract="$2"; root="$3"; ws="$4"; initrd="$5"
        rm -rf "$extract"; mkdir -p "$extract"
        tar -xzf "$archive" -C "$extract" --no-same-owner
        name="$(basename "$archive" .tar.gz)"
        sdk="$extract/$name"
        [ -d "$sdk" ]
        python3 - "$sdk" <<PY
import hashlib, json, sys
from pathlib import Path
root = Path(sys.argv[1])
manifest = json.loads((root / "manifest.json").read_text())
for key in ("env_version", "sdk_version", "instance", "scenario", "provenance"):
    if key not in manifest:
        raise SystemExit(f"missing {key}")
seen = set()
for artifact in manifest["artifacts"]:
    rel = artifact["path"]
    path = root / rel
    if not path.is_file():
        raise SystemExit(f"missing artifact {rel}")
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    if digest != artifact["sha256"] or path.stat().st_size != artifact["size"]:
        raise SystemExit(f"artifact mismatch {rel}")
    seen.add(rel)
for path in root.rglob("*"):
    if path.is_file() and path.name != "manifest.json":
        if path.relative_to(root).as_posix() not in seen:
            raise SystemExit(f"unlisted file {path.relative_to(root)}")
print("sdk manifest and artifacts ok")
PY
        make -C "$sdk/scenarios/hello" SDK_ROOT="$sdk" \
            CC="$sdk/toolchain/sysroot/bin/musl-gcc" OUT="$extract/hello" >/dev/null
        file "$extract/hello" | grep -q "ELF 64-bit LSB.*RISC-V"
        timeout 300 "$sdk/bin/rhetsim" "$ws/bin/platform.toml" \
            --firmware "$ws/bin/fw_jump.bin" --kernel "$ws/bin/Image" \
            --initrd "$initrd" --dtb "$ws/bin/riscv-virt.dtb" \
            --batch --steps 4000000000 >"$extract/boot.log" 2>&1
        grep -aq "hello from rhetsim sdk" "$extract/boot.log"
        grep -aq "RHETSIM_SCENARIO_OK" "$extract/boot.log"
        grep -aq "guest poweroff requested" "$extract/boot.log"
    ' _ "$archive" "$extract" "$ROOT" \
        "$WORK_DIR/env-$version/workspace/instances/$instance" \
        "$WORK_DIR/env-$version/scenario-hello/initrd.cpio"
fi
if [ "$failed" -eq 0 ]; then
    if [ "$PUBLISH" -eq 1 ]; then
        run_step publish_sdk "$ROOT/scripts/publish-sdk.sh" --execute
    else
        run_step publish_dry_run "$ROOT/scripts/publish-sdk.sh"
    fi
fi

python3 - "$report_dir" "$steps_file" "$INPUTS_DIR/release.json" <<'PY'
import hashlib
import json
import sys
from pathlib import Path

report_dir, steps_file, release_json = sys.argv[1:]
release = json.loads(Path(release_json).read_text())
steps = []
for line in Path(steps_file).read_text().splitlines():
    name, status, seconds = line.split("\t")
    steps.append({"name": name, "status": status, "seconds": int(seconds)})

def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()

dist = Path(report_dir).parent.parent / "dist"
archives = sorted(p for p in dist.glob("rhetsim-*-sdk-*.tar.gz") if p.is_file())
payload = {
    "report": "rhetsim-sdk-local-loop",
    "schema": 1,
    "env_version": release["version"],
    "steps": steps,
    "result": "passed" if all(s["status"] == "passed" for s in steps) else "failed",
    "inputs": {
        "cli_sha256": release["cli"]["sha256"],
        "env_sha256": release["env"]["sha256"],
        "dev_platform_commit": release["env"]["dev_platform_commit"],
        "rhetsim_commit": release["cli"]["commit"],
    },
    "sdk": [
        {"archive": str(p), "sha256": sha256(p)} for p in archives
    ],
}
canonical = json.dumps(payload, sort_keys=True, separators=(",", ":"))
digest = 0xCBF29CE484222325
for byte in canonical.encode():
    digest ^= byte
    digest = (digest * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
payload["digest"] = f"fnv1a64:{digest:016x}"
Path(report_dir, "local-loop.json").write_text(
    json.dumps(payload, indent=2, sort_keys=True) + "\n"
)
lines = [
    "# RhetSim SDK local loop",
    "",
    f"- result: **{payload['result']}**",
    f"- env version: {release['version']}",
    f"- dev-platform commit: `{release['env']['dev_platform_commit']}`",
    f"- rhetsim commit: `{release['cli']['commit']}`",
    f"- digest: `{payload['digest']}`",
    "",
    "| Step | Status | Seconds |",
    "|---|---|---:|",
]
for step in steps:
    lines.append(f"| `{step['name']}` | {step['status']} | {step['seconds']} |")
lines += ["", "| SDK archive | SHA-256 |", "|---|---|"]
for entry in payload["sdk"]:
    lines.append(f"| `{Path(entry['archive']).name}` | `{entry['sha256']}` |")
Path(report_dir, "local-loop.md").write_text("\n".join(lines))
print("\n".join(lines))
PY

if [ "$failed" -ne 0 ]; then
    printf '::error::SDK local loop failed; see %s\n' "$report_dir" >&2
    exit 1
fi
log "SDK local loop passed: $report_dir/local-loop.md"
