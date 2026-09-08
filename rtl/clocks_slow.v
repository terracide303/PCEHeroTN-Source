//
// clocks_slow.v - PCEHeroTN clock generation, SLOWED for #104.
//
// A copy of the protected rtl/clocks.v with ONE change: the core PLL ratio, so
// clk_sys lands at a frequency route B (VRAM in block RAM + work RAM to SDRAM)
// already meets. #103 measured that build at clk_sys 42.451 MHz against a 43.2
// floor -- 0.75 MHz short, one cone (CPU ALU -> VDC register CE). Rather than
// chase the 0.75 MHz, #104 drops the clock under it, builds, flashes, and looks
// at the screen: the first time this machine will have drawn with a
// reference-shaped 1-cycle VRAM. The permanent fix is the CPU->VDC-CE cone
// (#94/#103); this file is the shortcut to the ANSWER, not the fix.
//
// 43.2 was never a PC Engine number. The real machine is 42.954545 MHz (12x the
// 3.579545 colour burst); 43.2 is just what 27 x 8/5 gave, which is why the core
// runs +0.571% fast today. Slowing it moves TOWARDS the real figure.
//
//   NANO / #104 (this file):  27 MHz x 25 / 8 = 84.375 MHz  -> clk_sys 42.1875
//                             IDIV_SEL=7 (/8), FBDIV_SEL=24 (x25), ODIV_SEL=8
//                             PFD = 27/8      = 3.375 MHz  (>= 3 MHz, in range)
//                             VCO = 84.375x8  = 675 MHz    (400-1200, in range)
//                             clk_sys 1.79% SLOW vs 42.954545 -- inaudible,
//                             invisible, and this build answers a question
//                             rather than shipping. 0.26 MHz of real margin
//                             under the 42.451 MHz #103 already achieved.
//
//   ALTERNATE (better fidelity, less margin -- swap if @build finds room):
//                             27 MHz x 19 / 6 = 85.5 MHz   -> clk_sys 42.75
//                             IDIV_SEL=5 (/6), FBDIV_SEL=18 (x19), ODIV_SEL=8
//                             PFD 4.5 MHz, VCO 684 MHz. 0.48% slow, but only
//                             0.3 MHz over the measured 42.451 -- may not close.
//
// clk_ram stays clk_sys x2 (84.375 MHz) so the 2:1 phase lock an upstream developer flagged
// survives. clk_ram_sdram is still the 270-deg shifted copy for the chip pin;
// 270 deg of the new 11.852 ns period = 8.889 ns (was 8.681 at 86.4). The
// core CLKDIV /2 is untouched. **#106: the HDMI PLL is repurposed** -- rpll_hdmi
// is fed from clk_sys and makes clk_pixel_x5 = clk_sys * 10/3 = 140.625 MHz;
// a new CLKDIV /5 (clkdiv_pixel) gives clk_pixel = clk_sys * 2/3 = 28.125 MHz.
// Both are frequency-locked to clk_sys but separate nets -- the scandoubler's
// DVI encoder runs on clk_pixel, off the clk_sys timing budget. See the
// "DVI serialiser + pixel clock" block below.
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

    output wire clk_sys,      // 42.1875 MHz  -> pce_top CLK
    output wire clk_ram,      // 84.375 MHz   -> the SDRAM CONTROLLER's logic
    output wire clk_pixel,    // 28.125 MHz   -> DVI pixel clock  = clk_sys*2/3 (#106)
    output wire clk_pixel_x5, // 140.625 MHz  -> DVI serialiser    = clk_sys*10/3 (#106)

    // 84.375 MHz, PHASE SHIFTED 270 deg -> the SDRAM CHIP's clock pin.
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
// 27 MHz -> 84.375 MHz  (#104: was 86.4)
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
defparam rpll_inst.IDIV_SEL = 7;            // #104: divide by 8 (was /5)
defparam rpll_inst.DYN_FBDIV_SEL = "false";
defparam rpll_inst.FBDIV_SEL = 24;          // #104: multiply by 25 (was x16)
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
//   clk_pixel     = clk_sys * 2/3  = 28.125 MHz   (2730 clk_sys / source line
//                                     -> 1820 clk_pixel -> OLINE 910)
//   clk_pixel_x5  = clk_sys * 10/3 = 140.625 MHz  (5x, near the proven 135)
//
// rpll_hdmi: CLKIN = clk_sys, IDIV_SEL=2 (/3), FBDIV_SEL=9 (x10) -> CLKOUT =
//   clk_pixel_x5 = 42.1875 * 10/3 = 140.625 MHz.
//   PFD = 42.1875/3 = 14.0625 MHz   (>= 3, in range)
//   VCO = 140.625 * 4 = 562.5 MHz   (400-1200, in range;  ODIV_SEL=4)
// clkdiv_pixel: clk_pixel = clk_pixel_x5 / 5  (the hdl-util Gowin pattern).
//
// Note this rPLL is fed from clk_sys (a CLKDIV of clk_ram), i.e. cascaded off a
// divided PLL output -- build 2f330c6 confirmed Gowin locks that arrangement
// (rpll_hdmi locked, OSER10 closed) even at 210.9 MHz, so 140.625 is well
// inside the safe range.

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

defparam rpll_hdmi.FCLKIN = "42.1875";
defparam rpll_hdmi.DYN_IDIV_SEL = "false";
defparam rpll_hdmi.IDIV_SEL = 2;            // divide by 3
defparam rpll_hdmi.DYN_FBDIV_SEL = "false";
defparam rpll_hdmi.FBDIV_SEL = 9;           // multiply by 10 -> 140.625 MHz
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
// 84.375 MHz -> 42.1875 MHz  (#104: CLKDIV /2, unchanged)
CLKDIV clkdiv_inst (
    .CLKOUT (clk_sys),
    .HCLKIN (clk_ram),
    .RESETN (core_locked),
    .CALIB  (gnd)
);
defparam clkdiv_inst.DIV_MODE = "2";
defparam clkdiv_inst.GSREN = "false";

// ---------------------------------------------------------------------------
// 140.625 MHz -> 28.125 MHz  (#106: clk_pixel = clk_pixel_x5 / 5)
CLKDIV clkdiv_pixel (
    .CLKOUT (clk_pixel),
    .HCLKIN (clk_pixel_x5),
    .RESETN (hdmi_locked),
    .CALIB  (gnd)
);
defparam clkdiv_pixel.DIV_MODE = "5";
defparam clkdiv_pixel.GSREN = "false";

endmodule
