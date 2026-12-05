// GB とのやりとり（A000-BFFF の窓、cart_regs.h）。ファームと PC のシミュレータ
// （tools/sim）の両方で使う。mem はカートの 64KB の表（ファームでは gb_mem）。
#pragma once

#include <stdint.h>

#include "cart_regs.h"

#ifndef CART_INLINE
#define CART_INLINE static inline __attribute__((always_inline))
#endif

// GB の書き込み 1 つ。GB が書いてよい場所（コードの受け渡し、引数、名前）なら表に写す。
// 戻り値：0 = 窓の外（写さない）、1 = 写した、2 = 写した命令（CART_CMD）
// core1 の RAM で動く関数に展開される（フラッシュを使わない）。
CART_INLINE int cart_window_write(uint8_t *mem, uint16_t a, uint8_t d) {
    if ((a >= CART_DATA && a < CART_DATA_END) || (a >= CART_W_ARGS && a < CART_W_ARGS_END) ||
        (a >= CART_W_NAME && a < CART_W_NAME_END)) {
        mem[a] = d;
        return a == CART_CMD ? 2 : 1;
    }
    return 0;
}

// 窓の準備：一覧を書き、最後に magic を書く（GB はそれを見てカートを使う）。store_init() のあと
void cart_window_init(uint8_t *mem);

// 命令（CART_CMD）を実行し、結果を書いてから CART_DONE に通し番号を書く。
// *cmd に命令を返す。戻り値は結果 (RES_*)
uint8_t cart_do_command(uint8_t *mem, uint8_t *cmd);
