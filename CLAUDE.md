# Working rules for this repository

@AGENTS.md

Read [AGENTS.md](AGENTS.md) first: it says what the project is, where changes belong and what validation is required. The rules
below add the limits for builds and test runs on this host. They are kept in `docker/lib/heavy.sh` and the entrypoints named
here, so that following the entrypoints is following the rules.

## Heavy jobs

A heavy job is an image build, a compile, a cargo build or test, or a test suite.

- **One at a time.** Take the host lock: every entrypoint below does. A command that has no entrypoint runs as
  `docker/with-heavy-lock.sh <name> <command...>`. Runs started by hand hold no lock, so look at `docker ps` before starting
  one, and never stop, restart or replace a build or test container that is already running.
- **Image builds** go to the capped buildx builder `strom-capped` (6 GiB, swap off), through `docker/build-docker.sh`,
  `docker/strom-mxl/build.sh` or `docker/openlive-mxl/build.sh`. Not `docker build`, not `docker compose build` for the
  `utpl/*` images: those use the default builder, which has no ceiling.
- **Intermediate images.** The capped builder cannot see images built on this host. The scripts export each local `FROM` image
  (`utpl/base:<tag>`, `utpl/devel:<tag>`, `utpl/transcoder:<tag>`, the Strom image) and give it to the builder as a named
  context (`heavy_build` in `docker/lib/heavy.sh`). A build that names such an image without this fails by pulling it from a
  registry, or builds on the wrong one. Build the stages in order, one script run each.
- **Four compiler jobs at most**: `BuildJobs`, `MXL_JOBS` and `CARGO_BUILD_JOBS` are 4, and `make` is `-j4`. Never a bare `make -j`.
- **6 GiB per compile or test container, swap off**: `--memory=6g --memory-swap=6g`. Scripts that source `docker/lib/heavy.sh`
  get this on every `docker run` and `docker create`. A hand-written `docker run` gets it from `docker/with-heavy-lock.sh`.
- **Scratch engine builds**: `docker/build-engine-scratch.sh <dir> <tag>`, then `tests/run-in-container.sh` with
  `ENGINE_BUILD=<dir>`. Prove a change this way before building images; rebuild images and the Nandi UI container only when asked.
- **See what a script will do** with `HEAVY_DRY_RUN=1`: it prints the commands and runs nothing.

## Checks, narrow first

1. Run the one test that covers the change (for example `tests/run-in-container.sh audio/aac_delay`,
   `tests/run-in-container.sh mxl/input/15-start-sync`), and read the media it produced, not only the exit status.
2. Then the directory of that test, then the family (`mxl`, `audio`), and the whole suite last.
3. A failure in a wider run is repeated alone, on the changed engine and on the stock one, several times, before it is put to
   the change. `scte/hls/stream` and several `proto/*/hls` tests fail on stock under load.
4. Record what was run, what passed and what did not, in the handbook page the change belongs to (AGENTS.md, Documentation rule).
