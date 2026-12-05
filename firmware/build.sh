#!/bin/sh
# IR 学習リモコンのカート用ファームを docker の中でビルドし、out/ に置く。
#   firmware/build.sh          ROM（irlearn.gbc）を make してから、2 種類の基板のファーム
#   firmware/build.sh shell    コンテナの中でシェル
# out/irlearn.uf2          chromatic_cam の HM0360 版の基板（hardware/）
# out/ov7675/irlearn.uf2   OV7675 版の基板（hardware_ov7675/、GPIO の LED なし）
set -e
cd "$(dirname "$0")/.."
IMAGE=gbc-ir-learner-fw

if ! docker image inspect $IMAGE >/dev/null 2>&1; then
    docker build -t $IMAGE firmware/docker
fi

RUN="docker run --rm -u $(id -u):$(id -g) -e HOME=/tmp -v $PWD:/w -w /w"
if [ "$1" = shell ]; then
    exec $RUN -it $IMAGE bash
fi

$RUN $IMAGE sh -c '
    set -e
    make
    cmake -S firmware -B build/fw -G Ninja -DCMAKE_BUILD_TYPE=Release >/dev/null
    cmake --build build/fw
    cmake -S firmware -B build/fw_ov7675 -G Ninja -DCMAKE_BUILD_TYPE=Release -DCC_BOARD=ov7675 >/dev/null
    cmake --build build/fw_ov7675
    mkdir -p out/ov7675
    cp build/fw/irlearn.uf2 out/
    cp build/fw_ov7675/irlearn.uf2 out/ov7675/
    ls -l irlearn.gbc out/irlearn.uf2 out/ov7675/irlearn.uf2
'
