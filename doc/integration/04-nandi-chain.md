# OpenLive / Strom integration: Nandi at both ends of the mixer (work step 5)

Done on 2026-11-27, before step 4 (the lip-sync findings below are of 2026-11-30). Step 5 of the plan in
[project-status.md](../../project-status.md#after-step-5-openlive-and-strom-integration-one-host): real Nandi channels feed the mixer and
encode its programme. (This is step 5 of the OpenLive / Strom work, not Step 5 of the MXL plan.) Strom as in
[02-strom-blocks.md](02-strom-blocks.md), OpenLive as in [03-openlive-backend.md](03-openlive-backend.md); the Nandi images are
`utpl/transcoder-test:mxl`, as built before the engine change described under [lip-sync](#lip-sync); the runs of 2026-12-01 there also use the rebuilt image.

**Result:** the chain works on one host with no change to the engine, OpenLive or (when first run) Strom. Pictures and sound arrive on every
output, but it is not yet good enough: sound is behind the picture by 27 to 103 ms, over the limit in a third of the starts
([below](#lip-sync)), and the mixer repeats pictures, mostly at 1080p25 and under load ([below](#repeated-pictures-from-the-mixer)). Two faults in the Strom MXL
blocks, found while looking for the cause, are fixed ([02](02-strom-blocks.md)).

```
source -> Nandi camera A (mxlTap) -> MXL -+
                                          +-> Strom mixer (made by OpenLive) -> MXL -> Nandi programme channel -> HLS, DASH, SRT
source -> Nandi camera B (mxlTap) -> MXL -+
```

## Limits for the whole chain (agreed 2026-12-10)

Pass or fail for the chain from a camera's source to the programme's outputs, through the mixer. Gate A (agreed 2026-11-11,
[step 5 plan](../mxl/step5-plan-2026-11-11.md)) covers only the encoder worker against the same channel in one process; these are the
chain's own. Before this, the chain's checks used 80 ms of sound against picture, either way, as a provisional limit.

| What | Limit | Result so far |
|---|---|---|
| Sound against picture, every output, every start | at most 40 ms early and 60 ms late (EBU R37) | 3 ms early to 48 ms late in 15 of 15 cold starts with the AAC fix: met, over 15 runs, not a soak |
| Pictures | no black, frozen or repeated picture in 24 hours at 720p25 | one black picture at a cut back to camera A in 1 of 10 switch runs with the CPU compositor (R39): not met |
| Switching | every command executed; the programme reacts within 100 ms | 89 of 89 in each 30-minute rehearsal; the controller's CUT reaches the mixer at once and the sound starts to change 75 ms after it: met |
| Ad markers | within one frame of the right picture (Gate A's SCTE limit) | 11 and 17 ms in the cut and effects tests, against the test's 45 ms: met |
| Long run | 24 hours with no container restart; memory level after the first hour | longest run 30 minutes: not tested |
| Faults | a failed camera or output never stops the programme; a restarted camera is back within 5 s | camera: met; output: not met (R02) |
| CPU | no limit; recorded with each run (the host is shared) | |
| Delay from camera to viewer | none yet: measure first, then set it | not measured |

`chain_check.py` (`lipsync`, `flowsync`) fails a run whose median is outside 40 ms early to 60 ms late since 2026-12-10; the results
recorded below were read against 80 ms.

## The check

[tests/manual/mxl/openlive-chain.sh](../../tests/manual/mxl/openlive-chain.sh) `[run|sync|flows|cues|switch|mixercues|mixereffects]`, media checks in
[chain_check.py](../../tests/manual/mxl/chain_check.py) and [mxl_writes.py](../../tests/manual/mxl/mxl_writes.py) (which slots each
writer fills, and how late). `flows` and `cues` repeat one part for longer. The OpenLive stack is shared with `openlive-flow.sh`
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
| A source whose data flow id is its video flow id | refused by OpenLive (400); a data flow of its own is accepted since 2026-12-08 |
| Lip-sync, camera source to SRT output | picture 36 to 103 ms ahead of sound, 15 runs; **over the 80 ms limit in 5**; 30 more runs on 2026-12-01: 27 to 98 ms, over in 11; cause not traced; a separate fault of the MXL input (0.8 s) is fixed ([below](#lip-sync)) |
| The same source through one Nandi engine, no mixer | picture 40 to 64 ms ahead of sound, four runs |
| Mixer input delay of 200 ms | sound and picture pass on all outputs (first 20 s only) |
| 1080p25 | picture, sound, ad markers and restarts pass; repeated pictures, below (lip-sync not measured) |

Load, one sample per run while the outputs were being read, with the GPU compositor (CPU in cores):

| | 720p25 | 1080p25 | Memory at 1080p25 |
|---|---|---|---|
| each camera channel | 0.5 to 0.8 | 1.0 to 1.1 | 300 to 360 MiB |
| Strom | 1.4 to 2.1 | 2.0 to 2.2 | 430 to 460 MiB |
| programme channel | 0.9 to 1.7 | 1.2 to 1.3 | 300 to 320 MiB |

The host also ran the desktop and another Nandi container during these runs.

## Lip-sync

There are two different things here.

**1. A fault in Nandi's MXL input, found and fixed on 2026-11-27 and 2026-11-30.** In some starts the sound of an MXL input ran about 0.8 s
ahead of the picture, for as long as the channel ran. Found in a lab setup with no Strom: one channel taps a source that flashes and beeps
every four seconds, and a second channel reads the two flows through an MXL input and is started ten times. The installed engine read +818
ms in 1 start of 10 (the others 20 to 48 ms of sound behind the picture).

- **Cause:** the input moves both flows onto the channel's time with one shift, set as the pad offset of each flow's queue. It was set from
  the reader's thread while the queue's own thread delivered the segment event that carries the offset, so for the sound the offset was
  sometimes lost.
- **Fix** (`input/single.cpp`): the offset is set in a buffer probe on the queue's output pad, on the thread that delivers the buffers.
  Test `tests/tests/mxl/input/15-start-sync` (a start is read ten times, or `STARTS`; it fails when flash and beep are more than 200 ms
  apart). Run on 2026-11-30 on a copy of the tests in `utpl/transcoder-test:mxl`: on the installed engine, 30 starts, 3 failed (starts 19,
  24 and 30, at 752 to 782 ms; the other 27 read -69 to -30 ms); on the fixed engine (scratch build), 30 starts all good (-40 to -3 ms),
  and two more runs of 10 (-67 to -25 ms). The whole MXL input suite, `input/01` to `15`, passes on the fixed engine, 15 of 15.
- **Verified in a scratch build of the engine** (`utpl/transcoder:mxl` and the Nandi UI container have the fix since 2026-11-30, `utpl/transcoder-test:mxl` since 2026-12-01; the old test image is kept as `utpl/transcoder-test:mxl-before-lipsync-fix`): 30 starts, all good
  (sound 38 to 75 ms behind the picture, median 57); then 10 starts of each engine alternating against one camera: installed median 38 ms
  (28 to 64), fixed median 35 ms (25 to 55), so the fix adds no delay.
- Not seen in the 15 chain runs below (all had sound behind the picture), so it is not what made them differ.

**2. The spread in the chain, not traced.** Each run reads one value from end to end, and the next start reads another: 36 to 103 ms of
sound behind picture over 15 runs at 720p25. Five runs each, alternating, on the Strom image before and after the
[two block fixes](02-strom-blocks.md) overlap (before: 36, 63, 66, 90, 103; after: 57, 74, 79, 81, 89), so they are not the cause. Four
first runs read 43 to 59 ms and were taken as the whole spread; that was wrong. EBU R37 allows 60 ms of late sound.

Strom's MXL Output puts each picture in the nearest grain (up to 20 ms either way) while sound keeps its sample position. That was
suggested as the cause and checked: it is not. In the no-Strom lab the late sound was still 25 to 75 ms, some readings over the R37 limit,
so a part of it is in the Nandi engine and the MXL path, and not fixed. How much each stage adds has not been separated.

**The chain with both engines, 2026-12-01.** `openlive-chain.sh sync` with the GPU compositor, 15 runs on the old test image and 15 on
the rebuilt one, alternating. The source now flashes and beeps every four seconds (with one flash a second, sound 0.8 s early would read
as 0.2 s late). Medians, with ranges; "late" is sound behind picture.

| Read at | Old engine | Fixed engine |
|---|---|---|
| Camera A's flows | 12 ms early (40 early to 3 late) | level (40 early to 3 late) |
| Added by the mixer (its flows against the camera's) | 24 to 26 ms late | 24 to 26 ms late |
| Added after the mixer (SRT output against the mixer's flows) | 61 ms late (39 to 76) | 65 ms late (40 to 77) |
| SRT output, end to end | 69 ms late (28 to 98); over 80 ms in 4 of 15 | 79 ms late (27 to 96); over 80 ms in 7 of 15 |

- **The engine fix makes no difference to this.** The 10 ms between the end-to-end medians is mostly which camera reading each run
  happened to get; what is added after the mixer differs by 3 ms in the mean. The 0.8 s fault did not show in either set.
- The mixer adds the same 25 ms in all 30 runs. The part after the mixer (MXL input, encoders, muxer, SRT) is the larger one and the one
  that varies from start to start. Flows are read by their timestamps and the SRT output by decoding it, so that part also holds any
  difference between the two ways of reading.
- Other containers ran on the host during part of these runs.

**Part of it is the AAC encoder (2026-12-01).** `fdkaacenc` made the sound of every output 43 ms late, with or without MXL. Fixed in
the engine ([11](../codebase/11-audio-and-dolby-processing.md)); the images have not been rebuilt.

**The chain with the AAC fix, 2026-12-01.** `openlive-chain.sh sync` with the GPU compositor, 15 runs on the installed engine and 15 on a
scratch build of the fixed one (`ENGINE_BUILD`, same image otherwise), alternating, each from a cold start. "Late" is sound behind picture.

| Read at | Installed engine | AAC fix |
|---|---|---|
| Camera A's flows | 12 ms early (1 late to 40 early) | 5 ms early (1 late to 39 early) |
| The mixer's flows | 14 ms late (15 early to 26 late) | 20 ms late (15 early to 26 late) |
| SRT output, end to end | 60 ms late (26 to 106); over 80 ms in 4 of 15 | 29 ms late (3 early to 48 late); over 80 ms in 0 of 15 |

- Within a pair the SRT reading was 28 ms earlier with the fix (median; mean 33 ms, 15 pairs). The encoder's delay is 43 ms; the readings
  of one engine spread over about 60 ms from start to start, so 15 pairs put the shift at 33 ms give or take 7: consistent with 43 ms.
- The two readings before the encoders are as they were, as they should be: the fix is in the programme channel's encoders only.
- **The remaining spread is not the encoder.** The camera readings still vary from start to start (about 40 ms), and the mixer still adds
  about 25 ms; the sound is 29 ms late at the median, inside the 80 ms limit in all 15 runs, but this is 15 runs and not a soak.
- These runs used `STROM_GPU=1`, the same as the earlier comparison. The runs were interleaved with CUT/AUTO runs and AAC cases, one at a
  time (the host lock), so the host was never loaded by two jobs.

### Where a channel's own start-to-start offset comes from (R04c, traced 2026-12-10)

One channel (UDP H.264/AAC source with a flash and a beep every 4 s, one TS output, no MXL, no mixer), started many times against one
running source with the probe `tests/tests/audio/start_spread` (runs only with `PROBE=1`), GStreamer logs kept per start.

**It is not an offset per start: it steps during a run.** With 60 s captures (15 flash and beep pairs each), the sound starts level with
the picture (0 to 2 ms) and later steps once by about 20 ms (sound later), 10 to 25 s after the channel started, in 3 of 4 starts; the
fourth stayed level. With light logging the values read were 0 to 34 ms of late sound, never early. The source read 0 ms in every pair.
(Runs that logged every buffer read up to 16 ms early: the logging load itself moved the timing, so those are left out.)

**Mechanism, confirmed in three starts.**

1. **The input's timestamps are stretched.** `tsdemux` (its `mpegtspacketizer`) corrects for clock skew between the sender and this host,
   from the PCR. With the test source on the same host its estimate grows from 0 to 25 to 35 ms in the first 27 s and is still rising
   slowly. Both streams' timestamps move by the same amount (video +29.0 ms, audio +28.9 ms over 27 s in one start), so this alone changes
   nothing between picture and sound.
2. **Picture and sound each keep their own regular cadence.** The compositor outputs a fixed 40 ms grid and puts each picture in the slot
   its timestamp falls in; `encodebin` puts an `audiorate` in front of every audio encoder, which stamps the sound sample after sample.
   While the stretch grows, both simply let the timestamps slide against their cadence: the picture's position in its slot and the
   sound's distance to its timestamps change by the same amount in opposite directions (their sum held at -1 to -2 ms for 10 to 20 s in
   each start), and the output stays level.
3. **The sound corrects in 20 ms steps, the picture in 40 ms steps, at different moments.** When the sound's distance reaches
   `encodebin`'s `audio-jitter-tolerance` (20 ms, the default), `audiorate` inserts 20 ms of silence: from then on the sound is 20 ms later
   than the picture. In each of the three starts the output stepped from -1 or -2 ms to -21 to -23 ms between the two flash pairs around
   that moment (10, 18 and 20 s after the start). The picture would step by 40 ms when its slot position passes a whole picture (not
   reached in 30 s; it was at -35 ms in one start).

So the offset depends on how far the input's skew estimate has moved since the start and on where each cadence stood when the channel
started; the 0 to 35 ms of `audio/aac_delay` fit that. Both steps are made in our channel (the compositor and the encoders' `encodebin`),
the stretch by `tsdemux`.

**What it means for the chain's lip-sync figures.** `openlive-chain.sh sync` captures for 28 s, starting about 15 s after the programme
channel is up, so a run's median can mix readings from before and after a step; a step can also come later than the capture. The 15 of 15
within the limit is therefore not a reading of the settled state. The camera channels have the same kind of input (`tsdemux`) and their
taps have an `audiorate` of their own (`mxltap.cpp`, GStreamer's default tolerance unless set); the programme channel reads MXL (no
`tsdemux`), and its share of the chain's spread (39 to 77 ms after the mixer) is not explained by this.

**Checked by changing the sound's tolerance (2026-12-10).** A scratch build of the engine at dd2038e that reads
`audio-jitter-tolerance` from the environment (an experiment, not committed), the probe run 5 starts of 60 s for each value, flash minus
beep in ms (negative: sound late):

| `audio-jitter-tolerance` | What the sound against the picture did |
|---|---|
| 20 ms (the default) | steps of 20 ms as before: -2 to -22, 0 to -20, -3 to -23; one start stayed at 0, one at -34 throughout |
| 1 ms | no steps; it moves smoothly while the skew estimate moves, then holds: -13 to -31, -13 to -26, -24, -3, -34 |
| 10 s (never correct) | not usable: the half-second gaps at the start are no longer filled, so almost no flash and beep pairs matched |

- **The 20 ms steps are the sound's tolerance:** confirmed. With 1 ms the sound follows its timestamps and never steps.
- **What is left is the picture.** With 1 ms the output equals, within a millisecond or two, how far the compositor moved the pictures
  in its grid (-24 and -24, -3 and -3, -34 and -34; -7 to -30 against -13 to -31 in a start whose skew estimate moved). The compositor
  shows each picture from the start of the 40 ms slot its timestamp falls in, so up to 40 ms early, and the grid is set by a picture
  that comes before the gap at the start, so where the steady pictures fall in it differs from start to start (3 to 34 ms here), and
  moves when the skew estimate moves.

**A candidate change, tried and not adopted (2026-12-10).** A scratch build of d1738c0 with two changes in our channel:
`audio-jitter-tolerance` 1 ms on every flowline's `encodebin` (the sound stays with its timestamps), and the compositor's programme
layer set half a frame later (it shows the nearest picture rather than the one before). Kept as a patch outside the repository.

| | Stock (or the same build without the change) | With the change |
|---|---|---|
| Probe (UDP TS source), 6 starts of 60 s, every flash and beep pair | 0 to -34 ms; steps of 20 ms | -16 to +19 ms; no steps |
| `audio/aac_delay`, TS output against the source | 0 to -35 ms (2026-12-01) | +18, +18, -6, -9 ms |
| Programme MXL flows (`input/02` channel A, `programme/03`), two runs each | +7, -2, +1, +4 ms | **-15, -20, -11, -17 ms** |
| On-air output in the same tests | 0, -22, -22, -22 ms | -19, -19, -15, -18 ms |
| `mxl/input/15-start-sync`, two runs of 10 starts | -31 to 0, and +3 to +42 ms | -12 to +21, and +23 to +53 ms |
| 1 kHz tone, 1 ms dips below half level, 4 starts of 60 s | 0 | 2 in all |

- **It helps a TS input and hurts a clean one.** Where the input's timestamps slide (a UDP TS input), the change keeps the sound
  within about 20 ms either way of the picture. Where the pictures already sit on the compositor's grid (sources made in the
  pipeline, as in the programme and MXL input tests), the half-frame move adds an error of about the same size: the programme
  MXL flows went from about 0 to about -17 ms. The compositor's grid is set by the first picture it gets, so any fixed offset of its
  input keeps the grid in step with that picture; nearest-picture placement needs the grid set independently of it.
- **`mxl/input/15` is not changed by it:** its readings move by about 40 ms from run to run on both engines; that part comes from the
  writing channel's own start (channel A, started once per run), not from the reading channel.
- The 1 ms tolerance on its own removes the 20 ms steps (the 1 ms test above); it leaves the picture's 0 to 40 ms, and corrects the
  sound in 1 ms steps (4 to 68 in the first minute while an input settles; a dropped millisecond makes a phase jump that the dip
  count does not see).
- Suites on the change: `mxl/input` 15 of 15, `mxl/tap` 16 of 16, `mxl/programme` 6 of 7 (`07-scte-data` then 3 of 3, as on stock),
  `mxl/worker` 10 of 10, `audio` 16 of 16 and `scte` 8 of 9 with a stand-in `media/bbb.mov` (`scte/filter/passthrough` 2 of 3 on
  the change and on stock, R34); SCTE placement through MXL (`input/14`) 30.9, 10.9, 10.4 ms against stock 33.6, 4.3, 12.5 ms.
  Overlay graphics would sit 20 ms ahead of the programme picture (their layers are not moved). Not run: the chain, the overlay,
  squeeze, slate and playlist suites.

**Next.** The picture side needs the compositor's grid set from the steady pictures (or from the clock) rather than from the first
picture, then nearest-picture placement, measured on both kinds of source; the sound side is the 1 ms tolerance, with a check for
clicks on a source over a jittery network. The `tsdemux` stretch and the MXL output's own start offset are the other two parts.

### Nearest-picture placement with a 1 ms tolerance: tried and not adopted (2026-12-11)

A scratch build of 0974986, against the test image's engine ("stock", built 2026-12-08). Two versions:

- **A:** the compositor takes its grid from the first picture as before, then presents every later picture half a frame later, so each
  lands in the nearest output frame; `encodebin`'s `audio-jitter-tolerance` is 1 ms.
- **B:** A, and the MXL output's own `audiorate` (`mxltap.cpp`, default tolerance 40 ms) at 1 ms too.

Sound against picture, flash minus beep in ms (negative: sound late), three runs of each test:

| Test and point measured | Stock | A | B |
|---|---|---|---|
| `mxl/programme/03`, programme MXL flows | 7, 0, 5 | 9, 46, 47 | 19, 18, 9 |
| `mxl/programme/03`, on-air output | -26, -20, -22 | 1, 12, 12 | 11, 12, 3 |
| `mxl/input/02`, channel A's MXL flows | 6, 4, 6 | 46, 8, 45 | 14, 10, 0 |
| `mxl/input/02`, channel A's on-air output | -20, 1, 1 | 9, 4, 8 | 9, 8, 1 |
| `mxl/input/02`, channel B's output | 1, -27, -13 | 37, -4, 29 | 24, 4, -12 |
| `mxl/input/15`, channel B's output, 30 starts | -32 to 38 | -15 to 56 | -15 to 24 |

- A puts the MXL flows past the limit (sound 45 to 47 ms early in 4 of 6 runs, limit 40). B does not.
- On the TS probe (`audio/start_spread`, 4 starts of 60 s) stock held 38, 35, 33 and 20 ms of late sound; B ended at -2, 5, 9 and
  15 ms, and in two of its starts stepped once by about 37 ms (-19 to 19 and -18 to 18, 12 to 20 s after the start: the picture moving
  by one frame). Stock made none of the 20 ms steps in this run, so it does not show whether B removes them.

**Clicks: B fails.** A steady 440 Hz tone, breaks in the waveform counted in the encoded output and in the MXL audio flow (the
detector finds a 1 ms cut and 1 ms of inserted silence; the source as received had none). The source's clock was set 0.05 % slow and
fast (`ffmpeg -readrate`), 2 starts of 60 s each. Breaks per start:

| Source clock | Engine | Encoded output | MXL audio flow |
|---|---|---|---|
| 0.05 % slow | B | 23, 23 | 27, 26 |
| 0.05 % slow | stock | 2, 2 (the two edges of one 20 ms insert) | 0, 0 |
| 0.05 % fast | B | 27, 27 | 27, 26 |
| 0.05 % fast | stock | 1, 1 | 0, 0 |

Each correction is a cut or a piece of silence, so the tolerance sets how often the sound breaks: the tolerance divided by the clock
difference. At this test's 500 ppm that is every 2 s with 1 ms, every 40 s with 20 ms and every 80 s with 40 ms (hence no break on
stock's MXL flow within a minute). At 50 ppm it would be every 20 s, every 7 minutes and every 13 minutes (calculated, not
measured). Without a forced drift neither engine had a break, but B made no correction after its first 5 s, so that run says nothing
about corrections. A same-host source does get them while the input's skew estimate settles (4 to 68 in a first minute, 2026-12-10).

**State.** Not adopted; the engine is unchanged. Stock was inside the whole chain's limit in every reading above (the closest: 38 ms early in
`input/15`, limit 40). Closer lip-sync without breaks would need the sound resampled to follow its timestamps rather than cut and
padded. The patch and the runs are kept outside the repository.

## Repeated pictures from the mixer

Reading camera A's flow and the mixer's output flow side by side, camera A's flow had no repeated or skipped picture in any reading; the
mixer's flow did, a repeated picture followed by a skipped one. So they arise in Strom's mixing path. Reading the slots themselves
(`mxl_writes.py`) showed every slot of the mixer's flow written once, so the repeat is in the picture content, not in the writing.

- **Mixer alone, 1080p25:** short bursts in early readings; a 10-minute reading (15,000 pictures) and a 3-minute one were clean.
- **Under extra load** (three MXL Input → MXL Output flows added to the same Strom), 90-second readings of 2,250 pictures: before the
  block fixes 60, 56, 12, 420 and 0 repeated; after them 394, 0, 0, 0 and 0. One 2-minute reading after the fixes with delays of 200, 500
  and 1000 ms had 957 of 3,000, written up to 2.7 s late. The machine was far from full (28 cores, load about 11, GPU under 10 %).
- **720p25:** none in one 2-minute reading; one run had a single repeated picture in both HLS renditions.

The two block faults fixed on 2026-11-27 are not the cause: the stutter happens with and without the fixes. Cause not found.

## Ad markers (SCTE-35)

- **Camera cues pass through the mixer since 2026-12-08**, when the cameras' source taps and OpenLive's sources and output name data
  flows ([41](../codebase/41-mxl-integration.md#camera-cues-through-the-strom-mixer)).
- **Cues made in the programme channel work**, with its outputs on `scte.mode: passthrough`.
- No refusal of SCTE-35 passthrough on an MXL input was added: it would also stop the programme channel's own cues. The engine does
  not warn that an MXL input without a data flow brings no cues.

## CUT and AUTO over MXL (2026-12-01)

`openlive-chain.sh switch` connects to the production's controller WebSocket from inside the OpenLive
container and sends CUT to camera B, CUT back, a one-second fade (`TRANSITION`) to B and back, `SET_PVW` with `TAKE` (fade) to B, and CUT to A,
while the mixer's flow and the SRT output are captured. Camera A is red with a moving box and camera B is blue, so `chain_check.py switch`
reads which camera each picture shows: it wants 3 cuts and 3 fades, no black picture, and camera A's box one step a picture. At 720p25 with
the GPU compositor, 3 of 3 runs were clean (2 on the installed engine, 1 on the AAC build): a cut shows no mixed picture, a fade shows 19
mixed pictures in the flow (the blend is eased; 14 to 16 survive H.264 in the SRT output), and every command was accepted and executed. With
the CPU compositor, 9 of 10 runs were clean (6 of them in a row on the installed engine); one had one black picture (40 ms) at each of its two cuts back to camera A, in the flow and
in the SRT output (the cut to camera B was clean). Cause not known; it happened once in ten runs. Strom used about 180 % CPU
with the GPU compositor and 490 to 560 % without. **Sound:** audio-follows-video is an operator's switch per input (`AFV_SET`); without it both cameras' tones stay at full level whichever
camera is on air, and nothing changes at a cut. With it (`AFV=1`) the sound follows the picture. Read in the SRT output by each stream's own presentation time (`followlag`), the sound
changes 150 to 170 ms after the picture at a cut (the ramp is 300 ms up and 50 ms down) and 250 to 410 ms before the middle of a one-second
fade (the audio ramp starts with the command, the picture blends over the second); 6 of 6 switches, one run, GPU compositor. Read in the
mixer's own programme flow (picture and sound captured together from the MXL flows on the demo stack, 4 cuts), the sound changes 40 to
200 ms after the picture. The controller reaches the mixer at once: ACK `accepted` within 3 ms, the channel's `volume` starts to change
75 ms after a CUT is sent, is down in 50 to 100 ms and up in 300 ms, and `AFV_SET` acts at once (enabling it on the input that is not on air
took that channel's volume to 0 within 60 ms). **Correction (2026-12-01):** an earlier version of this page and register row R40 said the sound
switched 1.4 to 2.0 s late (0.5 to 1.1 s at a 1000 ms delay) and that AFV took effect only at the first switch. That was `followlag`
counting the picture and the sound each from its first decoded frame or sample and ignoring their start times; an SRT capture joins mid-GOP,
so the first picture can start 1.4 s or more after the first sound, and every lag in a run carried the same offset. It was fixed to use the
start times and the run was repeated. With a
delay of 100 ms camera A's sound was missing altogether and the rest broke up (the delay is too short for the flows, as for pictures).
 The test drives the controller directly, not the Studio's screen. Not
checked: 1080p, more than two cameras, FTB, graphics.

## Found: OpenLive switches off an unattended production

OpenLive deactivates a production that has had no connected client for `IDLE_TIMEOUT_SEC` seconds, 300 by default. A production started
through the API alone stops after five minutes. The test stack sets 3600; a deployment (step 6) has to choose this.

## Open

- Repeated pictures from the mixer, more under load: cause not found.
- Lip-sync: 27 to 103 ms of late sound in the chain over 45 runs, cause not traced. The mixer adds 25 ms and the stages after it 39 to 77 ms
  ([above](#lip-sync)). The fix of the MXL input does not change it.
- The HLS renditions' media sequence numbers drift apart (3 apart after 12 minutes). Seen in the 25-round ad-marker run (`cues`), so with
  repeated splices; the two renditions' timestamps still agreed. Not tried with a player. A likely cause, from reading the code and not
  reproduced: the 360p HLS rendition has the same settings as the DASH one, so the two share an encoder, and it gets DASH's keyframe
  requests too, which the 720p rendition does not.
- The ad-marker check failed once in eight full runs: the return cue gave no `CUE-IN` and one section on SRT. The log was not kept. The
  test now waits for a locked event database and reports a failed insert. Then 25 rounds: 24 passed; the one that failed was the test's
  timing. The first failure was not reproduced, and its cause is not known.
- DASH is checked by joining the engine's segments and by comparing their numbers with the manifest's clock. `ffmpeg`'s DASH demuxer,
  reading the live manifest from disk, ran far past the requested 20 s (164 MB); whether the demuxer or the manifest is at fault is not
  known. No DASH player has been tried.
- Not checked: runs longer than a few minutes, 29.97 and 50 pictures per second, 1080p switching, more than two cameras, the CPU
  compositor with Nandi cameras beyond the three switching runs below, and the encoder worker as the programme encoder.
- Strom logs `Using software fallback encoder: x264enc` at activation, with `--gpus all`. Not looked into.
- Next: step 6 (deployment). Step 4 (Studio) is done: [05](05-studio.md).
