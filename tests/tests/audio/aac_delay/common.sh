#!/usr/bin/env bash
# The body of the tests/audio/aac_delay cases (sourced by their test.sh): the AAC encoder adds no lateness to the sound.
# fdkaacenc puts 2048 samples (43 ms at 48 kHz) in front of the signal, voaacenc 1600 and avenc_aac 1024, and each stamps its
# output as if there were none; the engine makes up for it (flowline.cpp, _aacEncoderDelaySamples).
#
# One channel, a source that flashes and beeps every four seconds. Its TS, HLS and DASH outputs use the encoder's default;
# a fourth output turns the compensation off ("compensate-delay": "false"). Judged inside the one run, from the same
# decoded input: the TS output's sound is the encoder's delay earlier than the uncompensated one's (AAC_DELAY_SAMPLES at
# AAC_RATE, 5 ms either way), and HLS and DASH agree with TS within LIMIT_MS (10). Each output against the source is only
# reported: the channel adds an offset of its own between picture and sound, ahead of the encoders, which differs from
# start to start.
#
# The case sets AAC_ENCODER (fdkaacenc), AAC_RATE (48000), AAC_CHANNELS (2) and AAC_DELAY_SAMPLES (2048) before sourcing this.
AAC_ENCODER=${AAC_ENCODER:-fdkaacenc} AAC_RATE=${AAC_RATE:-48000} AAC_CHANNELS=${AAC_CHANNELS:-2} AAC_DELAY_SAMPLES=${AAC_DELAY_SAMPLES:-2048}

. ${SCRIPT_DIR}/../../../../framework/mxl.sh
mxl_test_begin "$SCRIPT_DIR"
mxl_require_engine

LIMIT_MS=${LIMIT_MS:-10}
OUT=$MXL_TMP/out
mkdir -p $OUT/hls $OUT/dash

aac() { # aac <bitrate> [more encoder properties]
    echo "{ \"type\": \"audio\", \"codec\": \"aac\", \"audio\": { \"rate\": $AAC_RATE, \"channels\": $AAC_CHANNELS }, \"aac\": { \"encoder\": \"$AAC_ENCODER\", \"properties\": { \"bitrate\": \"$1\"${2:+, $2} }, \"caps\": {} } }"
}
VIDEO='{ "type": "video", "codec": "h264", "video": { "width": 640, "height": 360 }, "h264": { "encoder": "x264enc", "properties": { "key-int-max": "50", "tune": "zerolatency", "speed-preset": "veryfast", "bitrate": "800" }, "caps": { "profile": "main" } } }'
link() { echo "{ \"type\": \"link\", \"link\": { \"type\": \"output\", \"output\": { \"name\": \"$1\", \"modifier\": \"$2\" } } }"; }
cat > $MXL_TMP/c.json <<JSON
{ "version": "1.5.0",
  "application": { "logger": { "transcoder": { "level": "log", "console": { "enable": true, "colors": false, "stderr": false } } } },
  "transcoder": {
    "inputs": [ { "transport": { "uri": "udp://127.0.0.1:${MXL_PORT_IN}" } } ],
    "outputs": [
      { "type": "single", "container": "mpegts", "transports": [ { "uri": "udp://127.0.0.1:4444" } ], "streams": [ $(aac 128000), $VIDEO ] },
      { "type": "single", "container": "mpegts", "transports": [ { "uri": "udp://127.0.0.1:4446" } ], "streams": [ $(aac 128000 '"compensate-delay": "false"'), $VIDEO ] },
      { "name": "hls-v", "type": "single", "container": "mpegts", "streams": [ $VIDEO, $(aac 128000) ] },
      { "name": "hls", "type": "group", "transports": [ { "uri": "hls+file:$OUT/hls",
          "hls": { "numSegments": 20, "segmentLength": 2, "singleDirectory": true, "vodMode": false } } ], "streams": [ $(link hls-v _hls) ] },
      { "name": "dash-v", "type": "single", "container": "fmp4", "streams": [ $VIDEO, $(aac 128000) ] },
      { "name": "dash", "type": "group", "transports": [ { "uri": "dash+file:$OUT/dash",
          "dash": { "segmentDuration": 2000, "numSegments": 20, "baseFileName": "live" } } ], "streams": [ $(link dash-v _dash) ] }
    ] } }
JSON

# ffmpeg's AAC encoder, the source's, accounts for its own delay in the timestamps it writes.
mxl_bg ffmpeg -nostdin -v error -re -f lavfi -i "color=c=black:s=640x360:r=25,geq=lum='if(lt(mod(T\,4)\,0.08)\,235\,16)':cb=128:cr=128" \
    -re -f lavfi -i "aevalsrc='if(lt(mod(t\,4)\,0.04)\,0.5*sin(2*PI*1000*t)\,0)':s=48000:c=stereo" \
    -c:v libx264 -preset veryfast -tune zerolatency -g 25 -b:v 1M -c:a aac -b:a 192k -ac 2 -f tee -map 0:v -map 1:a \
    "[f=mpegts]udp://127.0.0.1:${MXL_PORT_IN}?pkt_size=1316|[f=mpegts]udp://127.0.0.1:4450?pkt_size=1316"
mxl_start_engine $MXL_TMP/c.json c
sleep 8
capture() { timeout 40 ffmpeg -nostdin -v error -y -i "udp://127.0.0.1:$1?fifo_size=5000000&overrun_nonfatal=1" -t 20 -map 0:v:0 -map 0:a:0 -c copy "$2" >> $MXL_LOG 2>&1 || true; }
capture 4450 $OUT/source.ts & p1=$!
capture 4444 $OUT/ts.ts & p2=$!
capture 4446 $OUT/off.ts & p3=$!
wait $p1 $p2 $p3
mxl_alive $MXL_ENGINE_PID || mxl_fail "the channel stopped (see engine-c.log)"
mxl_stop $MXL_ENGINE_PID

# the segments in order, by the number before the extension
joined() { ls "$@" 2> /dev/null | sed -E 's/^(.*_)([0-9]+)(\.[a-z0-9]+)$/\2 &/' | sort -n | cut -d' ' -f2-; }
cat $(joined $OUT/hls/*_section_*.ts) > $OUT/hls.ts
d=$OUT/dash
cat $(ls $d/*video*init* | head -1) $(joined $d/*video*segment_*.cmfv) > $OUT/v.mp4
cat $(ls $d/*audio*init* | head -1) $(joined $d/*audio*segment_*.cmfa) > $OUT/a.mp4
ffmpeg -nostdin -v error -y -copyts -i $OUT/v.mp4 -copyts -i $OUT/a.mp4 -map 0:v -map 1:a -c copy $OUT/dash.mp4 >> $MXL_LOG 2>&1

read -r src n <<< "$(mxl_lipsync_file $OUT/source.ts)"
[ "${n:-0}" -ge 2 ] || mxl_abort "the source could not be measured (pairs ${n:-0})"
declare -A off_source
result="source $src"
for f in ts.ts hls.ts dash.mp4 off.ts; do
    read -r ms n <<< "$(mxl_lipsync_file $OUT/$f)"
    [ "${n:-0}" -ge 2 ] || mxl_abort "${f%.*}: could not measure (pairs ${n:-0})"
    off_source[${f%.*}]=$((ms - src))
    result+=", ${f%.*} $((ms - src))"
done
echo "RESULT flash-minus-beep, each output against the source (ms): $result"

# flash minus beep is negative when the sound is late
gain=$((off_source[ts] - off_source[off]))
want=$(((AAC_DELAY_SAMPLES * 1000 + AAC_RATE / 2) / AAC_RATE))
[ $gain -ge $((want - 5)) ] && [ $gain -le $((want + 5)) ] \
    || mxl_fail "the compensated sound is $gain ms earlier than the uncompensated; $((want - 5)) to $((want + 5)) expected ($AAC_ENCODER, $AAC_DELAY_SAMPLES samples at $AAC_RATE Hz)"
for o in hls dash; do
    diff=$((off_source[$o] - off_source[ts]))
    [ ${diff#-} -le $LIMIT_MS ] || mxl_fail "$o: $diff ms from the TS output; limit $LIMIT_MS"
done

mxl_test_end
