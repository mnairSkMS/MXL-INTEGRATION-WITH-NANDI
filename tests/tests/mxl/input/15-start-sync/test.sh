#!/usr/bin/env bash
# Sound and picture of an MXL input stay together at every start. The input moves both flows onto the channel's time by one
# shift; when the shift of one flow was lost on the way (3 starts in 30 on the installed engine, until the offset was set from the
# queue's own thread), that flow ran most of a second away from the other for as long as the channel ran.
#
# Channel A publishes a source through its input tap; channel B reads the two flows and is started STARTS (10) times. The
# source flashes and beeps once every FOUR seconds: with one a second, an error of 0.8 s reads as one of 0.2 s.

SCRIPT_DIR=$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )
. ${SCRIPT_DIR}/../../../../framework/mxl.sh
mxl_test_begin "$SCRIPT_DIR"
mxl_require_engine

STARTS=${STARTS:-10}

mxl_write_config $MXL_TMP/a.json "$(mxl_tap_json "$MXL_DOMAIN")"
MXL_OUT_PORT=4445 MXL_INPUT_TRANSPORT="$(mxl_input_json)" mxl_write_config $MXL_TMP/b.json ""
sed -i 's/udp:\/\/127.0.0.1:4444/udp:\/\/127.0.0.1:4446/' $MXL_TMP/a.json

mxl_bg ffmpeg -nostdin -v error -re -f lavfi -i "color=c=black:s=1280x720:r=25,geq=lum='if(lt(mod(T\,4)\,0.08)\,235\,16)':cb=128:cr=128" \
    -re -f lavfi -i "aevalsrc='if(lt(mod(t\,4)\,0.04)\,0.5*sin(2*PI*1000*t)\,0)':s=48000:c=stereo" \
    -c:v libx264 -preset veryfast -tune zerolatency -g 25 -b:v 3M -c:a aac -ac 2 -f mpegts "udp://127.0.0.1:${MXL_PORT_IN}?pkt_size=1316"
mxl_start_engine $MXL_TMP/a.json a
mxl_wait_flow $MXL_FLOW_VIDEO 40 || mxl_abort "channel A's video flow did not appear (see engine-a.log)"
mxl_wait_flow $MXL_FLOW_AUDIO 40 || mxl_abort "channel A's audio flow did not appear (see engine-a.log)"

# flash minus beep in ms for each pair up to 2 s apart (mxl_lipsync_file pairs within half a second only)
offset_of() {
    local flash beep astart
    flash=$(ffprobe -v error -f lavfi -i "movie=$1,signalstats" -show_entries frame=pts_time:frame_tags=lavfi.signalstats.YAVG -of csv=p=0 \
        | awk -F, '{ y = $2 + 0; if (y > 120 && prev <= 120) printf "%s ", $1; prev = y }')
    astart=$(ffprobe -v error -select_streams a:0 -show_entries stream=start_time -of default=nw=1:nk=1 "$1" | head -1)
    beep=$(ffmpeg -v info -i "$1" -map 0:a -af silencedetect=noise=-35dB:d=0.3 -f null - 2>&1 | grep -o 'silence_end: [0-9.]*' \
        | awk -v s="$astart" '{ printf "%.4f ", $2 + s }')
    python3 -I -c 'import sys
flash = [float(x) for x in sys.argv[1].split()]; beep = [float(x) for x in sys.argv[2].split()]
d = sorted((f - min(beep, key=lambda b: abs(b - f))) * 1000 for f in flash) if beep else []
d = [x for x in d if abs(x) < 2000]
print(f"{d[len(d) // 2]:.0f} {len(d)}" if d else "none 0")' "$flash" "$beep"
}

all=""
for i in $(seq 1 $STARTS); do
    mxl_start_engine $MXL_TMP/b.json b$i
    pid_b=$MXL_ENGINE_PID
    sleep 6
    timeout 30 ffmpeg -v error -y -i "udp://127.0.0.1:4445?fifo_size=5000000&overrun_nonfatal=1" -t 14 -c copy $MXL_TMP/b$i.ts >> $MXL_LOG 2>&1 || true
    mxl_alive $pid_b || mxl_fail "channel B stopped in start $i (see engine-b$i.log)"
    mxl_stop $pid_b
    read -r ms n <<< "$(offset_of $MXL_TMP/b$i.ts)"
    all+="$ms "
    # the AAC encoder moves the sound by 43 ms between a patched and an unpatched image; the fault was several hundred
    if [ "${n:-0}" -lt 2 ]; then mxl_fail "start $i: could not measure (pairs ${n:-0})"
    elif ! awk -v d="$ms" 'BEGIN { if (d < 0) d = -d; exit !(d <= 200) }'; then mxl_fail "start $i: flash minus beep is $ms ms; limit 200"
    fi
done
echo "RESULT flash-minus-beep in channel B's output over $STARTS starts (ms): $all"

mxl_test_end
