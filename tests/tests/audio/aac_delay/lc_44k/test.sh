#!/usr/bin/env bash
# fdkaacenc, 44.1 kHz stereo; see ../common.sh.

SCRIPT_DIR=$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )
AAC_RATE=44100
. ${SCRIPT_DIR}/../common.sh
