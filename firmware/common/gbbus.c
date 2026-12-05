#include "gbbus.h"

#include <string.h>

#include "board.h"
#include "gbbus.pio.h"
#include "hardware/dma.h"
#include "hardware/pio.h"
#include "hardware/structs/busctrl.h"

#define GB_PIO pio0

// GBBUS_MEM_SECTION: put the table in its own linker section (the Doom build
// places it in the top 64 KB of SRAM, above the zone memory).
#ifdef GBBUS_MEM_SECTION
__attribute__((section(GBBUS_MEM_SECTION)))
#endif
uint8_t gb_mem[0x10000] __attribute__((aligned(0x10000)));

static uint sm_rd, sm_oe, sm_wr;

void gbbus_init(const uint8_t *rom, size_t rom_len) {
    if (rom_len > 0x8000) rom_len = 0x8000;
    memset(gb_mem, 0xFF, sizeof gb_mem);
    memcpy(gb_mem, rom, rom_len);

    // DMA gets priority on the bus fabric over the CPUs.
    busctrl_hw->priority = BUSCTRL_BUS_PRIORITY_DMA_W_BITS | BUSCTRL_BUS_PRIORITY_DMA_R_BITS;

    PIO pio = GB_PIO;
    pio_set_gpio_base(pio, 0);
    uint off_rd = pio_add_program(pio, &gb_read_program);
    uint off_oe = pio_add_program(pio, &gb_oe_program);
    uint off_wr = pio_add_program(pio, &gb_write_program);
    sm_rd = pio_claim_unused_sm(pio, true);
    sm_oe = pio_claim_unused_sm(pio, true);
    sm_wr = pio_claim_unused_sm(pio, true);

    // D0-D7 belong to PIO0, inputs until gb_oe decides otherwise.
    for (uint i = 0; i < 8; i++) gpio_set_function(PIN_GB_D0 + i, GPIO_FUNC_PIO0);

    // gb_read
    pio_sm_config c = gb_read_program_get_default_config(off_rd);
    sm_config_set_in_pin_base(&c, PIN_GB_A0);
    sm_config_set_out_pins(&c, PIN_GB_D0, 8);
    sm_config_set_in_shift(&c, false, false, 32);
    sm_config_set_out_shift(&c, true, false, 32);
    pio_sm_init(pio, sm_rd, off_rd, &c);
    // X = upper half of the table address.
    pio_sm_put(pio, sm_rd, (uint32_t)gb_mem >> 16);
    pio_sm_exec(pio, sm_rd, pio_encode_pull(false, true));
    pio_sm_exec(pio, sm_rd, pio_encode_mov(pio_x, pio_osr));

    // gb_oe
    c = gb_oe_program_get_default_config(off_oe);
    sm_config_set_out_pins(&c, PIN_GB_D0, 8);
    sm_config_set_jmp_pin(&c, PIN_GB_WR);
    sm_config_set_out_shift(&c, true, false, 32);
    pio_sm_init(pio, sm_oe, off_oe, &c);
    pio_sm_set_consecutive_pindirs(pio, sm_oe, PIN_GB_D0, 8, false);

    // gb_write
    c = gb_write_program_get_default_config(off_wr);
    sm_config_set_in_pin_base(&c, PIN_GB_A0);
    sm_config_set_in_shift(&c, false, false, 32);
    sm_config_set_fifo_join(&c, PIO_FIFO_JOIN_RX);
    pio_sm_init(pio, sm_wr, off_wr, &c);

    // DMA: A moves each pushed address into B's read address and triggers it;
    // B copies one byte from the table into the TX FIFO.
    int ch_a = dma_claim_unused_channel(true);
    int ch_b = dma_claim_unused_channel(true);

    dma_channel_config cb = dma_channel_get_default_config(ch_b);
    channel_config_set_transfer_data_size(&cb, DMA_SIZE_8);
    channel_config_set_read_increment(&cb, false);
    channel_config_set_write_increment(&cb, false);
    channel_config_set_high_priority(&cb, true);
    dma_channel_configure(ch_b, &cb, &pio->txf[sm_rd], gb_mem, 1, false);

    dma_channel_config ca = dma_channel_get_default_config(ch_a);
    channel_config_set_transfer_data_size(&ca, DMA_SIZE_32);
    channel_config_set_read_increment(&ca, false);
    channel_config_set_write_increment(&ca, false);
    channel_config_set_dreq(&ca, pio_get_dreq(pio, sm_rd, false));
    channel_config_set_high_priority(&ca, true);
    dma_channel_configure(ch_a, &ca, &dma_hw->ch[ch_b].al3_read_addr_trig, &pio->rxf[sm_rd],
                          dma_encode_endless_transfer_count(), true);

    pio_enable_sm_mask_in_sync(pio, (1u << sm_rd) | (1u << sm_oe) | (1u << sm_wr));
}

// In RAM: called from core1's bus loop, which must not wait for flash.
bool __not_in_flash_func(gbbus_poll_write)(uint16_t *addr, uint8_t *data) {
    if (pio_sm_is_rx_fifo_empty(GB_PIO, sm_wr)) return false;
    uint32_t v = pio_sm_get(GB_PIO, sm_wr);
    *addr = v & 0xFFFF;
    *data = (v >> 16) & 0xFF;
    return true;
}
