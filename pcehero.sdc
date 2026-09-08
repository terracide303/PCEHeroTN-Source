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

# #104: 27 MHz * 25 / 8 = 84.375 MHz -- SDRAM. Was 16/5 = 86.4. clocks_slow.v
# (rtl/) drops the core PLL so route B (VRAM in block RAM + work RAM to SDRAM)
# builds at a clock it meets -- #103 measured that build at 42.451 MHz against
# the old 43.2 floor. Revert together with build_nano.tcl (rtl/clocks.v) and
# the two pcehero_nano_top.v localparams. rtl/clocks.v / build_rom.tcl keep 16/5.
# Flattened to one line per statement -- Gowin's SDC reader does not splice
# backslash-newline continuations the way standard Tcl/SDC does; it read each
# physical line as its own statement and choked on the trailing '\' as a
# syntax error (found 2026-08-24, Windows side, while rebuilding after this
# file was first added).
create_generated_clock -name clk_ram -source [get_ports {ex_clk_27m}] -master_clock ex_clk_27m -multiply_by 25 -divide_by 8 [get_pins {clocks_inst/rpll_inst/CLKOUT}]

# #104: 84.375 / 2 = 42.1875 MHz -- the PC Engine core (was 43.2). A CLKDIV off
# clk_ram, so these two are phase-locked and their crossings are real paths, not CDC.
create_generated_clock -name clk_sys -source [get_pins {clocks_inst/rpll_inst/CLKOUT}] -master_clock clk_ram -divide_by 2 [get_pins {clocks_inst/clkdiv_inst/CLKOUT}]

# #106 (DUAL-CLOCK): the DVI pixel/serialiser clocks. rpll_hdmi is fed from
# clk_sys and makes clk_pixel_x5 = clk_sys * 10/3 = 140.625 MHz; clkdiv_pixel
# then divides that by 5 for clk_pixel = clk_sys * 2/3 = 28.125 MHz. Both are
# frequency-locked to clk_sys (generated clocks of it) but the scandoubler runs
# its encoder on them off the clk_sys timing budget -- v1 ran clk_pixel = clk_sys
# and the encoder on clk_sys blew the CPU->VDC-CE cone (build 2f330c6).
create_generated_clock -name clk_pixel_x5 -source [get_pins {clocks_inst/clkdiv_inst/CLKOUT}] -master_clock clk_sys -multiply_by 10 -divide_by 3 [get_pins {clocks_inst/rpll_hdmi/CLKOUT}]
create_generated_clock -name clk_pixel -source [get_pins {clocks_inst/rpll_hdmi/CLKOUT}] -master_clock clk_pixel_x5 -divide_by 5 [get_pins {clocks_inst/clkdiv_pixel/CLKOUT}]

# The clk_sys <-> clk_pixel crossing in pce_scandoubler is a real CDC and is
# built as one: the line buffer is written on clk_sys and read on clk_pixel with
# the ping-pong guaranteeing the two sides never touch the same line, and the
# source line/frame edges cross via 2-FF toggle synchronisers. So group the two
# pixel clocks async from clk_sys/clk_ram -- analysing paths between them would
# be noise. clk_pixel <-> clk_pixel_x5 stay synchronous (same group), 1:5, which
# is what the serialiser needs. ex_clk_27m carries no logic (rpll_inst ref only).
#
# -group needs [get_clocks {...}], not a bare brace list -- confirmed against
# MSXHeroTN's working Z80_goauld.sdc (Windows side, 2026-08-24).
#
# #34 BISECT (2026-09-08): the `clk_audio` group is dropped here, and the
# `create_clock -name clk_audio` below is commented out, WHILE pce_hdmi_di runs
# with DI_ENABLE=0. That makes tmds_mode provably 0/1 only, so Gowin sweeps the
# whole packet chain (packet_picker -> ... -> psg) AND the clk_audio net that
# feeds it -- the two clk_audio SDC statements then reference a net that no
# longer exists (ERROR TA2003 / TA2004, placement never starts; @build d076795).
# RESTORE BOTH in the same commit as pcehero_nano_top.v's DI_ENABLE going back
# to 1.
set_clock_groups -asynchronous -group [get_clocks {clk_sys clk_ram}] -group [get_clocks {clk_pixel clk_pixel_x5}] -group [get_clocks {ex_clk_27m}]

# #75: the SDRAM DQ read capture. rPLL CLKOUTP (clocks.v, PSDA_SEL "1100") is a
# 270-deg shifted copy of clk_ram that clocks the embedded SDRAM chip; nothing
# here declared it, so IO_sdram_dq had no set_input_delay and the placer had no
# target to balance the four byte lanes against -- lane 2 landed outside the
# capture window (docs/captures/r8b_75_analysis.md). tAC/tOH below are the
# EM638325 -6/-7 grade at CAS Latency=3 (docs/datasheets/EM638325_Rev-3.2.pdf,
# Table 16) -- the conservative (looser-margin) end of the two grades this
# board could carry, and CL=3 is the case this design instantiates.
# #104: 270 deg of an 11.852 ns period (1/84.375MHz) = 8.889 ns (was 8.681 at
# 86.4). -edges {1 2 3} keeps the generated clock at the master's own edges (not
# halved, as -edges {1 3 5} would give); -edge_shift delays all three by that
# amount -- the standard SDC idiom for a same-frequency phase-shifted clock when
# -phase is not available.
create_generated_clock -name clk_ram_sdram -source [get_pins {clocks_inst/rpll_inst/CLKOUT}] -master_clock clk_ram -edges {1 2 3} -edge_shift {8.889 8.889 8.889} [get_pins {clocks_inst/rpll_inst/CLKOUTP}]
set_input_delay -clock clk_ram_sdram -max 5.4 [get_ports {IO_sdram_dq[*]}]
set_input_delay -clock clk_ram_sdram -min 2.5 [get_ports {IO_sdram_dq[*]}]

# #34: clk_audio is a clk_pixel-synchronous phase-accumulator MSB
# (pcehero_nano_top.v, a fractional divide averaging ~48 kHz, deliberately
# NOT a fixed integer ratio -- an integer divide drifts and drops samples,
# see the RTL comment there), but source/hdmi/packet_picker.sv clocks its own
# registers directly from it (`always_ff @(posedge clk_audio)`). Undeclared,
# Gowin could not see it as a clock at all (WARN TA1132: "determined to be a
# clock but was not created") and instead timed the crossing into it as
# same-cycle logic, producing large Setup/Hold violations on what is actually
# a properly-synchronized (2-FF toggle + mux) crossing into
# audio_sample_word_buffer -- the exact same class of gap this file's header
# was written to prevent for clk_sys/clk_ram, just for a second, later clock.
# Declared as its own clock (not "generated" off clk_pixel -- the accumulator's
# period is not a fixed ratio, so a generated-clock divide would misstate it)
# at its nominal 48 kHz average, and grouped async with clk_pixel: the RTL's
# own synchronizer is what makes this crossing safe, not a phase relationship,
# same reasoning as clk_pixel's own group being async from clk_sys/clk_ram.
#
# #34 BISECT (2026-09-08): commented out while DI_ENABLE=0 -- see the note on
# set_clock_groups above. The clk_audio net is swept in that build, so
# [get_nets {clk_audio}] is empty and this errors. Restore with DI_ENABLE=1.
# create_clock -name clk_audio -period 20833.333 [get_nets {clk_audio}]
