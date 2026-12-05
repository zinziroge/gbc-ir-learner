# Build environment for the IR learner cartridge firmware and the GB ROM
# (copied from chromatic_cam firmware/docker/Dockerfile; firmware/build.sh builds it).
#   docker build -t gbc-ir-learner-fw firmware/docker
FROM ubuntu:24.04

ARG PICO_SDK_VERSION=2.3.1
ARG PICOTOOL_VERSION=2.3.1
ARG RGBDS_VERSION=v1.0.4

RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        ca-certificates git cmake ninja-build make build-essential pkg-config python3 \
        gcc-arm-none-eabi libnewlib-arm-none-eabi libstdc++-arm-none-eabi-newlib \
        libusb-1.0-0-dev curl xz-utils \
    && rm -rf /var/lib/apt/lists/*

RUN git clone --depth 1 -b ${PICO_SDK_VERSION} https://github.com/raspberrypi/pico-sdk /opt/pico-sdk \
    && git -C /opt/pico-sdk submodule update --init --depth 1 lib/tinyusb
ENV PICO_SDK_PATH=/opt/pico-sdk

# picotool is installed so that the SDK does not try to download and build it on every configure.
RUN git clone --depth 1 -b ${PICOTOOL_VERSION} https://github.com/raspberrypi/picotool /tmp/picotool \
    && cmake -S /tmp/picotool -B /tmp/picotool/build -G Ninja -DCMAKE_INSTALL_PREFIX=/opt/picotool -DPICOTOOL_FLAT_INSTALL=1 \
    && cmake --build /tmp/picotool/build && cmake --install /tmp/picotool/build \
    && rm -rf /tmp/picotool
ENV picotool_DIR=/opt/picotool/picotool
ENV PATH=/opt/picotool/picotool:$PATH

RUN mkdir -p /opt/rgbds && curl -sSfL https://github.com/gbdev/rgbds/releases/download/${RGBDS_VERSION}/rgbds-linux-x86_64.tar.xz \
    | tar -xJ -C /opt/rgbds
ENV PATH=/opt/rgbds:$PATH
