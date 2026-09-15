# PCEHeroTN - stage 1 of replacing memory_ctrl.v with NanoMig's SDRAM controller.
#
# **This build contains no PC Engine.** Clock, LEDs, and a memory test: write a
# known pattern across all 8 MB through NanoMig's controller, read it back,
# compare. See rtl/pcehero_sdtest_top.v's header for why it is its own build
# and what it does and does not prove.
#
# Tiny by design -- a handful of LUTs plus the controller -- so its timing
# report says something clean about the controller itself, uncontaminated by
# the rest of the design. Report Fmax for clk_ram as usual; the baseline to
# beat is build_rom.tcl's ~45.3 MHz on clk_sys and ~174 MHz on clk_ram.
#
# Nothing needs to be in flash for this: it does not read the ROM.
#
# Expected result, from the top's LED map (Dennis's numbering, from the USB-C
# end): 6 blinking, 5 lit, 4 lit, 3 lit, 2 dark, 1 dark. Roughly 1.5 s after
# power-on. LEDs 5/4/3 must ALL be lit before LED 2 means anything.

set_device GW2AR-LV18QN88C8/I7 -device_version C

# --- ours -------------------------------------------------------------------
add_file rtl/pcehero_sdtest_top.v
add_file rtl/clocks.v

# --- vendored, GPLv3, unmodified -- see source/nanomig/README.md ------------
add_file source/nanomig/sdram.sv

add_file pcehero_sdtest.cst
# pcehero.sdc constrains clk_pixel_x5 (HDMI serialiser), which this design
# doesn't drive anywhere -- rpll_hdmi gets pruned as dead logic and the SDC
# fails to attach (TA2003/TA2004). Scoped-down constraints file for this
# build only; see pcehero_sdtest.sdc's header. pcehero.sdc itself is
# untouched.
add_file pcehero_sdtest.sdc

# sdram.sv is SystemVerilog: structs are not used but `$clog2` on localparams,
# real-typed localparams and the `real'()`/`int'()` casts in its CEIL/ITOR
# macros all need a SystemVerilog parser. Without this every one of those is a
# syntax error -- the same failure build_hdmi_test.tcl hit with hdl-util/hdmi.
set_option -verilog_std sysv2017
set_option -synthesis_tool gowinsynthesis
set_option -output_base_name pcehero_sdtest_tangnano20k
set_option -top_module pcehero_sdtest_top

# **Name the top module explicitly.** Without it the tool picks one by
# heuristic; on the X68000 measurements that pruned the entire netlist and
# reported almost nothing, which looked like a result rather than a mistake.
set_option -rw_check_on_ram 1

# #112 gate 1 (2026-09-15): matched to build_sdtest2.tcl's effort level so a
# comparison between the two engines' address/command and DQ Setup numbers
# is one variable (the RTL) rather than two (RTL + placement effort). This
# build's own Fmax has run without these before; this only matters for the
# side-by-side #112 read, not as a regression baseline change.
set_option -timing_driven 1
set_option -place_option 2
set_option -route_option 2

run all
