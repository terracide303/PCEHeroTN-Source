# PCEHeroTN - timing constraints for the HDMI test build ONLY.
#
# That build has no PC Engine in it, so clk_sys and clk_ram are optimised away
# entirely -- and the shared pcehero.sdc's generated-clock statements then
# target PLL pins that no longer exist, which fails in placement.
#
# So it gets its own, matching the per-build .cst convention already in use.
# Only the two clocks this build actually has.

create_clock -name ex_clk_27m -period 37.037 -waveform {0 18.518} [get_ports {ex_clk_27m}]

# 27 MHz * 5 = 135 MHz, for the TMDS serialiser
create_generated_clock -name clk_pixel_x5 -source [get_ports {ex_clk_27m}] -master_clock ex_clk_27m -multiply_by 5 [get_pins {clocks_inst/rpll_hdmi/CLKOUT}]
