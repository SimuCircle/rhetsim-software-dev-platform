# SDK layout

The repository has a top-level `./run.sh` for the development workflow
(`fetch`, `build`/`env`, `components`, `scenario`, `package`, `publish`,
`test`, `consumer`); it dispatches to `scripts/` and passes arguments through.
`build` accepts an optional positional instance name and component, matching
the dev-platform entry (`./run.sh build riscv-virt kernel`); `./run.sh
components` lists the catalog. `./run.sh consumer --version <ver>` downloads
released assets from GitHub and runs the consumer CI loop.

A packaged SDK bundle has its own `run.sh` below, which is different: it sets
`RHETSIM_CLI`/`RHETSIM_SRC` and execs the env-provided `build.sh`.

```text
rhetsim-<instance>-env<env-version>-sdk-<scenario>-v<sdk-version>/
├── README.md
├── LICENSE                # Apache-2.0 text
├── NOTICE                 # copyright and community attribution
├── manifest.json          # env/sdk versions, components, checksums, provenance
├── bin/rhetsim            # downloaded host simulator binary
├── toolchain/sysroot/     # cross toolchain/sysroot (musl-gcc)
├── env/                   # env definitions from the env asset
├── scripts/               # build recipes from the env asset
├── tools/                  # optional maintainer recipes
├── platforms/             # rhetsim reference platform manifests and DTBs
├── run.sh                 # sets RHETSIM_CLI/RHETSIM_SRC, execs build.sh
├── build.sh               # env command entry (fetch/create/build/...)
└── scenarios/<scenario>/  # scenario source, makefile and init overlay
```

## Run and build

```bash
./run.sh create riscv-virt
./run.sh build riscv-virt
```

`run.sh` points `RHETSIM_CLI` at the bundled simulator and `RHETSIM_SRC` at
the SDK root (reference platforms), so no simulator source tree is needed.

## Compile a scenario

```bash
export PATH="$PWD/toolchain/sysroot/bin:$PATH"
make -C scenarios/hello CC="$PWD/toolchain/sysroot/bin/musl-gcc" \
    SDK_ROOT="$PWD"
```

Kernel and rootfs images are built by the scenario from the env pins; the SDK
does not ship prebuilt images.
