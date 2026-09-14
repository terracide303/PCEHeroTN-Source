//
// clocks_slow.v - PCEHeroTN clock generation, SLOWED for #104, SLOWED AGAIN for
// #117 (2026-09-14).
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
// **clk_pixel is now DECOUPLED from clk_sys** -- #117's whole reason this needed
// more than a one-line PLL edit. Through #104/#106, rpll_hdmi was cascaded off
// clk_sys (itself a CLKDIV of clk_ram), so clk_pixel/clk_pixel_x5 scaled
// PROPORTIONALLY with any clk_sys change -- #104's 2.3% clk_sys cut would have
// been fine (small), but #117's audio-margin cut, chained the same way, would
// have dragged the HDMI pixel clock down by the SAME 4% (27.0 MHz vs the
// proven-locking 28.125 MHz) -- risking exactly the "will the TV even sync"
// regression #106/#28 spent multiple sessions solving, as a side effect of an
// audio test. Not worth that risk: rpll_hdmi now sources the RAW 27 MHz
// crystal directly (clkin_27m), computed independently of clk_sys entirely, so
// no future clk_sys retune can move the picture again.
//
//   #117 clk_pixel: 27 MHz x 26 / 5 = 140.4 MHz  (was 140.625, -0.16%)
//                   IDIV_SEL=4 (/5), FBDIV_SEL=25 (x26), ODIV_SEL=4
//                   PFD = 27/5 = 5.4 MHz (>=3, in range)
//                   VCO = 140.4 x 4 = 561.6 MHz (400-1200, in range)
//                   Best small-integer fit to 140.625 found by exhaustive
//                   search (IDIV_SEL 1..40, FBDIV_SEL 1..40) -- -0.16% is well
//                   inside normal HDMI/DVI receiver tolerance (real crystals
//                   are rarely exact either); clkdiv_pixel's /5 is unchanged,
//                   so clk_pixel = 28.08 MHz (was 28.125). The
//                   pcehero_nano_top.v 48 kHz phase-accumulator AUD_INC constant
//                   is retuned to match (57358, was 57266) so the audio sample
//                   rate stays ~48 kHz against the new clk_pixel -- see that
//                   file's #34 comment block.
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
// Instance and internal names (clocks_inst / rpll_inst / clkdiv_inst /
// rpll_hdmi) are kept identical to clocks.v so pcehero.sdc's get_pins paths
// still resolve; the new clkdiv_pixel is #106-only.
//
// NOT for the reference build. build_rom.tcl / pcehero_rom_top.v keep
// rtl/clocks.v at 86.4/43.2 unchanged -- only build_nano.tcl swaps this in.
//

module clocks_slow (
    input  wire clkin_27m,

    output wire clk_sys,      // 39.0 MHz     -> pce_top CLK (#117b, was 40.5/42.1875)
    output wire clk_ram,      // 78.0 MHz     -> the SDRAM CONTROLLER's logic (#117b, was 81.0/84.375)
    output wire clk_pixel,    // 28.08 MHz    -> DVI pixel clock, decoupled from clk_sys (#117)
    output wire clk_pixel_x5, // 140.4 MHz    -> DVI serialiser, decoupled from clk_sys (#117)

    // 78.0 MHz, PHASE SHIFTED 270 deg -> the SDRAM CHIP's clock pin.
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
// 27 MHz -> 78.0 MHz  (#117b: was 81.0 at #117, 84.375 at #104, 86.4 originally)
rPLL rpll_inst (
    .CLKOUT   (clk_ram),
    .LOCK     (core_locked),
    .CLKOUTP  (clk_ram_sdram),   // 270 deg shifted -- goes to the CHIP, not the logic
    .CLKOUTD  (),
    .CLKOUTD3 (),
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
defparam rpll_inst.IDIV_SEL = 8;            // #117b: divide by 9 (was /8) -- 81.0 MHz's
                                            // 4% cut left the ALU->PSG-reset fanout cone
                                            // at -0.220 ns/6 ep (a DIFFERENT endpoint in
                                            // the same cone than at 42.1875 -- the placer
                                            // does not converge cleanly on this cone just
                                            // from more slack budget). One more step.
defparam rpll_inst.DYN_FBDIV_SEL = "false";
defparam rpll_inst.FBDIV_SEL = 25;          // #117b: multiply by 26 -> 78.0 MHz, clk_sys 39.0
defparam rpll_inst.DYN_ODIV_SEL = "false";
defparam rpll_inst.ODIV_SEL = 8;
defparam rpll_inst.PSDA_SEL = "1100";   // 12/16 = 270 deg, matching NanoMig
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
//   clk_pixel     = 28.08 MHz    (#117: was clk_sys*2/3=28.125; now independent
//                                  of clk_sys entirely, see the #117 header note)
//   clk_pixel_x5  = 140.4 MHz    (#117: was clk_sys*10/3=140.625; 5x)
//
// rpll_hdmi: CLKIN = clkin_27m (#117: was clk_sys -- decoupled, see header),
//   IDIV_SEL=4 (/5), FBDIV_SEL=25 (x26) -> CLKOUT = 27 * 26/5 = 140.4 MHz.
//   PFD = 27/5 = 5.4 MHz   (>= 3, in range)
//   VCO = 140.4 * 4 = 561.6 MHz   (400-1200, in range;  ODIV_SEL=4)
// clkdiv_pixel: clk_pixel = clk_pixel_x5 / 5  (the hdl-util Gowin pattern).
//
// Through #106/#104 this rPLL was fed from clk_sys (cascaded off a divided PLL
// output -- build 2f330c6 confirmed Gowin locks that arrangement even at
// 210.9 MHz). #117 (2026-09-14) moved it to the raw crystal instead so a
// clk_sys retune can never again move the picture's clock as a side effect --
// see the #117 note at the top of this file for why that mattered here.

rPLL rpll_hdmi (
    .CLKOUT   (clk_pixel_x5),
    .LOCK     (hdmi_locked),
    .CLKOUTP  (),
    .CLKOUTD  (),
    .CLKOUTD3 (),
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

defparam rpll_hdmi.FCLKIN = "27";           // #117: was "42.1875" (clk_sys) -- now the crystal
defparam rpll_hdmi.DYN_IDIV_SEL = "false";
defparam rpll_hdmi.IDIV_SEL = 4;            // #117: divide by 5 (was /3)
defparam rpll_hdmi.DYN_FBDIV_SEL = "false";
defparam rpll_hdmi.FBDIV_SEL = 25;          // #117: multiply by 26 (was x10) -> 140.4 MHz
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
// 78.0 MHz -> 39.0 MHz  (#117b: CLKDIV /2, unchanged since #104)
CLKDIV clkdiv_inst (
    .CLKOUT (clk_sys),
    .HCLKIN (clk_ram),
    .RESETN (core_locked),
    .CALIB  (gnd)
);
defparam clkdiv_inst.DIV_MODE = "2";
defparam clkdiv_inst.GSREN = "false";

// ---------------------------------------------------------------------------
// 140.4 MHz -> 28.08 MHz  (#106: clk_pixel = clk_pixel_x5 / 5, unchanged; #117
// changed the numerator, not this divider)
CLKDIV clkdiv_pixel (
    .CLKOUT (clk_pixel),
    .HCLKIN (clk_pixel_x5),
    .RESETN (hdmi_locked),
    .CALIB  (gnd)
);
defparam clkdiv_pixel.DIV_MODE = "5";
defparam clkdiv_pixel.GSREN = "false";

endmodule
