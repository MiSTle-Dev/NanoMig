# NanoMig for Lattice ECP5 on ICEPi-Zero

This is a port of NanoMig to the [Lattice ECP5 FPGA family](https://www.latticesemi.com/en/Products/FPGAandCPLD/ECP5) and especially to the [LFE5U-25F](https://www.latticestore.com/products/tabid/417/categoryid/9/productid/122785/searchid/1/default.aspx?searchvalue=lfe5u*-25f-*bg256) on the [Icepi-Zero](https://github.com/cheyao/icepi-zero).

![IcePi-Zero and RP-Pico Breadboard Setup](icepizero_rpico.jpg)

It also runs on the [IcePi Carrier](https://github.com/MiSTle-Dev/Boards/tree/main/icepi_carrier).

## Current state

  - NanoMig working
  - ~~IDE temporarily disabled due to excessive logic usage~~ fixed
  - Joysticks and Companion through GPIO
  - ~~Temporary work-around for [flash clock issues](tests)~~ fixed
  - ~~HDMI signal are driven by logic. Should finally use DDR HW serializers or the like~~ fixed
  - ~~Uses OSD menu config from Gowin setup. Needs a custom config~~ fixed

## Setup

Joystick 0 and 1 are mapped to the GPIO as well as the Companion interface. Below
is the mapping of the companion interface.

![Wiring](wiring.png)

This can e.g. connected to the [RP2040 variant](https://github.com/MiSTle-Dev/FPGA-Companion/tree/main/src/rp2040) as seen in the photo of the breadboard setup above. For reliability, the SCK connection should not be wired directly but via a 220 ohms series resistor.

## Flashing

The core can be flashed using openFPGAloader using the following command:

```
openFPGALoader -cft231X --pins=7:3:5:6 -f impl/nanomig_impl.bit
```

Kickstart 1.3 needs to be flashed two times as the Amiga expects it to be mirrored in the 512k
kickstart address space:

```
openFPGALoader -cft231X --pins=7:3:5:6 --external-flash -o 0x400000 kick13.rom
openFPGALoader -cft231X --pins=7:3:5:6 --external-flash -o 0x440000 kick13.rom   
```

The NanoMig should boot to the kickstart splash screen even without anything connected to the
GPIO pins. The RP2040/FPGA Companion is needed to setup the on-screen-display and to
select a floppy disk image to boot from.

## Icepi-Zero XL with MC68881 and all 32MB RAM

The Icepi-Zero XL (LFE5U-45F) has room for an FPU. The Diamond project `nanomig_xl_fpu_32mb.ldf`
(headless: `pnmainc build_xl_fpu_32mb.tcl`) adds

  - the [MC68881](https://github.com/Kitrinx/MC68881) as coprocessor of the 68020
  - 20MB of Zorro III fast ram, so all of the 32MB SDRAM is in use

`nanomig_xl_fpu.ldf` is the same with the FPU only.

To use the Zorro III memory set **CPU** to **68020 32bit** in the OSD. **Fastmem** still controls the
Zorro II memory and should be set to **8MB** for the maximum. The regular **68020** setting remains
a 24 bit 68EC020 without Zorro III memory, for software that is not 32 bit clean. A Kickstart with
Zorro III support is required (2.0 or later). With Kickstart 1.3 use the 24 bit setting.

| Amiga address            | Size  | SDRAM (bytes)                      | Usage                       |
|--------------------------|-------|------------------------------------|-----------------------------|
| $000000                  | 2MB   | $0000000                           | Chip ram                    |
| $200000                  | 8MB   | $0200000, $0A00000, $0800000       | Zorro II fast ram           |
| $C00000                  | 1.5MB | $0600000                           | Slow ram                    |
| $F80000                  | 512kB | $0780000                           | Kickstart                   |
| first Zorro III board    | 16MB  | $1000000                           | Zorro III fast ram          |
| second Zorro III board   | 4MB   | $0C00000                           | Zorro III fast ram          |

The base addresses of the Zorro III boards are assigned by the Kickstart. The simulation in
[sim/zorro3_test](../../../sim/zorro3_test) verifies the memory map.

Tested on an Icepi-Zero XL: AmigaOS `Avail` reports 29360128 bytes (28MB) of fast ram, 8MB Zorro II
plus 20MB Zorro III, with slow ram disabled.

The 28MHz clock only just meets timing. Always check the timing report and, if needed, repeat
place and route with other placement seeds. With Diamond 3.14 one out of 11
seeds (`-t 4`, 28.7MHz) met timing.
