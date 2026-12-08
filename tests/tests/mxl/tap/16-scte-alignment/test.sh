#!/usr/bin/env bash
# A source's SCTE-35 through its tap: where a cue lands against the picture. The source flashes white for 2 frames every second and
# carries splice_insert events. Channel A copies it into MXL flows with "mxlTap", with a data flow for the cues, and also encodes it with
# SCTE-35 on PID 500. Channel B reads the three flows and encodes them with SCTE-35 on PID 500. B's splices must be within one frame
# (plus 5 ms) of where the source put them (tests/framework/scte_align.py), and A's tap must have refused no cue. It may have dropped
# one as stale, a heartbeat from before it wrote its first frame (seen with an MXL output as well).
# A cue scheduled in channel A itself (event 700) must reach B too. A's own output is a loose reference for it (its placement of the
# source's cues moves from run to run), so the limit against it is 120 ms: measured 48 to 72 ms, and 44 to 46 with an MXL output.

SCRIPT_DIR=$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )
. ${SCRIPT_DIR}/../../../../framework/mxl.sh
mxl_test_begin "$SCRIPT_DIR"
mxl_require_engine
mxl_require mxlsink mxlsrc mxl-info tsp tstables sqlite3

MXL_FLOW_DATA=7c1d2a52-3f0e-4b6e-9d54-0a6e5b1f8a31
SCTE='{ "pid": 500, "mode": "passthrough" }'

# Channel A: the source copied to the three flows, and its own on-air output on port 4445 with the cues for reference
TAP="$(mxl_tap_json)"
TAP="${TAP% \}}, \"data\": { \"flowId\": \"$MXL_FLOW_DATA\" } }"
MXL_OUT_PORT=4445 MXL_OUT_SCTE="$SCTE" mxl_write_config $MXL_TMP/a.json "$TAP"
# Channel B: the three flows to UDP with the cues on PID 500
MXL_INPUT_DATA_FLOW=$MXL_FLOW_DATA MXL_INPUT_TRANSPORT="$(MXL_INPUT_DATA_FLOW=$MXL_FLOW_DATA mxl_input_json)" MXL_OUT_SCTE="$SCTE" mxl_write_config $MXL_TMP/b.json ""

mxl_start_source scte-sync
mxl_start_engine $MXL_TMP/a.json a
mxl_wait_flow $MXL_FLOW_VIDEO 40 || mxl_abort "channel A's video flow did not appear (see engine-a.log)"
mxl_wait_flow $MXL_FLOW_DATA 40  || mxl_abort "channel A's data flow did not appear (see engine-a.log)"

mxl_bg tsp -I ip 4445 -P until --seconds 32 -O file $MXL_TMP/a.ts
capA=$MXL_LAST_PID
mxl_start_engine $MXL_TMP/b.json b
pid_b=$MXL_ENGINE_PID
mxl_bg tsp -I ip 4444 -P until --seconds 30 -O file $MXL_TMP/b.ts
capB=$MXL_LAST_PID
sleep 6
# a splice_insert made in channel A, 8 s from now (the engine reads its events table; the insert waits out its lock)
db=$(ls $MXL_TMP/db/e*a.sqlite | head -1)
sqlite3 $db < ${SCRIPT_DIR}/../../../../framework/schema/db.sql 2> /dev/null || true
sqlite3 -cmd '.timeout 5000' $db "INSERT INTO events(type, time, details, creation_time, read_time) VALUES('scte35_spliceinsert', '$(date -u '+%Y-%m-%d %H:%M:%S.%N' -d '+8 seconds')Z', '{\"scte35_spliceinsert\":{\"splice_event_id\":700,\"duration\":8000,\"auto_return\":false}}', '$(date -u '+%Y-%m-%d %H:%M:%S.%N' -d '-30 seconds')Z', NULL);" || mxl_fail "the event could not be put into channel A's database"
sleep 30
wait $capA $capB 2> /dev/null || true

mxl_alive $pid_b || { tail -20 $MXL_TMP/engine-b.log >> $MXL_LOG; mxl_abort "channel B is not running (see engine-b.log)"; }

python3 -I ${SCRIPT_DIR}/../../../../framework/scte_align.py $MXL_TMP/scte.ts $MXL_TMP/a.ts $MXL_TMP/b.ts 45 | tee $MXL_TMP/align.txt > /dev/null || true
grep '^RESULT' $MXL_TMP/align.txt
grep -q '^FAIL' $MXL_TMP/align.txt && mxl_fail "$(grep -m3 '^FAIL' $MXL_TMP/align.txt | tr '\n' ';')"

own=$(python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import scte_align as s
a, b = s.offsets(sys.argv[2])[0], s.offsets(sys.argv[3])[0]
if 700 not in a or 700 not in b:
    print("missing on %s" % " and ".join(n for n, x in (("A", a), ("B", b)) if 700 not in x))
else:
    print("%.1f" % ((b[700] - a[700] + 500) % 1000 - 500))' ${SCRIPT_DIR}/../../../../framework $MXL_TMP/a.ts $MXL_TMP/b.ts)
echo "RESULT the cue made in channel A: on B's output ${own} ms from where A's own output has it, against the picture"
awk -v d="$own" 'BEGIN { exit !(d ~ /^-?[0-9.]+$/ && d <= 120 && d >= -120) }' || mxl_fail "the cue made in channel A: $own"

stats=$(grep -E "MXL data flow $MXL_FLOW_DATA: [0-9]+ grains written" $MXL_TMP/engine-a.log | tail -1)
echo "RESULT channel A's tap: ${stats##*: }"
echo "$stats" | grep -qE ' 0 refused, 0 left out of a grain for space, [01] dropped as stale' || mxl_fail "channel A's tap lost cues, or logged no count: $stats"
mxl_alive $pid_b || mxl_fail "channel B stopped"

mxl_test_end
