#!/usr/bin/env bash
# An OpenLive production over MXL, driven only through OpenLive's REST API: two camera writers (Nandi image) -> MXL ->
# the flow OpenLive generates in Strom -> MXL -> a reader (Nandi image). Step 3 of the OpenLive / Strom integration
# (doc/integration/03-openlive-backend.md). Needs Docker, python3, curl, couchdb:3, the Nandi and Strom MXL images and
# an OpenLive image built from the patched checkout (docker/openlive-mxl/build.sh).
#
#   tests/manual/mxl/openlive-flow.sh [run|noblocks]
#       images: NANDI_IMAGE, STROM_IMAGE, OPENLIVE_IMAGE, COUCHDB_IMAGE; STROM_GPU=1 gives Strom the GPU
#
# run: sources, an MXL output and a production are created; the flow registry sees the cameras; the production
# activates; the programme flow carries camera A's picture and both cameras' sound; the output reads healthy; a camera
# whose writer dies reads down and comes back; deactivate, then activate again at once onto the same programme flows.
# Productions whose output would write a camera's flow are refused: one of its own source (422), and one that is not
# in the production but is being written (409), and the camera and the running programme are left alone.
# noblocks: against a Strom without the MXL blocks, activation is refused with 422 naming them.
#
# The registry is the engine API's own flow listing (api/src/transcoder_api/services/mxl.py) behind a few lines of HTTP,
# in a container of its own: it has to find writers that /proc/locks does not show it.

[ "${1:-}" = "--inside" ] || { . "$(dirname "${BASH_SOURCE[0]}")/../../../docker/lib/heavy.sh" && heavy_lock "$(basename "$0")"; } || exit 1   # memory ceiling, one heavy job at a time (WORKING-RULES.md)
MODE="${1:-run}"
NANDI="${NANDI_IMAGE:-utpl/transcoder-test:mxl}"
if [ "$MODE" = noblocks ]; then STROM="${STROM_IMAGE:-strom-mxl:0df2e4b-mxl1.1.0}"
else STROM="${STROM_IMAGE:-strom-mxl:0df2e4b-mxlblocks-mxl1.1.0}"; fi
OPENLIVE="${OPENLIVE_IMAGE:-open-live:31fe60c-mxl}"
COUCH="${COUCHDB_IMAGE:-couchdb:3}"
PORT="${OPENLIVE_PORT:-18090}"
API="http://127.0.0.1:$PORT/api/v1"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
CAM_A=11111111-0000-4000-8000-00000000000a
CAM_B=11111111-0000-4000-8000-00000000000b
AUD_A=11111111-0000-4000-8000-00000000001a
AUD_B=11111111-0000-4000-8000-00000000001b
PGM=11111111-0000-4000-8000-0000000000f0
PGM_AUD=11111111-0000-4000-8000-0000000000f1
NET=ol-mxl-$$
VOL=ol-mxl-$$
OUT=$(mktemp -d "${TMPDIR:-/tmp}/ol-mxl-XXXXXX"); chmod 0777 "$OUT"
CONTAINERS=()
RC=0

fail() { echo "FAIL: $*"; RC=1; }
ok()   { echo "ok:   $*"; }
note() { echo "note: $*"; }

cleanup() {
    # OPENLIVE_LOG=<file> / STROM_LOG=<file> keep the logs.
    [ -n "$OPENLIVE_LOG" ] && docker logs "openlive-$$" > "$OPENLIVE_LOG" 2>&1
    [ -n "$STROM_LOG" ] && docker logs "strom-$$" > "$STROM_LOG" 2>&1
    for c in "${CONTAINERS[@]}"; do docker rm -f -v "$c" > /dev/null 2>&1; done
    docker run --rm -v "$OUT:/out" --entrypoint sh "$NANDI" -c 'rm -rf /out/*' > /dev/null 2>&1
    rmdir "$OUT" 2> /dev/null
    docker volume rm "$VOL" > /dev/null 2>&1
    docker network rm "$NET" > /dev/null 2>&1
}
trap cleanup EXIT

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

SRC_A=$(create /sources "{\"name\":\"Cam A\",\"streamType\":\"mxl\",\"address\":\"\",\"mxl\":$(flows_of $CAM_A $AUD_A ',"delayMs":200')}") || exit 1
SRC_B=$(create /sources "{\"name\":\"Cam B\",\"streamType\":\"mxl\",\"address\":\"\",\"mxl\":$(flows_of $CAM_B $AUD_B ',"delayMs":200')}") || exit 1
OUTPUT=$(create /outputs "{\"name\":\"MXL PGM\",\"outputType\":\"mxl\",\"mxl\":$(flows_of $PGM $PGM_AUD '')}") || exit 1
PROD=$(create /productions '{"name":"mxl-step3"}') || exit 1
call PATCH "/productions/$PROD" '{"values":{"pgm_resolution":"1280x720","pgm_framerate":"25/1"}}'
[ "$CODE" = 200 ] || fail "production values: HTTP $CODE ${BODY:0:200}"
create "/productions/$PROD/sources" "{\"sourceId\":\"$SRC_A\",\"mixerInput\":\"video_in_0\"}" > /dev/null || exit 1
create "/productions/$PROD/sources" "{\"sourceId\":\"$SRC_B\",\"mixerInput\":\"video_in_1\"}" > /dev/null || exit 1
create "/productions/$PROD/outputs" "{\"outputId\":\"$OUTPUT\"}" > /dev/null || exit 1

if [ "$MODE" = noblocks ]; then
    call POST "/productions/$PROD/activate"
    error=$(echo "$BODY" | json 'd["error"]')
    [ "$CODE" = 422 ] && [[ "$error" == *builtin.mxl_input* && "$error" == *builtin.mxl_output* ]] \
        && ok "activation refused (422): $error" || fail "activation: HTTP $CODE ${BODY:0:300}"
    call GET "/productions/$PROD"
    [ "$(echo "$BODY" | json 'd["status"]')" = inactive ] && ok "the production stays inactive" || fail "production: ${BODY:0:200}"
    exit $RC
fi

call GET /mxl/flows
seen=$(echo "$BODY" | json 'sorted(f["id"][-3:] for f in d["flows"] if f["writerActive"])')
[ "$CODE" = 200 ] && ok "flow discovery lists written flows ending $seen" || fail "flow discovery: HTTP $CODE ${BODY:0:200}"
got=$(wait_for 10 healthy health "$SRC_A") && ok "source Cam A reads healthy" || fail "source Cam A reads '$got'"

check_programme() {  # check_programme <what>
    sleep 3
    read_pgm pgm.v210 50 || { fail "$1: the programme reader did not finish"; return; }
    rgb=$(colour pgm.v210)
    [ "$(echo "$rgb" | classify)" = red ] && ok "$1: programme shows camera A (mean RGB$rgb)" || fail "$1: programme picture is mean RGB$rgb, expected red"
    check_audio "$1: programme audio" both yes
}

activate || exit 1
call GET "/productions/$PROD"
warnings=$(echo "$BODY" | json '[w["type"] for w in d.get("activationWarnings") or []]')
[ "$warnings" = "[]" ] && ok "no activation warnings" || fail "activation warnings: $warnings"
check_programme "first activation"
got=$(wait_for 10 healthy output_status) && ok "the MXL output reads healthy" || fail "the MXL output reads '$got'"

# --- outputs that would write a camera's flow ---------------------------------------------------------------------------
refused() {  # refused <what> <expected code> <expected words> <camera video flow for the output> <source id>
    local out prod
    out=$(create /outputs "{\"name\":\"Wrong\",\"outputType\":\"mxl\",\"mxl\":{\"videoFlowId\":\"$4\"}}") || exit 1
    prod=$(create /productions '{"name":"wrong"}') || exit 1
    create "/productions/$prod/sources" "{\"sourceId\":\"$5\",\"mixerInput\":\"video_in_0\"}" > /dev/null || exit 1
    create "/productions/$prod/outputs" "{\"outputId\":\"$out\"}" > /dev/null || exit 1
    call POST "/productions/$prod/activate"
    error=$(echo "$BODY" | json 'd["error"]')
    [ "$CODE" = "$2" ] && [[ "$error" == *"$3"* ]] && ok "$1: refused ($2): $error" || fail "$1: HTTP $CODE ${BODY:0:300}"
    call DELETE "/outputs/$out"
}
refused "output on its own source's flow" 422 "which source" $CAM_A "$SRC_A"
refused "output on a running camera that is not a source of it" 409 "already has a writer" $CAM_B "$SRC_A"
check_audio "the running programme afterwards" still yes

docker kill "cam-a-$$" > /dev/null
got=$(wait_for 10 down health "$SRC_A") && ok "Cam A's writer killed: the source reads down" || fail "dead camera reads '$got'"
docker rm "cam-a-$$" > /dev/null
camera_a
got=$(wait_for 15 healthy health "$SRC_A") && ok "Cam A restarted: healthy again" || fail "restarted camera reads '$got'"
sleep 4
check_audio "programme audio after Cam A returned" after yes

call POST "/productions/$PROD/deactivate"
[ "$CODE" = 200 ] && ok "deactivated" || fail "deactivate: HTTP $CODE ${BODY:0:200}"
got=$(wait_for 10 down output_status) && ok "the MXL output reads down" || fail "the MXL output reads '$got' after deactivate"
activate || exit 1
call POST "/productions/$PROD/deactivate"
activate || exit 1
check_programme "second activation"
note "Strom: $(docker stats --no-stream --format '{{.CPUPerc}} CPU, {{.MemUsage}}' "strom-$$")"
# A Strom with no SRT port pool answers OpenLive's reservation with 503; OpenLive then goes without.
errors=$(docker logs "strom-$$" 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep -E " ERROR " \
    | grep -v -i -E "nvml|nvidia-smi|503 Service Unavailable.*path=/api/ports/reservations" | head -5)
[ -z "$errors" ] && ok "no ERROR lines in Strom's log" || { fail "Strom logged errors:"; echo "$errors" | cut -c1-200 | sed 's/^/   /'; }
call POST "/productions/$PROD/deactivate"
exit $RC
