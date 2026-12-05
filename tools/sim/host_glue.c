// PC のシミュレータ用：カートの表（窓）とフラッシュを PC のメモリに置き、
// ファームの store.c と cart.c をそのまま動かす。tools/sim/gbsim.py が ctypes で呼ぶ。
#include <stdlib.h>
#include <string.h>

#include "cart.h"
#include "hardware/flash.h"
#include "store.h"

#define HOST_FLASH_BYTES 0x140000u  // 1MB + 保存 2 面 (256KB)

// [0] が __flash_binary_end（build.sh の --defsym）。プログラムの終わり = フラッシュの先頭の手前
uint8_t host_mem[16 + HOST_FLASH_BYTES] __attribute__((aligned(16)));
static uint8_t window[0x10000];
static unsigned n_erase, n_program;
static int fail_program;  // 1 にすると、次の書き込みを途中で止める（電源断のまね）

void flash_range_erase(uint32_t off, size_t count) {
    if (off % FLASH_SECTOR_SIZE || count % FLASH_SECTOR_SIZE || off + count > HOST_FLASH_BYTES) abort();
    memset(host_mem + 16 + off, 0xFF, count);
    n_erase++;
}

void flash_range_program(uint32_t off, const uint8_t *data, size_t count) {
    if (off % FLASH_PAGE_SIZE || count % FLASH_PAGE_SIZE || off + count > HOST_FLASH_BYTES) abort();
    if (fail_program) {  // 半分だけ書いて止まる
        count /= 2;
        fail_program = 0;
    }
    for (size_t i = 0; i < count; i++) host_mem[16 + off + i] &= data[i];  // NOR: 1 → 0 だけ
    n_program++;
}

uint8_t *sim_window(void) { return window; }
uint8_t *sim_flash(void) { return host_mem + 16; }
unsigned sim_flash_writes(void) { return n_program; }
void sim_fail_next_program(void) { fail_program = 1; }
void sim_flash_wipe(void) { memset(host_mem + 16, 0xFF, HOST_FLASH_BYTES); }

// 電源を入れたとき：窓を 0xFF にして、フラッシュから読む
void sim_boot(void) {
    memset(window, 0xFF, sizeof window);
    store_init();
    cart_window_init(window);
}

// GB の書き込み。命令なら実行して 0x100 | 結果、そうでなければ cart_window_write の値
int sim_write(uint16_t a, uint8_t d) {
    int w = cart_window_write(window, a, d);
    if (w == 2) {
        uint8_t cmd;
        return 0x100 | cart_do_command(window, &cmd);
    }
    return w;
}
