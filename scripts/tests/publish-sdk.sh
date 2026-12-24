#!/usr/bin/env bash
# Tests for publish-sdk.sh: dry-run default, --execute create/upload with a
# fake gh, checksum/manifest/provenance/clean-tree failure branches.
set -euo pipefail

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fail() { echo "publish-sdk test: $*" >&2; exit 1; }

# Fixture parameters: derive package, archive and tag names from one place.
# sdk_version must match publish-sdk.sh's default (the test runs without
# --sdk-version); bump it here when the script default changes.
instance="riscv-virt"
scenario="hello"
env_version="9.9.9"
sdk_version="0.0.2"
dpc="d1111111111111111111111111111111111111111"
rhetsim_commit="1111111111111111111111111111111111111111"

pkg_name="rhetsim-$instance-env$env_version-sdk-$scenario-v$sdk_version"
tag="$instance-sdk-$scenario-v$sdk_version"

fake="$TMP/repo"
mkdir -p "$fake/scripts/lib" "$TMP/bin"
cp "$(dirname "${BASH_SOURCE[0]}")/../publish-sdk.sh" "$fake/scripts/"
cp "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh" "$fake/scripts/lib/"

cat > "$fake/.gitignore" <<'EOF'
inputs/
work/
dist/
logs/
EOF

git -C "$fake" init -q
git -C "$fake" config user.name test
git -C "$fake" config user.email test@example.com
git -C "$fake" add .gitignore scripts
git -C "$fake" commit -qm "fixture publish repo"
software_commit="$(git -C "$fake" rev-parse HEAD)"

mkdir -p "$fake/inputs" "$fake/work/env-$env_version" "$fake/dist/$pkg_name"
cat > "$fake/inputs/release.json" <<EOF
{
  "version": "$env_version",
  "cli": {"commit": "$rhetsim_commit", "build_id": "buildid"},
  "env": {"dev_platform_commit": "$dpc"}
}
EOF
cat > "$fake/work/env-$env_version/state.json" <<EOF
{"instance": "$instance"}
EOF

pkg_dir="$fake/dist/$pkg_name"
archive="$fake/dist/$pkg_name.tar.gz"
write_manifest() {
    cat > "$pkg_dir/manifest.json" <<EOF
{
  "instance": "$instance",
  "scenario": "$scenario",
  "sdk_version": "$sdk_version",
  "env_version": "$env_version",
  "provenance": {"software_platform_commit": "$software_commit"}
}
EOF
}
write_manifest
printf 'fake-sdk-archive\n' > "$archive"
write_sha() {
    (cd "$(dirname "$archive")" && sha256sum "$(basename "$archive")" \
        > "$(basename "$archive").sha256")
}
write_sha

cat > "$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_GH_LOG"
if [ "${1:-}" = "release" ] && [ "${2:-}" = "view" ]; then
    exit "${FAKE_GH_RELEASE_EXISTS:-1}"
fi
exit 0
EOF
chmod +x "$TMP/bin/gh"

run_publish() {
    local log="$1" token="$2"
    shift 2
    : > "$log"
    (
        cd "$fake"
        export PATH="$TMP/bin:$PATH" FAKE_GH_LOG="$log"
        export FAKE_GH_RELEASE_EXISTS="${FAKE_GH_RELEASE_EXISTS:-1}"
        if [ -n "$token" ]; then
            export GH_TOKEN="$token"
        else
            unset GH_TOKEN
        fi
        "$fake/scripts/publish-sdk.sh" "$@"
    )
}

expect_failure() {
    local what="$1" pattern="$2" log="$3"
    shift 3
    local out
    if out="$(run_publish "$log" "$@" 2>&1)"; then
        fail "$what"
    fi
    printf '%s\n' "$out" | grep -Fq -- "$pattern" ||
        fail "$what (unexpected error: $out)"
    [ ! -s "$log" ] || fail "$what invoked gh"
}

# Default dry-run: prints the command, never invokes gh.
log="$TMP/dry.log"
out="$(run_publish "$log" "" 2>&1)"
norm="$(printf '%s\n' "$out" | tr -s ' ')"
printf '%s\n' "$norm" | grep -Fq "gh release create $tag" ||
    fail "dry run missing release create command: $out"
printf '%s\n' "$norm" | grep -Fq -- "--repo SimuCircle/rhetsim-software-dev-platform" ||
    fail "dry run missing canonical repo: $out"
[ ! -s "$log" ] || fail "dry run invoked gh"

# --execute requires GH_TOKEN.
expect_failure "--execute without GH_TOKEN" "GH_TOKEN is required" \
    "$TMP/no-token.log" "" --execute

# --execute requires a clean tree.
printf 'dirty\n' > "$fake/scripts/dirty.txt"
expect_failure "--execute on a dirty tree" "working tree is dirty" \
    "$TMP/dirty.log" test --execute
rm -f "$fake/scripts/dirty.txt"

# --execute rejects mismatched manifest provenance.
cat > "$pkg_dir/manifest.json" <<EOF
{"instance":"$instance","scenario":"$scenario","sdk_version":"$sdk_version","env_version":"$env_version","provenance":{"software_platform_commit":"0000000000000000000000000000000000000000"}}
EOF
expect_failure "--execute with mismatched provenance" \
    "software_platform_commit" "$TMP/bad-prov.log" test --execute
write_manifest

# --execute rejects bad checksums.
printf 'corrupted\n' > "$archive"
expect_failure "--execute with a checksum mismatch" "checksum mismatch" \
    "$TMP/bad-sha.log" test --execute
printf 'fake-sdk-archive\n' > "$archive"
write_sha

# --execute rejects manifest field mismatches.
sed "s/\"scenario\": \"$scenario\"/\"scenario\": \"other\"/" \
    "$pkg_dir/manifest.json" > "$pkg_dir/manifest.tmp"
mv "$pkg_dir/manifest.tmp" "$pkg_dir/manifest.json"
expect_failure "--execute with a manifest scenario mismatch" "scenario" \
    "$TMP/bad-manifest.log" test --execute
write_manifest

# --execute creates a missing release.
log="$TMP/create.log"
FAKE_GH_RELEASE_EXISTS=1 run_publish "$log" test --execute >/dev/null 2>&1
grep -Fq "release view $tag --repo SimuCircle/rhetsim-software-dev-platform" "$log" ||
    fail "create path missing release view: $(cat "$log")"
grep -Fq "release create $tag $archive $archive.sha256 --repo SimuCircle/rhetsim-software-dev-platform --target $software_commit" "$log" ||
    fail "create path missing release create: $(cat "$log")"
grep -Fq "Provenance: software $software_commit, dev-platform $dpc, rhetsim $rhetsim_commit" "$log" ||
    fail "create path missing provenance notes: $(cat "$log")"
if grep -Fq "release upload" "$log"; then
    fail "create path unexpectedly uploaded"
fi

# --execute updates an existing release with --clobber.
log="$TMP/upload.log"
FAKE_GH_RELEASE_EXISTS=0 run_publish "$log" test --execute >/dev/null 2>&1
grep -Fq "release upload $tag $archive $archive.sha256 --repo SimuCircle/rhetsim-software-dev-platform --clobber" "$log" ||
    fail "upload path missing release upload: $(cat "$log")"
if grep -Fq "release create" "$log"; then
    fail "upload path unexpectedly created"
fi

echo "publish-sdk tests passed"
