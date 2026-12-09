# OpenLive / Strom integration: MXL in the OpenLive backend (work step 3)

Done on 2026-11-27. Step 3 of the plan in
[project-status.md](../../project-status.md#after-step-5-openlive-and-strom-integration-one-host): an `mxl` source and output type in the
OpenLive backend, flow generation, flow discovery and health. Pins as in [00-readiness-check.md](00-readiness-check.md); Strom as in
[02-strom-blocks.md](02-strom-blocks.md).

**Result:** with only OpenLive's REST API, two Nandi cameras in MXL are assigned to a production with an MXL output, the production activates,
and the programme flow carries camera A's picture and both cameras' sound, on the CPU and on the GPU compositor. Typecheck, build and all
OpenLive tests pass (2320 tests in 190 files; 49 of them new).

## Where the code is

A patch on open-live `31fe60c`: [docker/openlive-mxl/patches/](../../docker/openlive-mxl/patches/), exported from the local branch
`mxl-sources-outputs`; nothing was pushed upstream, and it holds no Nandi code.
[docker/openlive-mxl/build.sh](../../docker/openlive-mxl/build.sh) builds `open-live:31fe60c-mxl`. The patch's `docs/specs/mxl.md` and
`docs/openapi.yaml` describe the API.

## What it does

| | |
|---|---|
| Source | `streamType: 'mxl'`, empty `address`, `mxl: { videoFlowId?, audioFlowId?, domain?, delayMs? }` |
| Output | `outputType: 'mxl'`, `mxl: { videoFlowId?, audioFlowId?, domain? }`; a flow another MXL output writes is refused (409) |
| Activation | refused when an output would write a flow a source of the production reads (422), or one the registry sees written (409) |
| Flow | `builtin.mxl_input` → time offset → vision mixer and audio mixer, as other sources; black or silence for a missing half; `pgm_out` and `main_out` → `builtin.mxl_output`, no encoder |
| Strom without the blocks | activation refused with 422 naming the block and what needs it; the production stays inactive |
| Discovery | `GET /api/v1/mxl/flows`, from `MXL_FLOW_REGISTRY_URL` (here the Step 5 `GET /mxl/flows`) |
| Health | `health` on MXL sources, `status` of MXL outputs on air: `healthy` / `down` / `unknown`, from the registry's `writerActive`, read on request |

## The check

[tests/manual/mxl/openlive-flow.sh](../../tests/manual/mxl/openlive-flow.sh) `[run|noblocks]`: two Nandi camera writers, CouchDB, the
OpenLive backend, Strom and the registry's listing, driven through OpenLive's API. Cameras and programme checks are shared with
`strom-flow.sh` ([flow-lib.sh](../../tests/manual/mxl/flow-lib.sh)).

| Run | Result | Strom CPU while running |
|---|---|---|
| CPU compositor | all checks pass | 572 % |
| GPU (`STROM_GPU=1`) | all checks pass | 189 % |
| `noblocks` (the step 1 Strom image) | 422, production stays inactive | — |

The checks: discovery and source health; activation with no warnings; programme picture and 3 s of programme audio (both tones at their
levels, no break); output healthy; both clash cases refused and the running programme unaffected; camera A's writer killed (source `down`) and restarted (`healthy`, sound back); deactivate (output
`down`); activate again, and once more at once, onto the same programme flows. The CPU figures are one sample each and include OpenLive's usual encoders and
multiview.

A Strom with no SRT port pool answers OpenLive's port reservation with 503, which OpenLive handles by going without; the script ignores that
one `ERROR` line.

## Found and fixed: the registry could not see writers in other containers

`GET /mxl/flows` decided `writerActive` from `/proc/locks`, which lists only locks of processes in the reader's PID namespace, so a live
writer in another container read `false`. It now also tests the lock itself ([41](../codebase/41-mxl-integration.md#flow-registry-step-5-wp4)).
The check runs the listing in a container of its own.

## Found and guarded: a clashing output stops the whole programme

Probing after the first commit: an output given a running camera's flow id was accepted, Strom's pipeline errored, programme video stopped
on every output tried, and OpenLive still read `active` and `healthy`. Activation now refuses both clashes. The cause inside Strom, a
failing MXL Output taking the programme with it, is **open**
([27](../codebase/27-known-gaps-contradictions-and-remediation.md#openlive--strom-findings-2026-11-27)).

## Also run for real after the first commit

Sources with only video or only audio (silence and black filled in); a camera that starts after activation (it joins); reactivation at
another programme resolution (the flow is recreated at the new size); 1080p25 with the default input delay on CPU and GPU (two reads of 150
programme frames with none repeated, audio unbroken; Strom 851 % CPU on the CPU compositor, 190 % with the GPU, one sample each).
These were one-off probes and are not in the script.

## Cue data flows (2026-12-07; type-checked and tested 2026-12-08)

`mxl.dataFlowId` on a source and on an output; the flow generator hands MXL Output the sources' data flows by mixer pad
(`mxlCueProperties`), and activation is refused on a Strom whose MXL Output cannot write one. Type check and all 2325 tests pass. See the
backend's `docs/specs/mxl.md` and [41](../codebase/41-mxl-integration.md#camera-cues-through-the-strom-mixer).

## A late source is reported to the operator (2026-12-08)

Strom's MXL Input warns when a source stays later than its delay, which can freeze it in the mixer
([02](02-strom-blocks.md#found-on-2026-12-08-a-late-source-can-freeze-in-the-mixer)). The meter relay turns that one warning into an
`ERROR` controller message that names the source and the delay it needs (`src/services/mxl-late.ts`); other pipeline warnings are not
forwarded. Studio shows it as a pop-up, with no change to Studio:

> Cam A is arriving late and may freeze on air. Set its delay to at least 1000 ms. It applies when the production is activated again, which stops every camera: wait for a break.

Type check and all 2329 tests pass. `openlive-chain.sh late` on the rebuilt images: a controller was told about both late cameras, twice
in 40 s; with `CAM_OUTPUT=0` (cameras on time) it was told nothing. Also seen on Studio's controller screen with `demo-stack.sh` and
`CAM_OUTPUT=1`.

Limits: the pop-up lasts 6 s and returns every 30 s while the source stays late; nothing is shown where no controller screen is open,
and a screen opened later waits for the next warning; only MXL sources are covered. Applying the suggested delay needs a deactivate and
activate, which stops the whole mixer: see [what to do before and during a show](06-demo.md#real-cameras-set-the-delays-before-going-live).

## Open

- Switching (CUT, fade, SET_PVW with TAKE) over MXL was run on 2026-12-01 with `openlive-chain.sh switch` ([04](04-nandi-chain.md)): clean with the GPU compositor, one run of ten with a black picture at the cuts back to camera A with the CPU compositor. With audio-follows-video on, the sound follows the picture within 0.4 s (150 ms after a cut; one run, [04](04-nandi-chain.md)).
- Not checked: more than two cameras, audio other than stereo, and audio against video timing.
- OpenLive takes no action when a source's writer stops, and `healthy` does not show a stalled writer. No failure policy is decided.
- Next: step 4, the OpenLive Studio side.
