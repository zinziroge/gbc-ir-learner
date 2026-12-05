// Board header for the OV7675 (colour) variant of the chromatic_cam cartridge
// (hardware_ov7675/). Same MCU, flash and crystal as chromatic_cam.h; the
// GPIO LEDs are gone (GP30/31 are camera sync inputs), so there is no
// PICO_DEFAULT_LED_PIN.

// pico_cmake_set PICO_PLATFORM=rp2350

#ifndef _BOARDS_CHROMATIC_CAM_OV7675_H
#define _BOARDS_CHROMATIC_CAM_OV7675_H

pico_board_cmake_set(PICO_PLATFORM, rp2350)

#define CHROMATIC_CAM_BOARD
#define CHROMATIC_CAM_OV7675

// RP2350B: 48 GPIOs.
#define PICO_RP2350A 0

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
