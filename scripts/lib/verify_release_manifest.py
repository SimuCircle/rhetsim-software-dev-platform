#!/usr/bin/env python3
"""Verify a RhetSim release asset against its manifest and archive.

Checks artifact paths/hashes/sizes, tree completeness, symlinks, env instance
digests and external-resource references, plus the tarball's member safety,
ownership and modes. Exits non-zero on the first failure.
"""
import argparse
import hashlib
import json
import sys
import tarfile
from pathlib import Path

EXPECTED_MODES = {0o644, 0o755}


def fail(message):
    print(f"::error::release-verify: {message}", file=sys.stderr)
    sys.exit(1)


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def tree_sha256(root: Path) -> str:
    digest = hashlib.sha256()
    for path in sorted(p for p in root.rglob("*") if p.is_file()):
        digest.update(path.relative_to(root).as_posix().encode())
        digest.update(b"\0")
        digest.update(bytes.fromhex(sha256(path)))
        digest.update(b"\n")
    return digest.hexdigest()


def check_archive(archive: Path) -> None:
    checksum_file = Path(str(archive) + ".sha256")
    if not checksum_file.is_file():
        fail(f"missing checksum file {checksum_file}")
    fields = checksum_file.read_text(encoding="utf-8").split()
    if len(fields) != 2 or fields[1] != archive.name:
        fail(f"malformed checksum file {checksum_file}")
    if sha256(archive) != fields[0]:
        fail(f"archive checksum mismatch for {archive}")

    with tarfile.open(archive, "r:gz") as tar:
        members = tar.getmembers()
        tops = set()
        for member in members:
            name = member.name
            if name.startswith("/") or ".." in Path(name).parts or "\\" in name:
                fail(f"unsafe archive path {name}")
            tops.add(name.split("/", 1)[0])
            if member.uid != 0 or member.gid != 0:
                fail(f"{name}: owner {member.uid}/{member.gid} != 0/0")
            if not (member.isdir() or member.isfile()):
                fail(f"{name}: unsupported member type")
            mode = member.mode & 0o777
            if mode not in EXPECTED_MODES:
                fail(f"{name}: mode {oct(mode)} is not 0644/0755")
        if len(tops) != 1:
            fail(f"expected one top-level directory, found {sorted(tops)}")


def check_manifest(root: Path, args) -> dict:
    manifest_path = root / "manifest.json"
    if not manifest_path.is_file():
        fail(f"missing {manifest_path}")
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    if manifest.get("schema_version") != 1:
        fail("schema_version must be 1")
    expected_name = "rhetsim" if args.kind == "cli" else "rhetsim-sdk-env"
    if manifest.get("name") != expected_name:
        fail(f"name {manifest.get('name')!r} != {expected_name!r}")
    if args.version and manifest.get("version") != args.version:
        fail(f"version {manifest.get('version')!r} != {args.version!r}")
    if not manifest.get("artifacts"):
        fail("empty artifacts")
    seen = set()
    for artifact in manifest["artifacts"]:
        rel = artifact.get("path", "")
        if (
            not rel
            or rel.startswith("/")
            or ".." in Path(rel).parts
            or "\\" in rel
            or rel in seen
        ):
            fail(f"bad artifact path {rel!r}")
        seen.add(rel)
        path = root / rel
        if not path.is_file():
            fail(f"missing artifact {rel}")
        if path.stat().st_size != artifact.get("size"):
            fail(f"{rel}: size mismatch")
        if sha256(path) != artifact.get("sha256"):
            fail(f"{rel}: sha256 mismatch")
    for path in root.rglob("*"):
        if path.is_symlink():
            fail(f"symlink in bundle: {path.relative_to(root)}")
        if path.is_file() and path.name != "manifest.json":
            rel = path.relative_to(root).as_posix()
            if rel not in seen:
                fail(f"unlisted file {rel}")
    return manifest


def check_cli(root: Path, manifest: dict, args) -> None:
    if not manifest.get("build_id"):
        fail("missing build_id")
    commit = manifest.get("commit", "")
    if len(commit) != 40 or any(c not in "0123456789abcdef" for c in commit):
        fail(f"invalid commit {commit!r}")
    if args.commit and commit != args.commit:
        fail(f"commit {commit} != expected {args.commit}")
    deps = manifest.get("host", {}).get("runtime_dependencies")
    if not deps:
        fail("missing host.runtime_dependencies")
    if not (root / "rhetsim").is_file():
        fail("missing rhetsim")


def check_env(root: Path, manifest: dict, args) -> None:
    commit = manifest.get("dev_platform_commit", "")
    if len(commit) != 40 or any(c not in "0123456789abcdef" for c in commit):
        fail(f"invalid dev_platform_commit {commit!r}")
    if args.commit and commit != args.commit:
        fail(f"commit {commit} != expected {args.commit}")
    instances = manifest.get("instances")
    if not isinstance(instances, dict) or not instances:
        fail("missing instances")
    for name, entry in sorted(instances.items()):
        inst_dir = root / "env" / "instances" / name
        if not (inst_dir / "instance.toml").is_file():
            fail(f"instance {name}: missing instance.toml")
        if entry.get("config_sha256") != tree_sha256(inst_dir):
            fail(f"instance {name}: config digest mismatch")
        for resource in entry.get("resources", []):
            label = f"{name}:{resource.get('key')}"
            exists = resource.get("exists")
            path = Path(resource.get("path", ""))
            if not exists:
                if resource.get("size") is not None or resource.get("sha256") is not None:
                    fail(f"{label}: missing resource must have null size and sha256")
                continue
            if not path.is_file():
                fail(f"{label}: resource missing at verify time: {path}")
            if path.stat().st_size != resource.get("size"):
                fail(f"{label}: resource size mismatch")
            if sha256(path) != resource.get("sha256"):
                fail(f"{label}: resource sha256 mismatch")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--kind", choices=("cli", "env"), required=True)
    parser.add_argument("--root", required=True)
    parser.add_argument("--archive")
    parser.add_argument("--version", default="")
    parser.add_argument("--commit", default="")
    parser.add_argument("--release", action="store_true")
    args = parser.parse_args()

    root = Path(args.root).resolve()
    if not root.is_dir():
        fail(f"missing root {root}")
    if args.archive:
        check_archive(Path(args.archive).resolve())
    manifest = check_manifest(root, args)
    if args.kind == "cli":
        check_cli(root, manifest, args)
    else:
        check_env(root, manifest, args)
    print(f"release-verify: {args.kind} ok ({root})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
