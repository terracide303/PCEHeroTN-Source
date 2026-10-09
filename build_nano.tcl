# PCEHeroTN - THE REAL BUILD. The PC Engine on NanoMig's SDRAM controller.
#
# build_rom.tcl is the reference and is NOT touched by this. That build boots
# the game on about half of power-ups and is the only configuration that has
# ever put a picture on screen; it stays the baseline until this one beats it.
#
# Differences from build_rom.tcl: pcehero_nano_top.v instead of
# pcehero_rom_top.v, and pce_sdram_ctrl.v + source/nanomig/sdram.sv instead of
# memory_ctrl.v. #86/#24: pce_slots.v is no longer built here -- the controller
# derives its sync from video_ce + a failsafe, so nothing needs the phases.
#
# The ROM must be in flash first, same as build_rom:
#   openFPGALoader -b tangnano20k --external-flash -o 0x400000 game.pce
#
# WHAT TO EXPECT. The two halves fail independently.
#
#   The CPU half is forgiving -- ROM_RDY stalls the HuC6280 -- so expect MAX_AR
#   to reach $13 (full VDC init), and expect it on EVERY boot rather than half.
#   That is the result this whole exercise is for.
#
#   The VDC half cannot be stalled and is the fussy one. A wrong or absent
#   picture WITH a healthy MAX_AR is a pass for the memory work and a tuning job
#   for the video slot, not a failure of this build.
#
# Report Fmax before flashing, as always. Baseline: build_rom.tcl at clk_sys
# 45.307 MHz, clk_ram 173.693 MHz. The sdtest builds put NanoMig's controller
# alone at clk_ram 152-181 MHz, so there is room, but this is the first build
# where it shares the chip with the whole core.
#
#
# The 1.2 build with VRAM actually connected, through MSXHeroTN's SDRAM
# controller (rtl/memory_ctrl.v, 16-bit writes) and rtl/pce_slots.v generating
# the four-phase memory cycle it keys off.
#
# The SDRAM needs no pin constraints: the GW2AR has it in-package and Gowin
# infers the connection from the O_sdram_*/IO_sdram_dq port names. Same as
# MSXHeroTN, whose .cst has no SDRAM entries either.
#
# The ROM must be written to flash first:
#   openFPGALoader -b tangnano20k --external-flash -o 0x400000 game.pce
#
# This is the build where a blank screen stops being expected. The CPU finally
# has real code, so it should program the VDC and draw something.
#
# Phase 0's build.tcl keeps VRAM in block RAM and is the baseline: it proves
# the core fits and closes timing. Keep it working. This one moves VRAM out,
# which is what makes room for video, the OSD, the SD path and the ROM loader.
#
# Tree: MiST's VDC and top (they have RAM_RD and external-RAM support) with
# MiSTer's CPU and PSG, already ported and fixed. See rtl/pce_top_extram.vhd.
#
# There will be a second, separate CD-ROM core -- see docs/PLAN.md. The two
# cannot be combined: CD needs 64 KB of ADPCM RAM and this build already uses
# 93% of the chip's block RAM.
#
# Featureless on purpose: no video, no sound, no ROM. It exists to answer
# whether the PC Engine core fits the GW2AR-18 and closes timing at 43.2 MHz.
#
# The CD files, mb128, arcade, cheats and the Altera dpram/sdram are all
# deliberately absent -- see docs/PORTING.md. rtl/ overrides source/mister/
# where both have a file: dpram.vhd and pce_top.vhd are ours.

set_device GW2AR-LV18QN88C8/I7 -device_version C

# --- ours -------------------------------------------------------------------
add_file rtl/pcehero_nano_top.v
add_file rtl/joypad.v      ;# #32: joypad I/O-port protocol decode
add_file source/fpga_companion/fpga_companion.v  ;# #32: vendored from MSXnano-MiSTle/
add_file source/fpga_companion/hid.v              ;# CoreSwitch's own already-working
add_file source/fpga_companion/mcu_spi_new.v       ;# copy (Apache-2.0, MiSTle-Dev/
add_file source/fpga_companion/sys_ctrl.v          ;# FPGA-Companion upstream). #30 added
                                                    ;# one new instance (sdc_inst) and its
                                                    ;# ports to fpga_companion.v itself --
                                                    ;# no longer unmodified, see its header.
add_file source/fpga_companion/sdc.v   ;# #30: new, not vendored -- decodes SPI_SDC_INSERTED/
                                        ;# DIRECT (SPI target 3), see the file's own header
add_file source/fpga_companion/sdc_mcu_read.v  ;# #31: new, not vendored -- decodes SPI target
                                                ;# 3's MCU-initiated STATUS/MCU_READ, the real
                                                ;# fix for "no disk" in the OSD file browser
add_file source/fpga_companion/wondertang/sd_reader.sv    ;# #30: vendored from MSXnano-MiSTle
add_file source/fpga_companion/wondertang/sdcmd_ctrl.sv   ;# (itself WonderTANG, BSD-2-Clause),
add_file source/fpga_companion/wondertang/crc16.v          ;# one Icarus-compat fix (named the
                                                             ;# previously-anonymous crc instance),
                                                             ;# see wondertang/README.md/LICENSE
add_file rtl/sdc_mcu_buffer.v   ;# #31: new -- dual-clock 512-byte bridge, clk_pixel <-> clk_sys
add_file rtl/rom_sdc_loader.v   ;# #30/#31: the shared SD engine (arbiter + both read clients),
                                 ;# see the file's own header for the design and #30's/#31's
                                 ;# real, sim-proven history
add_file source/fpga_companion/osd_u8g2.v  ;# F12 OSD overlay, vendored unmodified from
                                            ;# MSXnano-MiSTle (itself MiSTle-Dev/MiSTeryNano
                                            ;# upstream), GPLv3 -- see the file's own header
add_file rtl/pce_reset_seq.v   ;# #112: core-release sequencing, pulled out for reuse/test
add_file rtl/rom_loader.v
add_file rtl/sdc_write_bridge.v   ;# #31 round 22: SD write-catcher's want/ack -> req/busy bridge,
                                   ;# feeds its own dedicated pce_sdram_bank2.v port (sdcw_*)
add_file rtl/wram_sdram.v   ;# 103: CPU work RAM -> SDRAM client (inert at WRAM_SDRAM=0)
add_file rtl/flash_reader.v
add_file rtl/pce_scandoubler.v   ;# #106: console-timed video -> bare DVI encoder
add_file rtl/crt_lite_px.v       ;# #133: CRT-Lite beam kernel, vendored from CRTLiteTN
add_file rtl/pce_colour_pal.v    ;# #162: OSD Colours -- MiSTer palette as LUT logic (generated, tools/gen_colour_pal.py)
add_file rtl/pce_hdmi_di.v        ;# #34: data-island layer on the scandoubler raster (audio + InfoFrames)
add_file rtl/pce_video.v         ;# #106: no longer instantiated by pcehero_nano_top; kept in the list
add_file rtl/pce_sdram_ctrl.v
# #112: pce_sdram_bank2.v + its per-client adapter -- generate-gated out of
# elaboration entirely at SDRAM_BANK2=0 (bb814e9 confirmed neither file even
# appears in that build's synthesis log), but the module still has to be in
# the file list for SDRAM_BANK2=1 to elaborate at all (EX3937 otherwise).
add_file rtl/pce_sdram_bank2.v
add_file rtl/pce_sdram_bank2_client.v
# #101: rtl/sdram_ungated.sv is source/nanomig/sdram.sv + one knob (UNGATE_CHIPSET,
# default 0 = byte-identical bitstream). Set by pcehero_nano_top.v localparam
# UNGATE_VDC_SYNC. To revert: restore `add_file source/nanomig/sdram.sv` here.
add_file rtl/sdram_ungated.sv       ;# GPLv3, adaptation of source/nanomig/sdram.sv -- see its header
# #104: clocks_slow.v (27*25/8 = 84.375 MHz -> clk_sys 42.1875) in place of the
# protected rtl/clocks.v, so route B (WRAM_SDRAM=1 + VRAM_BRAM=1) builds at a
# clock it meets. To revert: restore `add_file rtl/clocks.v` here and flip the
# two localparams in pcehero_nano_top.v. rtl/clocks.v is untouched -- the
# reference build (build_rom.tcl) still uses it at 86.4/43.2.
add_file rtl/clocks_slow.v
add_file rtl/init_pkg.vhd  ;# generated -- tools/hex2vhdl.py
add_file rtl/dpram.vhd
add_file rtl/vram_bram.vhd ;# #96: VRAM-as-BSRAM wrapper, only elaborated when VRAM_BRAM=1
add_file rtl/wram_bram.vhd ;# #120: work-RAM-as-BSRAM PROBE, only elaborated when WRAM_BRAM=1
add_file rtl/dprom.vhd     ;# read-only, for the 24-bit volume table
add_file rtl/pce_top_extram.vhd
add_file rtl/huc6270.vhd   ;# overrides source/mister -- Gowin case-expression fix
add_file rtl/psg.vhd       ;# overrides source/mister -- LFO xor width
add_file rtl/cd_stub_mist.vhd ;# MiST interface -- NOT rtl/cd_stub.vhd, see its header

# --- the PC Engine, vendor-neutral VHDL from MiSTer -------------------------
add_file source/mist/huc6260.vhd
add_file source/mist/huc6202.vhd
add_file source/mister/CEGen.vhd
add_file source/mister/HUC6280/HUC6280.vhd
add_file source/mister/HUC6280/HUC6280_PKG.vhd
add_file source/mister/HUC6280/HUC6280_CPU.vhd
add_file source/mister/HUC6280/HUC6280_ALU.vhd
add_file source/mister/HUC6280/HUC6280_AG.vhd
add_file source/mister/HUC6280/AddSubBCD.vhd
add_file source/mister/HUC6280/HUC6280_MC.vhd

add_file pcehero_nano.cst
add_file pcehero.sdc

# hdl-util/hdmi, and the -verilog_std these .sv files need. Both learned from
# build_hdmi_test.tcl -- without the std they parse as Verilog-2001 and every
# `logic` is a syntax error.
add_file source/hdmi/hdmi.sv
add_file source/hdmi/serializer.sv
add_file source/hdmi/tmds_channel.sv
add_file source/hdmi/packet_assembler.sv
add_file source/hdmi/packet_picker.sv
add_file source/hdmi/audio_clock_regeneration_packet.sv
add_file source/hdmi/audio_info_frame.sv
add_file source/hdmi/audio_sample_packet.sv
add_file source/hdmi/auxiliary_video_information_info_frame.sv
add_file source/hdmi/source_product_description_info_frame.sv

# #129: jcapture2 (github.com/robinsonb5/jcapture2, commit 875305d, GPLv3),
# vendored unmodified -- JTAG logic-capture probe, only elaborated when
# JCAPTURE=1 (see the generate guard next to WRAM_BRAM's own in
# pcehero_nano_top.v). vjtag_sync_fifo.v is jcapture.v's own FIFO dependency,
# not named in #129's shorthand plan but required for elaboration (EX3937
# otherwise) -- same must-be-in-the-file-list-either-way situation as
# pce_sdram_bank2.v above. Added LAST, deliberately: jcapture.v/
# vjtag_gw2a.v/vjtag_sync_fifo.v set `default_nettype none` and (unlike this
# project's other GPLv3 vendor drops -- sdram_ungated.sv, pce_sdram_bank2.v --
# which reset it) never set it back to `wire`; Gowin's analyzer carries that
# state across the whole add_file list, not per-file, so anything added AFTER
# these broke (confirmed: every hdmi/*.sv file failed EX3094 "net type must
# be explicitly specified" when these were ordered earlier). Keep last.
add_file rtl/jcapture.v
add_file rtl/vjtag_gw2a.v
add_file rtl/vjtag_sync_fifo.v

set_option -verilog_std sysv2017
set_option -synthesis_tool gowinsynthesis
set_option -output_base_name pcehero_nano_tangnano20k
set_option -top_module pcehero_nano_top
set_option -use_mspi_as_gpio 1
set_option -use_sspi_as_gpio 1
set_option -use_ready_as_gpio 1
set_option -use_done_as_gpio 1
set_option -rw_check_on_ram 1
# #28 retry: max place & route effort, one round before #105 (cut the CPU-ALU ->
# VDC0 REGS/CE cone) becomes mandatory. -place_option help text lists 0-4, but
# this device/toolchain rejects 3 and 4 ("unknown place option value", checked
# interactively) -- 2 is the actual max here. -route_option 2 is genuinely the
# documented max. -timing_driven was implicit via the SDC but made explicit here.
set_option -timing_driven 1
# #189 (Dennis 2026-10-05: "make sure we always use this layout"): place_option 0,
# not 2. The SAME tree c201470 gave false background collisions in Darius at
# place 2 (#193, CheckSum 0x22A0) and played clean at place 0 (#194 pvB, 0x89BB),
# with TNS 0/0 on every functional clock in both. So some path is placement-
# sensitive and STA does not show it -- this setting does NOT fix that, it only
# picks a placer mode that worked once. Any RTL change re-places the whole chip;
# every release build still needs the Darius check (#195). place 1 = place 2 here
# (pvA was byte-identical to #193, as in #142).
set_option -place_option 0
set_option -route_option 2

run all
