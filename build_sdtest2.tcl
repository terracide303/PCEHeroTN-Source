# PCEHeroTN - #112 implementation-order step 2: hardware soak test for the
# new bank-interleaved SDRAM engine (rtl/pce_sdram_bank2.v).
#
# **This build contains no PC Engine.** Same job as build_sdtest.tcl (the OLD
# serial engine's own memory test): clock, LEDs, and two independent test
# engines writing a known address-derived pattern into their own SDRAM bank
# (ROM = bank 0, work RAM = bank 1), then looping reads forever, comparing.
# See rtl/pcehero_sdtest2_top.v's header for the full reasoning, in particular
# why TWO concurrent engines (not one) and why two LEDs went to independent
# heartbeats instead of a wider mismatch count.
#
# Report Fmax for clk_ram as usual; compare against build_sdtest.tcl's own
# clk_ram number on the OLD engine, and against the current golden's clk_ram
# (86.4 MHz target, #105). BSRAM/LUT4/register/error counts too.
#
# Nothing needs to be in flash for this: it does not read the ROM.
#
# Expected result, from the top's LED map (Dennis's numbering, from the USB-C
# end) -- see rtl/pcehero_sdtest2_top.v's own comment block for the full read
# procedure: LEDs 6 and 5 both blinking (~1 s each, independently -- ROM and
# WRAM channel heartbeats), LEDs 4/3/2/1 all dark (both mismatch counts zero).

set_device GW2AR-LV18QN88C8/I7 -device_version C

# --- ours -------------------------------------------------------------------
add_file rtl/pcehero_sdtest2_top.v
add_file rtl/pce_sdram_bank2.v
add_file rtl/clocks.v

add_file pcehero_sdtest.cst
# Same scoped-down SDC as the old sdtest build -- reused verbatim. This
# design's top-level clock/reset/SDRAM-pin shape (ex_clk_27m -> clocks_inst,
# clk_ram/clk_sys via the same clocks module, same magic O_sdram_*/IO_sdram_dq
# port names) is identical to pcehero_sdtest_top.v's; only the engine inside
# changed, so the same clock-domain constraints apply unmodified. See
# pcehero_sdtest.sdc's own header for why pcehero.sdc itself doesn't fit here
# (HDMI PLL gets pruned, clk_pixel_x5 constraint fails to attach).
add_file pcehero_sdtest.sdc

set_option -verilog_std sysv2017
set_option -synthesis_tool gowinsynthesis
set_option -output_base_name pcehero_sdtest2_tangnano20k
set_option -top_module pcehero_sdtest2_top

# **Name the top module explicitly.** Without it the tool picks one by
# heuristic; on the X68000 measurements that pruned the entire netlist and
# reported almost nothing, which looked like a result rather than a mistake.
set_option -rw_check_on_ram 1

run all
