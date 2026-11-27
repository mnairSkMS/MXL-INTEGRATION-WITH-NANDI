# Shared by the Strom and OpenLive flow checks (strom-flow.sh, openlive-flow.sh): Nandi camera writers and the checks
# on the programme flows. Source it after setting NANDI, VOL, OUT, CONTAINERS, ok/fail, and the flow ids CAM_A, CAM_B,
# AUD_A, AUD_B, PGM, PGM_AUD.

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

