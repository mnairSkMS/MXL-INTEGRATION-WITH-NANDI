# The Nandi side of the chain, shared by openlive-chain.sh and demo-stack.sh: two camera channels (a live H.264/AAC source over
# UDP into a channel whose input is tapped into MXL) and the programme channel (MXL input -> HLS in two renditions, DASH and SRT).
# With SCTE-35 data flows (camera_config's fourth argument, PGM_CUE) a camera's tap also writes its cues, and the programme channel
# reads the programme's data flow.
# Source it after setting NANDI, ENGINE_MOUNT, ENGINE_BIN, ENGINE_LIBS, OUT (a world-writable directory), VOL, LICENCE, SIZE,
# CAM_A, CAM_B, AUD_A, AUD_B, PGM, PGM_AUD, CONTAINERS and the functions fail, ok and note. The caller starts the cameras.

LOGGER='"application": { "logger": { "transcoder": { "level": "log", "console": { "enable": true, "colors": false, "stderr": false } } } }'
# CAM_OUTPUT=1 publishes the camera through an output of type mxl instead of the source tap. Its frames then reach the
# mixer about 0.8 s late, which is how a source later than its delay is made here (no cue data in this form).
camera_config() {  # camera_config <name> <video flow> <audio flow> [data flow]
    local data=""
    [ -n "${4:-}" ] && data=", \"data\": { \"flowId\": \"$4\" }"
    local tap=", \"mxlTap\": { \"domain\": \"/run/mxl\", \"video\": { \"flowId\": \"$2\" }, \"audio\": { \"flowId\": \"$3\", \"channels\": 2 }$data }"
    local version=1.4.2 mxl_output=""
    if [ "${CAM_OUTPUT:-0}" = 1 ]; then
        version=1.5.0 tap=""
        mxl_output="{ \"type\": \"mxl\", \"name\": \"programme\", \"mxl\": { \"domain\": \"/run/mxl\", \"video\": { \"flowId\": \"$2\", \"width\": ${SIZE%x*}, \"height\": ${SIZE#*x}, \"rate\": 25 }, \"audio\": { \"flowId\": \"$3\", \"channels\": 2 } } },"
    fi
    cat > "$OUT/$1.json" <<JSON
{ "version": "$version", $LOGGER,
  "transcoder": {
    "inputs": [ { "transport": { "uri": "udp://127.0.0.1:2222" }$tap } ],
    "outputs": [ $mxl_output { "transports": [ { "uri": "udp://127.0.0.1:4444" } ], "container": "mpegts", "streams": [
      { "type": "audio", "codec": "aac", "audio": { "rate": 48000, "channels": 2 }, "aac": { "encoder": "fdkaacenc", "properties": { "bitrate": "128000" }, "caps": {} } },
      { "type": "video", "codec": "h264", "video": { "width": 320, "height": 180 }, "h264": { "encoder": "x264enc", "properties": { "key-int-max": "50", "tune": "zerolatency", "speed-preset": "ultrafast", "bitrate": "300" }, "caps": {} } } ] } ] } }
JSON
}

# chain_sources <default|sync|demo|watch>: the cameras' pictures and sound, as ffmpeg lavfi sources
chain_sources() {
    W=${SIZE%x*}; H=${SIZE#*x}
    case "$1" in
    sync)
        VIDEO_A="color=c=black:s=$SIZE:r=25,geq=lum='if(lt(mod(T,4),0.08),235,16)':cb=128:cr=128"
        AUDIO_A="aevalsrc='if(lt(mod(t,4),0.04),0.5*sin(2*PI*1000*t),0)':s=48000:c=stereo"
        AUDIO_B="anullsrc=r=48000:cl=stereo"
        VIDEO_B="color=c=blue:s=$SIZE:r=25" ;;
    demo)
        # something to look at: a test pattern with a running clock for camera A, colour bars with its own clock for B,
        # each with its own tone (A left, B right)
        VIDEO_A="testsrc2=s=$SIZE:r=25"
        AUDIO_A="aevalsrc='0.25*sin(2*PI*440*t)|0':s=48000:c=stereo"
        VIDEO_B="smptehdbars=s=$SIZE:r=25"
        AUDIO_B="aevalsrc='0|0.5*sin(2*PI*1000*t)':s=48000:c=stereo" ;;
    watch)
        # for the long run's picture check (chain_check.py watch): red for camera A, blue for B, each with a white box that
        # moves every picture, on a row of its own, so that a frozen or repeated picture shows on either camera
        local box="color=c=white:s=$((64 * W / 1280))x$((64 * H / 720)):r=25[box];[bg][box]overlay=x='mod(n,76)*$((16 * W / 1280))'"
        VIDEO_A="color=c=red:s=$SIZE:r=25[bg];$box:y=H-$((120 * H / 720))"
        VIDEO_B="color=c=blue:s=$SIZE:r=25[bg];$box:y=H-$((220 * H / 720))"
        AUDIO_A="aevalsrc='0.25*sin(2*PI*440*t)|0':s=48000:c=stereo"
        AUDIO_B="aevalsrc='0|0.5*sin(2*PI*1000*t)':s=48000:c=stereo" ;;
    *)
        # red, with a white box that moves 16 pixels (of 1280) every picture, so a repeated or lost picture shows
        VIDEO_A="color=c=red:s=$SIZE:r=25[bg];color=c=white:s=$((64 * W / 1280))x$((64 * H / 720)):r=25[box];[bg][box]overlay=x='mod(n,76)*$((16 * W / 1280))':y=H-$((120 * H / 720))"
        AUDIO_A="aevalsrc='0.25*sin(2*PI*440*t)|0':s=48000:c=stereo"
        AUDIO_B="aevalsrc='0|0.5*sin(2*PI*1000*t)':s=48000:c=stereo"
        VIDEO_B="color=c=blue:s=$SIZE:r=25" ;;
    esac
}
camera() {  # camera <a|b>; with CUE_FEED set, its source is the file $OUT/cue-<a|b>.ts (cues on PID 500) instead of ffmpeg's
    local video audio name="cam-$1-$$"
    if [ "$1" = a ]; then video=$VIDEO_A audio=$AUDIO_A; else video=$VIDEO_B audio=$AUDIO_B; fi
    docker run -d --name "$name" --user 1000:1000 --memory=1g --memory-swap=1g -v "$VOL:/run/mxl" -v "$OUT:/work:ro" \
        -v "$LICENCE:/lic/offline.lic:ro" "${ENGINE_MOUNT[@]}" -e ENGINE_BIN="$ENGINE_BIN" -e VIDEO="$video" -e AUDIO="$audio" \
        -e CFG="/work/cam-$1.json" -e CUE_TS="${CUE_FEED:+/work/cue-$1.ts}" --entrypoint bash "$NANDI" -c '
        if [ -n "$CUE_TS" ]; then   # packet by packet: ffmpeg would re-wrap the SCTE-35 sections and lose them
            tsp -I file "$CUE_TS" -P regulate --pcr-synchronous -O ip --packet-burst 7 127.0.0.1:2222 &
        else
        ffmpeg -nostdin -v error -re -f lavfi -i "$VIDEO" -re -f lavfi -i "$AUDIO" -c:v libx264 -preset veryfast -tune zerolatency \
            -g 25 -b:v 3M -pix_fmt yuv420p -c:a aac -b:a 256k -f mpegts "udp://127.0.0.1:2222?pkt_size=1316" &
        fi
        mkdir -p /tmp/db && : > /tmp/db/e.sqlite
        [ -d /engine ] && export LD_LIBRARY_PATH='"$ENGINE_LIBS"'
        exec $ENGINE_BIN -c "$CFG" -l /lic/offline.lic -b /tmp/db/e.sqlite' > /dev/null || exit 1
    CONTAINERS+=("$name")
}

# programme_config: $OUT/programme.json (SRT_BIND, 127.0.0.1 by default, is the address of the SRT listener)
programme_config() {
local cue=""
[ -n "${PGM_CUE:-}" ] && cue=", \"data\": { \"flowId\": \"$PGM_CUE\" }"
x264() {  # x264 <width> <height> <kbit/s>
    echo "{ \"type\": \"video\", \"codec\": \"h264\", \"video\": { \"width\": $1, \"height\": $2, \"rate\": 25, \"format\": \"I420\" }, \"h264\": { \"encoder\": \"x264enc\", \"properties\": { \"key-int-max\": \"50\", \"tune\": \"zerolatency\", \"speed-preset\": \"veryfast\", \"bitrate\": \"$3\" }, \"caps\": { \"profile\": \"main\" } } }"
}
AAC='{ "type": "audio", "codec": "aac", "audio": { "rate": 48000, "channels": 2 }, "aac": { "encoder": "fdkaacenc", "properties": { "bitrate": "192000" }, "caps": {} } }'
SCTE='"scte": { "pid": 500, "mode": "passthrough" }'
link() { echo "{ \"type\": \"link\", \"link\": { \"type\": \"output\", \"output\": { \"name\": \"$1\", \"modifier\": \"$2\" } } }"; }
cat > "$OUT/programme.json" <<JSON
{ "version": "1.5.0", $LOGGER,
  "transcoder": {
    "inputs": [ { "transport": { "uri": "mxl:///run/mxl", "mxl": { "video": { "flowId": "$PGM" }, "audio": { "flowId": "$PGM_AUD" }$cue } } } ],
    "outputs": [
      { "name": "hls-hi", "type": "single", "container": "mpegts", $SCTE, "streams": [ $(x264 1280 720 3000), $AAC ] },
      { "name": "hls-lo", "type": "single", "container": "mpegts", $SCTE, "streams": [ $(x264 640 360 800), $AAC ] },
      { "name": "hls", "type": "group", "transports": [ { "uri": "hls+file:/runtime/hls",
          "hls": { "numSegments": 6, "segmentLength": 2, "singleDirectory": true, "vodMode": false, "adMarkers": [ "enhanced" ] } } ],
        "streams": [ $(link hls-hi _720p), $(link hls-lo _360p) ] },
      { "name": "dash-lo", "type": "single", "container": "fmp4", "streams": [ $(x264 640 360 800), $AAC ] },
      { "name": "dash", "type": "group", "transports": [ { "uri": "dash+file:/runtime/dash", "dash": { "segmentDuration": 2000, "numSegments": 10, "baseFileName": "live" } } ],
        "streams": [ $(link dash-lo _360p) ] },
      { "name": "srt", "type": "single", "container": "mpegts", $SCTE, "streams": [ $(x264 1280 720 4000), $AAC ],
        "transports": [ { "uri": "srt://${SRT_BIND:-127.0.0.1}:9093?mode=listener", "srt": { "mode": "listener", "latency": 120 } } ] }
    ] } }
JSON
}
programme() {
    docker run -d --name "programme-$$" "${PROGRAMME_ARGS[@]}" --user 1000:1000 --memory=2g --memory-swap=2g -v "$VOL:/run/mxl" -v "$OUT:/work:ro" \
        -v "$OUT/pgm:/runtime" -v "$LICENCE:/lic/offline.lic:ro" "${ENGINE_MOUNT[@]}" -e ENGINE_BIN="$ENGINE_BIN" --entrypoint bash "$NANDI" -c '
        mkdir -p /runtime/hls /runtime/dash && : > /runtime/events.sqlite
        [ -d /engine ] && export LD_LIBRARY_PATH='"$ENGINE_LIBS"'
        $ENGINE_BIN -c /work/programme.json -l /lic/offline.lic -b /runtime/events.sqlite > /runtime/engine.log 2>&1 &
        engine=$!
        sqlite3 /runtime/events.sqlite < /work/db.sql
        wait $engine' > /dev/null || exit 1
    CONTAINERS+=("programme-$$")
}
in_pgm() { docker exec "programme-$$" bash -c "$1"; }
playlist() { in_pgm "ls /runtime/hls/*$1*.m3u8 2> /dev/null | head -1"; }
