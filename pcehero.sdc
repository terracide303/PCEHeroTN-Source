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

# #105 (2026-09-14): back to 27 MHz * 16 / 5 = 86.4 MHz -- SDRAM, the ORIGINAL
# ratio (rtl/clocks.v's own). clocks_slow.v (rtl/) carries the matching
# defparam edit, same commit -- see its #105 header entry for the full story:
# a retest at 25/8 (84.375/42.1875) cleared the #105 huc6270.vhd CPU->VDC0-REGS
# fix's target cone AND #117's PSG-reset cone with 1.581 MHz of Fmax margin
# (docs/BUILD_NOTES.md 2026-09-14 #105, a02a35a), but THIS FILE had not been
# reverted with it -- that run's STA checked the real 84.375/42.1875 hardware
# against these lines still declaring 78.0/39.0 (WARN CK3000/TA1123, correctly
# flagged by @build rather than silently trusted). Fixed here, and going
# straight to the real 86.4/43.2 target rather than re-confirming the
# intermediate 42.1875 floor first -- the measured margin covers it.
# Revert together with build_nano.tcl (rtl/clocks.v) and the two
# pcehero_nano_top.v localparams if going back to the protected reference path.
# rtl/clocks.v / build_rom.tcl keep 16/5 throughout regardless -- unaffected.
# Flattened to one line per statement -- Gowin's SDC reader does not splice
# backslash-newline continuations the way standard Tcl/SDC does; it read each
# physical line as its own statement and choked on the trailing '\' as a
# syntax error (found 2026-08-24, Windows side, while rebuilding after this
# file was first added).
create_generated_clock -name clk_ram -source [get_ports {ex_clk_27m}] -master_clock ex_clk_27m -multiply_by 16 -divide_by 5 [get_pins {clocks_inst/rpll_inst/CLKOUT}]

# #105: 86.4 / 2 = 43.2 MHz -- the PC Engine core (was 39.0 at #117b, 40.5 at
# #117, 42.1875 at #104). A CLKDIV off clk_ram, so these two are phase-locked
# and their crossings are real paths, not CDC.
create_generated_clock -name clk_sys -source [get_pins {clocks_inst/rpll_inst/CLKOUT}] -master_clock clk_ram -divide_by 2 [get_pins {clocks_inst/clkdiv_inst/CLKOUT}]

# #106 (DUAL-CLOCK): the DVI pixel/serialiser clocks. #117 (2026-09-14) tried
# moving rpll_hdmi off clk_sys onto the raw crystal directly, to stop a
# clk_sys retune ever dragging the HDMI pixel clock with it -- flashed as
# build 61, #118: Dennis saw "HDMI signal not found", cycling on/off, which
# reads as the new from-scratch PLL config not locking cleanly. **REVERTED**:
# rpll_hdmi is fed from clk_sys again (proven topology since #106/2f330c6).
# rpll_hdmi's own ratio (ODIV/IDIV/FBDIV in clocks_slow.v) is untouched by
# #105's clk_sys retune, so this stays clk_pixel_x5 = clk_sys*10/3 -- 144.0
# MHz again at #105's 43.2 clk_sys (was 130.0 at #117b's 39.0, 140.4 at #117's
# decoupled 27MHz*26/5, 140.625 at #104's 42.1875); clkdiv_pixel still divides
# that by 5 for clk_pixel = 28.8 MHz (was 26.0, 28.08, 28.125). Both are
# frequency-locked to clk_sys again -- the scandoubler still runs its encoder
# off the clk_sys timing budget, not clk_sys itself -- v1 ran clk_pixel =
# clk_sys and the encoder on clk_sys blew the CPU->VDC-CE cone (build
# 2f330c6); that lesson is unaffected by this change.
create_generated_clock -name clk_pixel_x5 -source [get_pins {clocks_inst/clkdiv_inst/CLKOUT}] -master_clock clk_sys -multiply_by 10 -divide_by 3 [get_pins {clocks_inst/rpll_hdmi/CLKOUT}]
create_generated_clock -name clk_pixel -source [get_pins {clocks_inst/rpll_hdmi/CLKOUT}] -master_clock clk_pixel_x5 -divide_by 5 [get_pins {clocks_inst/clkdiv_pixel/CLKOUT}]

# The clk_sys <-> clk_pixel crossing in pce_scandoubler is a real CDC and is
# built as one: the line buffer is written on clk_sys and read on clk_pixel with
# the ping-pong guaranteeing the two sides never touch the same line, and the
# source line/frame edges cross via 2-FF toggle synchronisers. So group the two
# pixel clocks async from clk_sys/clk_ram -- analysing paths between them would
# be noise. clk_pixel <-> clk_pixel_x5 stay synchronous (same group), 1:5, which
# is what the serialiser needs. ex_clk_27m carries no logic (rpll_inst ref
# only -- #118 reverted rpll_hdmi back off the crystal onto clk_sys, see the
# #117/#118 history above).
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
# #112 (2026-09-15): clk_ram_sdram was missing from every group below -- this
# line predates it by ten days (`#75` declared clk_ram_sdram at :100, never
# added here). Confirmed on a throwaway copy of this file: with clk_ram_sdram
# grouped with its own master clk_ram, `#75`'s set_input_delay constraint
# finally gets a real clk_ram_sdram -> clk_ram Setup check -- and this build
# (build_nano.tcl, the flashed golden core) shows a REAL violation on all 32
# IO_sdram_dq bits, worst -6.060 ns, ~-119 ns total across the endpoints
# (docs/BUILD_NOTES.md 2026-09-15, docs/SDRAM_PORT.md LIVE TASK). Before this
# fix, the tool treated clk_ram_sdram as its own ungrouped, effectively
# unrelated clock -- so this exact bus has been UNCHECKED by STA on every
# golden build since `#75`, including whatever is currently flashed. This
# line only makes the check real; it does not fix the violation it now
# reveals. New ticket filed for that: docs/PLAN.md.
set_clock_groups -asynchronous -group [get_clocks {clk_sys clk_ram clk_ram_sdram}] -group [get_clocks {clk_pixel clk_pixel_x5}] -group [get_clocks {ex_clk_27m}] -group [get_clocks {clk_audio}]

# #75: the SDRAM DQ read capture. rPLL CLKOUTP (clocks.v, PSDA_SEL "1100") is a
# 270-deg shifted copy of clk_ram that clocks the embedded SDRAM chip; nothing
# here declared it, so IO_sdram_dq had no set_input_delay and the placer had no
# target to balance the four byte lanes against -- lane 2 landed outside the
# capture window (docs/captures/r8b_75_analysis.md). tAC/tOH below are the
# EM638325 -6/-7 grade at CAS Latency=3 (docs/datasheets/EM638325_Rev-3.2.pdf,
# Table 16) -- the conservative (looser-margin) end of the two grades this
# board could carry, and CL=3 is the case this design instantiates.
# #105: 270 deg of an 11.574 ns period (1/86.4MHz) = 8.681 ns (was 9.615 at
# #117b's 78.0, 9.259 at #117's 81.0, 8.889 at #104's 84.375) -- the ORIGINAL
# value, restored verbatim (git history, commit before 3fe6259) now that
# clk_ram is back to 86.4 MHz. -edges {1 2 3} keeps the generated clock at the
# master's own edges (not halved, as -edges {1 3 5} would give); -edge_shift
# delays all three by that amount -- the standard SDC idiom for a
# same-frequency phase-shifted clock when -phase is not available.
create_generated_clock -name clk_ram_sdram -source [get_pins {clocks_inst/rpll_inst/CLKOUT}] -master_clock clk_ram -edges {1 2 3} -edge_shift {8.681 8.681 8.681} [get_pins {clocks_inst/rpll_inst/CLKOUTP}]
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
# safe, not a phase relationship. NanoMig's own belt-and-braces set_false_path
# on packet_picker's one transfer->buffer path used to sit here too, but it
# was already documented as redundant given the async group above ("harmless"
# -- never load-bearing) -- dropped 2026-09-16 (#112) because it hard-errors
# (TA2003) the moment packet_picker doesn't exist in the netlist at all
# (DI_ENABLE=0), which the async group alone does not.
create_clock -name clk_audio -period 20833.333 [get_nets {clk_audio}]
