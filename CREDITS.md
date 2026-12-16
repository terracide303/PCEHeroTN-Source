# Credits

PCEHeroTN is built on the work of many people. Thank you all. These are ports: the credit belongs to them. I use Claude (an AI) to do the porting work, see [AI-DISCLOSURE.md](AI-DISCLOSURE.md). Licences and per-file origin: [NOTICE](NOTICE).

## The PC Engine core

- Gregory Estrade (Torlus): [FPGAPCE](https://github.com/Torlus/FPGAPCE), the original PC Engine in an FPGA that all of this comes from. He died in July 2025 ([announcement](https://tinkerdifferent.com/threads/passing-of-gregory-torlus-estrade.4501/)). Every PC Engine core descends from his work.
- The MiSTer TurboGrafx16 core ([MiSTer-devel/TurboGrafx16_MiSTer](https://github.com/MiSTer-devel/TurboGrafx16_MiSTer)): Sorgelig (MiSTer port), srg320 (the rewritten HuC6280 CPU and more), greyrogue, Kitrinx and dshadoff. I use its CPU, sound chip and clock logic.
- The MiST TurboGrafx16 core ([mist-devel/TurboGrafx16_FPGA](https://github.com/mist-devel/TurboGrafx16_FPGA)): the MiST developers. I use its video chips (VDC and VCE) and the top level.
- Alastair M. Robinson ([robinsonb5](https://github.com/robinsonb5)): his PC Engine SDRAM controller for MiST (`sdram_amr.sv`, with Gyorgy Szombathelyi and Till Harbaum in its header) and his write-ups on [retroramblings.net](https://retroramblings.net/?p=1635) showed me how to feed the PC Engine fast enough from SDRAM on this kind of board. The bank scheduling in `rtl/pce_sdram_bank2.v` is ported from his controller. His [jcapture2](https://github.com/robinsonb5/jcapture2) is the JTAG capture tool whose logic is in `rtl/jcapture.v`; the scripts in `tools/jcapture/` drive it.

## Borrowed parts (stored in this repository)

- SDRAM controller (`rtl/sdram_ungated.sv`): Till Harbaum and Mateusz Nalewajski, from [NanoMig](https://github.com/MiSTle-Dev/NanoMig). GPL-3.0-or-later.
- On-screen menu, SD card and USB input link (`source/fpga_companion/`): Till Harbaum and the [MiSTle-Dev](https://github.com/MiSTle-Dev) project, from [MiSTeryNano](https://github.com/MiSTle-Dev/MiSTeryNano) and NanoMig, by way of my [MSXnano-MiSTle](https://github.com/terracide303/MSXnano-MiSTle) fork.
- SD card reader (`source/fpga_companion/wondertang/`): WangXuan95, [FPGA-SDcard-Reader](https://github.com/WangXuan95/FPGA-SDcard-Reader) (GPL-3.0), with writing added by lfantoniosi in [WonderTANG](https://github.com/lfantoniosi/WonderTANG) (BSD-2-Clause). `crc16.v` carries a header by Kay Gorontzi.
- HDMI video and sound (`source/hdmi/`): Sameer Puri, [hdl-util/hdmi](https://github.com/hdl-util/hdmi), MIT OR Apache-2.0.
- `rtl/memory_ctrl.v`: the SDRAM controller of my MSXHeroTN, the first controller of the bring-up.

## Pico firmware

[FPGA-Companion](https://github.com/MiSTle-Dev/FPGA-Companion) by Till Harbaum and MiSTle-Dev, Apache-2.0, built for the RP2040 with a gamepad setup menu added, from the dev branch of [my fork](https://github.com/terracide303/FPGA-Companion/tree/dev). It is not part of this repository.

## Colours and scanlines

The Original colour table is the MiSTer TurboGrafx16 core's `palette.mif` (`tools/data/mister_tg16_palette_827d45f.mif`). The CRT-Lite scanline effect (`rtl/crt_lite_px.v`) is my own (PCEHeroTN / CRTLiteTN), modelled on how a CRT beam spreads.

## Only read, or used to check against

- [nand2mario's sdram-tang-nano-20k](https://github.com/nand2mario/sdram-tang-nano-20k) and [calint's tang-nano-20k riscv cache sdram](https://github.com/calint/tang-nano-20k--riscv--cache-sdram): working SDRAM controllers for this board, compared with mine. No code from them is stored here.
- MiSTle-Dev's [snescore](https://github.com/MiSTle-Dev/snescore): read for how it does SD writes and settings saving.
- Etron's Verilog model of the board's SDRAM (`sim/sdr2mx32.v`, found in the repositories above) and Adam Edvardsson's OpenCores SD card model (`sim/vendor/sdModel.v`, LGPL-2.1, via mczerski/SD-card-controller): used only in simulation.
- The HuC6270, HuC6260, HuC6280 and CD-ROM2 manuals, the PC Engine schematics and the Tang Nano 20K datasheet: they are what I checked the hardware against. They are not in this repository.

## Hardware

- Sipeed for the Tang Nano 20K.
- The makers of the MiSTeryShield20k.
- The Gowin EDA toolchain, [openFPGALoader](https://github.com/trabucayre/openFPGALoader), GHDL and Icarus Verilog.

The PC Engine and the game titles belong to NEC, Hudson Soft and the game makers. This project has nothing to do with them and contains none of their data.
