# OpenLive / Strom integration: the Strom MXL blocks (work step 2)

Done on 2026-11-26. Step 2 of the plan in
[project-status.md](../../project-status.md#after-step-5-openlive-and-strom-integration-one-host): the Strom blocks `builtin.mxl_input`
and `builtin.mxl_output`, tested in Strom's own suite and in a real Strom flow with Nandi's image as the cameras and the programme reader.
Pins as in [00-readiness-check.md](00-readiness-check.md); the image as in [01-strom-image.md](01-strom-image.md).

**Result:** a Strom flow `2 × MXL Input → vision mixer → MXL Output` runs on the CPU and on the GPU compositor, from both programme
inputs, and a camera whose writer is killed and restarted is reported lost and back while the programme keeps running. 8 of 8 integration
tests and 13 of 13 unit tests of the blocks pass; the full Strom suite passed before the last change (467 of 468; the one failure,
`whep_output_starts_and_follows_a_size_change_av1`, also fails on pristine upstream: no AV1 codec in the image).

## Where the code is

The blocks are a patch on Strom `0df2e4b`: [docker/strom-mxl/patches/](../../docker/strom-mxl/patches/). It was exported from the local
Strom branch `nandi-mxl-blocks`; nothing was pushed upstream. [docker/strom-mxl/build.sh](../../docker/strom-mxl/build.sh) clones Strom at the
pin, applies the patches, builds Strom's own image, then adds MXL (`strom-mxl:0df2e4b-mxlblocks-mxl1.1.0`).
[docker/strom-mxl/dev.Dockerfile](../../docker/strom-mxl/dev.Dockerfile) is Strom's CI image plus MXL, for running Strom's tests.

## The blocks

| | MXL Input | MXL Output |
|---|---|---|
| Properties | `domain`, `mode` (video / audio / both), `video_flow_id`, `audio_flow_id`, `delay_ms` (default 500) | the same, and `label` |
| Pads | `video_out`, `audio_out` | `video_in`, `audio_in` |
| Inside | one reader pipeline per stream (`mxlsrc ! appsink`) feeding an `appsrc` in the flow | video: download front → `videoconvert` → v210 (BT.709, progressive) → `mxlsink`; audio: `audioconvert` → `audioresample` → F32LE 48 kHz → `mxlsink` |

- **Domain allowlist.** A flow may only name a domain listed in `STROM_MXL_DOMAINS` (default `/run/mxl`), and it must exist. Flow ids must be
  lower-case UUIDs, one per stream. Both blocks are hidden from the palette when the plugin is missing.
- **MXL Input** puts the reader on the flow's clock and base time and delays the frames by `delay_ms`. A watchdog restarts a reader that
  has seen nothing for 3 s, every 1 s until the writer is back, and logs the loss (also as a pipeline warning) and the return with the time away.
  The plain `mxlsrc` does not do this (step 1 finding; also in Strom's `docs/UPSTREAM_NOTES.md`).
- **MXL Output** has no queue before the sink: an MXL writer does not wait for readers, and a stalled reader does not slow the flow (tested).
  `async=false`, as Strom's other outputs. Encoded video is refused with an error that names the block.

## Found in the real flow: `mxlsink` refuses any caps change

The first real flow failed with not-negotiated. `mxlsink` builds the flow definition from the first caps it sees (format, size, rate,
interlace mode, **colorimetry**) and refuses every later caps event that differs ("does not support mid-stream format changes"). The
refusal travels back upstream and stops the flow. Strom's CPU compositor sends v210 first with `colorimetry=bt601`, then again with
`bt709`, `interlace-mode=progressive` and `chroma-site=mpeg2`. Fix: the output's caps filter now pins
`video/x-raw,format=v210,interlace-mode=progressive,colorimetry=bt709`, so the converter absorbs such changes. A test sends exactly this
change and fails when the pin is reverted (checked). A change of size or frame rate is still refused by the sink, and cannot be absorbed
without a new flow; that remains true for the block.

## The flow check

[tests/manual/mxl/strom-flow.sh](../../tests/manual/mxl/strom-flow.sh) `[cpu|gpu] [0|1]`: two Nandi camera writers (red and blue, 1280×720,
25 fps, v210), a Strom container with the flow created through its API, and a Nandi reader on the programme. It checks 50 frames of
1280×720 v210, the programme colour, the loss and return of camera A, and `ERROR` lines in Strom's log.

| Run | Result | Strom CPU while running |
|---|---|---|
| cpu, PGM 0 (red) / PGM 1 (blue) | all checks pass | 330–390 % |
| cpu, `output_format` empty (auto) | all checks pass | 290 % |
| gpu, PGM 0 / PGM 1 | all checks pass | 41–47 % |

CPU figures are one `docker stats` sample on this host (RTX 5060 Ti), not a benchmark. The GPU path downloads and converts to v210 in the
output block, as the readiness check expected.

## Open

- **Camera containers not running.** Twice, a run started right after a heavy job (the image build, a cargo run) found both camera
  containers not running, with no log output, and failed; repeated alone it passed. The script now reports it. Cause not found.
- Not checked: whether a Strom pipeline can hit the `mxlsrc` lock deadlock that patch 010 fixes. The patch is in the image.
- Not done: audio in a real flow (the tests cover the blocks' audio conversion only), and flows with more than two cameras.
- Next: step 3, OpenLive and Studio (MXL source and output types).
