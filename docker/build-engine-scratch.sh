#!/usr/bin/env bash
# Build the engine in a scratch directory, in the utpl/devel image, without building an image: the quick way to try an
# engine change (then test it with tests/run-in-container.sh and ENGINE_BUILD). Four compiler jobs, a 6 GiB container with
# swap off, one heavy job at a time (docker/lib/heavy.sh). Configures on the first run; later runs only recompile.
#
#   docker/build-engine-scratch.sh <build directory> [utpl/devel tag]       tag defaults to latest
#   HEAVY_DRY_RUN=1 prints the docker command and runs nothing

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
. "$HERE/lib/heavy.sh"

[ -n "${1:-}" ] || { sed -n 2,8p "${BASH_SOURCE[0]}" >&2; exit 1; }
BUILD="$1"
TAG="${2:-latest}"
if [ "${HEAVY_DRY_RUN:-0}" != 1 ]; then mkdir -p "$BUILD" && chmod 0777 "$BUILD"; fi
BUILD="$(realpath -m "$BUILD")"

heavy_lock "engine build" || exit 1

cmd=(docker run --rm --name "nandi-engine-build-$$" --user "$(id -u):$(id -g)" -e HOME=/tmp
     --memory="$HEAVY_MEMORY" --memory-swap="$HEAVY_MEMORY"
     -v "$ROOT/transcoder:/src:ro" -v "$ROOT/version.txt:/version.txt:ro" -v "$BUILD:/build" --entrypoint bash "utpl/devel:$TAG"
     -c "cd /build && { [ -f Makefile ] || cmake -DCMAKE_BUILD_TYPE=Release /src; } && make -j$HEAVY_JOBS")
if [ "${HEAVY_DRY_RUN:-0}" = 1 ]; then
    printf 'heavy: would run:'; printf ' %q' "${cmd[@]}"; echo
    exit 0
fi
"${cmd[@]}"
