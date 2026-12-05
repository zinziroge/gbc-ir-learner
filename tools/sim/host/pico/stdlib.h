// PC 用の差し替え（tools/sim）。store.c が使う分だけ。
#pragma once
#include <stdbool.h>
#include <stdint.h>
extern uint8_t host_mem[];        // [0..15] = __flash_binary_end の印、[16..] = フラッシュ
#define XIP_BASE ((uintptr_t)(host_mem + 16))
