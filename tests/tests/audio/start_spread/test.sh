#!/usr/bin/env bash
# Investigation probe for R04c (doc/integration/04-nandi-chain.md): one channel started STARTS times against one running source.
# For each start, sound against picture at the TS output and at the source, every flash and beep pair over RUN_S seconds
# (series.txt), and the engine's log with GST_DEBUG_SPEC (empty by default; for example
# "mpegtspacketizer:5,audiorate:6,videoaggregator:5" shows the skew estimate, the sound's distance to its timestamps and each
# picture's slot). Results go to PROBE_OUT. It measures and reports; it does not fail on a value.
#
# TONE=1: the source's sound is a steady 1 kHz tone instead of the beep, and each start reports the 1 ms stretches of the output
# whose level falls below half the steady level (DIPS): a gap or a step in the sound shows there, a click by ear.
#
# Runs only when asked, since it takes minutes:  DOCKER_ENV="PROBE=1 STARTS=4 RUN_S=60" tests/run-in-container.sh audio/start_spread
SCRIPT_DIR=$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )
. ${SCRIPT_DIR}/../../../framework/mxl.sh
mxl_test_begin "$SCRIPT_DIR"
mxl_require_engine
[ "${PROBE:-0}" = 1 ] || { echo "skip: an investigation probe; run it with PROBE=1" >&2; exit $TEST_RC_SKIP; }
STARTS=${STARTS:-4} RUN_S=${RUN_S:-60} PROBE_OUT=${PROBE_OUT:-$MXL_TMP/probe}
GST_DEBUG_SPEC=${GST_DEBUG_SPEC:-}
mkdir -p "$PROBE_OUT"; touch "$PROBE_OUT/series.txt"
VIDEO='{ "type": "video", "codec": "h264", "video": { "width": 640, "height": 360 }, "h264": { "encoder": "x264enc", "properties": { "key-int-max": "50", "tune": "zerolatency", "speed-preset": "veryfast", "bitrate": "800" }, "caps": { "profile": "main" } } }'
AAC='{ "type": "audio", "codec": "aac", "audio": { "rate": 48000, "channels": 2 }, "aac": { "encoder": "fdkaacenc", "properties": { "bitrate": "128000" }, "caps": {} } }'
cat > $MXL_TMP/c.json <<JSON
{ "version": "1.5.0",
  "application": { "logger": { "transcoder": { "level": "log", "console": { "enable": true, "colors": false, "stderr": false } } } },
  "transcoder": {
    "inputs": [ { "transport": { "uri": "udp://127.0.0.1:${MXL_PORT_IN}" } } ],
    "outputs": [ { "type": "single", "container": "mpegts", "transports": [ { "uri": "udp://127.0.0.1:4444" } ], "streams": [ $AAC, $VIDEO ] } ] } }
JSON
mxl_bg ffmpeg -nostdin -v error -re -f lavfi -i "color=c=black:s=640x360:r=25,geq=lum='if(lt(mod(T\,4)\,0.08)\,235\,16)':cb=128:cr=128" \
    -re -f lavfi -i "aevalsrc='$( [ "${TONE:-0}" = 1 ] && echo '0.5*sin(2*PI*1000*t)' || echo 'if(lt(mod(t\,4)\,0.04)\,0.5*sin(2*PI*1000*t)\,0)' )':s=48000:c=stereo" \
    -c:v libx264 -preset veryfast -tune zerolatency -g 25 -b:v 1M -c:a aac -b:a 192k -ac 2 -f tee -map 0:v -map 1:a \
    "[f=mpegts]udp://127.0.0.1:${MXL_PORT_IN}?pkt_size=1316|[f=mpegts]udp://127.0.0.1:4450?pkt_size=1316"
capture() { timeout $((RUN_S + 30)) ffmpeg -nostdin -v error -y -i "udp://127.0.0.1:$1?fifo_size=5000000&overrun_nonfatal=1" -t $RUN_S -map 0:v:0 -map 0:a:0 -c copy "$2" >> $MXL_LOG 2>&1 || true; }
# every flash and beep pair of a file: "<flash time> <flash minus beep ms>" per line
pairs_file() {
    local f="$1" flash beep astart
    flash=$(ffprobe -v error -f lavfi -i "movie=$f,signalstats" -show_entries frame=pts_time:frame_tags=lavfi.signalstats.YAVG -of csv=p=0 \
        | awk -F, '{ y = $2 + 0; if (y > 120 && prev <= 120) printf "%s ", $1; prev = y }')
    astart=$(ffprobe -v error -select_streams a:0 -show_entries stream=start_time -of default=nw=1:nk=1 "$f" | head -1)
    beep=$(ffmpeg -v info -i "$f" -map 0:a -af silencedetect=noise=-35dB:d=0.3 -f null - 2>&1 | grep -o 'silence_end: [0-9.]*' \
        | awk -v s="$astart" '{ printf "%.4f ", $2 + s }')
    python3 -I -c '
import sys
flash = [float(x) for x in sys.argv[1].split()]; beep = [float(x) for x in sys.argv[2].split()]
for t in flash:
    b = min(beep, key=lambda x: abs(x - t)) if beep else None
    if b is not None and abs(b - t) < 0.5: print(f"{t - flash[0]:.1f} {(t - b) * 1000:.0f}")
' "$flash" "$beep"
}
# dips <file>: the 1 ms stretches of the sound, after its first second, whose level is below half its median level
dips() {
    ffmpeg -nostdin -v error -i "$1" -map 0:a:0 -ac 1 -ar 48000 -f s16le - | python3 -I -c '
import sys, array, math
a = array.array("h"); a.frombytes(sys.stdin.buffer.read())
w = [math.sqrt(sum(x * x for x in a[i:i + 48]) / 48) for i in range(48000, len(a) - 48, 48)]
m = sorted(w)[len(w) // 2] if w else 0
print(sum(1 for x in w if x < m / 2), "of", len(w), "ms")'
}
sleep 3
for i in $(seq 1 $STARTS); do
    GST_DEBUG="$GST_DEBUG_SPEC" GST_DEBUG_NO_COLOR=1 mxl_start_engine $MXL_TMP/c.json s$i
    sleep 8
    capture 4450 $MXL_TMP/src$i.ts & p1=$!
    capture 4444 $MXL_TMP/out$i.ts & p2=$!
    wait $p1 $p2
    mxl_stop $MXL_ENGINE_PID INT
    sleep 1
    if [ "${TONE:-0}" != 1 ]; then
        read -r src n1 <<< "$(mxl_lipsync_file $MXL_TMP/src$i.ts)"
        read -r out n2 <<< "$(mxl_lipsync_file $MXL_TMP/out$i.ts)"
    fi
    if [ "${TONE:-0}" = 1 ]; then
        echo "START $i DIPS source $(dips $MXL_TMP/src$i.ts) output $(dips $MXL_TMP/out$i.ts)" | tee -a "$PROBE_OUT/results.txt"
    else
        echo "START $i source $src ($n1) output $out ($n2) output-minus-source $((out - src))" | tee -a "$PROBE_OUT/results.txt"
    fi
    [ "${TONE:-0}" = 1 ] || { echo "SERIES $i source"; pairs_file $MXL_TMP/src$i.ts; echo "SERIES $i output"; pairs_file $MXL_TMP/out$i.ts; } >> "$PROBE_OUT/series.txt"
    cp $MXL_TMP/engine-s$i.log "$PROBE_OUT/engine-s$i.log"
done
echo "SERIES (seconds into the capture, flash minus beep ms):"; cat "$PROBE_OUT/series.txt"
mxl_test_end
