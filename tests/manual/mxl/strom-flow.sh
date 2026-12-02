#!/usr/bin/env bash
# A Strom flow over MXL, through Strom's own API: two camera writers (Nandi image) -> two MXL Inputs -> the vision
# mixer and the audio mixer -> MXL Output -> a reader (Nandi image). Step 2 of the OpenLive / Strom integration
# (doc/integration/02-strom-blocks.md). Needs Docker, both images, python3, and for the GPU path the NVIDIA runtime.
#
#   tests/manual/mxl/strom-flow.sh [cpu|gpu] [pgm input 0|1]
#       images: NANDI_IMAGE (utpl/transcoder-test:mxl), STROM_IMAGE (strom-mxl:0df2e4b-mxlblocks-mxl1.1.0)
#
# Camera A is solid red with a 440 Hz tone on its left channel (-12 dBFS), camera B solid blue with a 1000 Hz tone on
# its right channel (-6 dBFS): 1280x720 at 25 fps v210, and 48 kHz Float32 stereo. Checks:
#   1. the programme flow carries 1280x720 v210 frames at the mixer's rate;
#   2. the programme shows the camera the mixer starts on (initial_pgm_input), by its colour;
#   3. the programme audio is 48 kHz Float32 stereo with both tones, each on its own channel at its own level, and
#      without a gap or a jump in any sample;
#   4. camera A's writer is killed and started again: the programme keeps running (camera B's tone unbroken, camera A's
#      channel silent, then back), and Strom logs the loss and the return of both flows (MXL Input's watchdog);
#   5. Strom's CPU while it runs (printed, not judged).

[ "${1:-}" = "--inside" ] || { . "$(dirname "${BASH_SOURCE[0]}")/../../../docker/lib/heavy.sh" && heavy_lock "$(basename "$0")"; } || exit 1   # memory ceiling, one heavy job at a time (WORKING-RULES.md)
PATH_KIND="${1:-cpu}"
PGM_INPUT="${2:-0}"
NANDI="${NANDI_IMAGE:-utpl/transcoder-test:mxl}"
STROM="${STROM_IMAGE:-strom-mxl:0df2e4b-mxlblocks-mxl1.1.0}"
PORT="${STROM_PORT:-18080}"
API="http://127.0.0.1:$PORT/api"
CAM_A=11111111-0000-4000-8000-00000000000a
CAM_B=11111111-0000-4000-8000-00000000000b
PGM=11111111-0000-4000-8000-0000000000f0
AUD_A=11111111-0000-4000-8000-00000000001a
AUD_B=11111111-0000-4000-8000-00000000001b
PGM_AUD=11111111-0000-4000-8000-0000000000f1
FLOW_ID=$(cat /proc/sys/kernel/random/uuid)
VOL=mxl-strom-flow-$$
OUT=$(mktemp -d "${TMPDIR:-/tmp}/mxl-strom-flow-XXXXXX"); chmod 0777 "$OUT"
STROM_C=strom-flow-$$
CONTAINERS=()
RC=0

fail() { echo "FAIL: $*"; RC=1; }
ok()   { echo "ok:   $*"; }
note() { echo "note: $*"; }

cleanup() {
    # STROM_LOG=<file> keeps Strom's log.
    [ -n "$STROM_LOG" ] && docker logs "$STROM_C" > "$STROM_LOG" 2>&1
    for c in "${CONTAINERS[@]}"; do docker rm -f "$c" > /dev/null 2>&1; done
    docker run --rm -v "$OUT:/out" --entrypoint sh "$NANDI" -c 'rm -rf /out/*' > /dev/null 2>&1
    rmdir "$OUT" 2> /dev/null
    docker volume rm "$VOL" > /dev/null 2>&1
}
trap cleanup EXIT

for img in "$NANDI" "$STROM"; do
    docker image inspect "$img" > /dev/null 2>&1 || { echo "skip: image $img not found"; exit 4; }
done
docker volume create --driver local --opt type=tmpfs --opt device=tmpfs --opt o=size=512m,mode=0777 "$VOL" > /dev/null || exit 1

. "$(dirname "${BASH_SOURCE[0]}")/flow-lib.sh"
camera_a
camera_b

GPU_ARGS=()
OUTPUT_FORMAT="${OUTPUT_FORMAT-v210}"   # the CPU compositor can emit v210 itself; the GPU path ignores it (RGBA in GL memory)
if [ "$PATH_KIND" = gpu ]; then GPU_ARGS=(--gpus all); OUTPUT_FORMAT=""; fi
docker run -d --name "$STROM_C" "${GPU_ARGS[@]}" -e GST_DEBUG="${STROM_GST_DEBUG:-}" -p "127.0.0.1:$PORT:8080" -v "$VOL:/run/mxl" "$STROM" > /dev/null || exit 1
CONTAINERS+=("$STROM_C")
for i in $(seq 1 60); do curl -sf "$API/version" > /dev/null && break; sleep 0.5; done
curl -sf "$API/version" > /dev/null || { fail "Strom did not come up"; docker logs "$STROM_C" 2>&1 | tail -5; exit 1; }

blocks=$(curl -s "$API/blocks" | grep -o -E '"builtin\.mxl_(input|output)"' | sort -u | tr '\n' ' ')
[ "$blocks" = '"builtin.mxl_input" "builtin.mxl_output" ' ] && ok "Strom lists the MXL blocks" || fail "Strom lists: '$blocks'"

block() {  # block <id> <definition> <json properties>
    printf '{"id":"%s","block_definition_id":"%s","properties":%s,"position":{"x":0,"y":0}}' "$1" "$2" "$3"
}
FLOW=$(cat <<EOF
{"id":"$FLOW_ID","name":"mxl-step2-$PATH_KIND","elements":[],
 "blocks":[
  $(block cam_a builtin.mxl_input "{\"mode\":\"audio_video\",\"video_flow_id\":\"$CAM_A\",\"audio_flow_id\":\"$AUD_A\",\"delay_ms\":200}"),
  $(block cam_b builtin.mxl_input "{\"mode\":\"audio_video\",\"video_flow_id\":\"$CAM_B\",\"audio_flow_id\":\"$AUD_B\",\"delay_ms\":200}"),
  $(block am builtin.mixer "{\"num_channels\":2}"),
  $(block vm builtin.vision_mixer "{\"num_inputs\":2,\"compositor_preference\":\"$PATH_KIND\",\"pgm_resolution\":\"1280x720\",\"pgm_framerate\":\"25/1\",\"initial_pgm_input\":$PGM_INPUT,\"output_format\":\"$OUTPUT_FORMAT\"}"),
  $(block pgm builtin.mxl_output "{\"mode\":\"audio_video\",\"video_flow_id\":\"$PGM\",\"audio_flow_id\":\"$PGM_AUD\",\"label\":\"Strom PGM\"}")
 ],
 "links":[
  {"from":"cam_a:video_out","to":"vm:video_in_0"},
  {"from":"cam_b:video_out","to":"vm:video_in_1"},
  {"from":"vm:pgm_out","to":"pgm:video_in"},
  {"from":"cam_a:audio_out","to":"am:input_1"},
  {"from":"cam_b:audio_out","to":"am:input_2"},
  {"from":"am:main_out","to":"pgm:audio_in"}
 ]}
EOF
)
created=$(curl -s -o "$OUT/create.json" -w '%{http_code}' -H 'Content-Type: application/json' -d "$FLOW" "$API/flows")
[ "${created:0:1}" = 2 ] || { fail "create flow: HTTP $created $(head -c 300 "$OUT/create.json")"; exit 1; }
started=$(curl -s -o "$OUT/start.json" -w '%{http_code}' -X POST "$API/flows/$FLOW_ID/start")
[ "${started:0:1}" = 2 ] && ok "flow started ($PATH_KIND mixer, PGM input $PGM_INPUT)" \
    || { fail "start flow: HTTP $started $(head -c 400 "$OUT/start.json")"; docker logs "$STROM_C" 2>&1 | grep -i -E "error|mxl" | tail -8; exit 1; }

# --- 1 and 2: the programme --------------------------------------------------------------------------------------
sleep 2
t0=$(date +%s.%N)
read_pgm pgm.v210 50 || fail "the programme reader did not finish"
t1=$(date +%s.%N)
frames=$(( $(stat -c %s "$OUT/pgm.v210" 2>/dev/null || echo 0) / (3456 * 720) ))
rate=$(awk -v n="$frames" -v a="$t0" -v b="$t1" 'BEGIN { printf "%.1f", n / (b - a) }')
[ "$frames" = 50 ] && ok "programme flow: 50 frames of 1280x720 v210 (about $rate fps including reader start)" \
    || fail "programme flow: $frames frames"
rgb=$(colour pgm.v210); want=$([ "$PGM_INPUT" = 0 ] && echo red || echo blue)
got=$(echo "$rgb" | classify)
[ "$got" = "$want" ] && ok "programme shows camera $PGM_INPUT ($want; mean RGB$rgb)" || fail "programme is '$got' (mean RGB$rgb), expected $want"

# --- 3: the programme audio ----------------------------------------------------------------------------------------
check_audio "programme audio, both cameras" both yes

# --- 4: camera A restarted -----------------------------------------------------------------------------------------
for c in cam-a-$$ cam-b-$$; do
    [ "$(docker inspect -f '{{.State.Running}}' "$c" 2> /dev/null)" = true ] \
        || { fail "camera container $c is not running ($(docker inspect -f '{{.State.Status}}, exit {{.State.ExitCode}}, oom {{.State.OOMKilled}}' "$c" 2>&1)):"
             docker logs "$c" 2>&1 | tail -5 | sed 's/^/   /'; }
done
echo "== camera A killed for 5 s, then started again"
docker kill cam-a-$$ > /dev/null; docker rm cam-a-$$ > /dev/null
sleep 5
read_pgm during.v210 25 && ok "programme kept running while camera A was gone" || fail "programme stopped while camera A was gone"
check_audio "programme audio while camera A is gone" during no
camera_a
sleep 4
check_audio "programme audio after camera A returned" after yes
log=$(docker logs "$STROM_C" 2>&1 | sed 's/\x1b\[[0-9;]*m//g')
echo "$log" | grep -E "MXL Input cam_a: (no (video|audio)|(video|audio) flow .* is back)" | sed 's/^/   /' | cut -c1-200
for stream in video audio; do
    echo "$log" | grep -q "MXL Input cam_a: no $stream" && ok "Strom reported camera A's $stream lost" || fail "no $stream loss reported for camera A"
    echo "$log" | grep -q -E "MXL Input cam_a: $stream flow .* is back" && ok "Strom reported camera A's $stream back" || fail "camera A's $stream not reported back"
done

# --- 5: cost ---------------------------------------------------------------------------------------------------------
note "Strom: $(docker stats --no-stream --format '{{.CPUPerc}} CPU, {{.MemUsage}}' "$STROM_C")"
errors=$(docker logs "$STROM_C" 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep -E " ERROR " | grep -v -i -E "nvml|nvidia-smi" | head -5)
[ -z "$errors" ] && ok "no ERROR lines in Strom's log" || { fail "Strom logged errors:"; echo "$errors" | cut -c1-200 | sed 's/^/   /'; }

curl -s -X POST "$API/flows/$FLOW_ID/stop" > /dev/null
exit $RC
