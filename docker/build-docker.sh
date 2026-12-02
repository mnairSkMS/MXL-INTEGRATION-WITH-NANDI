#!/usr/bin/env bash

# The images are built on the capped buildx builder (HEAVY_BUILDER, default strom-capped: 6 GiB, swap off) with four compiler
# jobs, one heavy job at a time on the host. The builder cannot see the images built here, so each image's FROM images that
# exist locally are handed over as named contexts (docker/lib/heavy.sh). See WORKING-RULES.md.
#
#   docker/build-docker.sh                      # tag latest
#   BASE_IMAGE_TAG=mxl ENABLE_MXL=1 docker/build-docker.sh
#   HEAVY_DRY_RUN=1 docker/build-docker.sh      # print the builds, run none
#   IMAGES_ONLY="utpl-transcoder"  docker/build-docker.sh   # a subset, by directory name

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/lib/heavy.sh"
cd "$HERE" || exit 1   # the image directories below are relative to this one

BASE_IMAGE_TAG="${BASE_IMAGE_TAG:-latest}"

# <directory>,<docker image name>,<docker target>,<docker context path>
# Where:
#  <docker context path> - image root path if empty
#IMAGES="\
#        utpl-base,utpl/base,, \
#        utpl-devel,utpl/devel,, \
#        utpl-gstreamer-test,utpl/gstreamer-test,gstreamer-test,../transcoder \
#"

IMAGES="\
        utpl-base,utpl/base,base,../ \
        utpl-devel,utpl/devel,,../ \
        utpl-transcoder,utpl/transcoder,transcoder,../ \
        utpl-transcoder-test,utpl/transcoder-test,,../ \
        utpl-license-toolkit,utpl/license-toolkit,,../ \
"

function log_info() {
        echo -e "## INFO: $@"
}


function docker_build() {
        local dir=$1; shift
        local name=$1; shift
        local target=$1; shift
        local contextDir=$1; shift

        dir=$(realpath $dir)

        if [ -z "$contextDir" ]; then
                contextDir=${dir}
        fi
        contextDir=$(realpath $contextDir)

        if [ ! -e ${dir} ]; then
                log_info "Directory $dir does not exist!"
        else
                local cmd=(-f "${dir}/Dockerfile" -t "${name}:${BASE_IMAGE_TAG}")
                local declared
                declared=$(python3 -I "$HERE/lib/dockerfile_info.py" args "${dir}/Dockerfile") || exit 1

                # only the arguments this Dockerfile declares
                if grep -qx BaseImageTag <<< "$declared"; then
                        cmd+=(--build-arg "BaseImageTag=${BASE_IMAGE_TAG}")
                fi

                if [ -n "${ENABLE_MXL}" ] && grep -qx ENABLE_MXL <<< "$declared"; then
                        cmd+=(--build-arg "ENABLE_MXL=${ENABLE_MXL}")
                fi

                if [ "x${target}" != "x" ]; then
                        cmd+=(--target "${target}")
                fi

                log_info "Building ${name}:${BASE_IMAGE_TAG} from ${dir}"

                heavy_build "${cmd[@]}" "${contextDir}" || exit 1
        fi
}

heavy_lock "build-docker.sh" || exit 1

for i in ${IMAGES}; do
        IFS=',' read -a array <<< "$i"
        if [ -n "${IMAGES_ONLY}" ] && [[ " ${IMAGES_ONLY} " != *" ${array[0]} "* ]]; then
                continue
        fi
        docker_build "${array[0]}" "${array[1]}" "${array[2]}" "${array[3]}"
done
