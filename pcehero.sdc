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

# #117 (2026-09-14): 27 MHz * 24 / 8 = 81.0 MHz -- SDRAM. Was 25/8 = 84.375 at
# #104, 16/5 = 86.4 originally. clocks_slow.v (rtl/) drops the core PLL further
# so the audio-enabled build (#34 build 60 measured clk_sys 42.022 MHz against
# the 42.1875 floor, -0.166 MHz, Setup TNS -0.186/2 ep) closes with real margin.
# Revert together with build_nano.tcl (rtl/clocks.v) and the two
# pcehero_nano_top.v localparams. rtl/clocks.v / build_rom.tcl keep 16/5.
# Flattened to one line per statement -- Gowin's SDC reader does not splice
# backslash-newline continuations the way standard Tcl/SDC does; it read each
# physical line as its own statement and choked on the trailing '\' as a
# syntax error (found 2026-08-24, Windows side, while rebuilding after this
# file was first added).
# #117b: 81.0 MHz (24/8) still left the ALU->PSG-reset fanout cone at
# -0.220 ns/6 endpoints -- a different specific endpoint in the same cone than
# the -0.186 ns/2 seen at 42.1875, not a clean pass. One more clean step: 27 *
# 26/9 = 78.0 MHz.
create_generated_clock -name clk_ram -source [get_ports {ex_clk_27m}] -master_clock ex_clk_27m -multiply_by 26 -divide_by 9 [get_pins {clocks_inst/rpll_inst/CLKOUT}]

# #117b: 78.0 / 2 = 39.0 MHz -- the PC Engine core (was 40.5 at #117, 42.1875 at
# #104, 43.2 originally). A CLKDIV off clk_ram, so these two are phase-locked
# and their crossings are real paths, not CDC.
create_generated_clock -name clk_sys -source [get_pins {clocks_inst/rpll_inst/CLKOUT}] -master_clock clk_ram -divide_by 2 [get_pins {clocks_inst/clkdiv_inst/CLKOUT}]

# #106 (DUAL-CLOCK): the DVI pixel/serialiser clocks. #117 (2026-09-14) moved
# rpll_hdmi off clk_sys onto the raw crystal (ex_clk_27m) directly -- through
# #104/#106 clk_pixel scaled PROPORTIONALLY with clk_sys (cascaded PLL), so
# #117's audio-margin clk_sys cut would otherwise have dragged the HDMI pixel
# clock down by the same amount, risking the TV losing sync as a side effect of
# an audio test (see rtl/clocks_slow.v's #117 header note for the full
# reasoning). rpll_hdmi now makes clk_pixel_x5 = 27 * 26/5 = 140.4 MHz (was
# clk_sys*10/3 = 140.625 -- -0.16%, inside normal HDMI/DVI tolerance); clkdiv_pixel
# still divides that by 5 for clk_pixel = 28.08 MHz (was 28.125). Both are now
# frequency-locked to ex_clk_27m, not clk_sys -- the scandoubler still runs its
# encoder off the clk_sys timing budget, just no longer off clk_sys's own rate
# -- v1 ran clk_pixel = clk_sys and the encoder on clk_sys blew the CPU->VDC-CE
# cone (build 2f330c6); that lesson is unaffected by this change.
create_generated_clock -name clk_pixel_x5 -source [get_ports {ex_clk_27m}] -master_clock ex_clk_27m -multiply_by 26 -divide_by 5 [get_pins {clocks_inst/rpll_hdmi/CLKOUT}]
create_generated_clock -name clk_pixel -source [get_pins {clocks_inst/rpll_hdmi/CLKOUT}] -master_clock clk_pixel_x5 -divide_by 5 [get_pins {clocks_inst/clkdiv_pixel/CLKOUT}]

# The clk_sys <-> clk_pixel crossing in pce_scandoubler is a real CDC and is
# built as one: the line buffer is written on clk_sys and read on clk_pixel with
# the ping-pong guaranteeing the two sides never touch the same line, and the
# source line/frame edges cross via 2-FF toggle synchronisers. So group the two
# pixel clocks async from clk_sys/clk_ram -- analysing paths between them would
# be noise. clk_pixel <-> clk_pixel_x5 stay synchronous (same group), 1:5, which
# is what the serialiser needs. ex_clk_27m carries no logic -- it is now the
# reference for BOTH rpll_inst and rpll_hdmi (#117), two separate PLL instances
# with no fixed phase relationship to each other despite the shared reference,
# so clk_sys/clk_ram and clk_pixel/clk_pixel_x5 stay genuinely async groups.
#
# -group needs [get_clocks {...}], not a bare brace list -- confirmed against
# MSXHeroTN's working Z80_goauld.sdc (Windows side, 2026-08-24).
#
# #34: the `clk_audio` group and the `create_clock -name clk_audio` below.
# 2026-09-09: build 53 tried NanoMig's "not a clock + one false_path" treatment
# (SDC change #3) -- it REGRESSED: STA auto-inferred clk_audio at a default
# 100 MHz and threw 15 Setup + 11 Hold clk_audio<->clk_pixel violations that
# build 52's `create_clock` had ZERO of.  NanoMig's Lattice tool tolerates that;
# GowinSynthesis' STA does not.  Reverted to build 52's treatment (a declared
# 48 kHz clock, grouped async) -- proven, 0 clk_audio violations.
set_clock_groups -asynchronous -group [get_clocks {clk_sys clk_ram}] -group [get_clocks {clk_pixel clk_pixel_x5}] -group [get_clocks {ex_clk_27m}] -group [get_clocks {clk_audio}]

# #75: the SDRAM DQ read capture. rPLL CLKOUTP (clocks.v, PSDA_SEL "1100") is a
# 270-deg shifted copy of clk_ram that clocks the embedded SDRAM chip; nothing
# here declared it, so IO_sdram_dq had no set_input_delay and the placer had no
# target to balance the four byte lanes against -- lane 2 landed outside the
# capture window (docs/captures/r8b_75_analysis.md). tAC/tOH below are the
# EM638325 -6/-7 grade at CAS Latency=3 (docs/datasheets/EM638325_Rev-3.2.pdf,
# Table 16) -- the conservative (looser-margin) end of the two grades this
# board could carry, and CL=3 is the case this design instantiates.
# #117b: 270 deg of a 12.821 ns period (1/78.0MHz) = 9.615 ns (was 9.259 at
# 81.0, 8.889 at 84.375, 8.681 at 86.4). -edges {1 2 3} keeps the generated
# clock at the master's own edges (not halved, as -edges {1 3 5} would give);
# -edge_shift delays all three by that amount -- the standard SDC idiom for a
# same-frequency phase-shifted clock when -phase is not available.
create_generated_clock -name clk_ram_sdram -source [get_pins {clocks_inst/rpll_inst/CLKOUT}] -master_clock clk_ram -edges {1 2 3} -edge_shift {9.615 9.615 9.615} [get_pins {clocks_inst/rpll_inst/CLKOUTP}]
set_input_delay -clock clk_ram_sdram -max 5.4 [get_ports {IO_sdram_dq[*]}]
set_input_delay -clock clk_ram_sdram -min 2.5 [get_ports {IO_sdram_dq[*]}]

# #34: clk_audio is a clk_pixel-synchronous phase-accumulator MSB
# (pcehero_nano_top.v, a fractional divide averaging ~48 kHz, deliberately NOT a
# fixed integer ratio -- an integer divide drifts and drops samples). But
# source/hdmi/packet_picker.sv clocks its own registers directly from it
# (`always_ff @(posedge clk_audio)`). Undeclared, Gowin auto-infers it (WARN
# TA1132) at a default 100 MHz and times the crossing into it as near-same-cycle
# logic, producing large Setup/Hold violations on what is actually a properly
# synchronized (2-FF toggle + mux) crossing -- build 53 (SDC change #3) proved
# exactly this, 26 violations vs build 52's zero.
#
# Declared as its own clock at its nominal 48 kHz average (not "generated" off
# clk_pixel -- the accumulator's period is not a fixed ratio) and grouped async
# with clk_pixel above: the RTL's own synchronizer is what makes the crossing
# safe, not a phase relationship. The set_false_path below is NanoMig's belt-and-
# braces on the one transfer->buffer path and is kept as a documented exception;
# it is redundant given the async group but harmless.
create_clock -name clk_audio -period 20833.333 [get_nets {clk_audio}]
set_false_path -from [get_regs {*packet_picker/audio_sample_word_transfer*}] -to [get_regs {*packet_picker/audio_sample_word_buffer*}]
