# The OpenLive stack and the calls on its REST API, shared by openlive-flow.sh and openlive-chain.sh. Source it after
# setting NANDI, STROM, OPENLIVE, COUCH, PORT, API, NET, VOL, ROOT, CONTAINERS and ok/fail. PROD and OUTPUT are the
# ids of the production and the output that status, output_status and activate look at.

start_stack() {  # CouchDB, Strom, the flow registry and OpenLive on NET, all sharing the MXL domain volume VOL
    local pw gpu=()
    pw=$(cat /proc/sys/kernel/random/uuid)
    docker run -d --name "couch-$$" --network "$NET" --network-alias couchdb -e COUCHDB_USER=admin -e COUCHDB_PASSWORD="$pw" "$COUCH" > /dev/null || exit 1
    CONTAINERS+=("couch-$$")
    [ "$STROM_GPU" = 1 ] && gpu=(--gpus all)
    # --ulimit: Strom's open files rise with every Studio page opened (857 of the default 1024 after about 40 minutes and a
    # few page loads on 2026-12-05); at 1024 it died with "Too many open files". NOFILE raises the limit; the cause is untraced.
    docker run -d --name "strom-$$" "${gpu[@]}" --ulimit "nofile=${STROM_NOFILE:-65536}:${STROM_NOFILE:-65536}" -e GST_DEBUG="${STROM_GST_DEBUG:-}" --network "$NET" --network-alias strom -v "$VOL:/run/mxl" "$STROM" > /dev/null || exit 1
    CONTAINERS+=("strom-$$")
    docker run -d --name "registry-$$" --network "$NET" --network-alias registry --user 1000:1000 -v "$VOL:/run/mxl:ro" \
        -v "$ROOT/api/src/transcoder_api/services:/svc:ro" --entrypoint python3 "$NANDI" -c '
import json, sys, http.server
sys.path.insert(0, "/svc")
import mxl
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = json.dumps(mxl.list_flows()).encode()
        self.send_response(200 if self.path == "/mxl/flows" else 404)
        self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(body)
    def log_message(self, *a): pass
http.server.ThreadingHTTPServer(("0.0.0.0", 8000), H).serve_forever()' > /dev/null || exit 1
    CONTAINERS+=("registry-$$")
    for i in $(seq 1 60); do docker exec "couch-$$" curl -sf http://127.0.0.1:5984/_up > /dev/null 2>&1 && break; sleep 0.5; done
    docker run -d --name "openlive-$$" --network "$NET" -p "127.0.0.1:$PORT:3000" \
        -e COUCHDB_URL="http://admin:$pw@couchdb:5984" -e COUCHDB_NAME=open-live -e CORS_ORIGIN=http://localhost:5173 \
        -e IDLE_TIMEOUT_SEC=3600 -e STROM_URL=http://strom:8080 -e STROM_AUTH_MODE=direct -e MXL_FLOW_REGISTRY_URL=http://registry:8000 "$OPENLIVE" > /dev/null || exit 1
    CONTAINERS+=("openlive-$$")
    for i in $(seq 1 60); do curl -sf "$API/sources" > /dev/null && break; sleep 0.5; done
    curl -sf "$API/sources" > /dev/null || { fail "OpenLive did not come up"; docker logs "openlive-$$" 2>&1 | tail -8; exit 1; }
}

json() { python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1], {"d": d}))' "$1" 2> /dev/null; }
call() {  # call <method> <path> [body]: sets CODE and BODY
    local out
    out=$(curl -s -w '\n%{http_code}' -X "$1" "$API$2" ${3:+-H 'Content-Type: application/json' -d "$3"})
    CODE=${out##*$'\n'}; BODY=${out%$'\n'*}
}
create() {  # create <path> <body>: prints the new id, or fails the run
    call POST "$1" "$2"
    [ "${CODE:0:1}" = 2 ] || { echo "FAIL: POST $1: HTTP $CODE ${BODY:0:300}" >&2; exit 1; }
    echo "$BODY" | json 'd.get("id") or d.get("_id")'
}
flows_of() { echo "{\"videoFlowId\":\"$1\",\"audioFlowId\":\"$2\"$3}"; }

health() {  # health <source id>
    call GET "/sources/$1"; echo "$BODY" | json 'd.get("health")'
}
wait_for() {  # wait_for <seconds> <expected> <command...>
    local end=$((SECONDS + $1)) want=$2 got; shift 2
    while got=$("$@"); [ "$got" != "$want" ] && [ $SECONDS -lt $end ]; do sleep 0.5; done
    echo "$got"; [ "$got" = "$want" ]
}
status() { call GET "/productions/$PROD"; echo "$BODY" | json 'd["status"]'; }
output_status() { call GET "/outputs/$OUTPUT"; echo "$BODY" | json 'd.get("status")'; }
activate() {
    call POST "/productions/$PROD/activate"
    [ "$CODE" = 200 ] || { fail "activate: HTTP $CODE ${BODY:0:300}"; return 1; }
    got=$(wait_for 45 active status) && ok "production active" || {
        fail "production is '$got'"
        docker logs "openlive-$$" 2>&1 | grep -i -E "error|fail" | tail -5 | cut -c1-400 | sed 's/^/   /'
        docker logs "strom-$$" 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep -E " (ERROR|WARN) " | tail -8 | cut -c1-300 | sed 's/^/   /'
        return 1
    }
}
