# OpenLive / Strom integration: the Strom MXL blocks (work step 2)

Done on 2026-11-26; audio in the real flow and the full suite on 2026-11-27. Step 2 of the plan in
[project-status.md](../../project-status.md#after-step-5-openlive-and-strom-integration-one-host): the Strom blocks `builtin.mxl_input`
and `builtin.mxl_output`, tested in Strom's own suite and in a real Strom flow with Nandi's image as the cameras and the programme reader.
Pins as in [00-readiness-check.md](00-readiness-check.md); the image as in [01-strom-image.md](01-strom-image.md).

**Result:** a Strom flow `2 × MXL Input → vision mixer and audio mixer → MXL Output` carries video and audio on the CPU and on the GPU
compositor, from both programme inputs, and a camera whose writer is killed and restarted is reported lost and back while the programme keeps
running. The blocks' 10 integration tests and 13 unit tests pass. In the full Strom suite 1890 tests pass, 2 fail and 11 are ignored:
`whep_output_starts_and_follows_a_size_change_av1` also fails on pristine upstream (no AV1 codec in the image), and the WHIP timing test
`watchdog_detects_inactivity_within_one_poll_of_the_timeout` failed once in the loaded run and passed 5 of 5 times alone (no WHIP code is
changed by the patch).

## Where the code is

The blocks are a patch on Strom `0df2e4b`: [docker/strom-mxl/patches/](../../docker/strom-mxl/patches/). It was exported from the local
Strom branch `nandi-mxl-blocks`; nothing was pushed upstream. [docker/strom-mxl/build.sh](../../docker/strom-mxl/build.sh) clones Strom at the
pin, applies the patches, builds Strom's own image, then adds MXL (`strom-mxl:0df2e4b-mxlblocks-mxl1.1.0`).
Patch 0001 is the blocks; patch 0002 (2026-11-30, commit `3ac93834` on that branch) is the two fixes below, and both are in the image built
from 2026-11-27. [docker/strom-mxl/dev.Dockerfile](../../docker/strom-mxl/dev.Dockerfile) is Strom's CI image plus MXL, for running Strom's tests.

## The blocks

| | MXL Input | MXL Output |
|---|---|---|
| Properties | `domain`, `mode` (video / audio / both), `video_flow_id`, `audio_flow_id`, `delay_ms` (default 500) | the same, and `label` |
| Pads | `video_out`, `audio_out` | `video_in`, `audio_in` |
| Inside | one reader pipeline per stream (`mxlsrc ! appsink`) feeding an `appsrc` in the flow | video: download front → `videoconvert` → v210 (BT.709, progressive) → `mxlsink`; audio: `audioconvert` → `audioresample` → F32LE 48 kHz (stereo first) → `mxlsink` |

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

## Found with audio: a stereo mix was written as mono

The audio mixer's buses pin their sample rate only, so they take the channel count that downstream lists first, and `mxlsink` lists one caps
structure per channel count, **mono first**. The programme went out with one channel and nothing was logged. Fix: the output's audio caps
list stereo first and then any count, so a mixer produces stereo while a mono or 6-channel source stays as it is. Tests:
`mxl_output_keeps_a_stereo_mix_stereo` (fails without the fix) and `mxl_output_keeps_the_channel_count_of_a_source`. The mixer is unchanged;
the behaviour is noted in Strom's `docs/UPSTREAM_NOTES.md`.

## Found with audio: the image took the domain away from Nandi

Docker gives an empty volume the owner and mode of the image's directory at the mount point. The image created `/run/mxl` as `root:root`
0755, so a Strom container that mounted the domain while it was still empty left writers running as another user (Nandi: uid 1000) with
`Permission denied`. The image no longer creates the directory ([docker/strom-mxl/Dockerfile](../../docker/strom-mxl/Dockerfile)); checked:
mounting it leaves the volume's mode alone. This is very likely why the camera writers sometimes died on 2026-11-26: it depends on which
container mounts the empty volume first.

## Found on 2026-11-27: MXL Input dropped delayed media at 1080p

The input holds its media for `delay_ms` in an `appsrc` that was limited to 20 MB of video (a constant of Strom's other inputs), under four
1080p v210 frames of 5.5 MB. With a consumer that waits for each frame's time (one camera through MXL Input straight to MXL Output),
about 1 slot in 6 was written at the default 500 ms; at 40, 100 and 200 ms all were. The `appsrc` is now limited by time, `delay_ms` plus
500 ms. After the change, 200, 500 and 1000 ms wrote all 3,000 slots of two minutes. A delay of 500 ms costs about 70 MB per 1080p input.
Regression test: `mxl_input_holds_its_delay_of_1080p_without_losing_frames` (46 of 75 frames before, all after). The earlier tests used
320×180 frames and a sink that did not wait.

## Found on 2026-11-27: MXL Output could stop the flow as audio started

A live `audiomixer` can begin with two buffers that overlap. An MXL flow takes samples in order only, so `libmxl` refuses the second and
`mxlsink` turns that into an error of the whole flow. `mxl_output_keeps_a_stereo_mix_stereo` failed 23 times in 100 for this reason (it
had passed by luck). The block now has `audiorate` (no tolerance) in front of the sink: 0 failures in 100, and 0 in 20 runs of all the MXL
tests. Not seen in any activation of the full chain, which has the same mixer.

## The flow check

[tests/manual/mxl/strom-flow.sh](../../tests/manual/mxl/strom-flow.sh) `[cpu|gpu] [0|1]`: two Nandi camera writers (1280×720, 25 fps, v210,
and 48 kHz Float32 stereo: camera A red with 440 Hz on the left at -12 dBFS, camera B blue with 1000 Hz on the right at -6 dBFS), a Strom
container with the flow created through its API, and a Nandi reader on the programme. It checks 50 frames of 1280×720 v210, the programme
colour, 3 s of programme audio (both tones, each on its channel at its level, and every sample continuing its sine), the loss and return of
camera A with the audio during and after it, and `ERROR` lines in Strom's log.

| Run | Result | Strom CPU while running |
|---|---|---|
| cpu, PGM 0 (red) / PGM 1 (blue) | all checks pass | 400–435 % |
| gpu, PGM 0 / PGM 1 | all checks pass | 84–86 % |

Audio levels were exactly -12.04 and -6.02 dBFS with no break in any run; with camera A gone its channel was silent and camera B's tone
unbroken. A run with `output_format` empty (auto) was done on 2026-11-26 with video only. CPU figures are one `docker stats` sample on this
host (RTX 5060 Ti), not a benchmark. The GPU path downloads and converts to v210 in the output block, as the readiness check expected.

## Running Strom's tests on this host

Limit them. Without limits, `cargo test --package strom --features efp` ran 26 linkers at once on 28 threads and filled 16 GB of RAM and the
swap. `CARGO_BUILD_JOBS=4`, `RUST_TEST_THREADS=4` and `docker run --memory=6g --memory-swap=6g` are enough; with the default test threads
the integration binary alone reached 6 GB.

## Cue data in MXL Output (2026-12-07, run 2026-12-08)

MXL Output takes `data_flow_id`, `data_source_flow_ids`, `data_source_delays_ms` and `mixer_block_id`, and then writes the cue data
of the mixer input on air (`mxl/cues.rs`, patches 0003 and 0004). For each programme frame it takes the grain of the picture the
compositor reports for that input from `samples-selected`; matching by time stamp found nothing when a source arrived late. The
reader pipeline and its watchdog moved from `input.rs` to `reader.rs`, which both blocks use. `cargo test --lib mxl` passes (21 of
21), clippy and `cargo fmt` are clean, and the whole chain passes with and without cues. Design, rules and results:
[41](../codebase/41-mxl-integration.md#camera-cues-through-the-strom-mixer).

## Open

- Not checked: whether a Strom pipeline can hit the `mxlsrc` lock deadlock that patch 010 fixes. The patch is in the image.
- Not done: flows with more than two cameras, a check of audio against video timing (A/V sync), and long runs.
- Next: step 3, OpenLive and Studio (MXL source and output types).

## Found on 2026-12-08: a late source can freeze in the mixer

GStreamer's live compositor discards a frame that is past its time if it arrives while a picture is being composed. A source that stays
late can therefore hold its first picture ([43](../codebase/43-issue-register.md), R44). MXL Input now warns, in the log and on the
flow's bus, when a video flow has arrived more than 100 ms after its delayed time for 2 s, again every 30 s, and names a delay that
covers it (`MXL Input ... arrives up to N ms later than its delay of D ms ... Set the delay to at least S ms`). It does not change the
media: the delay is set by whoever configures the source. Tests: `video_that_stays_late_is_reported_and_a_stall_is_not`,
`the_delay_asked_for_covers_the_lateness` (23 of 23 MXL tests, clippy and `cargo fmt` clean).

Run with a debug build of Strom mounted into the image, `openlive-chain.sh flows`, 20 s each (cameras made late by publishing through an
`mxl` output instead of the tap, `CAM_OUTPUT=1`):

| Cameras | `delayMs` | Late by (as warned) | Mixer's flow | Warnings |
|---|---|---|---|---|
| source tap | 500 | not late | 500 pictures, 0 repeated | none |
| late | 500 | 304 to 357 ms | 497 of 500 repeated | yes, asks for 1000 ms |
| late | 650 | 152 to 196 ms | 500 pictures, 0 repeated | yes, asks for 1000 ms |

The Strom image was rebuilt with it the same day. With late cameras at the 1000 ms it asks for, the mixer's flow had 750 pictures in
30 s with none repeated, and there was no warning. OpenLive passes the warning to Studio ([03](03-openlive-backend.md)).

**Not made: MXL Input raising a late source's delay by itself (looked at 2026-12-09).** It would stop the freeze after the first seconds,
but MXL Output writes each camera's cue grains at the picture's time plus `data_source_delays_ms` (the delay set for that input, see
`cues.rs`). A delay raised inside MXL Input would move the picture and leave the cues behind, so that camera's cues would fall on
the wrong pictures without any message. The picture would also drift out of line with the other cameras by the extra delay, and
would jump once when the delay is raised. A fix needs the cue path to follow the raised delay and a test with a late camera that
carries cues, which `openlive-chain.sh late` does not have (`CAM_OUTPUT=1` cameras write no cue data). Until then the operator sets
the delay.
