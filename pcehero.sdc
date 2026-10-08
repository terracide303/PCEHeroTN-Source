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

# #130 (2026-09-22): reverted #14's 129.6 MHz raise back to the original 27 *
# 16 / 5 = 86.4 MHz (2:1 clk_ram:clk_sys) -- round 1's real hardware capture
# proved #121's DQ Setup violation causes real, reproducible data corruption
# on ROM reads at 129.6 MHz, and ROM shares this exact SDRAM bus regardless of
# WRAM_BRAM, so #14's raise made WRAM_BRAM=1 untestable fairly. This is an
# exact revert of #14's own commit (85fc75e) -- rtl/clocks_slow.v carries the
# matching defparam edit, same commit. rtl/clocks.v / build_rom.tcl keep 16/5
# throughout regardless -- unaffected either way.
# Flattened to one line per statement -- Gowin's SDC reader does not splice
# backslash-newline continuations the way standard Tcl/SDC does; it read each
# physical line as its own statement and choked on the trailing '\' as a
# syntax error (found 2026-08-24, Windows side, while rebuilding after this
# file was first added).
create_generated_clock -name clk_ram -source [get_ports {ex_clk_27m}] -master_clock ex_clk_27m -multiply_by 16 -divide_by 5 [get_pins {clocks_inst/rpll_inst/CLKOUT}]

# #130: 86.4 / 2 = 43.2 MHz -- the PC Engine core, UNCHANGED (was 129.6/3 at
# #14, same 43.2 result). Back on a CLKDIV off clk_ram (clkdiv_inst restored
# in rtl/clocks_slow.v -- CLKOUTD3's fixed /3 can't give this 2:1 ratio), so
# these two are still phase-locked and this crossing is still a real path,
# not CDC.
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
set_clock_groups -asynchronous -group [get_clocks {clk_sys clk_ram clk_ram_sdram sdram_clk_pin}] -group [get_clocks {clk_pixel clk_pixel_x5}] -group [get_clocks {ex_clk_27m}] -group [get_clocks {clk_audio}]

# #75: the SDRAM DQ read capture. rPLL CLKOUTP (clocks.v, PSDA_SEL "1100") is a
# 270-deg shifted copy of clk_ram that clocks the embedded SDRAM chip; nothing
# here declared it, so IO_sdram_dq had no set_input_delay and the placer had no
# target to balance the four byte lanes against -- lane 2 landed outside the
# capture window (docs/captures/r8b_75_analysis.md). tAC/tOH below are the
# EM638325 -6/-7 grade at CAS Latency=3 (docs/datasheets/EM638325_Rev-3.2.pdf,
# Table 16) -- the conservative (looser-margin) end of the two grades this
# board could carry, and CL=3 is the case this design instantiates.
# #14 (2026-09-20): this used to be -edges {1 2 3} -edge_shift {5.787 5.787
# 5.787} (270 deg of the 7.716 ns clk_ram period at 129.6 MHz), on the stated
# premise that "-edge_shift [is] the standard SDC idiom ... when -phase is
# not available". That premise is wrong -- Gowin's own Design Timing
# Constraints User Guide (SUG940-2.0E Sec 5.2.2, Table 5-3) documents -phase
# <degrees> directly on create_generated_clock, frequency-independent, no
# per-ratio ns recomputation needed. PSDA_SEL (clocks.v) is a phase FRACTION
# (270/360 of whatever CLKOUT's period is) and is unaffected either way --
# this line only changes how STA models an already-correct hardware
# relationship. Real, open question this doesn't answer by itself: whether
# the edge_shift form was a faithful model of that relationship at all, which
# is #121's standing question about the Setup violation this same bus shows
# -- not proposing this is the fix, only that it is the more faithful model
# the manual actually documents. @build: report_timing-only re-check owed,
# no flash -- docs/SDRAM_PORT.md LIVE TASK.
create_generated_clock -name clk_ram_sdram -source [get_pins {clocks_inst/rpll_inst/CLKOUT}] -master_clock clk_ram -phase 270 [get_pins {clocks_inst/rpll_inst/CLKOUTP}]

# #226 (2026-10-08): the DQ input constraint, redone. Three things were wrong
# with the old two lines (-clock clk_ram_sdram -max 5.4 -min 2.5):
#
# 1. CAS latency. The comment above says CL=3 is what this design runs. It is
#    not: rtl/pce_sdram_bank2.v:250 programs CAS_LATENCY 2. EM638325 Table 16
#    (p.20), CL2, worst grade -7: tAC 6.5, tOH 2.5. The old -max 5.4 was the CL3
#    tAC, 1.1 ns optimistic on setup.
#
# 2. The capture edge. STA paired the chip edge at 0.75T with the next clk_ram
#    edge (a 0.25T = 2.894 ns relation) -- that is where the standing -2.619 on
#    all 32 bits came from. The RTL captures one cycle later: READ leaves the IOB
#    at clk_ram edge N, the chip samples it at N+0.75T, CL2 data is launched off
#    chip edge N+1.75T, and sd_data_q (pce_sdram_bank2.v:517) takes it at N+3
#    (latch2_port is set at N+3, rom_dout_r reads sd_data_q at N+4). Launch to
#    capture is 1.25T, so -setup 2.
#    NO -hold 1. The usual "setup N / hold N-1" pair is for same-phase clocks.
#    Here the default hold edge after -setup 2 is already the right one: the next
#    word, launched at N+2.75T, must not reach the pad before the N+3 capture --
#    a 0.25T hold relation. -hold 1 would move it to -0.75T and the check would
#    pass anything. docs/SDRAM_DQ_WINDOW.md has the same window (0.39..7.97 ns).
#
# 3. The clock to the chip. clk_ram_sdram is defined at the PLL pin, so STA has
#    no idea the chip sees it t_clkout later (CLKOUTP -> O_sdram_clk pad,
#    estimated ~3.5-4 ns in SDRAM_DQ_WINDOW.md, never measured). Without it the
#    setup check is optimistic and the hold check is ~3.5 ns pessimistic (hold
#    would report about -0.35 on a capture that has ~+3 ns of real margin).
#    sdram_clk_pin below is the same clock, defined at the port, so the input
#    delays are referenced to what the chip actually sees.
#    UNPROVEN: whether Gowin's STA puts the CLKOUTP -> port delay into this
#    clock's latency. The #226 report says: launch clock arrival at the port
#    well above 8.681 (= 0.75T) means yes; exactly 8.681 means no, and the hold
#    figure is then short by t_clkout, not a real violation.
# -add: Gowin resolves the port to O_sdram_clk_d, which already carries clk_ram_sdram
# (propagated from CLKOUTP); without -add it drops this clock (TA1119/TA1052, #228 on a749f93).
create_generated_clock -name sdram_clk_pin -source [get_pins {clocks_inst/rpll_inst/CLKOUTP}] -master_clock clk_ram_sdram -divide_by 1 -add [get_ports {O_sdram_clk}]
# #230 (SDF, 93c0538 + gen_sdf): t_clkout folded in here, because Gowin will not
# put it in sdram_clk_pin's latency. INTERCONNECT CLKOUTP -> O_sdram_clk_obuf/I =
# 1.632:2.037:2.442. The clock OBUF has an EMPTY delay block in the SDF (the only
# one of 41 OBUFs without one); the other 40 are I->O 2.183:2.934:3.684, taken
# here for the max. Cross-check: IO_sdram_dq_0 IO->O 1.392:1.853:2.314 = STA tINS.
#   max = tAC 6.5 + 2.442 + 3.684 = 12.626   (worst case: route max + buffer max)
#   min = tOH 2.5 + 1.632         =  4.132   (no buffer delay at all: safe side)
# Expected: setup 7.855 - 6.126 = +1.729, hold -0.559 + 1.632 = +1.073, all 32.
# The route is per-layout and measured on one layout only; re-read the SDF (gen_sdf) if
# the DQ hold slack in a report ever drops near 0.
set_input_delay -clock sdram_clk_pin -max 12.626 [get_ports {IO_sdram_dq[*]}]
set_input_delay -clock sdram_clk_pin -min 4.132 [get_ports {IO_sdram_dq[*]}]
# Written -from the ports, not -from [get_clocks {sdram_clk_pin}]: the clock form
# loads but matches zero paths in Gowin (report_exceptions, #229). This form gives
# relation 14.468 (1.25T) setup, 2.894 (0.25T) hold, as intended (#229 run c).
set_multicycle_path 2 -setup -end -from [get_ports {IO_sdram_dq[*]}] -to [get_clocks {clk_ram}]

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

# #32: fpga_companion_inst/mcu (source/fpga_companion/mcu_spi_new.v, vendored
# unmodified) crosses into/out of the external SPI companion's own clock
# domain, which isn't a declared system clock here any more than it is on
# MSXHeroTN -- same WARN TA1132 shape as clk_audio above ("determined to be
# a clock but was not created"), and the SAME fix this project already
# proved for that case applies: exclude the specific CDC paths rather than
# let STA auto-infer a bogus fast default and throw spurious violations on a
# crossing the RTL's own handshake already makes safe. Not invented here --
# ported directly from MSXnano-MiSTle/fpga/Z80_goauld.sdc's own working
# treatment of this exact vendored module (same instance names,
# `fpga_companion_inst`/`mcu`, since this file's own integration used the
# same names). Confirmed real and needed: build_nano.tcl showed a genuine
# -2.211 ns "error"-class violation on fpga_companion_inst/mcu/spi_io_dout's
# own CLEAR net before this was added.
#
# `fpga_companion_inst`'s own `.clk` moved from `clk_sys` to `clk_pixel`
# 2026-09-23 (real cause of garbled OSD content -- see that instantiation's
# own comment in rtl/pcehero_nano_top.v: a genuine, unsynchronised
# clk_sys->clk_pixel crossing into osd_u8g2, fixed by matching NanoMig's own
# proven single-clock shape instead). The two `get_clocks` lines below
# updated to match -- the pin-pattern lines needed no change, they don't
# name a clock.
set_false_path -from [get_pins {fpga_companion_inst/mcu/spi_data_in?*?/?*}] -to [get_pins {fpga_companion_inst/mcu/spi_target?*?/?*}]
set_false_path -from [get_pins {fpga_companion_inst/mcu/spi_data_in?*?/?*}] -to [get_pins {fpga_companion_inst/mcu/spi_in_data?*?/?*}]
set_false_path -from [get_pins {fpga_companion_inst/mcu/spi_data_in_ready?*?/?*}] -to [get_pins {fpga_companion_inst/mcu/spi_data_in_readyD?*?/?*}]
set_false_path -from [get_clocks {clk_pixel}] -to [get_pins {fpga_companion_inst/mcu/spi_data_in?*?/?*}]
set_false_path -from [get_pins {fpga_companion_inst/spi_ext?*?/?*}] -to [get_pins {fpga_companion_inst/mcu/spi_data_in?*?/?*}]
set_false_path -from [get_pins {fpga_companion_inst/spi_ext?*?/?*}] -to [get_pins {fpga_companion_inst/mcu/spi_sr_in?*?/?*}]
set_false_path -from [get_clocks {clk_pixel}] -to [get_pins {fpga_companion_inst/mcu/spi_io_dout?*?/?*}]
# Not in MSXHeroTN's own list (their placement evidently didn't surface it
# separately) but the identical mechanism: mcu_spi_new.v's `spi_io_ss` is
# `spi_ext ? m0s[2] : spi_csn` (fpga_companion.v), a mux selected by the
# same quasi-static spi_ext register -- and spi_io_ss is spi_cnt's own
# ASYNC clear. Confirmed real and needed: build_nano.tcl showed genuine
# Recovery/Removal "error"-class violations (worst -0.845 ns) from
# spi_ext_s0/Q into spi_cnt_[0-2]_s1/CLEAR before this line was added.
set_false_path -from [get_pins {fpga_companion_inst/spi_ext?*?/?*}] -to [get_pins {fpga_companion_inst/mcu/spi_cnt?*?/?*}]
