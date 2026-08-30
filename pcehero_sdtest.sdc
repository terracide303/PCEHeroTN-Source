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

# 86.4 / 2 = 43.2 MHz -- the PC Engine core clock this controller is built for.
create_generated_clock -name clk_sys -source [get_pins {clocks_inst/rpll_inst/CLKOUT}] -master_clock clk_ram -divide_by 2 [get_pins {clocks_inst/clkdiv_inst/CLKOUT}]
