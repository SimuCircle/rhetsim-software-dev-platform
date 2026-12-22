#!/usr/bin/env bash
# List or build one component of the extracted SDK environment.
#
# Components that are products of the env build (kernel, opensbi) are built
# through the env's own scripts and content-addressed caches. Provided or
# staged pieces (simulator, toolchain, initramfs) are verified and reported.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/common.sh
source "$ROOT/scripts/lib/common.sh"

INSTANCE=""
COMPONENT=""
LIST=0

usage() {
    cat <<EOF
usage: $0 [--list] [--instance NAME] <component>

Components:
$(catalog)

  all        build the whole env (kernel + opensbi + initramfs + relink)
  simulator  rhetsim from the release asset (not built here)
  opensbi    OpenSBI firmware for the instance (riscv-virt)
  kernel     Linux Image for the instance
  initramfs  prebuilt rootfs plus the NPU overlay (staged, not compiled)
  toolchain  soft-float musl sysroot (provided by the shared cache)
  scenario   built by ./run.sh scenario, not this command
EOF
}

catalog() {
    cat <<'EOF'
  component   kind        product
  all         build       whole env: bin/rhetsim, fw_jump.bin, Image, initramfs
  simulator   downloaded  inputs/<cli>/rhetsim
  opensbi     build       <instance>/bin/fw_jump.bin
  kernel      build       <instance>/bin/Image
  initramfs   staged      <instance>/bin/initramfs.cpio (prebuilt + NPU overlay)
  toolchain   provided    <env>/toolchain/sysroot
  scenario    separate    ./run.sh scenario --scenario <name>
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --list) LIST=1; shift ;;
        --instance) INSTANCE="$2"; shift 2 ;;
        --instance=*) INSTANCE="${1#*=}"; shift ;;
        --help|-h) usage; exit 0 ;;
        -*) die "unknown argument: $1" ;;
        *)
            [ -z "$COMPONENT" ] || die "unexpected argument: $1"
            COMPONENT="$1"
            shift
            ;;
    esac
done

if [ "$LIST" -eq 1 ]; then
    catalog
    exit 0
fi
[ -n "$COMPONENT" ] || { catalog >&2; die "component required"; }

require_file "$INPUTS_DIR/release.json"
version="$(python3 -c \
    'import json,sys; print(json.load(open(sys.argv[1]))["version"])' \
    "$INPUTS_DIR/release.json")"
env_root="$WORK_DIR/env-$version"
state="$env_root/state.json"

if [ -z "$INSTANCE" ]; then
    if [ -f "$state" ]; then
        INSTANCE="$(python3 -c \
            'import json,sys; print(json.load(open(sys.argv[1]))["instance"])' \
            "$state")"
    else
        INSTANCE="riscv-virt"
    fi
fi
ws="$env_root/workspace/instances/$INSTANCE"

case "$COMPONENT" in
    all)
        exec "$ROOT/scripts/build-env.sh" --instance "$INSTANCE"
        ;;
    simulator)
        cli_root="$(python3 -c \
            'import json,sys; print(json.load(open(sys.argv[1]))["cli"]["root"])' \
            "$INPUTS_DIR/release.json")"
        cli="$cli_root/rhetsim"
        require_file "$cli"
        log "simulator (downloaded): $cli"
        ;;
    toolchain)
        require_file "$state"
        sysroot="$(python3 -c \
            'import json,sys; print(json.load(open(sys.argv[1]))["sysroot"])' \
            "$state")"
        [ -x "$sysroot/bin/musl-gcc" ] ||
            die "no musl-gcc under $sysroot; run ./run.sh build $INSTANCE all"
        log "toolchain (provided): $sysroot"
        ;;
    initramfs)
        require_file "$state"
        cpio="$ws/bin/initramfs.cpio"
        require_file "$cpio"
        log "initramfs (prebuilt + NPU overlay): $cpio"
        ;;
    kernel)
        require_file "$state"
        require_dir "$ws"
        artifact="$("$env_root/scripts/build-kernel.sh" \
            --fragment "$env_root/env/configs/linux/fragments/smp-2hart.config" \
            --fragment "$env_root/env/configs/linux/fragments/initramfs.config" \
            --fragment "$ws/config/kernel.fragment" \
            --patch-dir "$env_root/env/patches/linux" \
            --patch-dir "$ws/config/patches/linux" | tail -n1)"
        log "kernel: $artifact"
        log "run ./run.sh build $INSTANCE all to relink the instance"
        ;;
    opensbi)
        [ "$INSTANCE" = "riscv-virt" ] ||
            die "opensbi component builds are wired for riscv-virt; run ./run.sh build $INSTANCE all"
        require_file "$state"
        require_dir "$ws"
        artifact="$("$env_root/scripts/build-firmware.sh" \
            --patch-dir "$env_root/env/patches/opensbi" \
            --patch-dir "$ws/config/patches/opensbi" | tail -n1)"
        log "opensbi: $artifact"
        log "run ./run.sh build $INSTANCE all to relink the instance"
        ;;
    scenario)
        die "scenario is built by ./run.sh scenario, not ./run.sh build"
        ;;
    *)
        catalog >&2
        die "unknown component: $COMPONENT"
        ;;
esac
