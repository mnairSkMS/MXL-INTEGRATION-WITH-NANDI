#!/usr/bin/env bash
# fdkaacenc, 48 kHz mono; see ../common.sh.

SCRIPT_DIR=$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )
AAC_CHANNELS=1
. ${SCRIPT_DIR}/../common.sh
