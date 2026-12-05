// 学習したコードの保管（SRAM に持ち、カートのフラッシュに保存する）。
// リモコン N_REMOTES 台 × ボタン N_BUTTONS 個。コードは 16bit LE の unit
// （mark/space 交互）で、詰めて並べる。
#pragma once

#include <stdbool.h>
#include <stdint.h>

#include "cart_regs.h"

// フラッシュから読む。どちらの面も読めなければ空で始める（store_state()）。
void store_init(void);
uint8_t store_state(void);  // STORE_LOADED / STORE_NEW / STORE_BROKEN

// GB の命令。戻り値は RES_*。変えたものはフラッシュに書いてから戻る。
uint8_t store_save_code(uint8_t r, uint8_t b, const uint8_t *src, uint16_t len);
uint8_t store_load_code(uint8_t r, uint8_t b, uint8_t *dst, uint16_t *len);
uint8_t store_erase(uint8_t r, uint8_t b);
uint8_t store_name_remote(uint8_t r, const uint8_t *name);
uint8_t store_name_button(uint8_t r, uint8_t b, const uint8_t *name);

// 一覧（CART_DIR）、空き（CART_FREE）、状態（CART_STORE）を窓に書く。mem = gb_mem
void store_publish(uint8_t *mem);

// USB コンソール用
void store_print_status(void);
void store_print_dir(void);
bool store_print_code(uint8_t r, uint8_t b);
