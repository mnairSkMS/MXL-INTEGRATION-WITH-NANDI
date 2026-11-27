# OpenLive / Strom integration: MXL in the OpenLive backend (work step 3)

Done on 2026-11-27. Step 3 of the plan in
[project-status.md](../../project-status.md#after-step-5-openlive-and-strom-integration-one-host): an `mxl` source and output type in the
OpenLive backend, flow generation, flow discovery and health. Pins as in [00-readiness-check.md](00-readiness-check.md); Strom as in
[02-strom-blocks.md](02-strom-blocks.md).

**Result:** with only OpenLive's REST API, two Nandi cameras in MXL are assigned to a production with an MXL output, the production activates,
and the programme flow carries camera A's picture and both cameras' sound, on the CPU and on the GPU compositor. Typecheck, build and all
OpenLive tests pass (2313 tests in 190 files; 42 of them new).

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
| CPU compositor | all checks pass | 548 % |
| GPU (`STROM_GPU=1`) | all checks pass | 192 % |
| `noblocks` (the step 1 Strom image) | 422, production stays inactive | — |

The checks: discovery and source health; activation with no warnings; programme picture and 3 s of programme audio (both tones at their
levels, no break); output healthy; camera A's writer killed (source `down`) and restarted (`healthy`, sound back); deactivate (output
`down`); activate again onto the same programme flows. The CPU figures are one sample each and include OpenLive's usual encoders and
multiview.

A Strom with no SRT port pool answers OpenLive's port reservation with 503, which OpenLive handles by going without; the script ignores that
one `ERROR` line.

## Found: the registry cannot see writers in other containers

`GET /mxl/flows` decides `writerActive` from `/proc/locks`, which lists only locks of processes in the reader's PID namespace. For a live
writer in another container it answers `false`, not `null` (measured; with `--pid=host`, or in the writer's container, it answers `true`).
The current Compose stack is not affected, because the API and the engine share a container. With Strom and cameras in other containers,
OpenLive would show healthy flows as `down`. The check runs the listing with `--pid=host`. **The fix is open** and has to be decided before
the step 6 stack ([27](../codebase/27-known-gaps-contradictions-and-remediation.md#openlive--strom-findings-2026-11-27)).

## Open

- Switching (CUT, AUTO) over MXL has not been run: the check sees only the first source on programme. That is step 7.
- Not checked: more than two cameras, audio other than stereo, a source with only video or only audio in a real flow (unit tested), and
  audio against video timing.
- OpenLive takes no action when a source's writer stops. No failure policy is decided.
- Next: step 4, the OpenLive Studio side.
