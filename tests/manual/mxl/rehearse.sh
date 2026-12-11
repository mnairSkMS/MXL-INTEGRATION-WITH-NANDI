#!/usr/bin/env bash
# A rehearsal of the demo stack (tests/manual/mxl/demo-stack.sh): cold start, the production activated, audio-follows-video on, then
# a CUT or a one-second fade every EVERY seconds for DUR seconds over one controller connection, and once a minute a probe of the
# HLS media sequences, DASH and the containers' CPU and memory. All the while every picture of the 720p HLS rendition is read
# (chain_check.py watch) for black, frozen and repeated pictures (the first 15 s, the programme's start-up, are reported but not
# counted); the cameras send the `watch` sources for that, red and blue with a moving box. At the end the SRT output is probed and the stack stopped.
#
#   DUR=1800 tests/manual/mxl/rehearse.sh                  # the CPU compositor, 30 minutes (the demo's choice)
#   STROM_GPU=1 DUR=1800 tests/manual/mxl/rehearse.sh      # the GPU compositor
#       env: DUR (seconds, 1800), EVERY (seconds between switches, 20), and the environment of demo-stack.sh (STROM_GPU, SIZE,
#            CAM_DELAY_MS, ENGINE_BUILD, NANDI_IMAGE, ...); the log directory is printed
#
# It shows that the stack keeps running, that every switch is executed, that the outputs keep being written and what the
# pictures of one of them did. It does not check the sound, nor the pictures of the 360p, DASH and SRT outputs. Register of
# what it was run on: doc/integration/06-demo.md. Exit 0 when every check holds.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DUR="${DUR:-1800}"; EVERY="${EVERY:-20}"
LOGD=$(mktemp -d "${TMPDIR:-/tmp}/rehearse-XXXXXX")
RC=0
ok()   { echo "ok:   $*"; }
fail() { echo "FAIL: $*"; RC=1; }
note() { echo "note: $*"; }
STACK=
WATCH=
cleanup() {
    if [ -n "$WATCH" ]; then
        docker logs "$WATCH" > "$LOGD/picture.log" 2>&1
        docker rm -f "$WATCH" > /dev/null 2>&1
    fi
    [ -n "$STACK" ] && kill -TERM "$STACK" 2> /dev/null && wait "$STACK" 2> /dev/null
    note "logs in $LOGD"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

PRECREATE=1 SOURCES=watch setsid "$HERE/demo-stack.sh" > "$LOGD/stack.log" 2>&1 < /dev/null &
STACK=$!
for i in $(seq 1 90); do grep -q "production 'demo' made" "$LOGD/stack.log" && break; sleep 2; done
PROD=$(grep -o 'prod-[0-9a-f-]*' "$LOGD/stack.log" | head -1)
[ -n "$PROD" ] || { fail "the stack did not make a production"; tail -5 "$LOGD/stack.log"; exit 1; }
code=$(curl -s -o /dev/null -w '%{http_code}' -X POST "http://127.0.0.1:${OPENLIVE_PORT:-18090}/api/v1/productions/$PROD/activate")
[ "$code" = 200 ] && ok "production active (HTTP $code), $([ -n "$STROM_GPU" ] && echo 'GPU' || echo 'CPU') compositor" || { fail "activation: HTTP $code"; exit 1; }
for i in $(seq 1 60); do grep -q 'programme channel is up' "$LOGD/stack.log" && break; sleep 2; done
grep -q 'programme channel is up' "$LOGD/stack.log" && ok "the programme channel is up" || { fail "no programme channel"; exit 1; }

HLS="http://127.0.0.1:${HLS_PORT:-8088}"
for i in $(seq 1 30); do curl -sf -m 5 -o /dev/null "$HLS/hls/variant_720p.m3u8" && break; sleep 2; done
WATCH="watch-$$"
docker run -d --name "$WATCH" --user 1000:1000 --memory=1g --memory-swap=1g --network host -v "$HERE/chain_check.py:/chain_check.py:ro" \
    --entrypoint python3 "${NANDI_IMAGE:-utpl/transcoder-test:mxl}" -u /chain_check.py watch "$HLS/hls/variant_720p.m3u8" "$DUR" > /dev/null \
    && ok "reading every picture of the 720p HLS output" || fail "the picture check did not start"

OL=$(docker ps --format '{{.Names}}' | grep '^openlive-' | head -1)
docker exec -i -e PROD="$PROD" -e DUR="$DUR" -e EVERY="$EVERY" "$OL" node - < "$HERE/rehearse-controller.js" > "$LOGD/controller.log" 2>&1 &
CT=$!
end=$(( $(date +%s) + DUR ))
while [ "$(date +%s)" -lt "$end" ]; do
    sleep 60
    hi=$(curl -s -m 5 "$HLS/hls/variant_720p.m3u8" | grep -o 'MEDIA-SEQUENCE:[0-9]*' | head -1 | cut -d: -f2)
    lo=$(curl -s -m 5 "$HLS/hls/variant_360p.m3u8" | grep -o 'MEDIA-SEQUENCE:[0-9]*' | head -1 | cut -d: -f2)
    dash=$(curl -s -m 5 -o /dev/null -w '%{http_code}' "$HLS/dash/live.mpd")
    stats=$(docker stats --no-stream --format '{{.Name}} {{.CPUPerc}} {{.MemUsage}}' 2> /dev/null | grep -E '^(strom|programme|cam-a|cam-b|openlive|watch)-' | sed -E 's/^([a-z-]+)-[0-9]+ /\1 /' | awk '{printf "%s %s %s ; ", $1, $2, $3}')
    echo "$(date +%T) hls720=${hi:-none} hls360=${lo:-none} dash=$dash ; $stats" >> "$LOGD/probe.log"
done
wait "$CT"
watched=$(timeout 120 docker wait "$WATCH" 2> /dev/null)
docker logs "$WATCH" > "$LOGD/picture.log" 2>&1
grep -E '^(ok|FAIL|note):' "$LOGD/picture.log" || fail "the picture check gave no result"
[ "$watched" = 0 ] || RC=1

found=0
for i in 1 2 3 4 5; do
    timeout 40 ffprobe -v quiet -show_entries stream=codec_name -of csv=p=0 "srt://127.0.0.1:${SRT_PORT:-9093}?mode=caller" 2> /dev/null | grep -q h264 && found=$((found + 1))
done
up=$(docker ps --format '{{.Names}}' | grep -cE '^(programme|openlive|registry|strom|couch|cam-a|cam-b)-')

python3 -I - "$LOGD" "$found" "$up" <<'PY' || RC=1
import re, sys
d, found, up = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
bad = 0
def ok(m): print("ok:   " + m)
def fail(m):
    global bad; bad += 1; print("FAIL: " + m)
c = open(d + "/controller.log").read()
m = re.search(r"done: (\d+) switches, (\d+) executed, (\d+) rejected", c)
if not m: fail("the controller did not finish: " + c.strip().splitlines()[-1][:120] if c.strip() else "no controller log")
else:
    n, e, r = map(int, m.groups())
    (ok if n and e == n and r == 0 else fail)(f"{n} switches, {e} executed, {r} rejected")
rows = [l for l in open(d + "/probe.log")] if __import__("os").path.exists(d + "/probe.log") else []
if len(rows) < 1: print("note: the run was shorter than a minute: no probes")
else:
    seq = {k: [int(x) for x in re.findall(k + r"=(\d+)", "\n".join(rows))] for k in ("hls720", "hls360")}
    for k, v in seq.items():
        steps = [b - a for a, b in zip(v, v[1:])]
        if len(v) < len(rows): fail(f"{k}: no playlist in {len(rows) - len(v)} of {len(rows)} probes")
        elif steps: (ok if 28 <= min(steps) and max(steps) <= 34 else fail)(f"{k} media sequence {v[0]} to {v[-1]}, {min(steps)} to {max(steps)} a minute (2 s segments: 30)")
        else: ok(f"{k} media sequence {v[0]} to {v[-1]} (one probe)")
    dash = re.findall(r"dash=(\d+)", "\n".join(rows))
    (ok if set(dash) == {"200"} else fail)(f"DASH manifest HTTP {sorted(set(dash))} in {len(dash)} probes")
    for name in ("strom", "programme", "cam-a", "cam-b", "openlive", "watch"):
        vals = []
        for l in rows:
            mm = re.search(name + r" ([\d.]+)% ([\d.]+)(MiB|GiB)", l)
            if mm: vals.append((float(mm.group(1)), float(mm.group(2)) * (1024 if mm.group(3) == "GiB" else 1)))
        if vals:
            cpu = [v[0] for v in vals]; mem = [v[1] for v in vals]
            print(f"note: {name}: CPU {min(cpu):.0f} to {max(cpu):.0f} %, memory {mem[0]:.0f} to {mem[-1]:.0f} MiB (largest {max(mem):.0f})")
(ok if up == 7 else fail)(f"{up} of 7 stack containers up at the end")
(ok if found >= 4 else fail)(f"the SRT output showed video in {found} of 5 probes")
sys.exit(1 if bad else 0)
PY
exit $RC
