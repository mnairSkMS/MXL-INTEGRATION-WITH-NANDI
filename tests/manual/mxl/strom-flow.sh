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

camera() {  # camera <name> <video flow> <pattern> <audio flow> <tone Hz> <amplitude> <matrix: which of 2 channels>
    docker run -d --name "$1" --user 1000:1000 --entrypoint bash -v "$VOL:/run/mxl" "$NANDI" -c "
        gst-launch-1.0 -q videotestsrc is-live=true pattern=$3 \
            ! video/x-raw,format=v210,width=1280,height=720,framerate=25/1 ! mxlsink flow-id=$2 domain=/run/mxl \
            audiotestsrc is-live=true do-timestamp=true wave=sine freq=$5 volume=$6 samplesperbuffer=480 \
            ! audio/x-raw,format=F32LE,rate=48000,channels=1 \
            ! audiomixmatrix in-channels=1 out-channels=2 matrix='$7' channel-mask=0x3 \
            ! 'audio/x-raw,format=F32LE,rate=48000,channels=2,layout=interleaved,channel-mask=(bitmask)0x3' \
            ! queue ! mxlsink flow-id=$4 domain=/run/mxl" > /dev/null
    CONTAINERS+=("$1")
}
camera_a() { camera cam-a-$$ $CAM_A red $AUD_A 440 0.25 '<<1.0>,<0.0>>'; }
camera_b() { camera cam-b-$$ $CAM_B blue $AUD_B 1000 0.5 '<<0.0>,<1.0>>'; }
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
read_pgm() {  # read_pgm <file> <frames>
    docker run --rm --user 1000:1000 --entrypoint bash -v "$VOL:/run/mxl:ro" -v "$OUT:/out" "$NANDI" -c "
        timeout 30 gst-launch-1.0 -q mxlsrc domain=/run/mxl video-flow-id=$PGM num-buffers=$2 ! filesink location=/out/$1"
}
colour() {  # colour <file>: the mean RGB of its last frame (a 1280x720 v210 frame is 3456 x 720 bytes)
    docker run --rm --entrypoint bash -v "$OUT:/out" "$NANDI" -c "
        tail -c $((3456 * 720)) /out/$1 > /tmp/last.v210 &&
        gst-launch-1.0 -q filesrc location=/tmp/last.v210 blocksize=$((3456 * 720)) \\
            ! rawvideoparse format=v210 width=1280 height=720 framerate=25/1 ! videoconvert ! videoscale \\
            ! video/x-raw,format=RGB,width=1,height=1 ! filesink location=/tmp/px.rgb && od -An -tu1 /tmp/px.rgb"
}
classify() { awk '{ if ($1 > 150 && $3 < 80) print "red"; else if ($3 > 150 && $1 < 80) print "blue"; else print "other" }'; }
# programme_audio <name> <tone expected on the left: yes|no>: read the programme audio flow and judge it. Per channel it
# prints the level of the channel's own tone over 100 ms windows (min..max), the other tone's highest level, and the
# samples that do not continue a sine of that frequency (a gap, a jump or a click).
programme_audio() {  # 3000 buffers: one is 1 ms
    docker run --rm --user 1000:1000 --entrypoint bash -v "$VOL:/run/mxl:ro" -v "$OUT:/out" "$NANDI" -c "
        timeout 30 gst-launch-1.0 -q -e mxlsrc domain=/run/mxl audio-flow-id=$PGM_AUD num-buffers=3000 \
            ! audioconvert ! wavenc ! filesink location=/out/$1.wav" || { echo "the audio reader did not finish"; return 1; }
    python3 -I - "$OUT/$1.wav" "$2" <<'PY'
import array, math, struct, sys
data = open(sys.argv[1], "rb").read()
pos, fmt, pcm = 12, None, b""
while pos + 8 <= len(data):
    tag, size = data[pos:pos + 4], struct.unpack("<I", data[pos + 4:pos + 8])[0]
    body = data[pos + 8:pos + 8 + size]
    if tag == b"fmt ":
        code, channels, rate, _, _, bits = struct.unpack("<HHIIHH", body[:16])
        if code == 0xFFFE:
            code = struct.unpack("<H", body[24:26])[0]
        fmt = (rate, channels, bits, code)
    elif tag == b"data":
        pcm = body
    pos += 8 + size + (size & 1)
if fmt != (48000, 2, 32, 3):
    sys.exit(f"format is {fmt} (rate, channels, bits, code), expected 48 kHz stereo Float32")
samples = array.array("f", pcm[:len(pcm) - len(pcm) % 8])
seconds = len(samples) / 2 / 48000
want = {"left": (440, -12.04 if sys.argv[2] == "yes" else None, 1000), "right": (1000, -6.02, 440)}
bad, parts = [], [f"{seconds:.1f} s"]
if seconds < 2:
    bad.append("too short")
db = lambda a: 20 * math.log10(max(a, 1e-9))
def level(window, hz):
    w = 2 * math.pi * hz / 48000
    re = sum(v * math.cos(w * n) for n, v in enumerate(window))
    im = sum(v * math.sin(w * n) for n, v in enumerate(window))
    return db(2 * math.hypot(re, im) / len(window))
for index, (side, (hz, expect, other)) in enumerate(want.items()):
    x = samples[index::2]
    windows = [x[i:i + 4800] for i in range(0, len(x) - 4799, 4800)]
    own = [level(w, hz) for w in windows]
    leak = max(level(w, other) for w in windows)
    k = 2 * math.cos(2 * math.pi * hz / 48000)
    breaks = sum(1 for n in range(2, len(x)) if abs(x[n] - k * x[n - 1] + x[n - 2]) > 0.002)
    if expect is None:
        peak = max(abs(v) for v in x)
        parts.append(f"{side}: peak {db(peak):.0f} dB")
        if db(peak) > -80:
            bad.append(f"{side} is not silent")
    else:
        parts.append(f"{side}: {hz} Hz {min(own):.2f}..{max(own):.2f} dB, {other} Hz below {leak:.0f} dB, {breaks} breaks")
        if abs(min(own) - expect) > 0.3 or abs(max(own) - expect) > 0.3:
            bad.append(f"{side} level, expected {expect} dB")
        if leak > -60:
            bad.append(f"{side} carries the other tone")
        if breaks:
            bad.append(f"{side} is not continuous")
print("; ".join(parts) + ("" if not bad else " -- " + ", ".join(bad)))
sys.exit(1 if bad else 0)
PY
}
check_audio() {  # check_audio <what> <name> <left tone: yes|no>
    local result
    result=$(programme_audio "$2" "$3" 2>&1) && ok "$1: $result" || fail "$1: $result"
}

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
