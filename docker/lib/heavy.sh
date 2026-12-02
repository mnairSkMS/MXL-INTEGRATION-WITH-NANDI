# Limits for heavy jobs (image builds, compiles, test suites), as one place to source. Operating rules: WORKING-RULES.md.
#
#   . docker/lib/heavy.sh
#   heavy_lock <what>             one heavy job at a time on this host: waits for the lock, holds it until the script ends
#   heavy_build <buildx args>     docker buildx build on the capped builder, with the host's own images as build contexts
#
# Sourcing it also puts a function `docker` in the shell: `docker run` and `docker create` get --memory and
# --memory-swap of HEAVY_MEMORY (swap off) unless the call sets its own; a request above the ceiling is brought down to it.
#
#   HEAVY_MEMORY    memory ceiling of a heavy container (6g)        HEAVY_JOBS     compiler jobs (4)
#   HEAVY_BUILDER   buildx builder for image builds (strom-capped)   HEAVY_DRY_RUN  1: print what would run, run nothing
#   HEAVY_LOCK_FILE the lock (${XDG_RUNTIME_DIR:-/tmp}/nandi-heavy-job.lock)   HEAVY_LOCK_WAIT  seconds to wait (86400)

HEAVY_MEMORY="${HEAVY_MEMORY:-6g}"
HEAVY_JOBS="${HEAVY_JOBS:-4}"
HEAVY_BUILDER="${HEAVY_BUILDER:-strom-capped}"
HEAVY_LOCK_FILE="${HEAVY_LOCK_FILE:-${XDG_RUNTIME_DIR:-/tmp}/nandi-heavy-job.lock}"
HEAVY_LOCK_WAIT="${HEAVY_LOCK_WAIT:-86400}"
# images of this host that a Dockerfile may name in FROM; others are fetched by the builder from their registry
HEAVY_LOCAL_IMAGES="${HEAVY_LOCAL_IMAGES:-^(utpl/|strom(-mxl)?:|open-live)}"
HEAVY_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

heavy_note() { echo "heavy: $*" >&2; }

# heavy_bytes <size>: 6g, 512m, 1024k or plain bytes, as a number
heavy_bytes() {
    local v="${1,,}" n
    n="${v%[bkmg]}"
    [[ $n =~ ^[0-9]+$ ]] || { echo 0; return; }
    case "$v" in
        *g) echo $((n * 1024 * 1024 * 1024));;
        *m) echo $((n * 1024 * 1024));;
        *k) echo $((n * 1024));;
        *)  echo "$n";;
    esac
}

heavy_lock() {
    [ "${HEAVY_DRY_RUN:-0}" = 1 ] && { heavy_note "dry run, no lock taken"; return 0; }
    # a script that runs another one keeps the lock it has
    [ -n "${NANDI_HEAVY_HOLDER:-}" ] && return 0
    command -v flock > /dev/null || { heavy_note "flock is not installed"; return 1; }
    exec 9> "$HEAVY_LOCK_FILE" || { heavy_note "cannot open $HEAVY_LOCK_FILE"; return 1; }
    if ! flock -n 9; then
        heavy_note "another heavy job holds $HEAVY_LOCK_FILE (${1:-this job} waits, up to ${HEAVY_LOCK_WAIT} s)"
        flock -w "$HEAVY_LOCK_WAIT" 9 || { heavy_note "gave up waiting for the lock"; return 1; }
    fi
    export NANDI_HEAVY_HOLDER="$$ ${1:-job}"
    heavy_note "lock taken for ${1:-job}"
}

# docker run / docker create with a memory ceiling and no swap; everything else is passed on unchanged.
# Only the long forms --memory=<size> and --memory-swap=<size> are looked at, so that a "-m" among the arguments of the
# container's own command is never taken for a limit. A call that gives --memory=<size> over the ceiling gets the ceiling;
# one that gives --memory=<size> and no --memory-swap gets a swap equal to the memory (that is, none).
docker() {
    if { [ "$1" != run ] && [ "$1" != create ]; } || [ "${HEAVY_LIMIT_SHIM:-1}" = 0 ]; then
        command docker "$@"
        return
    fi
    local sub="$1" arg out=() mem="" has_swap=0 ceiling bytes
    ceiling=$(heavy_bytes "$HEAVY_MEMORY")
    shift
    for arg in "$@"; do
        case "$arg" in
            --memory=*)
                mem="${arg#*=}"
                bytes=$(heavy_bytes "$mem")
                if [ "$bytes" = 0 ] || [ "$bytes" -gt "$ceiling" ]; then
                    heavy_note "a memory limit of $mem is not allowed here, using $HEAVY_MEMORY"
                    mem="$HEAVY_MEMORY"
                    arg="--memory=$mem"
                fi;;
            --memory) mem="(given as a separate word)";;
            --memory-swap=*|--memory-swap) has_swap=1;;
        esac
        out+=("$arg")
    done
    local add=() i
    [ -z "$mem" ] && { mem="$HEAVY_MEMORY"; add+=("--memory=$mem"); }
    if [ "${mem:0:1}" != "(" ]; then
        if [ "$has_swap" = 0 ]; then
            add+=("--memory-swap=$mem")
        else
            for i in "${!out[@]}"; do   # swap equal to the memory is no swap
                [[ ${out[i]} == --memory-swap=* ]] && out[i]="--memory-swap=$mem"
            done
        fi
    fi
    command docker "$sub" "${add[@]}" "${out[@]}"
}

# heavy_check_builder: the builder exists and has the memory ceiling the rules rely on
heavy_check_builder() {
    local info
    info=$(command docker buildx inspect "$HEAVY_BUILDER" 2> /dev/null) || {
        heavy_note "buildx builder '$HEAVY_BUILDER' does not exist. Create it with:"
        heavy_note "  docker buildx create --name $HEAVY_BUILDER --driver docker-container --driver-opt memory=$HEAVY_MEMORY,memory-swap=$HEAVY_MEMORY,cpuset-cpus=0-7"
        return 1
    }
    [[ $info == *"memory=\"$HEAVY_MEMORY\""* && $info == *"memory-swap=\"$HEAVY_MEMORY\""* ]] || {
        heavy_note "builder '$HEAVY_BUILDER' has no memory ceiling of $HEAVY_MEMORY with swap off; refusing to build on it"
        return 1
    }
}

# heavy_build [--dockerfile-arg-source] <docker buildx build arguments>
# Runs `docker buildx build` on the capped builder with --load and the job limits for the arguments the Dockerfile
# declares. The Dockerfile's FROM images that exist on this host (HEAVY_LOCAL_IMAGES) are exported once and handed to the
# builder as named contexts, because a docker-container builder cannot see the host's image store.
heavy_build() {
    local args=("$@") dockerfile="" i name overrides=() ctx=() declared pass=() export_dir="" image digest
    for ((i = 0; i < ${#args[@]}; i++)); do
        case "${args[i]}" in
            -f|--file) dockerfile="${args[i+1]}";;
            --file=*) dockerfile="${args[i]#*=}";;
            --build-arg) overrides+=("${args[i+1]}");;
            --build-arg=*) overrides+=("${args[i]#*=}");;
        esac
    done
    [ -n "$dockerfile" ] || { heavy_note "heavy_build needs -f <Dockerfile>"; return 1; }
    declared=$(python3 -I "$HEAVY_LIB_DIR/dockerfile_info.py" args "$dockerfile") || return 1
    for name in BuildJobs MXL_JOBS; do
        grep -qx "$name" <<< "$declared" && pass+=(--build-arg "$name=$HEAVY_JOBS")
    done
    heavy_check_builder || return 1
    [ "${HEAVY_DRY_RUN:-0}" = 1 ] || export_dir=$(mktemp -d "${TMPDIR:-/tmp}/heavy-ctx-XXXXXX")
    while read -r image; do
        [ -n "$image" ] || continue
        [[ $image =~ $HEAVY_LOCAL_IMAGES ]] || continue
        command docker image inspect "$image" > /dev/null 2>&1 || { heavy_note "local image $image is not there; the builder will try its registry"; continue; }
        if [ "${HEAVY_DRY_RUN:-0}" = 1 ]; then
            ctx+=(--build-context "$image=oci-layout:///<export of $image>@<digest>")
            continue
        fi
        name=$(tr '/:' '__' <<< "$image")
        mkdir -p "$export_dir/$name"
        heavy_note "exporting $image for the builder"
        command docker save "$image" | tar -x -C "$export_dir/$name" || { rm -rf "$export_dir"; return 1; }
        digest=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["manifests"][0]["digest"])' "$export_dir/$name/index.json") \
            || { rm -rf "$export_dir"; return 1; }
        ctx+=(--build-context "$image=oci-layout://$export_dir/$name@$digest")
    done < <(python3 -I "$HEAVY_LIB_DIR/dockerfile_info.py" locals "$dockerfile" "${overrides[@]}")
    local cmd=(command docker buildx build --builder "$HEAVY_BUILDER" --load --progress=plain "${pass[@]}" "${ctx[@]}" "${args[@]}")
    if [ "${HEAVY_DRY_RUN:-0}" = 1 ]; then
        printf 'heavy: would run:'; printf ' %q' "${cmd[@]:1}"; echo
        return 0
    fi
    "${cmd[@]}"
    local rc=$?
    rm -rf "$export_dir"
    return $rc
}
