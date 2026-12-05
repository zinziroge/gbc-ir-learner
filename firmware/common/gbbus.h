// GB cartridge bus: ROM, RAM window and registers served from one 64 KB table.
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// What the console reads at each address (0000-FFFF). 0000-7FFF is the ROM,
// A000-BFFF the window/registers. Other ranges are never selected by the
// console's own logic, but the cartridge drives them anyway (harmless: the
// console ignores the cartridge data bus for its internal memory).
extern uint8_t gb_mem[0x10000];

// Copies the ROM into gb_mem and starts PIO0 + 2 DMA channels. The CPU is not
// involved in answering reads afterwards. Call as early as possible after
// reset: the console starts reading ~60 ms after powering the slot.
void gbbus_init(const uint8_t *rom, size_t rom_len);

// Pops one captured write. Returns false when none is pending.
bool gbbus_poll_write(uint16_t *addr, uint8_t *data);
