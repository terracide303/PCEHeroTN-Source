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

add_file pcehero_sdtest2.cst
# Split from pcehero_sdtest.cst 2026-09-15 (#112 gate 1) -- identical apart
# from this top's own gao_keep_pin pin, which the old engine's top never had
# (build_sdtest.tcl broke when that pin's constraint lived in the shared
# file). Same scoped-down SDC as the old sdtest build -- reused verbatim.
# This design's top-level clock/reset/SDRAM-pin shape (ex_clk_27m ->
# clocks_inst, clk_ram/clk_sys via the same clocks module, same magic
# O_sdram_*/IO_sdram_dq port names) is identical to pcehero_sdtest_top.v's;
# only the engine inside changed, so the same clock-domain constraints apply
# unmodified. See pcehero_sdtest.sdc's own header for why pcehero.sdc itself
# doesn't fit here (HDMI PLL gets pruned, clk_pixel_x5 constraint fails to
# attach).
add_file pcehero_sdtest.sdc

set_option -verilog_std sysv2017
set_option -synthesis_tool gowinsynthesis
set_option -output_base_name pcehero_sdtest2_tangnano20k
set_option -top_module pcehero_sdtest2_top

# **Name the top module explicitly.** Without it the tool picks one by
# heuristic; on the X68000 measurements that pruned the entire netlist and
# reported almost nothing, which looked like a result rather than a mistake.
set_option -rw_check_on_ram 1

# #112 gate 1 (2026-09-15): this build never carried the placement-effort
# escalation build_nano.tcl and build_sdtest2_gao.tcl both already use.
# 2026-09-15's plain run of this file (git 5afac10) found the newly-added
# clk_ram_sdram/set_input_delay constraint (#75, ported into pcehero_sdtest.sdc
# same session) genuinely violating -- Path Slack -2.620 ns, uniform across
# every IO_sdram_dq bit checked, Data Delay 7.714 ns on a path that is a plain
# pad-to-flop connection with NO logic in between (rtl/pce_sdram_bank2.v's
# sd_data_q register is byte-identical to source/nanomig/sdram.sv's own #75-fixed
# capture register -- confirmed by diff, not assumed -- so a 7.7 ns data delay
# with zero logic between pad and flop is a routing/placement distance, not an
# RTL difference). This exact toolchain has already shown, on this exact ticket
# (docs/captures/r20_plan.md, GAO attempt 6->7), that a design with real slack
# available can still fail a newly-checked path at DEFAULT placement effort and
# then clear it (+0.199 MHz -> +5.683 MHz) purely from this escalation, no RTL
# change. Same one-variable move, applied here for the same reason.
set_option -timing_driven 1
set_option -place_option 2
set_option -route_option 2

run all
