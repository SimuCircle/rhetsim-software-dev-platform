#!/usr/bin/env bash
# RhetSim software development platform entry.
#
# This is a thin dispatcher over scripts/. It is not the SDK bundle's
# run.sh: a packaged SDK ships its own run.sh (from the env asset) that
# points RHETSIM_CLI/RHETSIM_SRC at the bundle and execs build.sh.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
    cat <<'EOF'
usage: ./run.sh <command> [args]

Commands:
  fetch [opts]      fetch and verify the rhetsim and env release assets
  build [<instance> [<component>]] [opts]
                    build the SDK components/environment; no component or
                    `all` builds everything, otherwise see `components`
  components        list buildable/provided components
  scenario [opts]   compile and boot a scenario
  package [opts]    package the scenario SDK
  publish [opts]    dry-run publication of the packaged SDK; --execute publishes
  test [opts]       run the local release loop (fetch -> build -> scenario ->
                    package -> verify -> dry-run or --publish)
  consumer [opts]   download released assets from GitHub and run the consumer CI loop
  help              show this help

Examples:
  ./run.sh fetch --rhetsim-tarball PATH --env-tarball PATH
  ./run.sh fetch --from-github --version 0.3.3
  ./run.sh build
  ./run.sh build riscv-virt
  ./run.sh build riscv-virt kernel
  ./run.sh components
  ./run.sh scenario --scenario hello
  ./run.sh package --sdk-version 0.0.1
  ./run.sh test --rhetsim-tarball PATH --env-tarball PATH
  ./run.sh consumer --version 0.3.3

Options are passed through to the underlying script; use
`./run.sh <command> --help` for its detailed usage.
EOF
}

cmd="${1:-help}"
if [ $# -gt 0 ]; then
    shift
fi

case "$cmd" in
    fetch)
        exec "$ROOT/scripts/fetch-release.sh" "$@"
        ;;
    build|env|build-env)
        if [ "${1:-}" = "--list" ] || [ "${1:-}" = "list" ]; then
            exec "$ROOT/scripts/build-component.sh" --list
        fi
        instance=""
        component=""
        if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
            instance="$1"
            shift
            case "$instance" in
                all|simulator|opensbi|kernel|initramfs|toolchain|scenario)
                    component="$instance"
                    instance=""
                    ;;
                *)
                    if [ $# -gt 0 ] && [[ "$1" != -* ]]; then
                        component="$1"
                        shift
                    fi
                    ;;
            esac
        fi
        if [ -z "$component" ] || [ "$component" = "all" ]; then
            args=()
            [ -n "$instance" ] && args+=(--instance "$instance")
            exec "$ROOT/scripts/build-env.sh" "${args[@]}" "$@"
        fi
        args=()
        [ -n "$instance" ] && args+=(--instance "$instance")
        exec "$ROOT/scripts/build-component.sh" "$component" "${args[@]}" "$@"
        ;;
    components|list-components)
        exec "$ROOT/scripts/build-component.sh" --list
        ;;
    scenario|build-scenario)
        exec "$ROOT/scripts/build-scenario.sh" "$@"
        ;;
    package)
        exec "$ROOT/scripts/package-sdk.sh" "$@"
        ;;
    publish)
        exec "$ROOT/scripts/publish-sdk.sh" "$@"
        ;;
    test|loop)
        if [ "${1:-}" = "local-loop" ]; then
            shift
        fi
        exec "$ROOT/scripts/tests/local-loop.sh" "$@"
        ;;
    consumer|consumer-ci)
        exec "$ROOT/scripts/tests/consumer-ci.sh" "$@"
        ;;
    help|-h|--help)
        usage
        ;;
    *)
        printf 'run.sh: unknown command: %s (try ./run.sh help)\n' "$cmd" >&2
        exit 2
        ;;
esac
