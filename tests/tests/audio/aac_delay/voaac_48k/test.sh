#!/usr/bin/env bash
# voaacenc, 48 kHz stereo; see ../common.sh.

SCRIPT_DIR=$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )
AAC_ENCODER=voaacenc AAC_DELAY_SAMPLES=1600
. ${SCRIPT_DIR}/../common.sh
