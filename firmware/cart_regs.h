// GB の ROM とのやりとりの取り決め（A000-BFFF の窓）。src/cart.inc と同じ値にしておくこと。
// 説明は src/cart.inc にある。
#pragma once

#define CART_VERSION 1

#define N_REMOTES 8
#define N_BUTTONS 12
#define NAME_LEN 8
#define MAX_ENTRIES 2047

#define CART_DATA 0xA000
#define CART_DATA_END 0xB000
#define CART_DIR 0xBB00
#define DIR_REMOTE_SIZE 0x80
#define DIR_BTN 8
#define DIR_BTN_SIZE 10

#define CART_MAGIC 0xBF00  // "IRLC"
#define CART_VER 0xBF04
#define CART_STORE 0xBF05
#define CART_FREE 0xBF06
#define CART_CMD 0xBF10
#define CART_ARG_R 0xBF11
#define CART_ARG_B 0xBF12
#define CART_ARG_LEN 0xBF13
#define CART_SEQ 0xBF15
#define CART_DONE 0xBF16
#define CART_RESULT 0xBF17
#define CART_RES_LEN 0xBF18
#define CART_NAME 0xBF20

// GB が書ける場所（ほかへの書き込みは窓に写さない）
#define CART_W_ARGS 0xBF10  // BF10-BF15: 命令、引数、通し番号
#define CART_W_ARGS_END 0xBF16
#define CART_W_NAME CART_NAME
#define CART_W_NAME_END (CART_NAME + NAME_LEN)

#define CMD_SAVE 0x01
#define CMD_LOAD 0x02
#define CMD_ERASE 0x03
#define CMD_NAME_REMOTE 0x04
#define CMD_NAME_BUTTON 0x05

#define RES_OK 0
#define RES_BADARG 1
#define RES_NOSPACE 2
#define RES_FLASH 3
#define RES_EMPTY 4
#define RES_BADCMD 5

// CART_STORE
#define STORE_LOADED 0
#define STORE_NEW 1
#define STORE_BROKEN 2

_Static_assert(CART_DATA_END - CART_DATA >= MAX_ENTRIES * 2, "data window holds one code");
_Static_assert(CART_DATA_END <= CART_DIR, "data window below the directory");
_Static_assert(CART_DIR + N_REMOTES * DIR_REMOTE_SIZE <= CART_MAGIC, "directory fits below the registers");
_Static_assert(DIR_BTN + N_BUTTONS * DIR_BTN_SIZE <= DIR_REMOTE_SIZE, "buttons fit in a remote's entry");
