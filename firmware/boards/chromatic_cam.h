// Board header for the chromatic_cam cartridge (hardware/).
// RP2350B (QFN-80) + W25Q128JVSIQ (16 MB), 12 MHz crystal, circuit copied from
// the Raspberry Pi "Minimal RP2350B" design.

// pico_cmake_set PICO_PLATFORM=rp2350

#ifndef _BOARDS_CHROMATIC_CAM_H
#define _BOARDS_CHROMATIC_CAM_H

pico_board_cmake_set(PICO_PLATFORM, rp2350)

#define CHROMATIC_CAM_BOARD

// RP2350B: 48 GPIOs.
#define PICO_RP2350A 0

// No UART is broken out; debug output goes over USB CDC.
#define PICO_DEFAULT_LED_PIN 31

#define PICO_BOOT_STAGE2_CHOOSE_W25Q080 1
#ifndef PICO_FLASH_SPI_CLKDIV
#define PICO_FLASH_SPI_CLKDIV 2
#endif

pico_board_cmake_set_default(PICO_FLASH_SIZE_BYTES, (16 * 1024 * 1024))
#ifndef PICO_FLASH_SIZE_BYTES
#define PICO_FLASH_SIZE_BYTES (16 * 1024 * 1024)
#endif

pico_board_cmake_set_default(PICO_RP2350_A2_SUPPORTED, 1)
#ifndef PICO_RP2350_A2_SUPPORTED
#define PICO_RP2350_A2_SUPPORTED 1
#endif

#endif
