cmake_minimum_required(VERSION 3.13)

# IR 学習リモコンのカートリッジ（chromatic_cam の基板の RP2350B）。
# irlearn.gbc をフラッシュに入れ、起動時に SRAM の 64KB の表へ写して、
# PIO0 + DMA（common/gbbus）が Chromatic の読み出しに答える。
# 基板：hm0360（chromatic_cam の hardware/、既定）または ov7675（hardware_ov7675/）。
# 違いは GPIO の LED の有無とカメラのピンだけ（カメラは使わず、止めておく）。
#   cmake -S firmware -B build/fw_ov7675 -DCC_BOARD=ov7675
set(CC_BOARD hm0360 CACHE STRING "board variant: hm0360 or ov7675")
if(CC_BOARD STREQUAL "ov7675")
    set(PICO_BOARD chromatic_cam_ov7675)
    set(CC_PRODUCT_SUFFIX " ov7675")
elseif(CC_BOARD STREQUAL "hm0360")
    set(PICO_BOARD chromatic_cam)
    set(CC_PRODUCT_SUFFIX "")
else()
    message(FATAL_ERROR "CC_BOARD must be hm0360 or ov7675")
endif()
set(PICO_BOARD_HEADER_DIRS ${CMAKE_CURRENT_LIST_DIR}/boards)
include($ENV{PICO_SDK_PATH}/external/pico_sdk_import.cmake)

project(irlearn_cart C CXX ASM)
set(CMAKE_C_STANDARD 11)
pico_sdk_init()

# ---- 載せる ROM：先にリポジトリの直下で make しておく ----
set(IRLEARN_ROM ${CMAKE_CURRENT_LIST_DIR}/../irlearn.gbc CACHE FILEPATH "GB ROM served by the cartridge")
if(NOT EXISTS ${IRLEARN_ROM})
    message(FATAL_ERROR "${IRLEARN_ROM} がない。先にリポジトリの直下で make する")
endif()
# ROM が変わったらヘッダを調べ直す
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS ${IRLEARN_ROM})
file(SIZE ${IRLEARN_ROM} rom_size)
file(READ ${IRLEARN_ROM} rom_hdr OFFSET 327 LIMIT 3 HEX)  # 0x147 種類, 0x148 ROM サイズ, 0x149 RAM サイズ
# このファームはバンク切り替えをしない：MBC なし・32KB だけを受ける。A000-BFFF はカート RAM
# ではなく、学習したコードを預かる窓（cart_regs.h）として答える
if(NOT rom_size EQUAL 32768 OR NOT rom_hdr STREQUAL "000000")
    message(FATAL_ERROR "${IRLEARN_ROM}: ${rom_size} バイト、ヘッダ 0147-0149 = ${rom_hdr}。"
                        "32KB・MBC なし（ヘッダ 000000）の ROM だけを載せられる")
endif()
configure_file(${CMAKE_CURRENT_LIST_DIR}/rom.S.in ${CMAKE_CURRENT_BINARY_DIR}/rom.S @ONLY)
set_source_files_properties(${CMAKE_CURRENT_BINARY_DIR}/rom.S PROPERTIES OBJECT_DEPENDS ${IRLEARN_ROM})

# ---- ファーム ----
set(COMMON ${CMAKE_CURRENT_LIST_DIR}/common)
add_executable(irlearn
    main.c
    cart.c
    store.c
    ${CMAKE_CURRENT_BINARY_DIR}/rom.S
    ${COMMON}/board.c
    ${COMMON}/console.c
    ${COMMON}/gbbus.c
)
target_include_directories(irlearn PRIVATE ${COMMON})
pico_generate_pio_header(irlearn ${COMMON}/gbbus.pio)
if(CC_BOARD STREQUAL "ov7675")
    target_compile_definitions(irlearn PRIVATE CC_BOARD_OV7675=1)
endif()
target_compile_options(irlearn PRIVATE -Wall -Wextra -Wno-unused-parameter)
target_compile_definitions(irlearn PRIVATE
    USBD_PRODUCT="IR learner cart${CC_PRODUCT_SUFFIX}"
    PICO_STDIO_USB_CONNECT_WAIT_TIMEOUT_MS=0)
target_link_libraries(irlearn
    pico_stdlib pico_bootrom pico_multicore
    hardware_pio hardware_dma hardware_vreg hardware_clocks hardware_watchdog hardware_flash)
pico_enable_stdio_usb(irlearn 1)
pico_enable_stdio_uart(irlearn 0)
pico_add_extra_outputs(irlearn)
