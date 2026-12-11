#!/usr/bin/env bash
# The whole chain on one host, left running so that it can be shown through OpenLive Studio: two Nandi camera channels (a test
# pattern with a clock, and colour bars) -> MXL -> the Strom mixer an OpenLive production generates -> MXL -> a Nandi programme
# channel (MXL input) -> HLS (two renditions), DASH and SRT. The stack of tests/manual/mxl/openlive-chain.sh, kept up and with the
# programme channel's outputs reachable from the host. Stop it with Ctrl-C.
#
#   tests/manual/mxl/demo-stack.sh
#       env: SIZE (1280x720), CAM_DELAY_MS (500), STROM_GPU=1, OPENLIVE_PORT (18090), HLS_PORT (8088), SRT_PORT (9093),
#            PRECREATE=1 makes the sources, the output and the production in OpenLive, so that Studio only has to activate it,
#            SOURCES (demo) the cameras' pictures, see chain_sources in chain-lib.sh; rehearse.sh asks for `watch`,
#            CUES=1 carries SCTE-35 from the cameras through the mixer (needs Nandi, Strom and OpenLive images with cue data; the test
#            sources themselves send no cues),
#            ENGINE_BUILD=<dir> runs the engine of a scratch build (docker/build-engine-scratch.sh) in the Nandi containers,
#            the images as for openlive-chain.sh
#
# Then, from the Studio checkout (branch mxl-sources-outputs), after `pnpm install`:
#   OPEN_LIVE_URL=http://127.0.0.1:18090 pnpm exec vite --port 5173
# and open http://localhost:5173/setup (`localhost`, not 127.0.0.1: OpenLive allows that origin only). The script prints the flow
# ids to put into Studio's MXL sources and into the MXL output; the programme channel starts when the production is active.

. "$(dirname "${BASH_SOURCE[0]}")/../../../docker/lib/heavy.sh"   # memory ceiling for docker run (WORKING-RULES.md); a stack, not a job: no lock
NANDI="${NANDI_IMAGE:-utpl/transcoder-test:mxl}"
STROM="${STROM_IMAGE:-strom-mxl:0df2e4b-mxlblocks-mxl1.1.0}"
OPENLIVE="${OPENLIVE_IMAGE:-open-live:31fe60c-mxl}"
COUCH="${COUCHDB_IMAGE:-couchdb:3}"
PORT="${OPENLIVE_PORT:-18090}"
HLS_PORT="${HLS_PORT:-8088}"
SRT_PORT="${SRT_PORT:-9093}"
API="http://127.0.0.1:$PORT/api/v1"
SIZE="${SIZE:-1280x720}"
CAM_DELAY_MS="${CAM_DELAY_MS:-500}"
STROM_GPU="${STROM_GPU:-}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
HERE="$ROOT/tests/manual/mxl"
LICENCE="$ROOT/transcoder/license/prod/licenses/offline.lic"
CAM_A=11111111-0000-4000-8000-00000000000a
CAM_B=11111111-0000-4000-8000-00000000000b
AUD_A=11111111-0000-4000-8000-00000000001a
AUD_B=11111111-0000-4000-8000-00000000001b
PGM=11111111-0000-4000-8000-0000000000f0
PGM_AUD=11111111-0000-4000-8000-0000000000f1
CUE_A="" CUE_B="" PGM_CUE="" FLOWS_WANTED=4
if [ "${CUES:-0}" = 1 ]; then
    CUE_A=11111111-0000-4000-8000-00000000002a
    CUE_B=11111111-0000-4000-8000-00000000002b
    PGM_CUE=11111111-0000-4000-8000-0000000000f2
    FLOWS_WANTED=6
fi
data_of() { [ -z "${1:-}" ] || echo ",\"dataFlowId\":\"$1\""; }   # data_of <data flow id or nothing>
ENGINE_MOUNT=() ENGINE_BIN=/opt/utpl/bin/transcoder
if [ -n "${ENGINE_BUILD:-}" ]; then
    [ -d "$ENGINE_BUILD" ] || { echo "ENGINE_BUILD $ENGINE_BUILD is not a directory" >&2; exit 1; }
    ENGINE_MOUNT=(-v "$(realpath "$ENGINE_BUILD"):/engine:ro") ENGINE_BIN=/engine/app/transcoder
fi
ENGINE_LIBS='$(find /engine -name "lib*.so" -printf "%h\n" 2> /dev/null | sort -u | tr "\n" ":")'
NET=demo-mxl-$$
VOL=demo-mxl-$$
OUT=$(mktemp -d "${TMPDIR:-/tmp}/demo-mxl-XXXXXX"); chmod 0777 "$OUT"; mkdir -m 0777 "$OUT/pgm"
CONTAINERS=()
PROGRAMME_ARGS=(-p "127.0.0.1:$HLS_PORT:8088" -p "127.0.0.1:$SRT_PORT:$SRT_PORT/udp")
SRT_BIND=0.0.0.0

fail() { echo "FAIL: $*"; }
ok()   { echo "ok:   $*"; }
note() { echo "note: $*"; }

cleanup() {
    for c in "${CONTAINERS[@]}"; do docker rm -f -v "$c" > /dev/null 2>&1; done
    docker run --rm --user 1000:1000 -v "$OUT:/out" --entrypoint sh "$NANDI" -c 'rm -rf /out/*' > /dev/null 2>&1; rmdir "$OUT" 2> /dev/null
    docker volume rm "$VOL" > /dev/null 2>&1
    docker network rm "$NET" > /dev/null 2>&1
    echo "stopped"
}
trap cleanup EXIT
trap 'exit 0' INT TERM

. "$HERE/openlive-lib.sh"
. "$HERE/chain-lib.sh"

for img in "$NANDI" "$STROM" "$OPENLIVE" "$COUCH"; do
    docker image inspect "$img" > /dev/null 2>&1 || { echo "skip: image $img not found"; exit 4; }
done
[ -f "$LICENCE" ] || { echo "skip: $LICENCE not found"; exit 4; }
docker network create "$NET" > /dev/null || exit 1
docker volume create --driver local --opt type=tmpfs --opt device=tmpfs --opt o=size=768m,mode=0777 "$VOL" > /dev/null || exit 1
cp "$ROOT/tests/framework/schema/db.sql" "$OUT/"

chain_sources "${SOURCES:-demo}"
camera_config cam-a $CAM_A $AUD_A $CUE_A
camera_config cam-b $CAM_B $AUD_B $CUE_B
camera a
camera b
programme_config
start_stack
for i in $(seq 1 60); do
    call GET /mxl/flows
    n=$(echo "$BODY" | json 'len([f for f in d["flows"] if f["writerActive"]])')
    [ "$n" = "$FLOWS_WANTED" ] && break
    sleep 0.5
done
[ "$n" = "$FLOWS_WANTED" ] && ok "the $FLOWS_WANTED flows of the two camera channels are written" || { fail "flows written: $n"; exit 1; }

if [ "${PRECREATE:-0}" = 1 ]; then
    SRC_A=$(create /sources "{\"name\":\"Cam A\",\"streamType\":\"mxl\",\"address\":\"\",\"mxl\":$(flows_of $CAM_A $AUD_A ",\"delayMs\":$CAM_DELAY_MS$(data_of $CUE_A)")}") || exit 1
    SRC_B=$(create /sources "{\"name\":\"Cam B\",\"streamType\":\"mxl\",\"address\":\"\",\"mxl\":$(flows_of $CAM_B $AUD_B ",\"delayMs\":$CAM_DELAY_MS$(data_of $CUE_B)")}") || exit 1
    OUTPUT=$(create /outputs "{\"name\":\"MXL PGM\",\"outputType\":\"mxl\",\"mxl\":$(flows_of $PGM $PGM_AUD "$(data_of $PGM_CUE)")}") || exit 1
    PROD=$(create /productions '{"name":"demo"}') || exit 1
    call PATCH "/productions/$PROD" "{\"values\":{\"pgm_resolution\":\"$SIZE\",\"pgm_framerate\":\"25/1\"}}"
    create "/productions/$PROD/sources" "{\"sourceId\":\"$SRC_A\",\"mixerInput\":\"video_in_0\"}" > /dev/null || exit 1
    create "/productions/$PROD/sources" "{\"sourceId\":\"$SRC_B\",\"mixerInput\":\"video_in_1\"}" > /dev/null || exit 1
    create "/productions/$PROD/outputs" "{\"outputId\":\"$OUTPUT\"}" > /dev/null || exit 1
    ok "production 'demo' made with Cam A, Cam B and the MXL output; activate it in Studio (or: curl -X POST $API/productions/$PROD/activate)"
fi

cat <<TXT

OpenLive:  $API      Studio:  OPEN_LIVE_URL=http://127.0.0.1:$PORT pnpm exec vite --port 5173   ->  http://localhost:5173/setup

Flows to use in Studio (New Source, type MXL; delay $CAM_DELAY_MS ms):
  Cam A  video $CAM_A   audio $AUD_A
  Cam B  video $CAM_B   audio $AUD_B
Flows for the programme (New Output, type MXL; type these ids, do not press New id):
  video $PGM   audio $PGM_AUD${PGM_CUE:+
Cue data flows (SCTE-35):  Cam A $CUE_A   Cam B $CUE_B   programme $PGM_CUE}
Mixer inputs: Cam A video_in_0, Cam B video_in_1.  The programme channel starts when the production is active, and then serves
  HLS   http://127.0.0.1:$HLS_PORT/hls/   (the .m3u8 files; the 720p and 360p renditions)
  DASH  http://127.0.0.1:$HLS_PORT/dash/live.mpd
  SRT   srt://127.0.0.1:$SRT_PORT?mode=caller          e.g.  ffplay 'srt://127.0.0.1:$SRT_PORT?mode=caller'
TXT

# the programme channel starts once the programme flow has a writer, and then stays up for the rest of the run
started=
while true; do
    if [ -z "$started" ]; then
        call GET /mxl/flows
        w=$(echo "$BODY" | json "len([f for f in d['flows'] if f['id'] == '$PGM' and f['writerActive']])")
        if [ "$w" = 1 ]; then
            programme
            docker exec -d "programme-$$" python3 -m http.server 8088 --directory /runtime > /dev/null 2>&1
            started=1
            ok "the programme flow has a writer: the programme channel is up"
            for i in $(seq 1 60); do [ -n "$(playlist _720p)" ] && in_pgm 'test -s /runtime/dash/live.mpd' && break; sleep 1; done
            ok "HLS master: $(in_pgm "grep -l EXT-X-STREAM-INF /runtime/hls/*.m3u8 | head -1" | sed "s|/runtime|http://127.0.0.1:$HLS_PORT|")"
        fi
    fi
    sleep 3
done
