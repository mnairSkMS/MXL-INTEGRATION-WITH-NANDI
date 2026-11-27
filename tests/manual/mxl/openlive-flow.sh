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

for img in "$NANDI" "$STROM" "$OPENLIVE" "$COUCH"; do
    docker image inspect "$img" > /dev/null 2>&1 || { echo "skip: image $img not found"; exit 4; }
done
docker network create "$NET" > /dev/null || exit 1
docker volume create --driver local --opt type=tmpfs --opt device=tmpfs --opt o=size=512m,mode=0777 "$VOL" > /dev/null || exit 1

camera_a
camera_b
PW=$(cat /proc/sys/kernel/random/uuid)
docker run -d --name "couch-$$" --network "$NET" --network-alias couchdb -e COUCHDB_USER=admin -e COUCHDB_PASSWORD="$PW" "$COUCH" > /dev/null || exit 1
CONTAINERS+=("couch-$$")
GPU_ARGS=(); [ "$STROM_GPU" = 1 ] && GPU_ARGS=(--gpus all)
docker run -d --name "strom-$$" "${GPU_ARGS[@]}" --network "$NET" --network-alias strom -v "$VOL:/run/mxl" "$STROM" > /dev/null || exit 1
CONTAINERS+=("strom-$$")
docker run -d --name "registry-$$" --network "$NET" --network-alias registry --user 1000:1000 -v "$VOL:/run/mxl:ro" \
    -v "$ROOT/api/src/transcoder_api/services:/svc:ro" --entrypoint python3 "$NANDI" -c '
import json, sys, http.server
sys.path.insert(0, "/svc")
import mxl
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = json.dumps(mxl.list_flows()).encode()
        self.send_response(200 if self.path == "/mxl/flows" else 404)
        self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(body)
    def log_message(self, *a): pass
http.server.ThreadingHTTPServer(("0.0.0.0", 8000), H).serve_forever()' > /dev/null || exit 1
CONTAINERS+=("registry-$$")
for i in $(seq 1 60); do docker exec "couch-$$" curl -sf http://127.0.0.1:5984/_up > /dev/null 2>&1 && break; sleep 0.5; done
docker run -d --name "openlive-$$" --network "$NET" -p "127.0.0.1:$PORT:3000" \
    -e COUCHDB_URL="http://admin:$PW@couchdb:5984" -e COUCHDB_NAME=open-live -e CORS_ORIGIN=http://localhost:5173 \
    -e STROM_URL=http://strom:8080 -e STROM_AUTH_MODE=direct -e MXL_FLOW_REGISTRY_URL=http://registry:8000 "$OPENLIVE" > /dev/null || exit 1
CONTAINERS+=("openlive-$$")
for i in $(seq 1 60); do curl -sf "$API/sources" > /dev/null && break; sleep 0.5; done
curl -sf "$API/sources" > /dev/null || { fail "OpenLive did not come up"; docker logs "openlive-$$" 2>&1 | tail -8; exit 1; }

json() { python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1], {"d": d}))' "$1" 2> /dev/null; }
call() {  # call <method> <path> [body]: sets CODE and BODY
    local out
    out=$(curl -s -w '\n%{http_code}' -X "$1" "$API$2" ${3:+-H 'Content-Type: application/json' -d "$3"})
    CODE=${out##*$'\n'}; BODY=${out%$'\n'*}
}
create() {  # create <path> <body>: prints the new id, or fails the run
    call POST "$1" "$2"
    [ "${CODE:0:1}" = 2 ] || { echo "FAIL: POST $1: HTTP $CODE ${BODY:0:300}" >&2; exit 1; }
    echo "$BODY" | json 'd.get("id") or d.get("_id")'
}
flows_of() { echo "{\"videoFlowId\":\"$1\",\"audioFlowId\":\"$2\"$3}"; }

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

health() {  # health <source id>
    call GET "/sources/$1"; echo "$BODY" | json 'd.get("health")'
}
wait_for() {  # wait_for <seconds> <expected> <command...>
    local end=$((SECONDS + $1)) want=$2 got; shift 2
    while got=$("$@"); [ "$got" != "$want" ] && [ $SECONDS -lt $end ]; do sleep 0.5; done
    echo "$got"; [ "$got" = "$want" ]
}
status() { call GET "/productions/$PROD"; echo "$BODY" | json 'd["status"]'; }
output_status() { call GET "/outputs/$OUTPUT"; echo "$BODY" | json 'd.get("status")'; }

call GET /mxl/flows
seen=$(echo "$BODY" | json 'sorted(f["id"][-3:] for f in d["flows"] if f["writerActive"])')
[ "$CODE" = 200 ] && ok "flow discovery lists written flows ending $seen" || fail "flow discovery: HTTP $CODE ${BODY:0:200}"
got=$(wait_for 10 healthy health "$SRC_A") && ok "source Cam A reads healthy" || fail "source Cam A reads '$got'"

activate() {
    call POST "/productions/$PROD/activate"
    [ "$CODE" = 200 ] || { fail "activate: HTTP $CODE ${BODY:0:300}"; return 1; }
    got=$(wait_for 45 active status) && ok "production active" || {
        fail "production is '$got'"
        docker logs "openlive-$$" 2>&1 | grep -i -E "error|fail" | tail -5 | cut -c1-400 | sed 's/^/   /'
        docker logs "strom-$$" 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep -E " (ERROR|WARN) " | tail -8 | cut -c1-300 | sed 's/^/   /'
        return 1
    }
}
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
