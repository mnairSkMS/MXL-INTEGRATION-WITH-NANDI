# Issue Register (Nandi, MXL, Strom, OpenLive)

One list of what is open, with how far each item has got. Page [27](27-known-gaps-contradictions-and-remediation.md) keeps the findings and their history; this page keeps the state. Where they differ, the source and a test run win, and this page is corrected.

State as of 2026-12-05. Versions: Nandi engine 1.1.0-beta.2-skandha.3 (GStreamer 1.24.2 patched, the Ubuntu `gstreamer1.0-fdkaac` 1.20 plugin beside it), MXL v1.1.0, Strom 1.28.2 (pin 0df2e4b), OpenLive pin 31fe60c. The commits up to `ba00b9d` (2026-12-05) are pushed to origin/Development; "Deployed" means the owner's running containers.

**Original numbers.** The brief of 2026-12-01 refers to a report of 35 numbered items. That report is not in the tree, so the numbers are filled in only where the brief names them (10, 11, 12, 15, 17, 20, 22, 23, 24, 28, 29, 31, 32, 34), and the mapping of 15 and 17 to the rows below is the brief's section, not confirmed. Every other row has `-` until the report is available.

**Statuses:** Unverified, Reproduced, Diagnosed, Fix implemented, Fix validated, Committed, Included in test image, Deployed, Deferred, Out of scope. A code change alone is not "fixed": a row says Committed only when it has been tested, and Deployed only when the owner's containers run it.

**Origin:** *Base* is in the Nandi engine as it was received (the first commit), *Integration* appeared with MXL, Strom or OpenLive, *Upstream* is in a library or an upstream project.

## Register

| ID | Orig | Component | Issue | Sev | Origin | Status | Deployed |
| --- | --- | --- | --- | --- | --- | --- | --- |
| R01 | 31 | Strom | The mixer repeats and skips pictures, mostly at 1080p25 and more with further flows | P2 | Integration | Reproduced | n/a |
| R02 | 32 | Strom, OpenLive | A failing MXL Output stops the whole Strom programme | P1 | Integration | Reproduced; the activation guard is Committed | Guard in the OpenLive image, not isolation |
| R03 | 34 | Nandi | Passthrough audio on a second output blacks and silences the re-encoded output of a live UDP channel | P1 | Base | Reproduced | no fix |
| R04 | 28, 29 | Nandi, Strom | Lip-sync through the chain: 27 to 103 ms of late sound, 16 of 45 runs over 80 ms (parts R04a to R04d) | P2 | Mixed | see the parts | see the parts |
| R04a | 28 | Nandi | AAC encoders add a start delay and stamp as if there were none: 43 ms `fdkaacenc`, 33 ms `voaacenc`, 21 ms `avenc_aac` (not usable from a channel, R41) | P2 | Base | Committed (5c623d3); validated in a channel for fdkaacenc 48/44.1 kHz and mono and voaacenc, and through the chain (SRT median 60 ms late before, 29 after; 15 + 15 cold starts); in the images rebuilt 2026-12-02 ([23](23-testing-and-validation.md)) | `utpl/transcoder:mxl`, `utpl/transcoder-test:mxl` and the UI container (2026-12-02) |
| R04b | 29 | Strom | The mixer adds a constant 25 ms | P2 | Integration | Reproduced | n/a |
| R04c | 29 | Nandi | A channel adds its own 0 to 35 ms offset between picture and sound ahead of its encoders, different at each start | P2 | Unverified origin | Reproduced | n/a |
| R04d | - | Nandi | MXL input could put sound about 0.8 s ahead of picture in a start (1 in 10) | P2 | Integration | Deployed | `utpl/transcoder:mxl` and the UI container (2026-11-30), `utpl/transcoder-test:mxl` (2026-12-01) |
| R05 | - | Nandi | Split channel CPU cost against Gate A (1.25 times in process) is not settled; measured between 0.94 and 1.44 | P2 | Integration | Unverified (method) | n/a |
| R06 | - | Tests | `worker/03-cost` counts CPU over the window plus 3 s, so absolute cores read about 12 % high | P3 | Integration | Diagnosed | n/a |
| R07 | - | Tests | Worker tests print a main-engine flow lag of about -37,000 ms on the installed images | P3 | Integration | Unverified | n/a |
| R08 | - | Nandi | Lip-sync of a worker moves up to 60 ms from run to run | P3 | Integration | Reproduced | n/a |
| R09 | 24 | Nandi | No keyframe at an SCTE-35 splice point, in process or in the worker (0 of 9 within a frame) | P2 | Base | Reproduced | no fix |
| R10 | - | Nandi | HLS segments are not cut at a splice (same cause as R09) | P3 | Base | Reproduced | no fix |
| R11 | 12 | Nandi | A return to network near a segment start is written twice (two `EXT-X-CUE-IN` on adjacent segments) | P3 | Base | Diagnosed (3 of 5 runs, code read) | no fix |
| R12 | 20 | Nandi | In-process splice_insert placed 6 to 28 pictures after the authored picture | P3 | Base | Reproduced | no fix; the worker is within 1 picture |
| R13 | 22 | Upstream | `mpegtsmux` (1.24.2) writes a wrong `pts_adjustment` when bit 32 is set | P2 | Upstream | Diagnosed; worked around in the MXL reader only | the DASH input and scheduler sections are not covered |
| R14 | - | Tests | SCTE cues through MXL read -32 to +46 ms from the source; the scatter was the test source's clock | P3 | Integration | Fix validated and Committed (`worker/07`, 6 of 6) | n/a |
| R15 | 10 | Nandi | `hls::Streamer::createSegment` and `addSegment` change shared maps without the lock | P3 | Base | Diagnosed by reading; no failure seen | no fix |
| R16 | 11 | Nandi | HLS renditions' media sequence numbers drift apart (3 apart after 12 minutes) | P3 | Base or Integration | Unverified (not reproduced) | n/a |
| R17 | 23 | Nandi, Strom | Camera SCTE-35 does not pass the Strom mixer, and the engine does not say so | P3 | Integration | Reproduced; carrying it through written 2026-12-07, compiled and unit-tested 2026-12-08, not yet run through the mixer ([41](41-mxl-integration.md#camera-cues-through-the-strom-mixer)) | n/a |
| R18 | 15, 17 | OpenLive | An MXL `healthy` means a process holds the flow; a stalled writer, or a pipeline error in Strom, still reads healthy | P3 | Integration | Reproduced | n/a |
| R19 | 15, 17 | Nandi | A starved worker is never reported late (0 of 8 runs) | P3 | Integration | Unverified (instrumentation or expectation) | n/a |
| R20 | - | OpenLive | A production with no client is deactivated after 300 s (`IDLE_TIMEOUT_SEC`) | P2 | Upstream | Diagnosed; deployment setting | Deferred to deployment (step 6 skipped) |
| R21 | - | Nandi | The engine segfaults when stopped while an SRT listener output exists (exit 139, 12 of 12) | P2 | Base | Reproduced | no fix |
| R22 | - | Nandi | The engine ignores SIGTERM (handles SIGINT) | P3 | Base | Reproduced; Compose's worker uses `stop_signal: SIGINT` (Committed) | the main engine unchanged |
| R23 | - | Nandi | HE-AAC does not negotiate with `fdkaacenc` | P3 | Base | Reproduced | no fix |
| R24 | - | Nandi | An AAC block with `caps.mpegversion` other than 4 segfaults at startup instead of refusing the config | P2 | Base | Reproduced | no fix |
| R25 | - | Nandi | Ubuntu's `gstreamer1.0-fdkaac` 1.20 runs beside the patched 1.24.2 | P3 | Base | Unverified (no compatibility problem reproduced) | n/a |
| R26 | - | Nandi | The one-writer check is made only when a tap is created | P3 | Integration | Diagnosed | no fix |
| R27 | - | MXL | The MXL "is this flow written" test and its clean-up take an exclusive lock for an instant, so a writer being created can fail | P3 | Upstream | Unverified (not reproduced) | n/a |
| R28 | - | Nandi | A cue that reaches the source while the main engine is down is lost | P3 | Integration | Reproduced | no fix |
| R29 | - | Nandi | A channel with only MXL outputs takes its live input without the three-second buffer (a deliberate change of 2026-11-12) | P3 | Integration | Deferred (do not bring the buffer back wholesale) | n/a |
| R30 | - | Nandi, MXL | A flow cannot be found by channel and output name: the group-hint tags come from the plugin | P3 | Integration | Diagnosed | no fix |
| R31 | - | Nandi | The SCTE ANC packet identifier (DID 0x58, SDID 0x01) is a placeholder, not registered | P3 | Integration | Deferred | n/a |
| R32 | - | Strom | Strom logs `Using software fallback encoder: x264enc` at activation with `--gpus all` | P3 | Integration | Unverified | n/a |
| R33 | - | Tests | `scte/hls/stream` fails sometimes; `proto/standard/*/hls`, `overlay/static`, `squeeze/*` and `ad_insertion` fail on stock; the sample-video link is HTTP 404 | P2 | Base | Reproduced (stock run 2026-12-01) | n/a |
| R34 | - | Tests | `scte/filter/passthrough` fails most runs alone: 5 of 6 on the changed engine and 5 of 6 on stock (2026-12-01); in the one full run on the changed engine the output had 2 of 3 SCTE events | P3 | Base | Reproduced (intermittent, same on both engines) | n/a |
| R35 | - | Nandi | The worker lost 10 pictures at two moments in one four-minute two-worker run | P3 | Integration | Unverified (once) | n/a |
| R36 | - | Chain | The chain's ad-marker check failed once (no `CUE-IN` on the return); the log was not kept | P3 | Integration | Unverified | n/a |
| R37 | - | Tests | ffmpeg's DASH demuxer on a live manifest ran far past the requested length | P3 | Upstream | Unverified | n/a |
| R38 | - | Docs | `AGENTS.md` still says a flow registry is not built (the owner's file, not edited) | P3 | Integration | Reproduced | n/a |
| R39 | - | Strom | One black picture (40 ms) at a cut back to camera A, with the CPU compositor: at each such cut in 1 run of 10 of the switch test, and at 1 of 2 such cuts in a run driven from Studio (2026-12-02); none with the GPU compositor in 3 runs, nor in a fourth with audio-follows-video on | P3 | Integration | Reproduced (twice) | n/a |
| R40 | - | Test | A check read the sound 1.4 to 2.0 s late behind the picture with audio-follows-video on; not real: `followlag` ignored the streams' start times. With that fixed the sound follows the picture within 0.4 s (+150 ms at a cut, -250 to -410 ms on a fade) | P3 | Integration | Fix validated (the check, one run of `openlive-chain.sh switch` with `AFV=1`, 2026-12-01; the mixer's own flow agrees) | n/a |
| R41 | - | Nandi | An AAC block with `"encoder": "avenc_aac"` segfaults the engine at startup (encodebin reports a missing plugin); the same on the stock engine | P3 | Base | Reproduced (2026-12-01, stock and fixed) | no fix; `avenc_aac` is not usable from a channel's config |
| R42 | - | Strom | Memory grows with each deactivate and activate of a production: 819 MiB to 1.07 GiB over six cycles with no viewer (about 45 MiB a cycle, not level after six), flat when idle; about 430 MiB through a 30-minute rehearsal without a re-activation | P3 | Unverified origin | Reproduced (2026-12-02, one run of six cycles) | n/a |
| R43 | - | Strom | Strom's open files climbed to its limit of 1024 (857 after about 40 minutes with the Studio page opened a few times, 1008 three minutes later) and it died with `Too many open files` (exit 133); the previews, controller and mixer stop with it, the programme channel keeps writing HLS without a live picture | P2 | Unverified origin | Reproduced once (2026-12-05); limit raised in `openlive-lib.sh`, cause not traced | n/a |

**Out of scope (owner):** MXL Fabrics (step 6, skipped 2026-11-24), multi-audio output (WP6, dropped 2026-11-26), NMOS registry. Mixer-aware SCTE-35 routing was approved on 2026-12-05 (R17).

## Details

| ID | Cause | How to reproduce, and evidence | Proposed fix | Waits for |
| --- | --- | --- | --- | --- |
| R01 | Not found. The camera's flow is clean and the mixer's slots are all written, so the repeat is in the content | `tests/manual/mxl/openlive-chain.sh flows` (the box of camera A counted picture by picture); [04](../integration/04-nandi-chain.md#repeated-pictures-from-the-mixer) | Number the pictures and count them at each stage between the camera and the final output, then find the stage | none |
| R02 | The MXL Output block is not isolated from the mixer | An MXL Output given a running camera's flow id errors the pipeline; [27](27-known-gaps-contradictions-and-remediation.md) (OpenLive / Strom findings) | Contain the branch and report it failed; the guard exists in OpenLive | Owner: what happens when the programme itself has no video source |
| R03 | Not known | One live UDP input, one re-encoded output, a second output with passthrough audio; [27](27-known-gaps-contradictions-and-remediation.md) (the P1 row on passthrough audio) | Find the cause, compare with the first commit | none |
| R04a | The encoders keep their algorithmic delay out of their timestamps | `tests/tests/audio/aac_delay` (fdkaacenc 48 kHz, 44.1 kHz, mono and voaacenc: compensated 43, 46, 43 and 33 ms earlier; TS, HLS and DASH within 10 ms); `mxl/input/15-start-sync` 0 of 30 bad starts; 123 of 133 tests on the changed engine (the failures are also on stock, R33 and R34); the chain, 15 + 15 cold starts: SRT sound 60 ms late at the median before, 29 ms after ([04](../integration/04-nandi-chain.md#lip-sync)) | Done in `TranscodingFlowline::prepare`; `compensate-delay: "false"` turns it off | none |
| R04b | Not traced | `openlive-chain.sh sync`: the mixer's flows read 25 ms later than the camera's | Trace by timestamps through the mixer | none |
| R04c | Not traced | `audio/aac_delay`, sound 0, 20, 29, 30 and 35 ms late in five starts of one channel | Compare picture and sound times in the channel ahead of the encoders | none |
| R05 | Not settled: images and the scratch build differ for a reason not found | `mxl/worker/03-cost`; [41](41-mxl-integration.md) | Correct the instrumentation first (R06, R07), then measure again on a quiet host | A quiet host |
| R09 | `flowline.cpp` drops upstream key-unit requests at the encoder's sink pad; why the muxer's request has no effect was not found | `mxl/worker/02-splice-keyframe` | Probe at the encoder, with encoder lookahead and scene-cut off | none |
| R11 | `playlist.cpp`: the first branch accepts a distance either side of the segment start, and `_endsInThePrecedingSegment` accepts the next segment | In-process playlist 3 of 5 runs | Make one branch own the cue | none |
| R13 | `gstbasetsmux.c` does `section_data[4] \|= pts_adjust >> 32` and never clears the old bit | `mxl/input/14-scte-alignment` | Clear the bit in the section before it is passed on | none |
| R15 | The renditions of a group share one streamer; other methods take `_mutex`, these two do not | Read in `output/group.cpp`, `output/sink/hls.cpp`, `hls/streamer.cpp` | Take the (recursive) mutex there, after checking the lock order; try a thread sanitizer | none |
| R16 | Likely the shared encoder of `hls-lo` and `dash-lo` (read, not reproduced) | The chain's programme channel with repeated ad markers | Reproduce first | none |
| R17 | The mixer does not carry SCTE-35 | Camera SCTE-35 into the chain | Strom's MXL Output copies the on-air camera's data grains (approved 2026-12-05); build, test the alignment, then ship | Owner, for the builds |
| R34 | Not known; the reason for the alone-run failures was not captured | Alone with the stand-in video, 6 runs on each engine, 1 pass on each ([23](23-testing-and-validation.md)); the full run showed 2 of 3 events | Keep the run's output on failure, then find which event is missing and why | none |
| R43 | Not known. In a fresh stack, four reloads of the Studio page took the count from 96 to 197 at most and back to 138 a minute later, so a reload leaves no fixed number open; the earlier climb to 1008 was not reproduced | Strom's log: `File descriptor usage high: 857/1024` at 11:45 UTC, `critical: 1008/1024` from 11:48, `GLib-ERROR ... Too many open files` and exit 133 at 11:52:58 (2026-12-05, `docker logs`, `docker inspect`); the container had the default limit (no `Ulimits`) | `demo-stack.sh` and the other stacks now start Strom with `--ulimit nofile=65536:65536` (`STROM_NOFILE`); find what keeps descriptors open per Studio session (WebRTC consumers of the previews are the first thing to look at), count them with `ls /proc/1/fd` in the container | none for the limit; the cause waits for an owner decision on Strom work |

Rows not in this table (R06 to R08, R10, R12, R14, R18 to R33, R35 to R42) have their cause and evidence in the row of page [27](27-known-gaps-contradictions-and-remediation.md) they come from; the details above are added when work on the item starts.
