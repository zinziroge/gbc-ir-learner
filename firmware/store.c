// 学習したコードの保管。SRAM の st に全部を持ち、変えるたびにフラッシュへ書く。
//
// フラッシュには 2 面（A/B）を置き、交互に書く。書いている途中で電源が切れても、
// もう一方の面が残る。読むときは、magic と CRC が正しい面のうち seq の大きいほうを使う。
// 書くのは先頭から data[used] までなので、ふだんは 1〜2 セクタ（数十 ms）で済む。
//
// フラッシュを書くあいだは core0 の割り込みを止め、XIP も止まる。バスの応答（PIO + DMA）と
// 書き込みの取り込み（core1、RAM で動く）はフラッシュを使わないので止まらない。

#include "store.h"

#include <stddef.h>
#include <stdio.h>
#include <string.h>

#include "hardware/flash.h"
#include "hardware/sync.h"
#include "pico/stdlib.h"

#define STORE_MAGIC 0x31535249u  // "IRS1"
#define STORE_BYTES (128u * 1024u)
// フラッシュの 1MB から 2 面。プログラムは 1MB より手前に収まること（store_init で確かめる）。
#define FLASH_STORE_OFF (1024u * 1024u)

typedef struct {
    char name[NAME_LEN];
    uint16_t len;  // エントリ数。0 = 未学習
    uint16_t pad;
    uint32_t off;  // data[] の中の位置（バイト）
} button_t;

#define HDR_BYTES (16u + N_REMOTES * NAME_LEN + N_REMOTES * N_BUTTONS * sizeof(button_t))

typedef struct {
    uint32_t magic;
    uint32_t seq;   // 書くたびに 1 増やす。大きいほうの面が新しい
    uint32_t used;  // data[] の使っているバイト数
    uint32_t crc;   // 先頭から data[used] まで（この欄は 0 として）の CRC-32
    char remote[N_REMOTES][NAME_LEN];
    button_t button[N_REMOTES][N_BUTTONS];
    uint8_t data[STORE_BYTES - HDR_BYTES];
} store_t;
_Static_assert(sizeof(store_t) == STORE_BYTES, "store layout");
_Static_assert(STORE_BYTES % FLASH_SECTOR_SIZE == 0, "whole sectors");

static store_t st;
static int cur_slot = -1;  // 最後に読み書きした面（-1 = まだない）
static uint8_t state = STORE_NEW;
static bool flash_ok;      // プログラムが保存の場所と重なっていない
static uint32_t n_flash_writes, n_flash_errors;

static const store_t *slot_ptr(int slot) {
    return (const store_t *)(XIP_BASE + FLASH_STORE_OFF + (uint32_t)slot * STORE_BYTES);
}

static uint32_t image_len(uint32_t used) { return offsetof(store_t, data) + used; }

static uint32_t crc32_update(uint32_t crc, const uint8_t *p, size_t n) {
    crc = ~crc;
    while (n--) {
        crc ^= *p++;
        for (int k = 0; k < 8; k++) crc = (crc >> 1) ^ (0xEDB88320u & (0u - (crc & 1)));
    }
    return ~crc;
}

static uint32_t image_crc(const store_t *s, uint32_t len) {
    static const uint8_t zero[4];
    const uint8_t *p = (const uint8_t *)s;
    uint32_t c = crc32_update(0, p, offsetof(store_t, crc));
    c = crc32_update(c, zero, sizeof zero);
    uint32_t rest = offsetof(store_t, crc) + 4;
    return crc32_update(c, p + rest, len - rest);
}

static bool image_valid(const store_t *s) {
    if (s->magic != STORE_MAGIC || s->used > sizeof s->data) return false;
    if (image_crc(s, image_len(s->used)) != s->crc) return false;
    for (int r = 0; r < N_REMOTES; r++)
        for (int b = 0; b < N_BUTTONS; b++) {
            const button_t *bt = &s->button[r][b];
            if (bt->len > MAX_ENTRIES) return false;
            if (bt->len && (bt->off > s->used || bt->len * 2u > s->used - bt->off)) return false;
        }
    return true;
}

static void store_reset(void) {
    memset(&st, 0, sizeof st);
    st.magic = STORE_MAGIC;
    memset(st.remote, ' ', sizeof st.remote);
    for (int r = 0; r < N_REMOTES; r++)
        for (int b = 0; b < N_BUTTONS; b++) memset(st.button[r][b].name, ' ', NAME_LEN);
}

void store_init(void) {
    extern char __flash_binary_end;
    cur_slot = -1;
    flash_ok = (uintptr_t)&__flash_binary_end <= XIP_BASE + FLASH_STORE_OFF;
    int best = -1;
    bool any_magic = false;
    for (int i = 0; i < 2; i++) {
        const store_t *f = slot_ptr(i);
        if (f->magic == STORE_MAGIC) any_magic = true;
        if (image_valid(f) && (best < 0 || (int32_t)(f->seq - slot_ptr(best)->seq) > 0)) best = i;
    }
    store_reset();
    if (best >= 0) {
        memcpy(&st, slot_ptr(best), image_len(slot_ptr(best)->used));
        cur_slot = best;
        state = STORE_LOADED;
    } else {
        // 別のファームが使っていた場所なら magic がない（新規）。magic があるのに
        // 読めないなら、保存が壊れている
        state = any_magic ? STORE_BROKEN : STORE_NEW;
    }
}

uint8_t store_state(void) { return state; }

// st を、いま使っていないほうの面に書く
static uint8_t persist(void) {
    if (!flash_ok) {
        n_flash_errors++;
        return RES_FLASH;
    }
    int slot = cur_slot < 0 ? 0 : cur_slot ^ 1;
    st.seq++;
    uint32_t len = image_len(st.used);
    st.crc = image_crc(&st, len);
    uint32_t off = FLASH_STORE_OFF + (uint32_t)slot * STORE_BYTES;
    uint32_t erase_len = (len + FLASH_SECTOR_SIZE - 1) & ~(FLASH_SECTOR_SIZE - 1);
    uint32_t prog_len = (len + FLASH_PAGE_SIZE - 1) & ~(FLASH_PAGE_SIZE - 1);
    uint32_t ints = save_and_disable_interrupts();
    flash_range_erase(off, erase_len);
    flash_range_program(off, (const uint8_t *)&st, prog_len);
    restore_interrupts(ints);
    n_flash_writes++;
    if (memcmp((const void *)(XIP_BASE + off), &st, len) != 0) {
        n_flash_errors++;
        return RES_FLASH;
    }
    cur_slot = slot;
    state = STORE_LOADED;
    return RES_OK;
}

static button_t *button_at(uint8_t r, uint8_t b) {
    return (r < N_REMOTES && b < N_BUTTONS) ? &st.button[r][b] : NULL;
}

// コードを data[] から抜き、後ろを詰める
static void remove_code(button_t *bt) {
    if (!bt->len) return;
    uint32_t off = bt->off, n = bt->len * 2u;
    memmove(st.data + off, st.data + off + n, st.used - off - n);
    st.used -= n;
    for (int r = 0; r < N_REMOTES; r++)
        for (int b = 0; b < N_BUTTONS; b++) {
            button_t *x = &st.button[r][b];
            if (x->len && x->off > off) x->off -= n;
        }
    bt->len = 0;
    bt->off = 0;
}

uint8_t store_save_code(uint8_t r, uint8_t b, const uint8_t *src, uint16_t len) {
    button_t *bt = button_at(r, b);
    if (!bt || !len || len > MAX_ENTRIES) return RES_BADARG;
    uint32_t n = len * 2u;
    if (st.used - bt->len * 2u + n > sizeof st.data) return RES_NOSPACE;
    remove_code(bt);
    memcpy(st.data + st.used, src, n);
    bt->off = st.used;
    bt->len = len;
    st.used += n;
    return persist();
}

uint8_t store_load_code(uint8_t r, uint8_t b, uint8_t *dst, uint16_t *len) {
    button_t *bt = button_at(r, b);
    *len = 0;
    if (!bt) return RES_BADARG;
    if (!bt->len) return RES_EMPTY;
    memcpy(dst, st.data + bt->off, bt->len * 2u);
    *len = bt->len;
    return RES_OK;
}

uint8_t store_erase(uint8_t r, uint8_t b) {
    button_t *bt = button_at(r, b);
    if (!bt) return RES_BADARG;
    remove_code(bt);
    memset(bt->name, ' ', NAME_LEN);
    return persist();
}

// 名前を写す。フォントにない文字は '?'。変わらなければ false
static bool set_name(char *dst, const uint8_t *src) {
    char n[NAME_LEN];
    for (int i = 0; i < NAME_LEN; i++) n[i] = (src[i] >= 0x20 && src[i] < 0x60) ? (char)src[i] : '?';
    if (!memcmp(dst, n, NAME_LEN)) return false;
    memcpy(dst, n, NAME_LEN);
    return true;
}

uint8_t store_name_remote(uint8_t r, const uint8_t *name) {
    if (r >= N_REMOTES) return RES_BADARG;
    return set_name(st.remote[r], name) ? persist() : RES_OK;
}

uint8_t store_name_button(uint8_t r, uint8_t b, const uint8_t *name) {
    button_t *bt = button_at(r, b);
    if (!bt) return RES_BADARG;
    return set_name(bt->name, name) ? persist() : RES_OK;
}

void store_publish(uint8_t *mem) {
    for (int r = 0; r < N_REMOTES; r++) {
        uint8_t *e = mem + CART_DIR + r * DIR_REMOTE_SIZE;
        memcpy(e, st.remote[r], NAME_LEN);
        for (int b = 0; b < N_BUTTONS; b++) {
            uint8_t *p = e + DIR_BTN + b * DIR_BTN_SIZE;
            memcpy(p, st.button[r][b].name, NAME_LEN);
            p[NAME_LEN] = st.button[r][b].len & 0xFF;
            p[NAME_LEN + 1] = st.button[r][b].len >> 8;
        }
    }
    mem[CART_FREE] = (uint8_t)((sizeof st.data - st.used) * 100u / sizeof st.data);
    mem[CART_STORE] = state;
}

// ---- USB コンソール ----

void store_print_status(void) {
    unsigned codes = 0;
    for (int r = 0; r < N_REMOTES; r++)
        for (int b = 0; b < N_BUTTONS; b++) codes += st.button[r][b].len != 0;
    static const char *const names[] = {"loaded from flash", "new (nothing saved yet)",
                                        "BROKEN in flash (started empty)"};
    printf("store: %s, slot %d, seq %lu; %u codes, %lu of %u bytes used; flash writes %lu, errors %lu%s\n",
           names[state], cur_slot, (unsigned long)st.seq, codes, (unsigned long)st.used, (unsigned)sizeof st.data,
           (unsigned long)n_flash_writes, (unsigned long)n_flash_errors,
           flash_ok ? "" : " (PROGRAM OVERLAPS THE STORE: saving disabled)");
}

void store_print_dir(void) {
    for (int r = 0; r < N_REMOTES; r++) {
        printf("remote %d \"%.8s\"\n", r + 1, st.remote[r]);
        for (int b = 0; b < N_BUTTONS; b++) {
            const button_t *bt = &st.button[r][b];
            if (bt->len) printf("  button %2d \"%.8s\" %u entries\n", b + 1, bt->name, bt->len);
        }
    }
}

// 1 unit = 28 M-cycles（倍速 2.097152MHz）= 28 * 15625 / 32768 us
static unsigned units_to_us(uint16_t u) { return (unsigned)((uint64_t)u * 28u * 15625u / 32768u); }

bool store_print_code(uint8_t r, uint8_t b) {
    const button_t *bt = button_at(r, b);
    if (!bt) return false;
    printf("remote %d \"%.8s\" button %d \"%.8s\": %u entries (us, +mark -space)\n", r + 1, st.remote[r], b + 1,
           bt->name, bt->len);
    for (unsigned i = 0; i < bt->len; i++) {
        const uint8_t *p = st.data + bt->off + i * 2;
        printf("%c%u%s", (i & 1) ? '-' : '+', units_to_us(p[0] | p[1] << 8), (i % 10 == 9) ? "\n" : " ");
    }
    printf("\n");
    return true;
}
