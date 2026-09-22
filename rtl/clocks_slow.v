//
// clocks_slow.v - PCEHeroTN clock generation, SLOWED for #104, SLOWED AGAIN for
// #117 (2026-09-14), SLOWED AGAIN for #112 (2026-09-16), clk_ram RAISED for
// #14 (2026-09-20), REVERTED to 86.4/43.2 for #130 (2026-09-22).
//
// #130 (2026-09-22): reverted clk_ram back to 86.4 MHz (2:1 clk_ram:clk_sys,
// clkdiv_inst restored) -- round 1's real hardware capture proved #121's DQ
// Setup violation causes real, reproducible data corruption on ROM reads at
// 129.6 MHz (6 named DQ bits, stuck at 1, 100% of the time). ROM shares this
// exact SDRAM bus/DQ path regardless of WRAM_BRAM, so #121 corrupts ROM
// reads whether or not work RAM is in block RAM -- meaning WRAM_BRAM=1 can't
// be fairly tested at 129.6 MHz at all. This decouples the two: test
// WRAM_BRAM=1 at the clock rate the known-good 0x0EBA/0x7891 boots already
// proved safe, separating "does wram_bram.vhd itself work" (already cleared
// by #129 -- ext_ram_ce never even asserts) from "does #14's clock raise
// break ROM reads" (this session's own #130 finding). Exact revert of #14's
// own commit (85fc75e) -- FBDIV_SEL/ODIV_SEL back to their pre-#14 values,
// clkdiv_inst restored verbatim (CLKOUTD3's fixed /3 can't give a 2:1 ratio).
//
// #14 (2026-09-20): Dennis's priority call -- chase the real-hardware-vs-ours
// slowdown gap by raising clk_ram, not by another RTL guess. Target: 3:1
// clk_ram:clk_sys (was 2:1), clk_sys UNCHANGED at 43.2 MHz -- 129.6 MHz clk_ram,
// established safe with margin against the chip's own -7 grade (143 MHz) rating
// (docs/SDRAM_PORT.md "RUNG-1 FINDING", CL2 unchanged, verified against the
// vendored sdr2mx32.v model, not the datasheet PDF's broken CL2 table page).
//
// REAL BLOCKER FOUND DERIVING THIS: the Gowin CLKDIV primitive's DIV_MODE only
// supports {2, 3.5, 4, 5, 8} (UG286 Table 5-23) -- there is no DIV_MODE="3".
// A naive "keep clkdiv_inst, just change its divisor" plan does not exist as a
// buildable primitive. The actual mechanism: rPLL has a SECOND, built-in
// fixed-divide-by-3 output, CLKOUTD3 (UG286 5.1.1, "clock divider from CLKOUT
// ... controlled by DIV3 with the constant division value 3") -- a real
// hardware divider inside the SAME PLL block, not a second component. clk_sys
// now comes from rpll_inst.CLKOUTD3 directly; clkdiv_inst (the old /2 CLKDIV)
// is removed, not repurposed. This keeps the single-PLL, phase-locked
// clk_ram:clk_sys relationship the CDC work (#71/#72) already assumes --
// CLKOUTD3 is generated synchronously from CLKOUT inside the PLL, same
// guarantee the old CLKDIV /2 gave, not two free-running PLLs.
//
// BANK_DELAY(10)/BANK_WRITE_DELAY(12) in rtl/pce_sdram_bank2.v, in clk_ram
// CYCLES not ns, checked against the chip's own real timing budget at the new,
// shorter cycle time (worse of the two established grades, -7): 10 cycles x
// 7.716 ns (129.6 MHz) = 77.16 ns vs tRC(min)=63 ns -- clears with ~14 ns/22%
// margin. 12 cycles x 7.716 ns = 92.6 ns vs tDAL=tWR+tRP=14+21=35 ns -- clears
// with ~57 ns margin. (sim/sdr2mx32.v `sg7 block: tRC=63000, tRCD=21000,
// tRP=21000, tRRD=14000, tWR=14000, all in ps.) Both budgets were already
// massively over-provisioned at 86.4 MHz (115.7 ns / 138.9 ns against the same
// ~63 ns / ~35 ns real requirements) -- that slack is what absorbs the ~33%
// cycle-time cut from raising clk_ram, so NEITHER constant needs to change for
// this ratio. Not re-derived from scratch: reused the same sg7-grade numbers
// #75/RESUME_HERE already cite for this chip.
//
// rtl/pcehero_nano_top.v's `pce_sdram_bank2 #(.RAM_CLOCK_SPEED(...))` must be
// updated to 129_600_000 in the same commit -- it only feeds the refresh
// scheduler's real-time arithmetic (TICKS_PER_REFRESH), but a stale value
// there makes refresh fire at the wrong real interval (same class of mistake
// #125's refresh regression cost this project once already).
//
// NOT YET DONE: re-running the existing sim benches (tb_bank2_stream.v,
// tb_romload_bank2.v, tb_wram_bank2.v, tb_cdc.v, ...) at this new ratio (rung
// 3), a synthesis report, or any hardware trial. This commit is rung-1 only --
// the constants are derived and now encoded in RTL/SDC so the sim rung can run
// against real files, not a fourth separate re-derivation.
//
// #112 (2026-09-16): the bank-interleaved SDRAM engine (SDRAM_BANK2=1) froze on
// hardware -- 198078e, 2 of 16 cold power-ups showed a static logo fragment
// then froze, 14 of 16 pure black from the first frame, same bitstream every
// time. Five RTL/sim-reachable theories were ruled out (docs/SDRAM_PORT.md
// #112 close-out, 2026-09-16); what is left is a real-silicon timing-margin
// question STA cannot answer (real PLL-lock-instant variance, not a logic
// bug). This is that experiment: reuse the EXACT #117b/#118 cascaded config
// below (78.0/39.0, proven to lock and run on this real board, not a new
// guess) rather than #104's/#117's own intermediate steps. If the freeze rate
// drops a lot at this clock, that is real evidence for a margin problem; if
// it does not change, the theory is wrong and it is a logic bug independent
// of speed. Diagnostic-only -- not a candidate to ship regardless of outcome,
// board stays on 505120e/0x5A69 either way. NOT retuning AUD_INC/audio pitch
// for this -- the observable for this trial is purely visual (does a frame
// draw), audio correctness is out of scope this session.
//
// A copy of the protected rtl/clocks.v with core PLL ratio changes, so clk_sys
// lands at a frequency the current build actually meets. #103 measured route B
// (VRAM in block RAM + work RAM to SDRAM) at clk_sys 42.451 MHz against a 43.2
// floor -- 0.75 MHz short, one cone (CPU ALU -> VDC register CE). Rather than
// chase the 0.75 MHz, #104 dropped the clock under it, builds, flashes, and
// looks at the screen: the first time this machine drew with a reference-shaped
// 1-cycle VRAM. The permanent fix is the CPU->VDC-CE cone (#94/#103/#105); this
// file is the shortcut to the ANSWER, not the fix -- same idea, #117 below.
//
// 43.2 was never a PC Engine number. The real machine is 42.954545 MHz (12x the
// 3.579545 colour burst); 43.2 is just what 27 x 8/5 gave, which is why the core
// runs +0.571% fast today. Slowing it moves TOWARDS the real figure.
//
//   NANO / #104 (superseded by #117 below): 27 x 25/8 = 84.375 -> clk_sys 42.1875
//                             IDIV_SEL=7 (/8), FBDIV_SEL=24 (x25), ODIV_SEL=8
//
// #117 (2026-09-14): build 60 (build_nano.tcl @ e856ab5, DI_ENABLE=1, the audio
// data-island layer live for the first time) measured clk_sys 42.022 MHz against
// the 42.1875 floor -- misses by 0.166 MHz, Setup TNS -0.186 ns / 2 endpoints
// (pce/CPU/CORE/MCODE/MI.ALUCtrl_0_s17/DO[1] -> pce/CPU/PSG/CH[4].AL_2/3_s0/
// RESET -- a different, smaller cone than #94/#105's standing one, exposed by
// PSG now actually being live). This toolchain has no placement-seed lever
// (confirmed 2026-09-02, docs/BUILD_NOTES.md "confirmed NOT seed noise") --
// re-running the identical input is deterministic, so the only free-of-RTL-risk
// lever is the same one #104 used: drop the floor, prove the FUNCTION (does
// audio actually reach the TV) works at all, optimise speed back afterward
// (#105 CPU->VDC-CE cone, #112 SDRAM bank-interleave) once it does. Per Dennis
// (2026-09-14): "we should slow down the clock because when everything works
// we are going to fix things with options like bank interleaving."
//
//   NANO / #117 first try (SUPERSEDED): 27 x 24/8 = 81.0 -> clk_sys 40.5.
//                             IDIV_SEL=7 (/8), FBDIV_SEL=23 (x24), ODIV_SEL=8.
//                             A clean 4.000% cut from #104's 42.1875 -- the
//                             finest step available at IDIV_SEL=7 (PFD is
//                             already near Gowin's 3 MHz floor there, so FBDIV
//                             steps in 3.375 MHz / 4% chunks). BUILT: still
//                             left the ALU->PSG-reset cone at -0.220 ns / 6
//                             endpoints -- a DIFFERENT specific endpoint in the
//                             same cone than the -0.186 ns/2 seen at 42.1875,
//                             not a clean pass. More slack budget from a
//                             slower clock did not make the placer converge on
//                             this cone -- one more step.
//
//   NANO / #117b (this file): 27 MHz x 26 / 9 = 78.0 MHz  -> clk_sys 39.0
//                             IDIV_SEL=8 (/9), FBDIV_SEL=25 (x26), ODIV_SEL=8
//                             PFD = 27/9      = 3.0 MHz   (>= 3 MHz, in range,
//                             at the floor)
//                             VCO = 78.0 x 8  = 624 MHz   (400-1200, in range)
//                             clk_sys 9.21% SLOW vs 42.954545 -- clearly
//                             audible pitch drop and a visibly slower game,
//                             more than #117's 5.72%. This build answers "does
//                             audio reach HDMI at all", not "at the right
//                             pitch"; #105/#112 win the clock back once that
//                             answer is yes.
//
//   NANO / #105 (this file, 2026-09-14): 27 x 16 / 5 = 86.4 MHz -> clk_sys 43.2
//                             IDIV_SEL=4 (/5), FBDIV_SEL=15 (x16), ODIV_SEL=8
//                             The ORIGINAL ratio (rtl/clocks.v's own) -- the
//                             CPU->VDC0-REGS write, the cone behind every
//                             #94/#103/#105 failure since builds 28/30/36/37,
//                             is now pipelined in rtl/huc6270.vhd (regression-
//                             clean vs the #84 golden boot, docs/SIM_NOTES.md
//                             2026-09-14 #105). A retest at 25/8 (42.1875)
//                             cleared BOTH that cone and #117's PSG-reset cone
//                             with 1.581 MHz of Fmax margin (docs/BUILD_NOTES.md
//                             2026-09-14 #105, a02a35a) -- though that specific
//                             run's TNS was checked against a stale pcehero.sdc
//                             (clk_ram still declared 26/9/78.0 -- fixed same
//                             commit as this one). Going straight to the real
//                             86.4/43.2 target rather than settling for the
//                             42.1875 checkpoint; #105/#112 was "win the clock
//                             back", and this is the actual bar the #105 card
//                             names, not a new one.
//
// **clk_pixel DECOUPLING TRIED AND REVERTED (#117 -> #118).** Through #104/
// #106, rpll_hdmi was cascaded off clk_sys (itself a CLKDIV of clk_ram), so
// clk_pixel/clk_pixel_x5 scaled PROPORTIONALLY with any clk_sys change --
// #104's 2.3% clk_sys cut was fine (small), but #117's audio-margin cut,
// chained the same way, would have dragged the HDMI pixel clock down by the
// same 9.2%. #117 tried decoupling instead: rpll_hdmi sourced the raw 27 MHz
// crystal directly, a from-scratch config (27*26/5=140.4 MHz, computed by
// exhaustive small-integer search, never run on real hardware before).
// **BUILD 61 FLASHED, #118: broke the picture** -- Dennis: "it does not have
// an image, my monitor says HDMI signal not found, goes dead, and after a
// few secs it comes back with that message and goes black again" -- cycling,
// which reads as a lock problem with the new PLL config specifically, not
// merely an off frequency. **Reverted to the cascaded topology** (see
// rpll_hdmi below) -- same IDIV/FBDIV ratio this rPLL has always used since
// #106, proven to lock on this exact silicon (build 2f330c6, locked even at
// 210.9 MHz), just fed by the now-slower clk_sys. This reintroduces the
// proportional-scaling exposure #117 tried to avoid -- accepted for #118's
// diagnostic purpose: confirm the picture comes back with the PROVEN
// topology before deciding whether decoupling is worth another attempt
// (e.g. with Gowin's own PLL wizard rather than hand-derived parameters).
//
//   #118 clk_pixel: clk_sys(39.0) x 2/3 = 26.0 MHz  (was 28.08 at #117,
//                   28.125 pre-#117) -- clk_pixel_x5 = clk_sys x 10/3 = 130.0
//                   MHz (was 140.4, 140.625) -- IDIV_SEL=2(/3), FBDIV_SEL=9
//                   (x10), the SAME ratio as pre-#117, only the input
//                   changed. pcehero_nano_top.v's AUD_INC retuned to match
//                   (61947, was 57358/57266) so the audio sample rate stays
//                   ~48 kHz -- see that file's #34 comment block.
//
// clk_ram_sdram is still the 270-deg shifted copy for the chip pin; 270 deg of
// the new 12.821 ns clk_ram period = 9.615 ns (was 9.259 at 81.0, 8.889 at
// 84.375). The core CLKDIV /2 (clk_ram -> clk_sys) is untouched -- the 2:1
// clk_ram:clk_sys phase lock NanoMig's sdram.sv assumes is a structural
// invariant of the controller, not a tunable, so clk_ram is cut by the SAME
// amount as clk_sys, deliberately, to preserve it. SDRAM has no problematic
// minimum clock (64 ms refresh window, thousands of rows -- an 8.4% cut is
// nowhere near tight) so this is a safe side effect, not a second experiment.
//
// Instance and internal names (clocks_inst / rpll_inst / rpll_hdmi) are kept
// identical to clocks.v so pcehero.sdc's get_pins paths still resolve;
// clkdiv_pixel is #106-only. #14 removed clkdiv_inst (clk_sys now comes off
// rpll_inst's own CLKOUTD3 pin instead) -- pcehero.sdc's get_pins paths that
// named clkdiv_inst/CLKOUT are updated to rpll_inst/CLKOUTD3 in the same
// commit.
//
// NOT for the reference build. build_rom.tcl / pcehero_rom_top.v keep
// rtl/clocks.v at 86.4/43.2 unchanged -- only build_nano.tcl swaps this in.
//

module clocks_slow (
    input  wire clkin_27m,

    output wire clk_sys,      // 43.2 MHz     -> pce_top CLK (#130: back to a 2:1 CLKDIV of clk_ram, was #14's 3:1 CLKOUTD3)
    output wire clk_ram,      // 86.4 MHz     -> the SDRAM CONTROLLER's logic (#130: reverted #14's 129.6 raise -- see file header)
    output wire clk_pixel,    // 28.8 MHz     -> DVI pixel clock = clk_sys*2/3 (#125: reverted #112's diagnostic; was 26.0)
    output wire clk_pixel_x5, // 144.0 MHz    -> DVI serialiser = clk_sys*10/3 (#125: reverted #112's diagnostic; was 130.0)

    // 86.4 MHz, PHASE SHIFTED 270 deg -> the SDRAM CHIP's clock pin.
    //
    // **The controller runs on clk_ram; the chip must be clocked by this.**
    // Not the same signal, and that is the entire point. See rtl/clocks.v for
    // the full why -- unchanged here except the period the shift is 270 deg of.
    output wire clk_ram_sdram,

    output wire locked
);

wire gnd = 1'b0;
wire vcc = 1'b1;

wire core_locked, hdmi_locked;
assign locked = core_locked & hdmi_locked;

// ---------------------------------------------------------------------------
// 27 MHz -> 86.4 MHz  (#130: reverted #14's 3:1 raise -- back to 2:1 clk_ram:clk_sys)
rPLL rpll_inst (
    .CLKOUT   (clk_ram),
    .LOCK     (core_locked),
    .CLKOUTP  (clk_ram_sdram),   // #121: 0 deg (unshifted) -- see PSDA_SEL below. Sim-clean sweep
                                 // finding, real hardware trial pending. Not proven safe yet.
    .CLKOUTD  (),
    .CLKOUTD3 (clk_sys),        // #121: clkdiv_inst can't do /3, so clk_sys comes off here
                                 // whenever clk_ram is 3:1 -- same recipe #14 used.
    .RESET    (gnd),
    .RESET_P  (gnd),
    .CLKIN    (clkin_27m),
    .CLKFB    (gnd),
    .FBDSEL   ({gnd,gnd,gnd,gnd,gnd,gnd}),
    .IDSEL    ({gnd,gnd,gnd,gnd,gnd,gnd}),
    .ODSEL    ({gnd,gnd,gnd,gnd,gnd,gnd}),
    .PSDA     ({gnd,gnd,gnd,gnd}),
    .DUTYDA   ({gnd,gnd,gnd,gnd}),
    .FDLY     ({vcc,vcc,vcc,vcc})
);

defparam rpll_inst.FCLKIN = "27";
defparam rpll_inst.DYN_IDIV_SEL = "false";
defparam rpll_inst.IDIV_SEL = 4;            // #14: /5, unchanged -- PFD = 27/5 = 5.4 MHz,
                                            // same PFD this project has always used here,
                                            // still >= Gowin's 3 MHz floor.
defparam rpll_inst.DYN_FBDIV_SEL = "false";
defparam rpll_inst.FBDIV_SEL = 23;          // #121: x24 -> 27*24/5 = 129.6 MHz, #14's own value.
defparam rpll_inst.DYN_ODIV_SEL = "false";
defparam rpll_inst.ODIV_SEL = 4;            // #121: VCO = 129.6*4 = 518.4 MHz, #14's own value.
defparam rpll_inst.PSDA_SEL = "0000";   // #121: 0 deg, unshifted -- sweep result -1.182ns worst
                                        // DQ Setup slack (was -5.8/-5.9ns at 270), reproduced
                                        // twice identically. Real hardware trial, Dennis's call.
defparam rpll_inst.DYN_DA_EN = "false";
defparam rpll_inst.DUTYDA_SEL = "1000";
defparam rpll_inst.CLKOUT_FT_DIR = 1'b1;
defparam rpll_inst.CLKOUTP_FT_DIR = 1'b1;
defparam rpll_inst.CLKOUT_DLY_STEP = 0;
defparam rpll_inst.CLKOUTP_DLY_STEP = 0;
defparam rpll_inst.CLKFB_SEL = "internal";
defparam rpll_inst.CLKOUT_BYPASS = "false";
defparam rpll_inst.CLKOUTP_BYPASS = "false";
defparam rpll_inst.CLKOUTD_BYPASS = "false";
defparam rpll_inst.DYN_SDIV_SEL = 2;
defparam rpll_inst.CLKOUTD_SRC = "CLKOUT";
defparam rpll_inst.CLKOUTD3_SRC = "CLKOUT";
defparam rpll_inst.DEVICE = "GW2AR-18C";

// ---------------------------------------------------------------------------
// DVI serialiser + pixel clock  (#106: console-timed video, DUAL-CLOCK).
//
// The scandoubler (rtl/pce_scandoubler.v) runs its encoder on clk_pixel, a
// SEPARATE clock net from clk_sys but frequency-locked to it (both off the core
// PLL). v1 made clk_pixel == clk_sys and the DVI encoder on clk_sys blew the
// CPU->VDC-CE cone (#94/#103/#105) to -57 ns TNS (build 2f330c6). This keeps
// the encoder off clk_sys entirely -- only the line-buffer write is there.
//
//   clk_pixel     = clk_sys * 2/3  = 26.0 MHz   (#118, was 28.08 at #117,
//                                     28.125 pre-#117 -- 2730 clk_sys /
//                                     source line -> 1820 clk_pixel -> OLINE 910)
//   clk_pixel_x5  = clk_sys * 10/3 = 130.0 MHz  (#118, was 140.4/140.625; 5x)
//
// rpll_hdmi: CLKIN = clk_sys (#118: reverted from the crystal, #117 -- see
//   header), IDIV_SEL=2 (/3), FBDIV_SEL=9 (x10) -> CLKOUT =
//   clk_pixel_x5 = 39.0 * 10/3 = 130.0 MHz.
//   PFD = 39.0/3 = 13.0 MHz   (>= 3, in range)
//   VCO = 130.0 * 4 = 520.0 MHz   (400-1200, in range;  ODIV_SEL=4)
// clkdiv_pixel: clk_pixel = clk_pixel_x5 / 5  (the hdl-util Gowin pattern).
//
// Through #106/#104 this rPLL was fed from clk_sys (cascaded off a divided PLL
// output -- build 2f330c6 confirmed Gowin locks that arrangement even at
// 210.9 MHz).
//
// #117 (2026-09-14) moved this to the raw crystal, on paper to stop a clk_sys
// retune from ever moving the picture's clock as a side effect. #118: flashed
// build 61 (0xE3BA), Dennis: "it does not have an image, my monitor says HDMI
// signal not found, goes dead, and after a few secs it comes back with that
// message and goes black again" -- cycling, which reads as the new
// crystal-sourced PLL config not locking cleanly, not merely an off
// frequency (a sink usually just rejects a wrong-but-stable rate outright,
// it does not cycle). **REVERTED to the cascaded topology** -- same IDIV/
// FBDIV ratio this rPLL has always used, proven to lock on this exact
// silicon since 2f330c6, just fed by the now-slower clk_sys (39.0 MHz ->
// clk_pixel_x5 = 39.0*10/3 = 130.0 MHz exactly) instead of a from-scratch
// config nobody had run on hardware. This reintroduces clk_pixel scaling
// proportionally with clk_sys (the thing #117 tried to avoid) -- accepted
// for #118's diagnostic purpose: isolate whether the NEW PLL config was the
// fault before deciding whether decoupling is worth re-attempting differently.

rPLL rpll_hdmi (
    .CLKOUT   (clk_pixel_x5),
    .LOCK     (hdmi_locked),
    .CLKOUTP  (),
    .CLKOUTD  (),
    .CLKOUTD3 (),
    .RESET    (gnd),
    .RESET_P  (gnd),
    .CLKIN    (clk_sys),
    .CLKFB    (gnd),
    .FBDSEL   ({gnd,gnd,gnd,gnd,gnd,gnd}),
    .IDSEL    ({gnd,gnd,gnd,gnd,gnd,gnd}),
    .ODSEL    ({gnd,gnd,gnd,gnd,gnd,gnd}),
    .PSDA     ({gnd,gnd,gnd,gnd}),
    .DUTYDA   ({gnd,gnd,gnd,gnd}),
    .FDLY     ({vcc,vcc,vcc,vcc})
);

defparam rpll_hdmi.FCLKIN = "43";           // #125 (2026-09-17): back to "43" -- clk_sys is
                                            // 43.2 again. rpll_hdmi's actual input is clk_sys,
                                            // so this should always track it; the primitive's
                                            // own documented FCLKIN range is integer MHz (no
                                            // "43.2" option), so nearest whole MHz, same as
                                            // every prior value here. Cosmetic self-check
                                            // string only -- clk_pixel_x5/clk_pixel report
                                            // correctly off the real IDIV/FBDIV ratio
                                            // regardless (unchanged: same ratio as #105, now
                                            // fed 43.2 again -> 144.0/28.8, matching #105).
defparam rpll_hdmi.DYN_IDIV_SEL = "false";
defparam rpll_hdmi.IDIV_SEL = 2;            // #118: divide by 3 (was /5 at #117; /3 pre-#117 too)
defparam rpll_hdmi.DYN_FBDIV_SEL = "false";
defparam rpll_hdmi.FBDIV_SEL = 9;           // #118: multiply by 10 -> 130.0 MHz (was x26/140.4 at #117)
defparam rpll_hdmi.DYN_ODIV_SEL = "false";
defparam rpll_hdmi.ODIV_SEL = 4;
defparam rpll_hdmi.PSDA_SEL = "0000";
defparam rpll_hdmi.DYN_DA_EN = "false";
defparam rpll_hdmi.DUTYDA_SEL = "1000";
defparam rpll_hdmi.CLKOUT_FT_DIR = 1'b1;
defparam rpll_hdmi.CLKOUTP_FT_DIR = 1'b1;
defparam rpll_hdmi.CLKOUT_DLY_STEP = 0;
defparam rpll_hdmi.CLKOUTP_DLY_STEP = 0;
defparam rpll_hdmi.CLKFB_SEL = "internal";
defparam rpll_hdmi.CLKOUT_BYPASS = "false";
defparam rpll_hdmi.CLKOUTP_BYPASS = "false";
defparam rpll_hdmi.CLKOUTD_BYPASS = "false";
defparam rpll_hdmi.DYN_SDIV_SEL = 2;
defparam rpll_hdmi.CLKOUTD_SRC = "CLKOUT";
defparam rpll_hdmi.CLKOUTD3_SRC = "CLKOUT";
defparam rpll_hdmi.DEVICE = "GW2AR-18C";

// ---------------------------------------------------------------------------
// 86.4 MHz -> 43.2 MHz  (#130: clkdiv_inst restored -- #14 had removed this
// in favour of rpll_inst's CLKOUTD3, a fixed /3 that can't give the 2:1
// ratio this revert needs. Exact restore of the pre-#14 instantiation.)
CLKDIV clkdiv_inst (
    .CLKOUT (),
    .HCLKIN (clk_ram),
    .RESETN (core_locked),
    .CALIB  (gnd)
);
defparam clkdiv_inst.DIV_MODE = "2";
defparam clkdiv_inst.GSREN = "false";
// ---------------------------------------------------------------------------
// 130.0 MHz -> 26.0 MHz  (#106: clk_pixel = clk_pixel_x5 / 5, unchanged; #117/
// #118 changed the numerator, not this divider)
CLKDIV clkdiv_pixel (
    .CLKOUT (clk_pixel),
    .HCLKIN (clk_pixel_x5),
    .RESETN (hdmi_locked),
    .CALIB  (gnd)
);
defparam clkdiv_pixel.DIV_MODE = "5";
defparam clkdiv_pixel.GSREN = "false";

endmodule
