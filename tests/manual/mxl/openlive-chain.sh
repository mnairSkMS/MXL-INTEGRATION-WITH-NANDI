#!/usr/bin/env bash
# The whole chain on one host, step 5 of the OpenLive / Strom integration (doc/integration/04-nandi-chain.md):
# two Nandi camera channels (input -> mxlTap) -> MXL -> the Strom mixer an OpenLive production generates -> MXL ->
# a Nandi programme channel (MXL input) -> HLS (two renditions), DASH and SRT. Needs Docker, python3, curl, couchdb:3,
# the Nandi test image, the Strom MXL image, an OpenLive image (docker/openlive-mxl/build.sh) and the test licence.
#
#   tests/manual/mxl/openlive-chain.sh [run|sync|flows|cues|switch|mixercues|mixereffects|late]
#       env: SIZE (1280x720), CAM_DELAY_MS (the delay of Strom's MXL inputs, 500), STROM_GPU=1,
#            AFV=1 (switch only) sends AFV_SET for both inputs first, as an operator's screen does, and measures how late the
#            sound follows the picture (150 ms after a cut, 250 to 410 ms before the middle of a fade; R40 was a fault in the check),
#            ENGINE_BUILD=<dir> runs Nandi's engine from a scratch build (docker/build-engine-scratch.sh) instead of the
#            Nandi image's, in all three Nandi containers,
#            KEEP=1 keeps the captures and logs, and the images as for openlive-flow.sh
#
# run: every output carries camera A's picture, picture for picture, and both cameras' sound; ad markers made in the
# programme channel reach HLS and SRT; camera A's channel is killed and restarted; the production is deactivated and
# activated again under the running programme channel.
# sync: camera A flashes and beeps every four seconds and camera B is silent; picture against sound in camera A's flows,
# in the mixer's flows and on the SRT output. (With a flash every second, sound 0.8 s early would read as 0.2 s late.)
# flows: no encode checks; for SECONDS_TO_READ (120) seconds the pictures are counted, side by side, of camera A's flow, the
# mixer's flow, and camera A passed through Strom without the mixer (MXL Input -> MXL Output), once per delay in
# PASS_DELAYS ("500 480"). The pictures are counted as they are read, so the reading can be long.
# cues: only the ad markers, ROUNDS (25) times over in one programme channel.
# switch: what an operator's screen does: CUT, TRANSITION (fade, one second) and SET_PVW with TAKE, sent over the
# controller's WebSocket while the programme's pictures (camera A red, camera B blue) and sound are captured; with AFV
# (audio follows video, an operator's switch per input) the sound must be the camera on air.
# mixercues: both cameras send SCTE-35 of their own and the mixer is cut between them; the programme must carry the cues of the
# camera on air, in their place against the picture (cue_check.py). About 3 minutes.
# mixereffects: the same with a 14 s fade, a fade to black and a picture-in-picture instead of cuts: the incoming camera's cues
# go out from the start of a fade, none while faded to black, the background camera's in a picture-in-picture.
# late: both cameras arrive later than their delay (CAM_OUTPUT=1); a controller, which is what Studio is, must be told which
# camera and what delay to set. With CAM_OUTPUT=0 the cameras are on time and it must be told nothing. About 2 minutes.

[ "${1:-}" = "--inside" ] || { . "$(dirname "${BASH_SOURCE[0]}")/../../../docker/lib/heavy.sh" && heavy_lock "$(basename "$0")"; } || exit 1   # memory ceiling, one heavy job at a time (WORKING-RULES.md)
MODE="${1:-run}"
AFV="${AFV:-}"
NANDI="${NANDI_IMAGE:-utpl/transcoder-test:mxl}"
ENGINE_MOUNT=() ENGINE_BIN=/opt/utpl/bin/transcoder
if [ -n "${ENGINE_BUILD:-}" ]; then
    [ -d "$ENGINE_BUILD" ] || { echo "ENGINE_BUILD $ENGINE_BUILD is not a directory" >&2; exit 1; }
    ENGINE_MOUNT=(-v "$(realpath "$ENGINE_BUILD"):/engine:ro") ENGINE_BIN=/engine/app/transcoder
fi
# in the container: the libraries of a scratch build are found beside it, as in tests/framework/mxl.sh
ENGINE_LIBS='$(find /engine -name "lib*.so" -printf "%h\n" 2> /dev/null | sort -u | tr "\n" ":")'
STROM="${STROM_IMAGE:-strom-mxl:0df2e4b-mxlblocks-mxl1.1.0}"
OPENLIVE="${OPENLIVE_IMAGE:-open-live:31fe60c-mxl}"
COUCH="${COUCHDB_IMAGE:-couchdb:3}"
PORT="${OPENLIVE_PORT:-18090}"
API="http://127.0.0.1:$PORT/api/v1"
SIZE="${SIZE:-1280x720}"
CAM_DELAY_MS="${CAM_DELAY_MS:-500}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
HERE="$ROOT/tests/manual/mxl"
LICENCE="$ROOT/transcoder/license/prod/licenses/offline.lic"
CAM_A=11111111-0000-4000-8000-00000000000a
CAM_B=11111111-0000-4000-8000-00000000000b
AUD_A=11111111-0000-4000-8000-00000000001a
AUD_B=11111111-0000-4000-8000-00000000001b
PGM=11111111-0000-4000-8000-0000000000f0
PGM_AUD=11111111-0000-4000-8000-0000000000f1
CUE_A=11111111-0000-4000-8000-00000000002a
CUE_B=11111111-0000-4000-8000-00000000002b
PGM_CUE=""
CUE_FEED=""
FLOWS_WANTED=4
PIPS=""
if [[ $MODE == mixer* ]]; then PGM_CUE=11111111-0000-4000-8000-0000000000f2 CUE_FEED=1 FLOWS_WANTED=6; fi
[ "$MODE" = mixereffects ] && PIPS=',"num_pips":"1"'
[ "$MODE" = late ] && CAM_OUTPUT="${CAM_OUTPUT:-1}"
NET=chain-mxl-$$
VOL=chain-mxl-$$
OUT=$(mktemp -d "${TMPDIR:-/tmp}/chain-mxl-XXXXXX"); chmod 0777 "$OUT"; mkdir -m 0777 "$OUT/pgm"
CONTAINERS=()
RC=0

fail() { echo "FAIL: $*"; RC=1; }
ok()   { echo "ok:   $*"; }
note() { echo "note: $*"; }

cleanup() {
    [ -n "$OPENLIVE_LOG" ] && docker logs "openlive-$$" > "$OPENLIVE_LOG" 2>&1
    [ -n "$STROM_LOG" ] && docker logs "strom-$$" > "$STROM_LOG" 2>&1
    for c in "${CONTAINERS[@]}"; do
        [ "$KEEP" = 1 ] && docker logs "$c" > "$OUT/$c.log" 2>&1
        docker rm -f -v "$c" > /dev/null 2>&1
    done
    if [ "$KEEP" = 1 ]; then echo "note: captures and logs kept in $OUT"
    else docker run --rm --user 1000:1000 -v "$OUT:/out" --entrypoint sh "$NANDI" -c 'rm -rf /out/*' > /dev/null 2>&1; rmdir "$OUT" 2> /dev/null; fi
    docker volume rm "$VOL" > /dev/null 2>&1
    docker network rm "$NET" > /dev/null 2>&1
}
trap cleanup EXIT

. "$HERE/openlive-lib.sh"
. "$HERE/chain-lib.sh"

for img in "$NANDI" "$STROM" "$OPENLIVE" "$COUCH"; do
    docker image inspect "$img" > /dev/null 2>&1 || { echo "skip: image $img not found"; exit 4; }
done
[ -f "$LICENCE" ] || { echo "skip: $LICENCE not found"; exit 4; }
docker network create "$NET" > /dev/null || exit 1
docker volume create --driver local --opt type=tmpfs --opt device=tmpfs --opt o=size=768m,mode=0777 "$VOL" > /dev/null || exit 1
cp "$HERE/chain_check.py" "$HERE/mxl_writes.py" "$ROOT/tests/framework/schema/db.sql" "$OUT/"

# --- the Nandi camera channels --------------------------------------------------------------------------------------
# One container per camera: a live H.264/AAC source over UDP into a channel whose input is tapped into MXL. A channel
# needs an output for its input to run, so each has a very small one that nobody reads.
chain_sources "$([ "$MODE" = sync ] && echo sync || echo default)"
# A camera's source with cues: a picture of a colour of its own that flashes white every 4 s, and twelve splice_insert events 6 s apart, each sent
# 5 s before its splice (tsp hangs with more than twelve).
cue_source() {  # cue_source <a|b> <first event id> <pts_time of the first splice, s> <cb> <cr>
    local k
    {
        echo '<?xml version="1.0" encoding="UTF-8"?>'
        echo '<tsduck>'
        for ((k = 0; k < 12; k++)); do
            echo "  <splice_information_table><splice_insert splice_event_id=\"$(($2 + k))\" unique_program_id=\"1\" out_of_network=\"true\" pts_time=\"$((($3 + 6 * k) * 90000))\"/></splice_information_table>"
        done
        echo '</tsduck>'
    } > "$OUT/splice-$1.xml"
    docker run --rm --user 1000:1000 -v "$OUT:/work" --entrypoint bash "$NANDI" -c "
        ffmpeg -nostdin -v error -y -f lavfi -i \"color=c=black:s=$SIZE:r=25,format=yuv420p,geq=lum='if(lt(mod(T,4),0.08),235,16)':cb=$4:cr=$5\" \
            -f lavfi -i anullsrc=r=48000:cl=stereo -t 185 -c:v libx264 -preset veryfast -g 25 -b:v 3M -c:a aac -f mpegts /work/plain-$1.ts &&
        tsp --add-input-stuffing 1/10 -I file /work/plain-$1.ts -P pmt --service 1 --add-programinfo-id 0x43554549 --add-pid 500/0x86 \
            -P spliceinject --inject-count 1 --service 1 --start-delay 5000 --files /work/splice-$1.xml --min-bitrate 1024 --wait-first-batch \
            -P filter --negate --pid 0x1FFF -O file /work/cue-$1.ts" > "$OUT/cue-$1.log" 2>&1 || { echo "FAIL: camera $1's cue source could not be made"; tail -5 "$OUT/cue-$1.log"; exit 1; }
}
if [ -n "$CUE_FEED" ]; then
    cue_source a 100 100 128 200
    cue_source b 200 103 200 100
    cp "$HERE/cue_check.py" "$ROOT/tests/framework/scte_events.py" "$OUT/"
    camera_config cam-a $CAM_A $AUD_A $CUE_A
    camera_config cam-b $CAM_B $AUD_B $CUE_B
else
    camera_config cam-a $CAM_A $AUD_A
    camera_config cam-b $CAM_B $AUD_B
fi
CAM_START=$SECONDS
camera a
camera b

# --- the Nandi programme channel ------------------------------------------------------------------------------------
programme_config
capture() {  # capture <name> <seconds> <input url>: copies a piece of an output into /runtime/<name>.ts
    in_pgm "timeout $(($2 + 25)) ffmpeg -nostdin -v error -y -i '$3' -t $2 -map 0:v:0 -map 0:a:0 -c copy /runtime/$1.ts" > "$OUT/$1.capture.log" 2>&1
}
# DASH is not read through ffmpeg's demuxer: reading this live manifest from disk, it went on far past -t (164 MB for
# 20 s). The newest complete 2 s segments the engine wrote are joined to their init segment instead.
capture_dash() {  # capture_dash <name> <seconds>: into /runtime/<name>.mp4
    sleep "$2"
    in_pgm "cd /runtime/dash && v=live_variant_360p_video_0 a=live_variant_360p_audio_1 &&
        n=\$(ls \${v}_segment_*.cmfv | sed -E 's/.*_([0-9]+)\.cmfv/\1/' | sort -n | head -n -1 | tail -n $(($2 / 2))) &&
        { cat \${v}_init.cmfi; for i in \$n; do cat \${v}_segment_\$i.cmfv; done; } > /tmp/v.mp4 &&
        { cat \${a}_init.cmfi; for i in \$n; do cat \${a}_segment_\$i.cmfa; done; } > /tmp/a.mp4 &&
        ffmpeg -nostdin -v error -y -copyts -i /tmp/v.mp4 -copyts -i /tmp/a.mp4 -map 0:v -map 1:a -c copy /runtime/$1.mp4" > "$OUT/$1.capture.log" 2>&1
}
# A player of this manifest works out the newest segment number from the clock, so the numbers must keep up with it.
dash_clock() {
    local drift
    drift=$(in_pgm "cd /runtime/dash && start=\$(grep -oE 'availabilityStartTime=\"[^\"]+' live.mpd | cut -d'\"' -f2) &&
        newest=\$(ls live_variant_360p_video_0_segment_*.cmfv | sed -E 's/.*_([0-9]+)\.cmfv/\1/' | sort -n | tail -1) &&
        echo \$(( (\$(date +%s) - \$(date -d \"\$start\" +%s)) / 2 - newest ))")
    [[ $drift =~ ^-?[0-9]+$ ]] && [ "${drift#-}" -le 3 ] && ok "$1: DASH segment numbers are $drift segment(s) from the manifest's clock" \
        || fail "$1: DASH segment numbers are '$drift' segments from the manifest's clock"
}
judge() {  # judge <what> <picture|sound|lipsync> <captured file>
    local result
    result=$(in_pgm "timeout 120 python3 -I /work/chain_check.py $2 /runtime/$3" 2>&1) && ok "$1 $2: $result" || fail "$1 $2: $result"
}
age() { in_pgm "echo \$((\$(date +%s) - \$(stat -c %Y '$1')))"; }
SRT_URL='srt://127.0.0.1:9093?mode=caller'
# The pictures of a flow as the programme channel's container sees them, so a repeated or lost one can be put to a stage.
capture_flow() {  # capture_flow <name> <seconds> <video flow>
    in_pgm "timeout $(($2 + 25)) gst-launch-1.0 -q mxlsrc domain=/run/mxl video-flow-id=$3 num-buffers=$(($2 * 25)) \
        ! videoconvert ! videoscale ! video/x-raw,format=RGB,width=320,height=180 ! filesink location=/runtime/$1.rgb" > "$OUT/$1.capture.log" 2>&1
}
# every output at once, and the camera's and the mixer's flows: capture_all <tag> <seconds>
capture_all() {
    local hi lo
    hi=$(playlist _720p); lo=$(playlist _360p)
    [ -n "$hi" ] && [ -n "$lo" ] || { fail "$1: no HLS playlists"; in_pgm "ls -R /runtime | head -30"; return 1; }
    capture "$1-hls-hi" "$2" "$hi" &
    local p1=$!
    capture "$1-hls-lo" "$2" "$lo" &
    local p2=$!
    capture_dash "$1-dash" "$2" &
    local p3=$!
    capture "$1-srt" "$2" "$SRT_URL" &
    local p4=$!
    capture_flow "$1-camera" "$2" $CAM_A &
    local p5=$!
    capture_flow "$1-mixer" "$2" $PGM &
    local p6=$!
    [ "$1" = first ] && { sleep $(($2 / 2)); stats; }
    wait $p1 $p2 $p3 $p4 $p5 $p6
}
judge_all() {  # judge_all <tag> <what>
    local o ext
    dash_clock "$2"
    judge "$2 camera A's flow" flow "$1-camera.rgb"
    judge "$2 mixer's flow" flow "$1-mixer.rgb"
    for o in hls-hi hls-lo dash srt; do
        ext=ts; [ $o = dash ] && ext=mp4
        judge "$2 $o" picture "$1-$o.$ext"
        judge "$2 $o" sound "$1-$o.$ext"
    done
}
stats() {
    docker stats --no-stream --format '{{.Name}} {{.CPUPerc}} CPU {{.MemUsage}}' "${CONTAINERS[@]}" \
        | sed "s/-$$//; s| / [0-9.]*[GM]iB||; s/^/note: load: /"
}

# --- OpenLive: cameras as MXL sources, the programme as an MXL output -----------------------------------------------
start_stack
call GET /mxl/flows
for i in $(seq 1 60); do
    call GET /mxl/flows
    n=$(echo "$BODY" | json 'len([f for f in d["flows"] if f["writerActive"]])')
    [ "$n" = $FLOWS_WANTED ] && break
    sleep 0.5
done
[ "$n" = $FLOWS_WANTED ] && ok "OpenLive lists the $FLOWS_WANTED flows of the two camera channels as written" \
    || { fail "flows listed as written: $n"; docker logs "cam-a-$$" 2>&1 | tail -5 | cut -c1-200; exit 1; }
data_of() { [ -z "${1:-}" ] || echo ",\"dataFlowId\":\"$1\""; }
SRC_A=$(create /sources "{\"name\":\"Cam A\",\"streamType\":\"mxl\",\"address\":\"\",\"mxl\":$(flows_of $CAM_A $AUD_A "$(data_of ${CUE_FEED:+$CUE_A}),\"delayMs\":$CAM_DELAY_MS")}") || exit 1
SRC_B=$(create /sources "{\"name\":\"Cam B\",\"streamType\":\"mxl\",\"address\":\"\",\"mxl\":$(flows_of $CAM_B $AUD_B "$(data_of ${CUE_FEED:+$CUE_B}),\"delayMs\":$CAM_DELAY_MS")}") || exit 1
# A data flow is a flow of its own: one that repeats the video's id must be refused.
call POST /sources "{\"name\":\"Cues\",\"streamType\":\"mxl\",\"address\":\"\",\"mxl\":$(flows_of $CAM_A $AUD_A "$(data_of $CAM_A)")}"
[ "$CODE" = 400 ] && [[ $BODY == *dataFlowId* ]] && ok "an MXL source whose data flow is its video flow is refused (400)" \
    || fail "an MXL source whose data flow is its video flow: HTTP $CODE ${BODY:0:200}"
OUTPUT=$(create /outputs "{\"name\":\"MXL PGM\",\"outputType\":\"mxl\",\"mxl\":$(flows_of $PGM $PGM_AUD "$(data_of $PGM_CUE)")}") || exit 1
PROD=$(create /productions '{"name":"chain"}') || exit 1
call PATCH "/productions/$PROD" "{\"values\":{\"pgm_resolution\":\"$SIZE\",\"pgm_framerate\":\"25/1\"$PIPS}}"
[ "$CODE" = 200 ] || fail "production values: HTTP $CODE ${BODY:0:200}"
create "/productions/$PROD/sources" "{\"sourceId\":\"$SRC_A\",\"mixerInput\":\"video_in_0\"}" > /dev/null || exit 1
create "/productions/$PROD/sources" "{\"sourceId\":\"$SRC_B\",\"mixerInput\":\"video_in_1\"}" > /dev/null || exit 1
create "/productions/$PROD/outputs" "{\"outputId\":\"$OUTPUT\"}" > /dev/null || exit 1
activate || exit 1
got=$(wait_for 15 healthy output_status) && ok "the MXL programme reads healthy" || fail "the MXL programme reads '$got'"

programme
for i in $(seq 1 60); do [ -n "$(playlist _720p)" ] && in_pgm 'test -s /runtime/dash/live.mpd' && break; sleep 1; done
sleep 12
in_pgm 'pgrep -x transcoder > /dev/null' || { fail "the programme channel is not running"; in_pgm 'tail -20 /runtime/engine.log'; exit 1; }

# A Strom flow of its own, beside the one OpenLive made: camera A through MXL Input straight to MXL Output.
passthrough() {  # passthrough <delay ms> <video flow to write>
    local id out
    id=$(cat /proc/sys/kernel/random/uuid)
    out=$(docker exec "couch-$$" curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' http://strom:8080/api/flows -d "{
        \"id\":\"$id\",\"name\":\"pass-$1\",\"elements\":[],\"blocks\":[
          {\"id\":\"in\",\"block_definition_id\":\"builtin.mxl_input\",\"position\":{\"x\":0,\"y\":0},
           \"properties\":{\"mode\":\"video\",\"video_flow_id\":\"$CAM_A\",\"delay_ms\":$1}},
          {\"id\":\"out\",\"block_definition_id\":\"builtin.mxl_output\",\"position\":{\"x\":0,\"y\":0},
           \"properties\":{\"mode\":\"video\",\"video_flow_id\":\"$2\"}}],
        \"links\":[{\"from\":\"in:video_out\",\"to\":\"out:video_in\"}]}")
    [ "${out:0:1}" = 2 ] || { fail "passthrough flow: HTTP $out"; return 1; }
    out=$(docker exec "couch-$$" curl -s -o /dev/null -w '%{http_code}' -X POST "http://strom:8080/api/flows/$id/start")
    [ "${out:0:1}" = 2 ] || fail "passthrough flow start: HTTP $out"
}
count_flow() {  # count_flow <what> <seconds> <video flow>: judged as it is read
    local result
    result=$(in_pgm "set -o pipefail; timeout $(($2 + 60)) gst-launch-1.0 -q mxlsrc domain=/run/mxl video-flow-id=$3 num-buffers=$(($2 * 25)) \
        ! videoconvert ! videoscale ! video/x-raw,format=RGB,width=320,height=180 ! fdsink fd=3 3>&1 1>&2 \
        | python3 -I /work/chain_check.py flow -" 2>&1) && ok "$1: $result" || { fail "$1: $result"; return 1; }
}
event() {  # event <seconds from now> <type> <details>
    # the engine reads the same database, so the insert waits for a lock instead of failing on it
    in_pgm "sqlite3 -cmd '.timeout 5000' /runtime/events.sqlite \"INSERT INTO events(type, time, details, creation_time, read_time) VALUES('$2', '\$(date -u '+%Y-%m-%d %H:%M:%S.%N' -d '+$1 seconds')Z', '$3', '\$(date -u '+%Y-%m-%d %H:%M:%S.%N' -d '-30 seconds')Z', NULL);\"" || fail "event $2 could not be put into the programme channel's database"
}
# A splice out and back, scheduled in the programme channel: sets out_marks and in_marks (HLS playlists that showed
# CUE-OUT, CUE-IN) and sections (splice_insert sections of this event on the SRT output).
cue_round() {  # cue_round <splice event id>
    local cap
    in_pgm "timeout 60 tsp -I srt --caller 127.0.0.1:9093 -P until --seconds 24 -O file /runtime/cues.ts" > "$OUT/cues.log" 2>&1 &
    cap=$!
    event 8 scte35_spliceinsert "{\\\"scte35_spliceinsert\\\":{\\\"splice_event_id\\\":$1,\\\"duration\\\":8000,\\\"auto_return\\\":false}}"
    event 16 scte35_returntonetwork "{\\\"scte35_returntonetwork\\\":{\\\"splice_event_id\\\":$1}}"
    # The playlists roll, so they are looked at while the break is in them. One rendition can place its marker a few
    # seconds after the other, so each is waited for.
    marked() { in_pgm "grep -l -E '$1' /runtime/hls/*.m3u8 | wc -l"; }
    sleep 8
    out_marks=$(wait_for 10 2 marked CUE-OUT)
    in_marks=$(wait_for 12 2 marked CUE-IN)
    wait $cap
    sections=$(in_pgm "tstables /runtime/cues.ts --pid 500 --tid 0xFC 2> /dev/null | grep -c 'Splice event id: .*($1)'")
}

if [ "$MODE" = cues ]; then
    rounds=${ROUNDS:-25}
    failed=0
    for i in $(seq 1 "$rounds"); do
        id=$((700 + i))
        cue_round $id
        if [ "$out_marks" = 2 ] && [ "$in_marks" = 2 ] && [ "${sections:-0}" -ge 2 ]; then
            echo "ok:   round $i"
        else
            failed=$((failed + 1))
            fail "round $i (event $id): CUE-OUT in $out_marks, CUE-IN in $in_marks of 2 playlists, $sections sections on SRT"
            in_pgm "grep -E 'splice_event_id=$id |Event id: .*eventId: $id,|MISSED|database|locked' /runtime/engine.log | tail -12 | cut -c1-400; sqlite3 /runtime/events.sqlite 'SELECT id, type, time, read_time FROM events ORDER BY id DESC LIMIT 3'" | sed 's/^/   /'
        fi
        # until the playlists have rolled past this break
        sleep 14
    done
    [ "$failed" = 0 ] && ok "ad markers: $rounds of $rounds rounds complete" || fail "ad markers: $failed of $rounds rounds failed"
    exit $RC
fi

if [ "$MODE" = flows ]; then
    seconds=${SECONDS_TO_READ:-120}
    delays=${PASS_DELAYS-500 480}
    n=2
    for d in $delays; do passthrough "$d" "11111111-0000-4000-8000-0000000000f$n"; n=$((n + 1)); done
    sleep 5
    stats
    readers=()
    count_flow "camera A's channel" "$seconds" $CAM_A & readers+=($!)
    count_flow "the mixer" "$seconds" $PGM & readers+=($!)
    n=2
    for d in $delays; do
        count_flow "no mixer, input delay $d ms" "$seconds" "11111111-0000-4000-8000-0000000000f$n" & readers+=($!)
        n=$((n + 1))
    done
    # and what each writer does slot by slot, which a reader that has fallen into a hole cannot show
    writes="camera=$CAM_A mixer=$PGM"
    n=2
    for d in $delays; do writes+=" no-mixer-$d=11111111-0000-4000-8000-0000000000f$n"; n=$((n + 1)); done
    in_pgm "timeout $((seconds + 30)) python3 -I /work/mxl_writes.py $seconds /run/mxl $writes" > "$OUT/writes.txt" 2>&1 || RC=1
    sed 's/^/note: writes: /' "$OUT/writes.txt"
    for r in "${readers[@]}"; do wait "$r" || RC=1; done
    exit $RC
fi

# Sound against picture as a pair of flows holds them: both read in one pipeline, so on one clock.
flow_sync() {  # flow_sync <name> <seconds> <video flow> <audio flow>
    in_pgm "timeout $2 gst-launch-1.0 -m mxlsrc domain=/run/mxl video-flow-id=$3 ! videoconvert ! videoscale \
        ! video/x-raw,width=160,height=90 ! videoanalyse message=true ! fakesink sync=false \
        mxlsrc domain=/run/mxl audio-flow-id=$4 ! audioconvert ! level interval=1000000 post-messages=true ! fakesink sync=false \
        > /runtime/$1.log 2>&1" || true
}
if [ "$MODE" = sync ]; then
    stats
    flow_sync camera 30 $CAM_A $AUD_A &
    p1=$!
    flow_sync mixer 30 $PGM $PGM_AUD &
    p2=$!
    capture sync 28 "$SRT_URL"
    wait $p1 $p2
    judge "camera A's flows" flowsync camera.log
    judge "the mixer's flows" flowsync mixer.log
    judge "two engines and the mixer, SRT output" lipsync sync.ts
    exit $RC
fi

# What an operator's screen sends over the controller's WebSocket (node 22's own client, run in the OpenLive container).
controller() {  # controller <json list of [milliseconds after the connection, message]>; the log is $OUT/controller.log
    docker exec -i -e PROD="$PROD" -e SEQ="$1" "openlive-$$" node - > "$OUT/controller.log" 2>&1 <<'JS'
const seq = JSON.parse(process.env.SEQ);
const ws = new WebSocket(`ws://127.0.0.1:3000/ws/productions/${process.env.PROD}/controller`);
const t0 = Date.now();
const log = (s) => console.log(`${((Date.now() - t0) / 1000).toFixed(2)} ${s}`);
let started = false;
ws.onmessage = (e) => {
  const m = JSON.parse(e.data);
  if (m.type === 'SNAPSHOT_END' && !started) {
    started = true;
    log('connected');
    for (const [after, msg] of seq) setTimeout(() => { log(`send ${msg.type} ${msg.mixerInput || ''} ${msg.transitionType || ''}`); ws.send(JSON.stringify(msg)); }, after);
    setTimeout(() => { ws.close(); process.exit(0); }, Math.max(...seq.map((s) => s[0])) + 3000);
  } else if (['ACK', 'SWITCH_REJECTED', 'ERROR'].includes(m.type)) log(`${m.type} ${JSON.stringify(m).slice(0, 200)}`);
};
ws.onerror = (e) => { log(`error ${e.message || ''}`); process.exit(2); };
setTimeout(() => { if (!started) { log('no snapshot'); process.exit(3); } }, 60000);
JS
}
if [ "$MODE" = switch ]; then
    msg_cut()  { echo "[$1,{\"type\":\"CUT\",\"mixerInput\":\"$2\",\"cmdId\":\"c$1\"}]"; }
    msg_fade() { echo "[$1,{\"type\":\"TRANSITION\",\"mixerInput\":\"$2\",\"transitionType\":\"fade\",\"durationMs\":1000,\"cmdId\":\"t$1\"}]"; }
    afv() { echo "[$1,{\"type\":\"AFV_SET\",\"mixerInput\":\"$2\",\"enabled\":true,\"cmdId\":\"a$1\"}]"; }
    SEQ="[${AFV:+$(afv 300 video_in_0),$(afv 500 video_in_1),}$(msg_cut 4000 video_in_1),$(msg_cut 9000 video_in_0),$(msg_fade 14000 video_in_1),$(msg_fade 19000 video_in_0),
        [24000,{\"type\":\"SET_PVW\",\"mixerInput\":\"video_in_1\",\"cmdId\":\"p24\"}],
        [25000,{\"type\":\"TAKE\",\"transitionType\":\"fade\",\"durationMs\":1000,\"cmdId\":\"k25\"}],$(msg_cut 30000 video_in_0)]"
    stats
    capture_flow switch 40 $PGM &
    p1=$!
    capture switchsrt 40 "$SRT_URL" &
    p2=$!
    sleep 3
    controller "$SEQ"
    wait $p1 $p2
    sed "s/^/note: controller: /" "$OUT/controller.log"
    judge "the programme's flow under CUT and AUTO" "switch" "switch.rgb 3 3"
    if [ -n "$AFV" ]; then judge "the SRT output's sound against the picture, audio-follows-video on," followlag "switchsrt.ts"
    else in_pgm "timeout 60 python3 -I /work/chain_check.py tones /runtime/switchsrt.ts" 2>&1 | sed 's/^/note: SRT output, /'; fi
    judge "the SRT output through the switches" switch "switchsrt.ts 3 3"
    exit $RC
fi

if [ "$MODE" = late ]; then
    # Strom repeats its warning every 30 s, so 40 s of a controller hears it at least once.
    controller '[[40000,{"type":"SET_PVW","mixerInput":"video_in_1","cmdId":"late"}]]' || fail "the controller did not connect"
    grep ' ERROR ' "$OUT/controller.log" | sed "s/^/note: controller: /"
    for cam in "Cam A" "Cam B"; do
        told=$(grep -c " ERROR .*$cam is arriving late" "$OUT/controller.log")
        if [ "$CAM_OUTPUT" = 1 ]; then [ "$told" -ge 1 ] && ok "late: the controller was told about $cam" || fail "late: the controller was not told about $cam"
        else [ "$told" = 0 ] && ok "on time: nothing about $cam" || fail "on time: the controller was told $cam is late ($told times)"; fi
    done
    exit $RC
fi

if [[ $MODE == mixer* ]]; then
    # Times are seconds of the cameras' sources (they started with the camera containers). Camera A's splices are near 98.6 + 6k,
    # camera B's 3 s later.
    # at <ms of the sources> <controller message without cmdId>
    at() { echo "[$(($1 - 90000)),{$2,\"cmdId\":\"m$1\"}]"; }
    cut_to() { at $1 "\"type\":\"CUT\",\"mixerInput\":\"video_in_$2\""; }
    if [ "$MODE" = mixercues ]; then
        scenario=cuts
        # A on air, twice left for 2 s while a cue of it is pending; then a few cuts 3.9 s apart or more; then B alone.
        SEQ="[$(cut_to 107000 1),$(cut_to 109000 0),$(cut_to 119000 1),$(cut_to 121000 0),$(cut_to 127000 1),$(cut_to 130900 0),$(cut_to 134800 1),$(cut_to 138700 0),$(cut_to 142600 1)]"
    else
        scenario=effects
        # a 14 s fade to B; 14 s faded to black; back to A, then A with B inset
        SEQ="[$(at 100000 '"type":"TRANSITION","mixerInput":"video_in_1","transitionType":"fade","durationMs":14000'),
            $(at 118000 '"type":"FTB","active":true,"durationMs":200'),$(at 132000 '"type":"FTB","active":false,"durationMs":200'),
            $(cut_to 133000 0),
            $(at 134000 '"type":"SET_PIP","pip":0,"bg":0,"zones":[{"rect":{"x":0.6,"y":0.6,"w":0.35,"h":0.35},"capacity":1,"sources":[1]}]'),
            $(at 135000 '"type":"TAKE","pip":0,"transitionType":"cut"')]"
    fi
    late=$((SECONDS - CAM_START - 90))
    [ $late -le 1 ] || { fail "the chain took too long to start: ${late} s past the first cut's time"; exit 1; }
    [ $late -ge 0 ] || sleep $((-late))
    stats
    in_pgm "timeout 130 tsp -I srt --caller 127.0.0.1:9093 -P until --seconds 85 -O file /runtime/mixcues.ts" > "$OUT/mixcues.log" 2>&1 &
    p1=$!
    controller "$SEQ"
    wait $p1
    sed "s/^/note: controller: /" "$OUT/controller.log"
    # the engine's log reaches the file in blocks: it is whole only once the engine has ended
    in_pgm 'pkill -INT -x transcoder'
    timeout 60 docker wait "programme-$$" > /dev/null || fail "the programme channel did not stop"
    docker run --rm --user 1000:1000 -v "$OUT:/work:ro" --entrypoint python3 "$NANDI" -I /work/cue_check.py /work/cue-a.ts /work/cue-b.ts \
        /work/pgm/mixcues.ts /work/pgm/engine.log $scenario > "$OUT/cue-check.txt" 2>&1 || RC=1
    cat "$OUT/cue-check.txt"
    exit $RC
fi

capture_all first 20
judge_all first "first"
master=$(in_pgm "grep -l EXT-X-STREAM-INF /runtime/hls/*.m3u8 | head -1")
variants=$(in_pgm "grep -c EXT-X-STREAM-INF '$master'")
[ "$variants" = 2 ] && ok "HLS multivariant playlist with 2 renditions" || fail "HLS multivariant playlist: '$variants' renditions"

# --- ad markers made in the programme channel -----------------------------------------------------------------------
cue_round 700
[ "$out_marks" = 2 ] && [ "$in_marks" = 2 ] && ok "ad markers: CUE-OUT and CUE-IN in both HLS renditions" \
    || fail "ad markers: CUE-OUT in $out_marks and CUE-IN in $in_marks of 2 HLS playlists"
[ "${sections:-0}" -ge 2 ] && ok "ad markers: $sections splice_insert sections on PID 500 of the SRT output" \
    || fail "ad markers: ${sections:-0} splice_insert sections on the SRT output"

# --- camera A's channel dies and comes back -------------------------------------------------------------------------
docker kill "cam-a-$$" > /dev/null
got=$(wait_for 10 down health "$SRC_A") && ok "camera A's channel killed: the source reads down" || fail "dead camera reads '$got'"
sleep 6
hi=$(playlist _720p); newest=$(age "$hi")
[ "$newest" -le 5 ] && ok "the programme channel keeps writing HLS without camera A (playlist ${newest} s old)" || fail "HLS playlist is ${newest} s old without camera A"
docker rm "cam-a-$$" > /dev/null
camera a
got=$(wait_for 20 healthy health "$SRC_A") && ok "camera A restarted: healthy" || fail "restarted camera reads '$got'"
sleep 20
capture_all back 8
judge_all back "after camera A returned,"

# --- the production stops and starts under the running programme channel --------------------------------------------
call POST "/productions/$PROD/deactivate"
[ "$CODE" = 200 ] && ok "deactivated" || fail "deactivate: HTTP $CODE ${BODY:0:200}"
sleep 8
hi=$(playlist _720p); note "HLS playlist ${hi##*/} is $(age "$hi") s old with the production off"
activate || exit 1
sleep 30
in_pgm 'pgrep -x transcoder > /dev/null' && ok "the programme channel ran through the whole test" || fail "the programme channel stopped"
capture_all again 8
judge_all again "after reactivation,"

note "programme channel log:"
in_pgm "grep -E -i 'delay|late|reattach|no buffers|restart' /runtime/engine.log | cut -c1-220 | sed -E 's/^\[[^]]*\] \[[^]]*\] \[[^]]*\] \[[^]]*\] : //' | sort | uniq -c | sort -rn | head -12"
exit $RC
