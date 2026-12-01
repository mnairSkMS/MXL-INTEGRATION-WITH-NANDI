# Development and test container for the Strom MXL blocks (OpenLive / Strom step 2).
#
# Strom's own CI image (.github/ci-images/linux.Dockerfile at 0df2e4b: Ubuntu 26.04, GStreamer 1.28, the
# pinned Rust toolchain) plus MXL v1.1.0 from the strom-mxl builder stage (docker/strom-mxl/Dockerfile), so
# `cargo test` runs the MXL tests against the real mxlsrc / mxlsink. The Strom source is mounted, not copied:
#
#   docker build -f docker/strom-mxl/Dockerfile --target mxl-builder -t strom-mxl-builder:mxl1.1.0 .
#   docker build -f docker/strom-mxl/dev.Dockerfile -t strom-mxl-dev:0df2e4b .
#   docker run --rm -v ../strom:/src -v strom-mxl-target:/target -w /src strom-mxl-dev:0df2e4b cargo test ...
#
# Rust 1.98.1 is the channel Strom's rust-toolchain.toml pins.

ARG MXL_BUILDER=strom-mxl-builder:mxl1.1.0
FROM ${MXL_BUILDER} AS mxl

FROM ubuntu:26.04

RUN apt-get update -qq \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    build-essential ca-certificates curl git pkg-config cmake libclang-dev procps \
    libunwind-dev libssl-dev libcairo2-dev \
    libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev libgstreamer-plugins-bad1.0-dev \
    gstreamer1.0-plugins-base gstreamer1.0-plugins-good gstreamer1.0-plugins-bad \
    gstreamer1.0-plugins-ugly gstreamer1.0-libav gstreamer1.0-nice gstreamer1.0-gl \
    gstreamer1.0-tools libsoup-3.0-0 gsettings-desktop-schemas libegl-mesa0 libgl1-mesa-dri \
    zstd \
 && rm -rf /var/lib/apt/lists/*

ARG RUST_CHANNEL=1.98.1
ENV RUSTUP_HOME=/usr/local/rustup \
    CARGO_BUILD_JOBS=4 \
    CARGO_HOME=/usr/local/cargo \
    CARGO_TARGET_DIR=/target \
    PATH=/usr/local/cargo/bin:$PATH \
    RUSTUP_TOOLCHAIN=$RUST_CHANNEL
RUN curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs \
    | sh -s -- -y --no-modify-path --profile minimal \
      --default-toolchain "$RUST_CHANNEL" --component rustfmt,clippy \
 && rustc --version

# MXL as in the runtime image: libraries and tools in /usr/local, plugins in the system plugin directory, and
# the libmxl.so path gst-mxl-rs recorded at build time.
COPY --from=mxl /opt/mxl-install /usr/local
COPY --from=mxl /opt/mxl-plugins /opt/mxl-plugins
RUN cp /opt/mxl-plugins/*.so /usr/lib/x86_64-linux-gnu/gstreamer-1.0/ && \
    mkdir -p /opt/mxl-src/build/Linux-Clang-Release/lib && \
    ln -s "$(ls /usr/local/lib/libmxl.so* | head -n1)" /opt/mxl-src/build/Linux-Clang-Release/lib/libmxl.so && \
    ldconfig && \
    gst-inspect-1.0 mxlsrc > /dev/null && gst-inspect-1.0 mxlsink > /dev/null

# The embedded frontend (backend/dist) is not needed by the backend tests, but rust-embed needs the folder.
WORKDIR /src
