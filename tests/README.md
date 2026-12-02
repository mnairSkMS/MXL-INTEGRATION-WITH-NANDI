# Running

* `tests/run.sh <path under tests/tests>` runs every `test.sh` below it, for example
  `tests/run.sh mxl` for the MXL SDK tests. Inside `utpl/transcoder-test` the tree is at `/tests`:
  `docker run --rm --user $(id -u):$(id -g) --entrypoint bash -v $PWD/tests:/tests utpl/transcoder-test:<tag> -c 'cd /tests && bash run.sh mxl'`
* Prefer `tests/run-in-container.sh [suite]`: the same run on a copy of the tree, as the invoking user, with the host's limits
  (one heavy job at a time, 6 GiB, swap off; `ENGINE_BUILD=<dir>` tests a scratch engine build, `HEAVY_DRY_RUN=1` prints the command).
  The manual scripts in `tests/manual/` take the same lock and ceiling; the rules are in `WORKING-RULES.md`.
* `tests/tests/mxl/sdk` tests need only GStreamer and the MXL plugin (`tests/framework/mxl.sh`).
  They return `Skipped` if the image was built with `ENABLE_MXL=0`.
* `tests/tests/mxl/tap` (14 tests of the input source tap, `inputs[n].mxlTap`), `tests/tests/mxl/programme`
  (6 tests of the programme output, `outputs[n].type = "mxl"`) and `tests/tests/mxl/input` (12 tests of the MXL
  input, `transport.uri = "mxl:///..."`; most run two engines, one publishing and one reading) start the real engine on a generated UDP source,
  so they need the licence at `/tmp/transcoder.lic` (present in `utpl/transcoder-test`) and report `Skipped`
  without it. To test a build made in a scratch directory instead of the engine in the image, mount it and set
  `MXL_ENGINE_BUILD_DIR`. Pass `-e TEST_DISABLE_CLEANUP=1` to keep a failed run's `tmp/` (engine log, config,
  captures). `bash run.sh mxl/tap` runs all of a suite and `bash run.sh mxl/tap/09-redundant-failover` one test;
  the runner takes a directory, not a glob. Some print `RESULT` lines with measurements.
* `tests/manual/mxl/*.sh` need Docker on the host and are not collected by `run.sh`. `tap-soak.sh [minutes]` is
  a long run of the source tap (drift of the flows against the clock, lip-sync, memory, CPU); `input-soak.sh [minutes]`
  is the same for the MXL input (a channel reading another channel's programme output); `input-jitter.sh [seconds]` measures how far the writer's lag moves, which is what the input's `delayMs` has to cover. `writer-memory.sh <variant> [minutes]` follows the memory of one process (a channel in one of several variants, or a plain `gst-launch` or `ffmpeg` decode of the same source) in a container of its own, splits it into heap-like and file-backed memory and says which memory areas grew; it was written to find where the writer's memory growth comes from, and runs one variant after another (the heavy-job lock allows one at a time).

# Configuration environment variables

* **TEST_LOG_TO_STDOUT** - Enable logging to stdout
* **TEST_DISABLE_CLEANUP** - Disable cleanup procedure even a test passes
