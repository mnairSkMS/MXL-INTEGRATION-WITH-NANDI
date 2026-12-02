#!/usr/bin/env bash
# Build the Strom image with MXL: upstream Strom at the pinned commit, plus the patches in patches/ (the MXL Input and
# MXL Output blocks), built with Strom's own Dockerfile, then MXL v1.1.0 added by ./Dockerfile.
#
#   docker/strom-mxl/build.sh            # from the repository root
#
# Works in a temporary clone, so a Strom checkout next to this repository is never touched. Images:
#   strom:<pin>-mxlblocks                 Strom with the blocks, no MXL plugin (Strom's own image)
#   strom-mxl:<pin>-mxlblocks-mxl1.1.0    the same plus MXL; this is the one to run
# Without patches (patches/ empty) it builds the plain upstream image, as in step 1.

set -euo pipefail

STROM_REPO="${STROM_REPO:-https://github.com/Eyevinn/strom}"
STROM_PIN="${STROM_PIN:-0df2e4b}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/../lib/heavy.sh"   # capped builder, one heavy job at a time (WORKING-RULES.md)
ROOT="$(cd "$HERE/../.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/strom-build-XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

shopt -s nullglob
PATCHES=("$HERE"/patches/*.patch)
SUFFIX=""
[ ${#PATCHES[@]} -gt 0 ] && SUFFIX="-mxlblocks"
STROM_TAG="strom:${STROM_PIN}${SUFFIX}"
FINAL_TAG="strom-mxl:${STROM_PIN}${SUFFIX}-mxl1.1.0"

echo "== Strom ${STROM_PIN} from ${STROM_REPO}"
git clone -q "$STROM_REPO" "$WORK/strom"
git -C "$WORK/strom" checkout -q "$STROM_PIN"
for p in "${PATCHES[@]}"; do
    echo "== applying $(basename "$p")"
    git -C "$WORK/strom" apply --index "$p"
done

HASH="$(git -C "$WORK/strom" rev-parse --short=8 HEAD)"
heavy_lock "strom-mxl build"

# Strom's own Dockerfile does not limit cargo. The copy in the temporary clone gets a job limit in its builder stages.
sed -i "/^FROM .* AS .*builder/a ENV CARGO_BUILD_JOBS=${HEAVY_JOBS}" "$WORK/strom/Dockerfile"

echo "== building ${STROM_TAG}"
heavy_build -f "$WORK/strom/Dockerfile" \
    --build-arg GIT_HASH="$HASH" \
    --build-arg GIT_TAG="$(git -C "$WORK/strom" describe --tags --always)" \
    --build-arg GIT_BRANCH="mxl${SUFFIX:+-blocks}" \
    -t "$STROM_TAG" "$WORK/strom"

echo "== building ${FINAL_TAG}"
heavy_build -f "$HERE/Dockerfile" --build-arg STROM_IMAGE="$STROM_TAG" -t "$FINAL_TAG" "$ROOT"
echo "done: ${FINAL_TAG}"
