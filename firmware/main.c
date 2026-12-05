// IR 学習リモコンのカートリッジ（chromatic_cam の基板、RP2350B）。
//
// irlearn.gbc（32KB、MBC なし、CGB 専用、倍速で動く）をフラッシュから SRAM の 64KB の表
// （gb_mem）に写し、PIO0 + DMA（common/gbbus）が読み出しに答える。CPU は応答に関わらない
// ので、倍速の応答期限（約 400ns）は PIO と DMA だけで守る（1 周 100ns 前後の見込み）。
//
// 学習したコードを預かる（store.c、カートのフラッシュに保存）。GB とは A000-BFFF の窓で
// やりとりする（cart_regs.h、src/cart.inc）。
//   core1：GB の書き込みを拾って窓に写す。命令（CART_CMD）が来たら core0 に知らせる。
//          フラッシュを書いている間も止まらないよう、RAM だけで動く
//   core0：命令の実行とフラッシュへの保存、USB コンソール、LED、バスの測定
//
// LED（HM0360 版の基板だけ。OV7675 版には GPIO の LED がない）
//   LED1：アドレスバスが動いている（Chromatic がカートのコードを実行中）
//   LED2：ゆっくり点滅＝ファームが動いている。速い点滅＝バスが倍速で動いている

#include <stdio.h>
#include <string.h>

#include <stdlib.h>

#include "board.h"
#include "cart.h"
#include "console.h"
#include "gbbus.h"
#include "hardware/structs/sio.h"
#include "hardware/sync.h"
#include "hardware/watchdog.h"
#include "pico/bootrom.h"
#include "pico/multicore.h"
#include "pico/stdio_usb.h"
#include "pico/stdlib.h"
#include "store.h"

#define SYS_KHZ 200000

#define MEASURE_US 20000        // 1 回の測定の長さ
#define MEASURE_EVERY_MS 1000   // LED2 のための測定の間隔
// 倍速の判定。1 M サイクルは通常速度で 954ns（1.05MHz）、倍速で 477ns（2.10MHz）。
// アドレスは M サイクルにつき多くて 1 回しか変わらない（カートからの DMA 中を除く。
// この ROM はしない）ので、1.05MHz を大きく超えて変わっていれば倍速。
#define DOUBLE_ADDR_KHZ 1300
// Chromatic が倍速で PHI も速くするかは分からない。速くしていればそれでも判定する。
#define DOUBLE_PHI_KHZ 1500

extern const uint8_t gb_rom[], gb_rom_end[];

typedef struct {
    uint32_t us;              // 測った時間
    uint32_t addr_changes;    // A0-A15 が別の値に落ち着いた回数
    uint32_t phi_rises;       // PHI の立ち上がりの回数
    uint32_t rom_changes;     // そのうち行き先が 0000-7FFF だった回数
    uint16_t rom_lo, rom_hi;  // そのときのアドレスの最小と最大
} busrate_t;

static busrate_t last_rate;
// ROM のうち埋め草でない最後のバイト。rgblink は 0000-3FFF の空きを $00、rgbfix は
// 4000-7FFF を $FF で埋めるので、どちらでもない最後のバイトを探す（データの末尾が
// $00 なら数バイト手前になるが、判定の目安には足りる）。
static uint16_t rom_used_end;

// core1 が数える書き込み（/WR）。この ROM は 0000-7FFF に書かないので、そこへの書き込みが
// 見えたら GB のプログラムが暴走している疑いがある。
static volatile uint32_t n_writes, n_window_writes, n_rom_writes;
static volatile uint16_t last_rom_addr;
static volatile uint8_t last_rom_data;
static volatile uint32_t cmd_count;  // CART_CMD に書かれた回数

// core0 が実行した命令
static uint32_t n_cmds;
static uint8_t last_cmd, last_res;

// GB の書き込みを窓に写す（cart.h）。GB が読み返すのは早くても約 1us あと。
static void __not_in_flash_func(core1_main)(void) {
    for (;;) {
        uint16_t a;
        uint8_t d;
        if (!gbbus_poll_write(&a, &d)) continue;
        n_writes++;
        int w = cart_window_write(gb_mem, a, d);
        if (w) {
            n_window_writes++;
            if (w == 2) {
                __dmb();
                cmd_count++;
            }
        } else if (a < 0x8000) {
            n_rom_writes++;
            last_rom_addr = a;
            last_rom_data = d;
        }
    }
}

// A0-A15 と PHI を `us` マイクロ秒のあいだ見張って数える。1 回の読み取りは約 50ns
// （倍速の 1 M サイクル 477ns に 9 回ほど）。ビットごとの変わる時刻のずれで
// 途中の値を拾わないよう、続けて 2 回同じ値だったときだけ「変わった」と数える。
// フラッシュ待ちで間が空かないよう RAM で動かす。USB の割り込みで少し取りこぼす。
static void __not_in_flash_func(measure_bus)(uint32_t us, busrate_t *r) {
    uint32_t prev = sio_hw->gpio_in;
    uint32_t stable = prev & 0xFFFF;
    uint32_t changes = 0, rises = 0, rom_changes = 0;
    uint32_t lo = 0xFFFF, hi = 0;
    uint32_t t0 = time_us_32(), t;
    do {
        for (int i = 0; i < 256; i++) {
            uint32_t v = sio_hw->gpio_in;
            uint32_t a = v & 0xFFFF;
            if (a == (prev & 0xFFFF) && a != stable) {
                stable = a;
                changes++;
                if (a < 0x8000) {
                    rom_changes++;
                    if (a < lo) lo = a;
                    if (a > hi) hi = a;
                }
            }
            rises += (v & ~prev) >> PIN_GB_PHI & 1;
            prev = v;
        }
        t = time_us_32() - t0;
    } while (t < us);
    r->us = t;
    r->addr_changes = changes;
    r->phi_rises = rises;
    r->rom_changes = rom_changes;
    r->rom_lo = rom_changes ? lo : 0;
    r->rom_hi = rom_changes ? hi : 0;
}

static uint32_t khz(uint32_t count, uint32_t us) { return (uint32_t)((uint64_t)count * 1000 / us); }

static bool is_double_speed(const busrate_t *r) {
    return r->us && (khz(r->addr_changes, r->us) > DOUBLE_ADDR_KHZ || khz(r->phi_rises, r->us) > DOUBLE_PHI_KHZ);
}

// A0-A15 が数マイクロ秒のうちに変われば true。動いていない・電源の入っていない
// スロットではアドレスは止まっている。
static bool bus_moving(void) {
    uint32_t first = gpio_get_all() & 0xFFFF;
    uint32_t t0 = time_us_32();
    while (time_us_32() - t0 < 5)
        if ((gpio_get_all() & 0xFFFF) != first) return true;
    return false;
}

static void print_header(void) {
    char title[17];
    memcpy(title, &gb_mem[0x134], 16);
    title[16] = 0;
    for (int i = 0; i < 16; i++)
        if (title[i] && (title[i] < 0x20 || title[i] > 0x7E)) title[i] = '?';
    uint8_t hchk = 0;
    for (int a = 0x134; a <= 0x14C; a++) hchk = hchk - gb_mem[a] - 1;
    uint16_t gchk = 0;
    for (int a = 0; a < 0x8000; a++)
        if (a != 0x14E && a != 0x14F) gchk += gb_mem[a];
    uint8_t cgb = gb_mem[0x143];
    printf("ROM \"%s\", %u bytes (program 0000-%04X), %s, type %02X, header checksum %s, global checksum %s\n",
           title, (unsigned)(gb_rom_end - gb_rom), rom_used_end,
           cgb == 0xC0 ? "CGB only" : cgb == 0x80 ? "CGB/DMG" : "DMG", gb_mem[0x147],
           hchk == gb_mem[0x14D] ? "OK" : "NG", gchk == (gb_mem[0x14E] << 8 | gb_mem[0x14F]) ? "OK" : "NG");
}

static void cmd_stat(void) {
    print_header();
    measure_bus(MEASURE_US, &last_rate);
    const busrate_t *r = &last_rate;
    uint32_t addr_khz = khz(r->addr_changes, r->us), phi_khz = khz(r->phi_rises, r->us);
    if (!r->addr_changes) {
        printf("bus idle (the console is off or not running the cartridge); PHI %lu kHz\n", (unsigned long)phi_khz);
    } else {
        printf("bus running, %s: address %lu kHz, PHI %lu kHz (normal speed ~1050 kHz at most, double ~2100)\n",
               is_double_speed(r) ? "DOUBLE speed" : "normal speed", (unsigned long)addr_khz, (unsigned long)phi_khz);
        // この ROM は 0100 より前（RST、割り込みのベクタ）を使わない（0100-014F は起動時に
        // 本体がヘッダを読む）。暴走すると $FF（RST 38h）を実行して 0038 に来たり、
        // 埋め草の領域を読んだりする。
        if (r->rom_changes) {
            bool inside = r->rom_lo >= 0x100 && r->rom_hi <= rom_used_end;
            printf("ROM reads %04X-%04X: %s\n", r->rom_lo, r->rom_hi,
                   inside ? "inside the program" : "OUTSIDE the program (the GB code may have crashed)");
        } else {
            printf("no ROM reads (the GB code is not running from the cartridge)\n");
        }
    }
    printf("writes %lu: to the window %lu, to the ROM area %lu", (unsigned long)n_writes,
           (unsigned long)n_window_writes, (unsigned long)n_rom_writes);
    if (n_rom_writes) printf(" (last %02X at %04X; this ROM never writes there)", last_rom_data, last_rom_addr);
    printf("\n");
    printf("commands %lu", (unsigned long)n_cmds);
    if (n_cmds) printf(" (last %02X, result %u)", last_cmd, last_res);
    printf("\n");
    store_print_status();
}

// code <リモコン 1-8> <ボタン 1-12>
static void cmd_code(int argc, char **argv) {
    if (argc != 3 || !store_print_code((uint8_t)(atoi(argv[1]) - 1), (uint8_t)(atoi(argv[2]) - 1)))
        printf("usage: code <remote 1-%d> <button 1-%d>\n", N_REMOTES, N_BUTTONS);
}

int main(void) {
    board_init();
    board_set_sys_clock(SYS_KHZ);
    gbbus_init(gb_rom, gb_rom_end - gb_rom);  // Chromatic はスロットの電源を入れて約 60ms で読み始める
    multicore_launch_core1(core1_main);
    store_init();   // GB が窓を見るのは起動画面のあと（数秒後）
    cart_window_init(gb_mem);
    stdio_init_all();

    rom_used_end = 0x7FFF;
    while (rom_used_end > 0x150 && (gb_mem[rom_used_end] == 0x00 || gb_mem[rom_used_end] == 0xFF)) rom_used_end--;

    bool was_connected = false;
    uint32_t last_moving = 0, last_measure = 0, cmd_done = 0;
    bool double_speed = false;
    for (;;) {
        uint32_t c = cmd_count;
        if (c != cmd_done) {
            cmd_done = c;
            last_res = cart_do_command(gb_mem, &last_cmd);
            n_cmds++;
        }

        uint32_t now = to_ms_since_boot(get_absolute_time());
        if (bus_moving()) last_moving = now;
        bool moving = last_moving && now - last_moving < 200;
        led_set(PIN_LED1, moving);

        if (now - last_measure >= MEASURE_EVERY_MS) {
            last_measure = now;
            measure_bus(MEASURE_US, &last_rate);
            double_speed = is_double_speed(&last_rate);
        }
        led_set(PIN_LED2, (now / (double_speed ? 125 : 500)) % 2);

        bool connected = stdio_usb_connected();
        if (connected && !was_connected) {
            printf("\nIR learner cartridge (" BOARD_NAME " board). commands: stat, dir, code R B, usbboot, reset\n");
            cmd_stat();
            console_prompt();
        }
        was_connected = connected;
        int argc;
        char **argv;
        if (console_poll(&argc, &argv)) {
            if (!strcmp(argv[0], "stat")) cmd_stat();
            else if (!strcmp(argv[0], "dir")) store_print_dir();
            else if (!strcmp(argv[0], "code")) cmd_code(argc, argv);
            else if (!strcmp(argv[0], "usbboot")) reset_usb_boot(0, 0);
            else if (!strcmp(argv[0], "reset")) watchdog_reboot(0, 0, 0);
            else printf("unknown command\n");
            console_prompt();
        }
    }
}
