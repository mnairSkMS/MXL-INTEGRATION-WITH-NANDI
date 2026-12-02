#!/usr/bin/env bash
# Run a test suite in the test image with the host's limits: one heavy job at a time, a 6 GiB memory ceiling with swap
# off (docker/lib/heavy.sh), as the invoking user so that a failed run leaves no root-owned tmp/ in the tree. The suite
# runs on a copy of tests/, so editing the tree during the run changes nothing.
#
#   tests/run-in-container.sh [suite]            e.g. mxl/input/15-start-sync, audio, mxl (everything: no argument)
#       env: IMAGE         the test image (utpl/transcoder-test:latest)
#            ENGINE_BUILD  a scratch engine build to test instead of the image's engine (mounted, MXL_ENGINE_BUILD_DIR set)
#            MEDIA_DIR     files copied into the copy's media/ (the sample video the tests download is gone: HTTP 404)
#            DOCKER_ENV    extra container environment, e.g. "STARTS=30 TEST_DISABLE_CLEANUP=1"
#            HEAVY_DRY_RUN=1 prints the docker command and runs nothing
#
# Run the one test that covers a change first, then its directory, then the wider suites (WORKING-RULES.md).

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/../docker/lib/heavy.sh"

IMAGE="${IMAGE:-utpl/transcoder-test:latest}"
SUITE="${1:-}"

heavy_lock "tests ${SUITE:-all}" || exit 1

if [ "${HEAVY_DRY_RUN:-0}" = 1 ]; then
    COPY="<copy of $HERE>"
else
    COPY="$(mktemp -d "${TMPDIR:-/tmp}/tests-copy-XXXXXX")"
    trap 'rm -rf "$COPY"' EXIT
    cp -r "$HERE/." "$COPY/"
    find "$COPY/tests" -type d -name tmp -prune -exec rm -rf {} + 2> /dev/null
    if [ -n "${MEDIA_DIR:-}" ]; then
        [ -d "$MEDIA_DIR" ] || { echo "MEDIA_DIR $MEDIA_DIR is not a directory" >&2; exit 1; }
        mkdir -p "$COPY/media" && cp -r "$MEDIA_DIR/." "$COPY/media/"
    fi
fi

env_args=()
for kv in ${DOCKER_ENV:-}; do env_args+=(-e "$kv"); done
mount_args=()
if [ -n "${ENGINE_BUILD:-}" ]; then
    [ -d "$ENGINE_BUILD" ] || { echo "ENGINE_BUILD $ENGINE_BUILD is not a directory" >&2; exit 1; }
    mount_args+=(-v "$(realpath "$ENGINE_BUILD"):/engine:ro" -e MXL_ENGINE_BUILD_DIR=/engine)
fi

cmd=(docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp --shm-size=1g --memory="$HEAVY_MEMORY" --memory-swap="$HEAVY_MEMORY"
     "${env_args[@]}" "${mount_args[@]}" -v "$COPY:/tests" "$IMAGE" bash -c "cd /tests && bash run.sh $SUITE")
if [ "${HEAVY_DRY_RUN:-0}" = 1 ]; then
    printf 'heavy: would run:'; printf ' %q' "${cmd[@]}"; echo
    exit 0
fi
"${cmd[@]}"
