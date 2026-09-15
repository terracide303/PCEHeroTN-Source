# PCEHeroTN sdtest timing constraints.
#
# Scoped down from pcehero.sdc for this build only. pcehero_sdtest_top.v has
# no HDMI output -- clk_pixel/clk_pixel_x5 are wired out of clocks_inst but
# never consumed by anything, so Gowin prunes the rpll_hdmi PLL instance
# entirely during synthesis. pcehero.sdc's clk_pixel_x5 generated-clock and
# clock-group lines then fail: TA2003 "Can't set timing constraint to
# object" on the get_pins that no longer exists, then TA2004 "Cannot get
# clock with name 'clk_pixel_x5'" as a knock-on of that.
#
# Not a bug in pcehero.sdc -- it's correct for the real PC Engine core, which
# does drive HDMI. This is a separate file for a separate, smaller design,
# not an edit to the one build_rom.tcl depends on.
#
# Only the two clocks this design actually has: ex_clk_27m (board oscillator)
# and clk_ram/clk_sys (the SDRAM/core clocks under test). See pcehero.sdc for
# the reasoning behind declaring clk_ram/clk_sys as related generated clocks.

create_clock -name ex_clk_27m -period 37.037 -waveform {0 18.518} [get_ports {ex_clk_27m}]

# 27 MHz * 16 / 5 = 86.4 MHz -- SDRAM
create_generated_clock -name clk_ram -source [get_ports {ex_clk_27m}] -master_clock ex_clk_27m -multiply_by 16 -divide_by 5 [get_pins {clocks_inst/rpll_inst/CLKOUT}]

# 86.4 / 2 = 43.2 MHz -- clk_sys, the PC Engine core clock.
#
# **REMOVED IN BUILD 2, for the same reason clk_pixel_x5 was removed in build
# 1.** Build 1 ran its heartbeat on clk_sys; build 2 drives the marker LED from
# the test's own pass counter instead (clk_ram), so NOTHING is left in the
# clk_sys domain. Gowin then prunes clkdiv_inst exactly as it prunes rpll_hdmi,
# and this line would fail with the same TA2003 on a get_pins that no longer
# exists.
#
# Nothing is lost by dropping it: build 1 reported clk_sys at 447 MHz against a
# 43.2 MHz requirement precisely BECAUSE the domain was almost empty, which is
# a number about nothing. The figure that matters here is clk_ram, and that is
# still constrained above.
#
# Put this line back the moment anything real runs on clk_sys again -- stage 2
# onwards, when the core arrives.

# #112 gate 1 (2026-09-15): this file has NEVER carried the clk_ram_sdram /
# set_input_delay block pcehero.sdc gained at #75 (a83ad58, 2026-09-03) --
# confirmed by git history, not assumed: this file's only two commits
# (9cc7832, aa271cd) both predate a83ad58 by several days and neither was
# ever revisited. #75's own root cause was a real hardware corruption traced
# to exactly this gap on IO_sdram_dq -- Setup TNS read clean because nothing
# told the tool what the SDRAM chip's own clk_ram_sdram edge actually
# requires of that bus, so the placer had no target to balance the four DQ
# byte lanes against and lane 2 landed outside its capture window
# (docs/captures/r8b_75_analysis.md). Every sdtest build -- old serial engine
# AND the new bank-interleaved one -- has run under this same blind spot ever
# since; #112 gate 1's own capture (docs/captures/r20_gao_p1.csv) shows a
# bus-level symptom (real data, wrong address) in the same family #75 already
# diagnosed once on this board. One variable: port the already-proven fix
# verbatim, do not also touch the address/command bus this session (a
# separate, unprecedented set_output_delay hypothesis -- see docs/SDRAM_PORT.md
# LIVE TASK -- kept for its own build, not bundled here).
create_generated_clock -name clk_ram_sdram -source [get_pins {clocks_inst/rpll_inst/CLKOUT}] -master_clock clk_ram -edges {1 2 3} -edge_shift {8.681 8.681 8.681} [get_pins {clocks_inst/rpll_inst/CLKOUTP}]
set_input_delay -clock clk_ram_sdram -max 5.4 [get_ports {IO_sdram_dq[*]}]
set_input_delay -clock clk_ram_sdram -min 2.5 [get_ports {IO_sdram_dq[*]}]
