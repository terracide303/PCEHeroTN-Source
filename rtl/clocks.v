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
    output wire clk_ram,      // 86.4 MHz  -> the SDRAM CONTROLLER's logic
    output wire clk_pixel,    // 27 MHz    -> HDMI pixel clock
    output wire clk_pixel_x5, // 135 MHz   -> HDMI serialiser

    // 86.4 MHz, PHASE SHIFTED 270 deg -> the SDRAM CHIP's clock pin.
    //
    // **The controller runs on clk_ram; the chip must be clocked by this.**
    // Not the same signal, and that is the entire point.
    //
    // Read from NanoMig (MiSTle-Dev), src/tang/nano20k/top.sv, which ships on
    // this exact board:
    //
    //     .clk        ( clk_85m )              // controller logic
    //     assign O_sdram_clk = clk_85m_shifted;   // the chip
    //
    // and src/tang/nano20k/amigaclks.v:
    //
    //     .CLKOUTP(clk_sdram)
    //     defparam sysclk_inst.PSDA_SEL = "1100";   // 12/16 = 270 deg
    //
    // Why it matters: with the chip clocked in phase with the FPGA's own
    // logic, every read is sampled on the same edge the data is changing on,
    // with no setup or hold margin to speak of. It works nearly all the time.
    // "Nearly" is the problem -- that is a fault that shows up as one bad word
    // in millions, which is exactly what build 1 of the SDRAM test measured
    // (1 mismatch in 4,194,304, then zero in ~865 million further reads).
    //
    // **This output is additive.** Existing tops that do not connect it are
    // unaffected: build_rom.tcl's design keeps feeding the chip clk_ram and
    // behaves exactly as before, so the 50%-working reference build is not
    // disturbed by this commit.
    output wire clk_ram_sdram,

    output wire locked
);

wire gnd = 1'b0;
wire vcc = 1'b1;

wire core_locked, hdmi_locked;
assign locked = core_locked & hdmi_locked;

// ---------------------------------------------------------------------------
// 27 MHz -> 86.4 MHz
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
defparam rpll_inst.IDIV_SEL = 4;            // divide by 5
defparam rpll_inst.DYN_FBDIV_SEL = "false";
defparam rpll_inst.FBDIV_SEL = 15;          // multiply by 16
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
// HDMI: 720x480p60, VIDEO_ID_CODE 2, which wants a 27 MHz pixel clock and 5x
// that for the TMDS serialiser. Copied from MSXHeroTN's CLK_135, which drives
// the same hdl-util/hdmi library on this board.
//
// The pixel clock is the crystal itself, not a PLL output -- 27 MHz is exactly
// what 480p60 needs, which is a convenient accident of this board.
assign clk_pixel = clkin_27m;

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

defparam rpll_hdmi.FCLKIN = "27";
defparam rpll_hdmi.DYN_IDIV_SEL = "false";
defparam rpll_hdmi.IDIV_SEL = 0;            // divide by 1
defparam rpll_hdmi.DYN_FBDIV_SEL = "false";
defparam rpll_hdmi.FBDIV_SEL = 4;           // multiply by 5 -> 135 MHz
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
// 86.4 MHz -> 43.2 MHz
CLKDIV clkdiv_inst (
    .CLKOUT (clk_sys),
    .HCLKIN (clk_ram),
    .RESETN (core_locked),
    .CALIB  (gnd)
);
defparam clkdiv_inst.DIV_MODE = "2";
defparam clkdiv_inst.GSREN = "false";

endmodule
