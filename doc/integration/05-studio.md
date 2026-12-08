# OpenLive / Strom integration: MXL in OpenLive Studio (work step 4)

Done on 2026-11-30. Step 4 of the plan in
[project-status.md](../../project-status.md#after-step-5-openlive-and-strom-integration-one-host): the screens for the `mxl` source and
output type that [03-openlive-backend.md](03-openlive-backend.md) added to the backend. Studio is pinned at `b42e886` (see
[00-readiness-check.md](00-readiness-check.md)).

**Result:** in Studio an operator can add an MXL source and an MXL programme output, see whether a writer holds their flows, assign them to a
production and activate it, with no API call by hand. Typecheck, lint, build and all Studio tests pass (699 tests in 58 files; 62 of them
new). The screens were also used in a browser against the real OpenLive, Strom and two Nandi cameras
([below](#used-in-a-browser)).

## Where the code is

A commit on `../open-live-studio` `b42e886`, on the local branch `mxl-sources-outputs` (`30e7d65`), exported as
[docker/openlive-studio-mxl/patches/](../../docker/openlive-studio-mxl/patches/) (it applies on the pin and gives the committed `src/`).
Nothing is pushed upstream and no Nandi code is in it. There is no build script or image for Studio yet.

| File | Change |
|---|---|
| `src/lib/api.ts` | `mxl` in `StreamType` and `OutputType`; `MxlFlows`, `MxlSourceSettings`, flow-list types; `health` and `mxl` on a source, `mxl` on an output; `mxlApi.flows()` |
| `src/lib/mxl.ts` | form values to the `mxl` body, with the backend's checks (UUID, at least one flow, delay 0 to 10000 ms); row text; badge |
| `src/components/ui/MxlFlowFields.tsx` | the fields: video and audio flow, domain, and for a source the delay |
| `src/components/ui/MxlHealth.tsx` | the health badge |
| `src/pages/SetupPage/SourcesPanel.tsx`, `OutputsPanel.tsx` | the MXL type in New and Edit, the row text and the badge |
| `src/store/sources.store.ts`, `ProductionsPanel.tsx` | `mxl` and `health` carried in the store; labels |
| tests | `src/lib/mxl.test.ts`, `SourcesPanel.mxl.test.tsx`, `OutputsPanel.mxl.test.tsx` |

## What the operator sees

- **New Source, type MXL:** a video flow and an audio flow (at least one), an optional domain, and an optional delay in ms. The flow fields
  suggest the flows that the host lists (picture or sound by kind, with size, rate or channels). Under a flow id Studio says when the flow
  is not on the host, is of the other kind, or has no writer. Without a flow list (no registry on the server, or it cannot be read) the
  ids are typed, and Studio says so.
- **New Output, type MXL:** the same fields without the delay, and a "New id" button for each flow, because the operator chooses the ids
  of the flows the programme is written to.
- **The row:** `video 1a2b3c4d · audio 5e6f7a8b`, the domain and the delay, with the full ids as a tooltip, and a badge: `HEALTHY` (a
  process holds the flows for writing), `DOWN`, `UNKNOWN` (no flow list), `DEGRADED`. For an output that is not on air `DOWN` is normal;
  the tooltip says so.
- **Production:** an MXL source and an MXL output are offered in the production's input and output slots like the other types.
- Refusals from the backend (a flow another output writes, an output on air changing its flows, a bad value) stay in the open dialog with
  the backend's text, as for the other types.
- **Not changed:** an MXL source or output in an active production cannot be edited or deleted, as for every type. Audio stream choice,
  input recording and commentator preview do not apply to MXL sources and are not shown.

## Cue data flow field (2026-12-07; type-checked and tested 2026-12-08)

The MXL source and output forms have a third, optional field, "Cue data flow" (`dataFlowId`). Type check, lint and all 701 tests pass. The field
has not been tried in a browser.

## Used in a browser

[tests/manual/mxl/studio-stack.sh](../../tests/manual/mxl/studio-stack.sh) starts the two Nandi cameras, Strom, the flow registry and
OpenLive (the images of step 3) and leaves them running; Studio ran from its dev server against it. Through the screens only:

| Step | Result |
|---|---|
| New Source, MXL, camera A's flow ids and a delay of 200 ms | stored by OpenLive as typed, empty `address`, no `latency` |
| The row | `HEALTHY` within one refresh (15 s); the list is read again at once after a create |
| Camera A's writer killed | `DOWN` in the row at the next refresh; `HEALTHY` again when a writer returned |
| New Output, MXL, "New id" twice | two UUIDs stored; row `DOWN` while off air |
| New Production with camera A and the MXL output, Activate | production `active`, output `HEALTHY`, the registry shows a writer on the new programme flows |

## Not checked

- The Edit dialogs, the flow suggestions and the messages under a flow id were checked only in the component tests, with made-up
  listings. The real registry's answer (video and audio flows with their sizes) was read through OpenLive, not looked at in the dialog.
- What the screen shows when activation is refused (a Strom without the blocks, a flow clash). Studio shows the backend's text in its usual
  error toast; this was not triggered.
- The phone layout, and a Docker image of Studio (dev server only; the patch has no build script). The controller page (switching,
  programme and multiview tiles) with MXL sources was driven on 2026-12-02 ([06](06-demo.md#driven-from-studio-in-a-browser-2026-12-02-cpu-compositor-installed-images)).
- Only two flows exist per camera here. A host with many flows has not been tried, and the datalist is not paged.

## Notes

- Health is read by OpenLive when the list is asked for, and Studio polls every 15 s. `HEALTHY` means a process holds the flow; a stalled
  writer still reads `HEALTHY` ([03](03-openlive-backend.md)).
- The first 8 characters of a flow id stand for it in a row. Flow ids made by hand that share a start (like the test cameras', which differ
  at the end) look alike in the row; the tooltip has the whole id.
- Not done, since the backend sends none: a warning for an MXL source with no writer when the production is activated. The production
  panel's existing list of activation warnings would show it if the backend added one.
