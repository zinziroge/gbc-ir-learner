#!/bin/sh
# ファームの store.c と cart.c を PC 用の共有ライブラリにする（tools/sim/gbsim.py が使う）
set -e
cd "$(dirname "$0")/../.."
mkdir -p build/sim
gcc -shared -fPIC -O1 -Wall -Wextra -Wno-unused-parameter \
    -I tools/sim/host -I firmware \
    firmware/store.c firmware/cart.c tools/sim/host_glue.c \
    -Wl,--defsym=__flash_binary_end=host_mem \
    -o build/sim/libcart.so
