# PCEHeroTN timing constraints.
#
# Written 2026-08-24 after the Windows side found real setup and hold
# violations that the Total Negative Slack summary never showed. That summary
# only rolls up same-domain paths; cross-domain ones are reported separately,
# and with no .sdc at all Gowin had no way to know these clocks are related.
#
# They are: clk_ram comes from the PLL, and clk_sys is simply clk_ram divided
# by two. Declaring that lets the tool analyse the paths between them properly
# instead of assuming the worst case.
#
# Worth stating plainly what this does and does not do. It does not "fix"
# anything by itself -- if the paths genuinely do not meet timing, saying they
# are related will show that honestly rather than hide it. What it removes is
# the pessimism of treating two phase-locked clocks as strangers.

create_clock -name ex_clk_27m -period 37.037 -waveform {0 18.518} [get_ports {ex_clk_27m}]

# 27 MHz * 16 / 5 = 86.4 MHz -- SDRAM
# Flattened to one line per statement -- Gowin's SDC reader does not splice
# backslash-newline continuations the way standard Tcl/SDC does; it read each
# physical line as its own statement and choked on the trailing '\' as a
# syntax error (found 2026-08-24, Windows side, while rebuilding after this
# file was first added).
create_generated_clock -name clk_ram -source [get_ports {ex_clk_27m}] -master_clock ex_clk_27m -multiply_by 16 -divide_by 5 [get_pins {clocks_inst/rpll_inst/CLKOUT}]

# 86.4 / 2 = 43.2 MHz -- the PC Engine core. A CLKDIV off clk_ram, so these
# two are phase-locked and their crossings are real paths, not CDC.
create_generated_clock -name clk_sys -source [get_pins {clocks_inst/rpll_inst/CLKOUT}] -master_clock clk_ram -divide_by 2 [get_pins {clocks_inst/clkdiv_inst/CLKOUT}]

# 27 MHz * 5 = 135 MHz -- the HDMI serialiser
create_generated_clock -name clk_pixel_x5 -source [get_ports {ex_clk_27m}] -master_clock ex_clk_27m -multiply_by 5 [get_pins {clocks_inst/rpll_hdmi/CLKOUT}]

# The video path IS a genuine clock-domain crossing and is built as one: the
# line buffer in pce_video.v is written on clk_sys and read on clk_pixel
# (= ex_clk_27m), with the ping-pong guaranteeing the two sides never touch
# the same line. 43.2 and 27 have no useful phase relationship, so analysing
# paths between them would produce noise, not information.
#
# -group needs [get_clocks {...}], not a bare brace list -- confirmed against
# MSXHeroTN's working Z80_goauld.sdc (Windows side, 2026-08-24).
set_clock_groups -asynchronous -group [get_clocks {clk_sys clk_ram}] -group [get_clocks {ex_clk_27m clk_pixel_x5}]
