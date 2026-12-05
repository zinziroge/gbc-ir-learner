#include "board.h"

#include "hardware/clocks.h"
#include "hardware/structs/ioqspi.h"
#include "hardware/structs/sio.h"
#include "hardware/sync.h"
#include "hardware/vreg.h"

static void input_no_pull(uint pin) {
    gpio_init(pin);
    gpio_set_dir(pin, GPIO_IN);
    gpio_disable_pulls(pin);
}

void board_init(void) {
    // Cart bus: the console drives these. No pulls, in particular none on
    // /RES, which the console pulls up and which resets it when low.
    for (uint pin = PIN_GB_A0; pin <= PIN_GB_PHI; pin++) input_no_pull(pin);

    // SD: CS high (deselected).
    gpio_init(PIN_SD_CS);
    gpio_put(PIN_SD_CS, 1);
    gpio_set_dir(PIN_SD_CS, GPIO_OUT);

#if CC_BOARD_OV7675
    // Camera: PWDN released (the 10k pull-up keeps the sensor powered down),
    // XCLK low, everything else an input without pulls (the 2.8 V side has
    // its own pull-ups on SDA/SCL).
    input_no_pull(PIN_CAM_PWDN);
    gpio_init(PIN_CAM_XCLK);
    gpio_put(PIN_CAM_XCLK, 0);
    gpio_set_dir(PIN_CAM_XCLK, GPIO_OUT);
    input_no_pull(PIN_CAM_VSYNC);
    input_no_pull(PIN_CAM_HREF);
    input_no_pull(PIN_CAM_PCLK);
    input_no_pull(PIN_CAM_SDA);
    input_no_pull(PIN_CAM_SCL);
    for (uint pin = PIN_CAM_D7; pin <= PIN_CAM_DATA_LAST; pin++) input_no_pull(pin);
#else
    gpio_init(PIN_AUDIO_PWM);
    gpio_set_dir(PIN_AUDIO_PWM, GPIO_IN);
    gpio_pull_down(PIN_AUDIO_PWM);

    gpio_init(PIN_LED1);
    gpio_set_dir(PIN_LED1, GPIO_OUT);
    gpio_put(PIN_LED1, 0);
    gpio_init(PIN_LED2);
    gpio_set_dir(PIN_LED2, GPIO_OUT);
    gpio_put(PIN_LED2, 0);

    // SD card detect with the internal pull-up.
    gpio_init(PIN_SD_DET);
    gpio_set_dir(PIN_SD_DET, GPIO_IN);
    gpio_pull_up(PIN_SD_DET);

    // Camera: hold in shutdown and sleep. Everything else is an input without
    // pulls (the 2.8 V side has its own pull-ups).
    input_no_pull(PIN_CAM_XSHUTDOWN);
    od_low(PIN_CAM_XSHUTDOWN);
    input_no_pull(PIN_CAM_XSLEEP);
    od_low(PIN_CAM_XSLEEP);
    input_no_pull(PIN_CAM_SDA);
    input_no_pull(PIN_CAM_SCL);
    for (uint pin = PIN_CAM_D0; pin <= PIN_CAM_VSYNC; pin++) input_no_pull(pin);
#endif
}

// From pico-examples picoboard/button (BSD-3-Clause).
bool __no_inline_not_in_flash_func(board_bootsel_pressed)(void) {
    const uint CS_PIN_INDEX = 1;
    uint32_t flags = save_and_disable_interrupts();

    // Float the flash CS so the button (1k to GND) can pull it low.
    hw_write_masked(&ioqspi_hw->io[CS_PIN_INDEX].ctrl,
                    GPIO_OVERRIDE_LOW << IO_QSPI_GPIO_QSPI_SS_CTRL_OEOVER_LSB,
                    IO_QSPI_GPIO_QSPI_SS_CTRL_OEOVER_BITS);
    for (volatile int i = 0; i < 1000; ++i) {
    }
    bool pressed = !(sio_hw->gpio_hi_in & SIO_GPIO_HI_IN_QSPI_CSN_BITS);
    hw_write_masked(&ioqspi_hw->io[CS_PIN_INDEX].ctrl,
                    GPIO_OVERRIDE_NORMAL << IO_QSPI_GPIO_QSPI_SS_CTRL_OEOVER_LSB,
                    IO_QSPI_GPIO_QSPI_SS_CTRL_OEOVER_BITS);

    restore_interrupts(flags);
    return pressed;
}

void board_set_sys_clock(uint32_t khz) {
    if (khz > 150000) {
        vreg_set_voltage(VREG_VOLTAGE_1_15);
        sleep_ms(2);
    }
    set_sys_clock_khz(khz, true);
}
