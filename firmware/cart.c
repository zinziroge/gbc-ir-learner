#include "cart.h"

#include <string.h>

#include "hardware/sync.h"
#include "store.h"

void cart_window_init(uint8_t *mem) {
    store_publish(mem);
    mem[CART_DONE] = 0;
    mem[CART_RESULT] = RES_OK;
    mem[CART_RES_LEN] = mem[CART_RES_LEN + 1] = 0;
    mem[CART_VER] = CART_VERSION;
    __dmb();
    memcpy(&mem[CART_MAGIC], "IRLC", 4);
}

uint8_t cart_do_command(uint8_t *mem, uint8_t *cmd_out) {
    __dmb();
    uint8_t cmd = mem[CART_CMD], seq = mem[CART_SEQ];
    uint8_t r = mem[CART_ARG_R], b = mem[CART_ARG_B];
    uint16_t len = mem[CART_ARG_LEN] | mem[CART_ARG_LEN + 1] << 8;
    uint16_t out_len = 0;
    uint8_t res;
    switch (cmd) {
    case CMD_SAVE: res = store_save_code(r, b, &mem[CART_DATA], len); break;
    case CMD_LOAD: res = store_load_code(r, b, &mem[CART_DATA], &out_len); break;
    case CMD_ERASE: res = store_erase(r, b); break;
    case CMD_NAME_REMOTE: res = store_name_remote(r, &mem[CART_NAME]); break;
    case CMD_NAME_BUTTON: res = store_name_button(r, b, &mem[CART_NAME]); break;
    default: res = RES_BADCMD; break;
    }
    store_publish(mem);
    mem[CART_RES_LEN] = out_len & 0xFF;
    mem[CART_RES_LEN + 1] = out_len >> 8;
    mem[CART_RESULT] = res;
    __dmb();
    mem[CART_DONE] = seq;  // GB はこれを待っている
    *cmd_out = cmd;
    return res;
}
