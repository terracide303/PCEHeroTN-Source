# PCEHeroTN - PC Engine / TurboGrafx-16 on the Tang Nano 20K (source)

Source code (this page) - [Downloads, install guide and photos (PCEHeroTN-Beta)](https://github.com/terracide303/PCEHeroTN-Beta) - [PCEHero, the Icepi Zero 45F version](https://github.com/terracide303/PCEHero-Release)

This repository holds the FPGA source of PCEHeroTN: the Verilog and VHDL, the Gowin build scripts and constraints, the simulation benches and a few helper tools. If you only want to play, you don't need it. The bitstream, the Pico firmware and the install guide are in [PCEHeroTN-Beta](https://github.com/terracide303/PCEHeroTN-Beta). This page is for reading the code and for building it yourself.

This repository never contains game ROMs, the System Card, disc images, bitstreams or the manufacturers' manuals. The bitstreams are in PCEHeroTN-Beta, and you bring your own games.

## What it is

PCEHeroTN is a PC Engine / TurboGrafx-16 core for the Sipeed Tang Nano 20K (Gowin GW2AR-18C). It plays HuCard games (no CD-ROM games, no SuperGrafx) from an SD card, with HDMI picture and sound, an on-screen menu, USB gamepads and CRT-Lite scanlines.

The PC Engine itself is not mine. It goes back to Gregory Estrade's (Torlus) FPGAPCE and to the MiSTer and MiST TurboGrafx-16 cores built on it (see [CREDITS.md](CREDITS.md)). What I did is move it to the Tang Nano 20K and the Gowin toolchain: the VHDL changes that Gowin's parser needs, a memory system on the board's SDRAM, an HDMI output, a loader that reads games from the SD card, and the link to a Pico that runs the menu and reads the USB pads. It is not an official MiSTle core.

PCEHero, the version for the Icepi Zero 45F, was made from this one and has more features (CD-ROM games, Arcade Card, saves).

## Status

The latest release is Release Candidate 3 (RC3, bitstream checksum 0x8378), published as a bitstream in PCEHeroTN-Beta. I tested it on a Tang Nano 20K with a MiSTeryShield20k and a Pico, with USB gamepads. My note of 2026-10-09 says that a set of five games ran clean on it with scanlines off and with CRT-Lite, without glitches, and that the Colours option works. The Beta page shows photos of Raiden and Salamander running. Compared with RC1, RC3 is faster in busy scenes (R-Type II), no longer shows the graphics glitches that stopped RC2 (Darius, Mr Heli), boots bit-reversed US dumps such as Cadash (U), and has the S1 menu button, Reset in the menu, turbo, overscan and border options and colour bars when no game is loaded.

What does not work, or I haven't tested:

- RC3 needs a Pico. The bare Tang Nano with its own BL616 chip ran RC2, but I haven't tested it with RC3 and put it aside for now.
- A few games don't start, for example Street Fighter II (my notes say a 2.5 MB size entry is missing in the loader).
- HuCards only: no CD-ROM games, no SuperGrafx.
- Switching Scanlines moves the picture 2 lines up or down.
- With no SD card in the slot, choosing the SD card in the menu hangs the menu.
- A DB9 joystick works as player 1 on the shield, but I haven't confirmed that both fire buttons work.

The timing of this design is placement luck. The system clock has to clear 43.2 MHz, and my notes record builds that landed just above and just below it. Two builds of the same logic can behave differently on the board, which is why I check every build on the board before I say anything about it.

This repository stops at RC3. Later work (saving settings to an ini file on the SD card, a Master Audio Boost option) is not in it. I haven't published that part.

## Where the files come from

The history here is the history of the files in this repository, taken out of my private working repository, so it starts on 2026-08-23 and ends on 2026-10-10. Commits that only touched working notes, builds or documents are not in it. The tags rc1, rc2 and rc3 are the three release candidates. The main branch differs from the rc3 tag only in comments and in the licence list, according to my notes. I checked that with a script in the working repository and haven't rebuilt the bitstream from this repository.

## Hardware

- Tang Nano 20K (Sipeed), with its in-package SDRAM, HDMI and micro SD slot
- a Raspberry Pi Pico (RP2040) running my build of [FPGA-Companion](https://github.com/MiSTle-Dev/FPGA-Companion) with a Setup Gamepad menu added (a test firmware, the .uf2 is in PCEHeroTN-Beta). The Pico sits on a MiSTeryShield20k or is wired to the Tang on a breadboard, as in the FPGA-Companion wiring guide
- a micro SD card (FAT32) with your `.pce` files in a folder called `PCE`
- one or two USB gamepads, an HDMI screen

## Build it yourself

The builds run in Gowin EDA, and the scripts are Gowin Tcl scripts. Run them from the top folder of this repository.

```sh
gw_sh build_nano.tcl                                     # the real build, device GW2AR-LV18QN88C8/I7; output goes to impl/
openFPGALoader -b tangnano20k -f impl/pnr/pcehero_nano_tangnano20k.fs   # always flash with -f (flash, not SRAM)
```

Flashing without `-f` loads the bitstream into SRAM, which is gone when you unplug the board, and the board then silently comes back with the old one. The build script says the same in its header.

The other `build_*.tcl` files are bring-up and test builds (an SDRAM test, a video test, a build with the Gowin analyzer in it). `build_rom.tcl` is the first reference build from the bring-up (a game from the board's own flash, not from SD) and is kept as it is. I haven't run them again for this repository.

The files that the real build reads are `rtl/`, the vendored upstream code in `source/` and the three files `pcehero_nano.cst` (pins), `pcehero.sdc` (timing) and `build_nano.tcl`. The `.gao`, `.rao` and `.gprj` files are Gowin analyzer set-ups for the debug builds.

### Simulation

`sim/README.md` describes the GHDL bench for the VHDL core and `sim/README_VERILOG.md` the Icarus Verilog benches for my own glue logic, against models of the SDRAM, the flash and an SD card. Some benches need files that are not in this repository: a HuCard image (`sim/README.md` says where it goes), the ramdisk test data under `sim/vendor/testdata/`, and the NanoMig `sdram.sv` that `sim/README_VERILOG.md` names (the copy used by the build is `rtl/sdram_ungated.sv`). I haven't tried the benches again from this repository, so expect to fix a path or two. A passing simulation is not proof that something works on the board.

## Repository map

- `rtl/` my own and modified RTL: the top levels (`pcehero_nano_top.v` is the real one, the others are test builds), the SDRAM client and controller glue, the SD loader, the HDMI interface, the scandoubler and CRT-Lite scanlines, the joypad logic and the VHDL core adapted for Gowin
- `source/` vendored upstream code: the MiST and MiSTer core files the build uses, hdl-util's HDMI, and the FPGA side of FPGA-Companion with the SD card reader; see [NOTICE](NOTICE)
- `build_*.tcl`, `*.cst`, `*.sdc` Gowin build scripts, pin and timing constraints
- `sim/` GHDL and Icarus benches and models
- `tools/` helpers: palette and hex conversion, a disassembler, JTAG capture scripts, a host test of the HID parser
- `licenses/` licence texts of the third-party code
- `LICENCES.md` the short list of parts that state a licence, `NOTICE` the full table with the open points

## Contributing

Bug reports and test results are welcome: which game, which build, which board, what you saw. Please say what you tested on a real board and what only in simulation. Please don't add ROMs, the System Card, disc images or game data. Keep the licence headers of third-party files and add new third-party code to [NOTICE](NOTICE). If an AI helped with your change, a `Co-Authored-By` line in the commit is appreciated, as in this repository.

## Licence

The parts that are mine are meant to be GPL-3.0, see [LICENSE](LICENSE), because the code they are built on (NanoMig's SDRAM controller, the SD card reader, the FPGA-Companion RTL side) is GPL-3.0. The third-party parts and their licences are listed in [NOTICE](NOTICE). One thing is not settled: the original PC Engine core goes back to Torlus's FPGAPCE, which has no licence file ("All rights reserved", and he died in July 2025), and the MiSTer and MiST cores built on it have no licence file either and carry licence headers in only some files. NOTICE says what I found. The PC Engine and the games belong to NEC, Hudson Soft and the game makers; this project has nothing to do with them.

## Credits

Above all Gregory Estrade (Torlus), whose FPGAPCE every PC Engine core comes from, the people behind the MiSTer and MiST TurboGrafx-16 cores, Alastair M. Robinson, Till Harbaum and Mateusz Nalewajski, the MiSTle-Dev developers (FPGA-Companion, MiSTeryNano, NanoMig), WangXuan95, lfantoniosi (WonderTANG) and Sameer Puri. Everyone is in [CREDITS.md](CREDITS.md).

If it helps you, a coffee on [Ko-fi](https://ko-fi.com/terracide) helps me keep going. There is also a Discord for the PC Engine FPGA community: https://discord.gg/zsYdGqHXS

---

## AI disclosure

These are ports. I did not invent any of this. The PC Engine core grows from [Torlus's FPGAPCE](https://github.com/Torlus/FPGAPCE), the [MiSTer TurboGrafx16 core](https://github.com/MiSTer-devel/TurboGrafx16_MiSTer) and the [MiST TurboGrafx16 core](https://github.com/mist-devel/TurboGrafx16_FPGA); the framework, menu and firmware belong to [MiSTle-Dev](https://github.com/MiSTle-Dev) and Till Harbaum and the people behind FPGA-Companion; the PC Engine and its games are NEC's, Hudson's and the game makers'. I stand on the shoulders of giants, and all the credit goes to them (see [CREDITS.md](CREDITS.md)). My part is to bring their work to one more platform, the Tang Nano 20K.

I use Claude, Anthropic's AI (through Claude Code), wherever I can to get more cores onto this platform. Claude wrote most of the code, the tests and these pages: by my estimate roughly 80% of the work. I decide what gets built, I run the builds on real hardware, I test as well as I can, and I correct what is wrong. I say that something works only when I have seen it work on my board, and the [Status](#status) section keeps what I have seen apart from what I have not. AI-written code can contain mistakes that I didn't catch, so please tell me when something is wrong.

The commits show how much Claude did. Of the 485 commits in this repository, 437 (90 percent) carry a `Co-Authored-By: Claude` line. Full text: [AI-DISCLOSURE.md](AI-DISCLOSURE.md).
