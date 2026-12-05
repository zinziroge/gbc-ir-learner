// Pin map and small helpers for the chromatic_cam boards.
//   default:          hardware/        (HM0360, mono, 4-bit DVP, 2 GPIO LEDs)
//   CC_BOARD_OV7675:  hardware_ov7675/ (OV7675, colour, 8-bit DVP, no GPIO LEDs)
// Source of truth: docs/spec.md section 3, hardware_ov7675/README.md and the
// netlists. The cart bus and microSD pins are the same on both.
#pragma once

#include <stdbool.h>
#include <stdint.h>
#include "pico/stdlib.h"

#ifndef CC_BOARD_OV7675
#define CC_BOARD_OV7675 0
#endif

#define PIN_NONE 0xFFu  // a signal this board does not have

// ---- GB cartridge bus (PIO0, GPIO base 0) ----
#define PIN_GB_A0       0   // A0..A15 = GP0..GP15
#define PIN_GB_D0       16  // D0..D7  = GP16..GP23
#define PIN_GB_RD       24  // /RD
#define PIN_GB_WR       25  // /WR
#define PIN_GB_CS       26  // /CS
#define PIN_GB_RES      27  // /RES: INPUT ONLY. Driving it low resets the console.
#define PIN_GB_PHI      28  // PHI

// ---- microSD (SPI0) ----
#define SD_SPI          spi0
#define PIN_SD_MISO     32
#define PIN_SD_CS       33
#define PIN_SD_SCK      34
#define PIN_SD_MOSI     35

#define CAM_I2C         i2c1

#if CC_BOARD_OV7675
#define BOARD_NAME      "OV7675"
// ---- OV7675 camera (2.8 V I/O; its inputs take 3.3 V, hardware_ov7675/README) ----
#define PIN_CAM_PWDN    29  // high = power down (10k pull-up to 2.8 V); the MCU pulls it low
#define PIN_CAM_VSYNC   30
#define PIN_CAM_HREF    31
#define PIN_CAM_PCLK    36
#define PIN_CAM_XCLK    37  // PWM slice 10 B, 25 MHz
#define PIN_CAM_SDA     38
#define PIN_CAM_SCL     39
#define PIN_CAM_D7      40  // D7..D0 = GP40..GP47 (reversed; PIO undoes it)
#define PIN_CAM_DATA_LAST 47
// No GPIO LEDs (only a power LED on +3V3), no card-detect switch, no audio.
#define PIN_LED1        PIN_NONE
#define PIN_LED2        PIN_NONE
#define PIN_SD_DET      PIN_NONE
#define PIN_CART_LAST   PIN_GB_PHI  // last pin of the cart bus solder check
#else
#define BOARD_NAME      "HM0360"
#define PIN_AUDIO_PWM   29  // AUDIO_IN circuit is not fitted

// ---- LEDs (active high) ----
#define PIN_LED1        30  // SD write
#define PIN_LED2        31  // status

#define PIN_SD_DET      36  // card-detect switch, internal pull-up

// ---- HM0360 camera (2.8 V I/O; never drive these pins high) ----
#define PIN_CAM_XSHUTDOWN 37  // low = off, released = on (10k pull-up to 2.8 V)
#define PIN_CAM_SDA     38
#define PIN_CAM_SCL     39
#define PIN_CAM_D0      40  // D0..D3 = GP40..GP43 (4-bit DVP)
#define PIN_CAM_PCLK    44
#define PIN_CAM_HREF    45
#define PIN_CAM_VSYNC   46
#define PIN_CAM_XSLEEP  47  // low = sleep, released = awake (10k pull-up to 2.8 V)
#define PIN_CART_LAST   PIN_AUDIO_PWM
#endif

// Puts every pin in a safe default state: cart bus as plain inputs without
// pulls, LEDs off, camera held in shutdown / power down, SD deselected.
void board_init(void);

static inline void led_set(uint pin, bool on) {
    if (pin != PIN_NONE) gpio_put(pin, on);
}

// Open-drain style control for the 2.8 V camera pins: either pull low or
// release and let the external pull-up take the line high.
static inline void od_low(uint pin) {
    gpio_put(pin, 0);
    gpio_set_dir(pin, GPIO_OUT);
}
static inline void od_release(uint pin) { gpio_set_dir(pin, GPIO_IN); }

// Reads the BOOTSEL button (SW1) at run time. Briefly stops flash access, so
// the other core must not be executing from flash when this is called.
bool board_bootsel_pressed(void);

// true when the SD card-detect switch reports a card. The switch polarity is
// not verified yet (hardware/README.md); SD_DET_ACTIVE_LOW selects it. The
// OV7675 board has no switch: always true (a missing card shows up when the
// card is initialised).
#ifndef SD_DET_ACTIVE_LOW
#define SD_DET_ACTIVE_LOW 1
#endif
static inline bool board_sd_detect(void) {
    if (PIN_SD_DET == PIN_NONE) return true;
    return gpio_get(PIN_SD_DET) == (SD_DET_ACTIVE_LOW ? 0 : 1);
}

// Raise the core voltage a little and run the system clock at `khz`.
void board_set_sys_clock(uint32_t khz);
