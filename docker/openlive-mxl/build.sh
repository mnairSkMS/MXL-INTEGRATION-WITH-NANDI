#!/usr/bin/env bash
# Build the OpenLive backend with MXL: upstream open-live at the pinned commit, plus the patches in patches/ (MXL
# source and output types), built with its own Dockerfile.
#
#   docker/openlive-mxl/build.sh            # from the repository root
#
# Works in a temporary clone, so an open-live checkout next to this repository is never touched.
# Image: open-live:<pin>-mxl

set -euo pipefail

OPENLIVE_REPO="${OPENLIVE_REPO:-https://github.com/Eyevinn/open-live}"
OPENLIVE_PIN="${OPENLIVE_PIN:-31fe60c}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/../lib/heavy.sh"   # capped builder, one heavy job at a time (WORKING-RULES.md)
WORK="$(mktemp -d "${TMPDIR:-/tmp}/openlive-build-XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

echo "== open-live ${OPENLIVE_PIN} from ${OPENLIVE_REPO}"
git clone -q "$OPENLIVE_REPO" "$WORK/open-live"
git -C "$WORK/open-live" checkout -q "$OPENLIVE_PIN"
for p in "$HERE"/patches/*.patch; do
    echo "== applying $(basename "$p")"
    git -C "$WORK/open-live" apply --index "$p"
done

TAG="open-live:${OPENLIVE_PIN}-mxl"
echo "== building ${TAG}"
heavy_lock "openlive-mxl build" || exit 1
heavy_build -f "$WORK/open-live/Dockerfile" -t "$TAG" "$WORK/open-live"
echo "done: ${TAG}"
