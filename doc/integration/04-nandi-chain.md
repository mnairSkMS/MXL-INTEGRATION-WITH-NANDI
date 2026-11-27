# OpenLive / Strom integration: Nandi at both ends of the mixer (work step 5)

Done on 2026-11-27, before step 4. Step 5 of the plan in
[project-status.md](../../project-status.md#after-step-5-openlive-and-strom-integration-one-host): real Nandi channels feed the mixer and
encode its programme. (This is step 5 of the OpenLive / Strom work, not Step 5 of the MXL plan.) Strom as in
[02-strom-blocks.md](02-strom-blocks.md), OpenLive as in [03-openlive-backend.md](03-openlive-backend.md); the Nandi images are
`utpl/transcoder-test:mxl`, with no engine change.

**Result:** the chain works on one host with no change to the engine, Strom or OpenLive. At 720p25 all checks pass in most runs. Repeated
pictures come out of the mixer now and then ([below](#repeated-pictures-from-the-mixer)), mostly at 1080p25.

```
source -> Nandi camera A (mxlTap) -> MXL -+
                                          +-> Strom mixer (made by OpenLive) -> MXL -> Nandi programme channel -> HLS, DASH, SRT
source -> Nandi camera B (mxlTap) -> MXL -+
```

## The check

[tests/manual/mxl/openlive-chain.sh](../../tests/manual/mxl/openlive-chain.sh) `[run|sync|flows]`, media checks in
[chain_check.py](../../tests/manual/mxl/chain_check.py). The OpenLive stack is shared with `openlive-flow.sh`
([openlive-lib.sh](../../tests/manual/mxl/openlive-lib.sh)).

| Part | What it is |
|---|---|
| Camera channels | one container each: a live H.264/AAC source over UDP, `inputs[0].mxlTap`, and a 320×180 output nobody reads (with no output at all the input errors and no flow appears) |
| Camera A / B | red with a box that moves every picture, 440 Hz on the left / blue, 1000 Hz on the right |
| Mixer | the OpenLive production of step 3, driven through the API; MXL input delay 500 ms (`CAM_DELAY_MS`) |
| Programme channel | MXL input with its default delay; HLS multivariant (720p 3000 kbit/s, 360p 800 kbit/s), DASH (360p), SRT listener (720p 4000 kbit/s) |

`run` checks, on every output: size and rate, camera A's picture, the box picture by picture (repeated, skipped), both tones at their
levels with no break, packet gaps and decode errors. It then checks ad markers, kills and restarts camera A's channel, and deactivates and
reactivates the production under the running programme channel.

## Results

| Check | Result |
|---|---|
| Outputs at 720p25 | picture and sound pass on HLS (both renditions), DASH and SRT: 20 s, then 8 s after each restart |
| Camera A's channel killed and restarted | source `down` then `healthy`; programme channel keeps writing; picture back |
| Production deactivated and activated again | programme channel stays up, reattaches, all outputs pass again |
| Ad markers made in the programme channel | `CUE-OUT` and `CUE-IN` in both HLS renditions, both `splice_insert` sections on PID 500 of SRT (one failed run, [below](#open)) |
| A source naming a SCTE-35 data flow | refused by OpenLive (400) |
| Lip-sync, camera source to SRT output | picture 43 to 59 ms ahead of sound, four runs, steady within each run |
| The same source through one Nandi engine, no mixer | picture 40 to 64 ms ahead of sound, four runs |
| Mixer input delay of 200 ms | sound and picture pass on all outputs (first 20 s only) |
| 1080p25 | all else passes; repeated pictures, below |

So the mixer path adds no lip-sync error that this method can see. The offset of about 50 ms is the engine's own (as in
`tests/tests/mxl/input/02`) and is close to the 60 ms that EBU R37 allows for late sound.

Load, one sample per run while the outputs were being read, with the GPU compositor (CPU in cores):

| | 720p25 | 1080p25 | Memory at 1080p25 |
|---|---|---|---|
| each camera channel | 0.5 to 0.8 | 1.0 to 1.1 | 300 to 360 MiB |
| Strom | 1.4 to 2.1 | 2.0 to 2.2 | 430 to 460 MiB |
| programme channel | 0.9 to 1.7 | 1.2 to 1.3 | 300 to 320 MiB |

The host also ran the desktop and another Nandi container during these runs.

## Repeated pictures from the mixer

Reading camera A's flow and the mixer's output flow side by side, camera A's flow had no repeated or skipped picture in any reading; the
mixer's flow did. So they arise in Strom (its MXL input, compositor or MXL output; not narrowed further). They come as a repeated picture
followed by a skipped one, twice or three times about half a second apart.

| Size | Seen |
|---|---|
| 1080p25 | in both full runs (3 repeated and 3 skipped in one 8 s or 20 s reading each); in one of two 2-minute readings (2 and 2 in 3,000 pictures) |
| 720p25 | none in one 2-minute reading; one run had a single repeated picture in both HLS renditions (stage not read, no skip) |

Sound was unbroken throughout. Cause not found.

## Ad markers (SCTE-35)

- **Cues do not pass through the mixer.** Strom's MXL blocks carry video and audio only. A camera's cues stop there.
- **Cues made in the programme channel work**, with its outputs on `scte.mode: passthrough`.
- The plan said to refuse SCTE-35 passthrough on an MXL input until Q7 was decided. Q7 was decided on 2026-11-11 (the main engine keeps the
  timeline), and a blanket refusal would also stop the programme channel's own cues, so **no refusal was added to the engine**.
- OpenLive refuses a source that names a data flow. The engine does not warn that an MXL input without a data flow brings no cues.

## Found: OpenLive switches off an unattended production

OpenLive deactivates a production that has had no connected client for `IDLE_TIMEOUT_SEC` seconds, 300 by default. A production started
through the API alone stops after five minutes. The test stack sets 3600; a deployment (step 6) has to choose this.

## Open

- Repeated pictures from the mixer: cause not found.
- The ad-marker check failed once in eight full runs: the return cue gave no `CUE-IN` and one section on SRT. The log was not kept. The
  test now waits for a locked event database and reports a failed insert; whether that was the cause is not known.
- DASH is checked by joining the engine's segments and by comparing their numbers with the manifest's clock. `ffmpeg`'s DASH demuxer,
  reading the live manifest from disk, ran far past the requested 20 s (164 MB); whether the demuxer or the manifest is at fault is not
  known. No DASH player has been tried.
- Not checked: switching (CUT, AUTO), runs longer than a few minutes, 29.97 and 50 pictures per second, more than two cameras, the CPU
  compositor with Nandi cameras, and the encoder worker as the programme encoder.
- Strom logs `Using software fallback encoder: x264enc` at activation, with `--gpus all`. Not looked into.
- Next: step 4 (OpenLive Studio), then step 6 (deployment).
