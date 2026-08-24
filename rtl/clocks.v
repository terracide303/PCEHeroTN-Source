//
// clocks.v - PCEHeroTN clock generation. Phase 0, step 5.
//
// MiSTer runs pce_top at 42.954545 MHz and its SDRAM at twice that. 42.954545
// is 12x the NTSC colour burst (3.579545), which is where every PC Engine
// timing comes from: master 21.477, CPU 7.159 or 1.789, dot clocks 5.369,
// 7.159 and 10.738.
//
// **That exact figure is not reachable from the Tang's 27 MHz crystal.** The
// exact ratio is 35/22, which needs a phase-detector frequency of 27/22 =
// 1.23 MHz, far below the rPLL's ~3 MHz minimum.
//
// So it is approximated, and the closest reachable value is a familiar one:
//
//   27 MHz x 8 / 5 = 43.2 MHz     +0.571% fast
//
// **MSXHeroTN already runs with exactly that error** -- its CPU is 3.600 MHz
// against a standard 3.579545, which is +0.571% for the same reason: 27 MHz
// sits 0.571% off a multiple of the colour burst. So this is not a new
// compromise being introduced, it is the one already proven on this board.
//
// What it costs: a 60.34 Hz frame rate rather than 60.00, and audio 0.571%
// sharp. Inaudible, and HDMI sinks accept the frame rate happily. It would
// matter for analogue NTSC colour, which this does not produce.
//
// The arrangement follows MSXHeroTN's: one rPLL to the fast clock, then a
// CLKDIV for the system clock, rather than asking one PLL for both.
//
//   rPLL   27 -> 86.4 MHz   IDIV_SEL=4 (/5), FBDIV_SEL=15 (x16), ODIV_SEL=8
//                           PFD  = 27/5   = 5.4 MHz    (>= 3 MHz, in range)
//                           VCO  = 86.4x8 = 691.2 MHz  (400-1200, in range)
//   CLKDIV 86.4 -> 43.2 MHz for pce_top
//
// 86.4 is kept as the SDRAM clock because it preserves MiSTer's 2:1
// relationship. Note MSXHeroTN's memory_ctrl is proven at 54 MHz, not 86.4,
// so that is a number to confirm rather than assume when the ROM path is
// built -- see docs/INTEGRATION.md.
//
// UNTESTED. No Gowin build has been run.
//

module clocks (
    input  wire clkin_27m,

    output wire clk_sys,      // 43.2 MHz  -> pce_top CLK
    output wire clk_ram,      // 86.4 MHz  -> SDRAM
    output wire locked
);

wire gnd = 1'b0;
wire vcc = 1'b1;

// ---------------------------------------------------------------------------
// 27 MHz -> 86.4 MHz
rPLL rpll_inst (
    .CLKOUT   (clk_ram),
    .LOCK     (locked),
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

defparam rpll_inst.FCLKIN = "27";
defparam rpll_inst.DYN_IDIV_SEL = "false";
defparam rpll_inst.IDIV_SEL = 4;            // divide by 5
defparam rpll_inst.DYN_FBDIV_SEL = "false";
defparam rpll_inst.FBDIV_SEL = 15;          // multiply by 16
defparam rpll_inst.DYN_ODIV_SEL = "false";
defparam rpll_inst.ODIV_SEL = 8;
defparam rpll_inst.PSDA_SEL = "0000";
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
// 86.4 MHz -> 43.2 MHz
CLKDIV clkdiv_inst (
    .CLKOUT (clk_sys),
    .HCLKIN (clk_ram),
    .RESETN (locked),
    .CALIB  (gnd)
);
defparam clkdiv_inst.DIV_MODE = "2";
defparam clkdiv_inst.GSREN = "false";

endmodule
