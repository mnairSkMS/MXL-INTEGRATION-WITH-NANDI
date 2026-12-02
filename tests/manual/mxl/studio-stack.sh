#!/usr/bin/env bash
# The OpenLive stack with two Nandi camera writers, left running so that OpenLive Studio can be tried by hand against it
# (work step 4, doc/integration/05-studio.md). Needs the same images as openlive-flow.sh. Stop it with Ctrl-C or kill.
#
#   tests/manual/mxl/studio-stack.sh
#       images: NANDI_IMAGE, STROM_IMAGE, OPENLIVE_IMAGE, COUCHDB_IMAGE; OPENLIVE_PORT (default 18090); STROM_GPU=1
#
# Then, from the Studio checkout (branch mxl-sources-outputs), after `pnpm install`:
#   OPEN_LIVE_URL=http://127.0.0.1:18090 pnpm exec vite --port 5173
# and open http://localhost:5173/setup. OpenLive allows the origin http://localhost:5173 only, so use `localhost`, not 127.0.0.1.
# The cameras write these flows (video, then audio):
#   camera A  11111111-0000-4000-8000-00000000000a  11111111-0000-4000-8000-00000000001a
#   camera B  11111111-0000-4000-8000-00000000000b  11111111-0000-4000-8000-00000000001b
# Nothing is created in OpenLive: the sources, the output and the production are made in Studio. The flow list in Studio comes
# from the flow registry started here, behind OpenLive's MXL_FLOW_REGISTRY_URL.

[ "${1:-}" = "--inside" ] || . "$(dirname "${BASH_SOURCE[0]}")/../../../docker/lib/heavy.sh"   # memory ceiling for docker run (WORKING-RULES.md); a stack, not a job: no lock
NANDI="${NANDI_IMAGE:-utpl/transcoder-test:mxl}"
STROM="${STROM_IMAGE:-strom-mxl:0df2e4b-mxlblocks-mxl1.1.0}"
OPENLIVE="${OPENLIVE_IMAGE:-open-live:31fe60c-mxl}"
COUCH="${COUCHDB_IMAGE:-couchdb:3}"
PORT="${OPENLIVE_PORT:-18090}"
API="http://127.0.0.1:$PORT/api/v1"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
CAM_A=11111111-0000-4000-8000-00000000000a
CAM_B=11111111-0000-4000-8000-00000000000b
AUD_A=11111111-0000-4000-8000-00000000001a
AUD_B=11111111-0000-4000-8000-00000000001b
NET=ol-studio-$$
VOL=ol-studio-$$
CONTAINERS=()

fail() { echo "FAIL: $*"; }
ok()   { echo "ok:   $*"; }

cleanup() {
    for c in "${CONTAINERS[@]}"; do docker rm -f -v "$c" > /dev/null 2>&1; done
    docker volume rm "$VOL" > /dev/null 2>&1
    docker network rm "$NET" > /dev/null 2>&1
    echo "stopped"
}
trap cleanup EXIT
trap 'exit 0' INT TERM

. "$(dirname "${BASH_SOURCE[0]}")/flow-lib.sh"
. "$(dirname "${BASH_SOURCE[0]}")/openlive-lib.sh"

for img in "$NANDI" "$STROM" "$OPENLIVE" "$COUCH"; do
    docker image inspect "$img" > /dev/null 2>&1 || { echo "skip: image $img not found"; exit 4; }
done
docker network create "$NET" > /dev/null || exit 1
docker volume create --driver local --opt type=tmpfs --opt device=tmpfs --opt o=size=512m,mode=0777 "$VOL" > /dev/null || exit 1

camera_a
camera_b
start_stack
echo "ready: OpenLive at $API (containers: ${CONTAINERS[*]})"
while true; do sleep 5; done
