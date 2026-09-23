# SEED/PLACEMENT VARIANCE TEST -- not a real build target, not committed.
# Identical to build_nano.tcl except: two HDMI file lines reordered (harmless,
# no functional effect) to perturb netlist ordering and see if it moves
# placement, and a distinct output_base_name so it never collides with the
# real build's artifacts.

set_device GW2AR-LV18QN88C8/I7 -device_version C

add_file rtl/pcehero_nano_top.v
add_file rtl/joypad.v      ;# #32: joypad I/O-port protocol decode
add_file source/fpga_companion/fpga_companion.v  ;# #32: vendored unmodified from
add_file source/fpga_companion/hid.v              ;# MSXnano-MiSTle/CoreSwitch's own
add_file source/fpga_companion/mcu_spi_new.v       ;# already-working copy (Apache-2.0,
add_file source/fpga_companion/sys_ctrl.v          ;# MiSTle-Dev/FPGA-Companion upstream)
add_file source/fpga_companion/osd_u8g2.v  ;# F12 OSD overlay, vendored unmodified from
                                            ;# MSXnano-MiSTle (itself MiSTle-Dev/MiSTeryNano
                                            ;# upstream), GPLv3 -- see the file's own header
add_file rtl/pce_reset_seq.v   ;# #112: core-release sequencing, pulled out for reuse/test
add_file rtl/rom_loader.v
add_file rtl/flash_reader.v
add_file rtl/pce_video.v
add_file rtl/pce_sdram_ctrl.v
add_file source/nanomig/sdram.sv
add_file rtl/clocks.v
add_file rtl/init_pkg.vhd
add_file rtl/dpram.vhd
add_file rtl/dprom.vhd
add_file rtl/pce_top_extram.vhd
add_file rtl/huc6270.vhd
add_file rtl/psg.vhd
add_file rtl/cd_stub_mist.vhd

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

# Reordered vs build_nano.tcl -- last-in-first-out swap, no functional effect.
add_file source/hdmi/source_product_description_info_frame.sv
add_file source/hdmi/auxiliary_video_information_info_frame.sv
add_file source/hdmi/audio_sample_packet.sv
add_file source/hdmi/audio_info_frame.sv
add_file source/hdmi/audio_clock_regeneration_packet.sv
add_file source/hdmi/packet_picker.sv
add_file source/hdmi/packet_assembler.sv
add_file source/hdmi/tmds_channel.sv
add_file source/hdmi/serializer.sv
add_file source/hdmi/hdmi.sv

set_option -verilog_std sysv2017
set_option -synthesis_tool gowinsynthesis
set_option -output_base_name pcehero_nano_seedtest
set_option -top_module pcehero_nano_top
set_option -use_mspi_as_gpio 1
set_option -use_sspi_as_gpio 1
set_option -use_ready_as_gpio 1
set_option -use_done_as_gpio 1
set_option -rw_check_on_ram 1

run all
