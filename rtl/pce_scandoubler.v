//
// pce_scandoubler.v - #106: the PC Engine's video into HDMI, timed by the
// console instead of by a free-standing generator.  DUAL-CLOCK.
//
// WHY THIS EXISTS
// ---------------
// The old path (pce_video.v + source/hdmi/hdmi.sv) ran hdmi.sv's cx/cy raster
// counter off the 27 MHz crystal, asynchronous to clk_sys. The PC Engine frame
// (on clk_sys) and the HDMI frame (on the crystal) then drift, and the picture
// rolls vertically. Every genlock variant that reset hdmi.sv either did nothing
// or dropped the HDMI signal (#106 notes, builds 0x8CB7 / 0xB31C).
//
// The rung-2 diff (2026-09-08) showed no working core runs an independent
// display-timing generator: Torlus FPGAPCE puts the scandoubler INSIDE the VCE
// on the core clock -- its VGA HS/VS *are* the console's, doubled, one domain,
// nothing to drift. This module is that idea at the boundary.
//
// WHY DUAL-CLOCK (the first, single-clock version failed to build)
// --------------------------------------------------------------
// v1 made clk_pixel == clk_sys, so the whole DVI encoder (3x tmds_channel:
// running-disparity accumulator + 8->10 encode + popcounts, plus the read /
// raster / pixel-mux logic here) landed on clk_sys -- the design's tightest
// domain, already carrying the marginal CPU-ALU -> VDC0 REGS/CE cone
// (#94/#103/#105). Build 2f330c6: clk_sys 39.567 MHz vs 42.1875, Setup TNS
// -57 ns / 83 endpoints -- that cone, blown wide. rpll_hdmi and OSER10 closed
// fine; the encoder on clk_sys was the problem. pce_video.v had always kept the
// encoder on the crystal, "nowhere near the clk_sys cone".
//
// So: the encoder runs on a SEPARATE clk_pixel = clk_sys * 2/3 = 28.125 MHz
// (clocks_slow.v), frequency-locked to clk_sys (both from the core PLL) but a
// distinct clock net. Only the line-buffer WRITE and two edge detectors sit on
// clk_sys -- the small amount pce_video.v put there with no timing cost.
//
// HOW IT STAYS LOCKED WITHOUT EVER RESETTING THE ENCODER
// ---------------------------------------------------
//   * clk_pixel is frequency-locked to clk_sys, so the source line (2730
//     clk_sys) is exactly 1820 clk_pixel and an output line is OLINE = 910
//     clk_pixel -- two output lines per source line, vertical 2x for free, and
//     the ratio is exact so nothing accumulates.
//   * `wr_sel` (clk_sys, flips per source line at HBL blank->active) is the
//     write bank AND, 2-FF-synced into clk_pixel, the read bank (~wr_sel) and
//     the output-line-start realign for `ox`. `ox` also self-wraps at OLINE-1
//     mid-pair; the two agree because OLINE*2 == the source line.
//   * `fs_toggle` (clk_sys, flips per source frame at VS rising) is 2-FF-synced
//     into clk_pixel and zeroes `oy` at the next line boundary -- in vertical
//     blanking. That single per-frame nudge absorbs the console's 262/263-line
//     artifact-bit toggle.
//   * The tmds_channel encoders and the serialiser are NEVER reset by this.
//     Pixel clock, line rate and bit timing are pure PLL ratios -> a sink stays
//     locked. That is the whole difference from the failed hdmi.sv-reset genlock.
//
// Displayed frame rate == console frame rate by construction. A slow clk_sys
// (route B's clocks_slow.v, ~58.9 Hz) just runs the whole picture slow, which a
// TV locks (58-62 Hz).
//
// The clk_sys -> clk_pixel line-buffer read is a real CDC, safe only because the
// ping-pong means the two sides never touch the same line -- exactly as the old
// pce_video.v did it against the 27 MHz crystal.
//
// SCOPE: like the old pce_video.v this handles the common 256-dot mode. 320/512
// wide modes are horizontally mis-scaled, not corrupted -- that is #28/#29, not
// #106. #106 is the vertical roll.
//
// UNTESTED ON HARDWARE. Simulated in sim/tb_pce_scandoubler.v.
//

module pce_scandoubler #(
    // --- output raster, in clk_pixel ticks / output lines ------------------
    // OLINE = source line * (clk_pixel/clk_sys) / 2 = 2730 * (2/3) / 2 = 910.
    parameter OLINE           = 910,
    parameter HS_WIDTH        = 64,    // output hsync pulse, clk_pixel ticks
    parameter VS_LINES_OUT    = 6,     // output vsync pulse, output lines (PCE VS 3 * 2)

    // Data-enable window, centred in OLINE / the field.
    parameter H_ACT_START     = 95,
    parameter H_ACT_W         = 720,
    parameter V_ACT_START     = 38,
    parameter V_ACT_H         = 480,

    // Where the doubled source content sits inside the DE window. SRC_W source
    // dots at 2x -> SRC_W*2 output pixels; the rest of DE is pillarbox.
    parameter H_CONTENT_START = 199,
    parameter V_CONTENT_START = 40,
    parameter SRC_W           = 256,
    parameter SRC_H           = 240,

    parameter LBUF_DEPTH      = 512,   // max source dots buffered per line
    parameter LBUF_AW         = 9,     // clog2(LBUF_DEPTH)

    // Fill the pillarbox with colour bars instead of black. Bring-up aid.
    parameter BORDER_BARS     = 0
) (
    // --- source side: the PC Engine, on clk_sys ---------------------------
    input  wire        clk_sys,
    input  wire        ce,        // VIDEO_CE  - one pulse per source dot
    input  wire [2:0]  r,
    input  wire [2:0]  g,
    input  wire [2:0]  b,
    input  wire        hs,        // VIDEO_HS  - reserved; timing keys off HBL/VS
    input  wire        vs,        // VIDEO_VS  - active HIGH
    input  wire        hbl,       // VIDEO_HBL - 1 = blanking
    input  wire        vbl,       // VIDEO_VBL - reserved

    // --- sink side: clk_pixel (= clk_sys * 2/3, frequency-locked) --------
    input  wire        clk_pixel,
    output reg  [23:0] rgb,
    output reg         de,
    output reg         hsync,     // DVI/480p: high in active, low during pulse
    output reg         vsync
);

// ---------------------------------------------------------------------------
// Line buffer: two lines of LBUF_DEPTH dots at 9 bits {r,g,b}. Written on
// clk_sys, read on clk_pixel -- a genuine CDC, safe only because the ping-pong
// keeps the two sides on different lines. Gowin infers a dual-clock BSRAM.
reg [8:0] linebuf [0:(2*LBUF_DEPTH)-1];

// ---------------------------------------------------------------------------
// WRITE SIDE -- clk_sys. wr_sel flips at each source line start and is also the
// toggle the read side syncs for its line-start / bank. fs_toggle flips at each
// source frame start.
reg [LBUF_AW:0] wr_dot    = 0;
reg             hbl_d     = 1'b1;
reg             vs_d      = 1'b0;
reg             wr_sel    = 1'b0;
reg             fs_toggle = 1'b0;

always @(posedge clk_sys) begin
    hbl_d <= hbl;
    vs_d  <= vs;

    if (hbl_d && !hbl) begin              // blank -> active: new source line
        wr_sel <= ~wr_sel;
        wr_dot <= 0;
    end else if (ce && !hbl && wr_dot < LBUF_DEPTH) begin
        linebuf[{wr_sel, wr_dot[LBUF_AW-1:0]}] <= {r, g, b};
        wr_dot <= wr_dot + 1'b1;
    end

    if (vs && !vs_d)                      // new source frame
        fs_toggle <= ~fs_toggle;
end

// ---------------------------------------------------------------------------
// clk_pixel: 2-FF synchronise the two toggles, then edge-detect.
reg wsel_m = 1'b0, wsel_s = 1'b0, wsel_sd = 1'b0;
reg fs_m   = 1'b0, fs_s   = 1'b0, fs_sd   = 1'b0;

always @(posedge clk_pixel) begin
    wsel_m <= wr_sel;   wsel_s <= wsel_m;   wsel_sd <= wsel_s;
    fs_m   <= fs_toggle; fs_s  <= fs_m;     fs_sd   <= fs_s;
end

wire line_start_p  = wsel_s ^ wsel_sd;    // a new source line began (synced)
wire frame_start_p = fs_s   ^ fs_sd;      // a new source frame began (synced)
wire rd_bank       = ~wsel_s;             // read the bank the writer is NOT in

// ---------------------------------------------------------------------------
// clk_pixel: raster counters. ox realigns to 0 at each source line start and
// self-wraps at OLINE-1 mid-pair (the two agree -- OLINE*2 == the source line).
// oy is zeroed once per frame at the synced source VSYNC edge, on the next line
// boundary, i.e. in vertical blanking.
reg [11:0] ox = 0;
reg [9:0]  oy = 0;
reg        vs_pending = 1'b0;

wire oline_start = line_start_p | (ox == OLINE-1);

always @(posedge clk_pixel) begin
    if (frame_start_p) vs_pending <= 1'b1;

    if (oline_start) begin
        ox <= 12'd0;
        if (vs_pending) begin
            oy         <= 10'd0;
            vs_pending <= 1'b0;
        end else begin
            oy <= oy + 1'b1;
        end
    end else begin
        ox <= ox + 1'b1;
    end
end

// ---------------------------------------------------------------------------
// clk_pixel: raster output, one pixel of pipeline (like hdmi.sv / old pce_video).
wire        h_pulse = (ox < HS_WIDTH);
wire        v_pulse = (oy < VS_LINES_OUT);
wire        in_h    = (ox >= H_ACT_START) && (ox < H_ACT_START + H_ACT_W);
wire        in_v    = (oy >= V_ACT_START) && (oy < V_ACT_START + V_ACT_H);

wire        in_cont = (ox >= H_CONTENT_START) && (ox < H_CONTENT_START + SRC_W*2)
                   && (oy >= V_CONTENT_START) && (oy < V_CONTENT_START + SRC_H*2);
wire [11:0] cont_x  = ox - H_CONTENT_START;
wire [LBUF_AW-1:0] rd_dot = cont_x[LBUF_AW:1];   // >>1 : 2x horizontal

reg  [8:0]  pix;
reg         de_d, in_cont_d;

always @(posedge clk_pixel) begin
    pix       <= linebuf[{rd_bank, rd_dot}];
    de_d      <= in_h && in_v;
    in_cont_d <= in_cont && in_h && in_v;

    de    <= de_d;
    hsync <= ~h_pulse;
    vsync <= ~v_pulse;

    if (!de_d)
        rgb <= 24'h000000;
    else if (in_cont_d)
        // 3 bits/channel -> 8: replicate so full-scale stays full-scale.
        rgb <= { {pix[8:6], pix[8:6], pix[8:7]},
                 {pix[5:3], pix[5:3], pix[5:4]},
                 {pix[2:0], pix[2:0], pix[2:1]} };
    else if (BORDER_BARS != 0)
        rgb <= bar_rgb;
    else
        rgb <= 24'h000000;
end

// pillarbox diagnostic bars (only when BORDER_BARS != 0)
reg [23:0] bar_rgb;
always @(posedge clk_pixel) begin
    case (oy[7:5])
        3'd0: bar_rgb <= 24'hFFFFFF;
        3'd1: bar_rgb <= 24'hFFFF00;
        3'd2: bar_rgb <= 24'h00FFFF;
        3'd3: bar_rgb <= 24'h00FF00;
        3'd4: bar_rgb <= 24'hFF00FF;
        3'd5: bar_rgb <= 24'hFF0000;
        3'd6: bar_rgb <= 24'h0000FF;
        3'd7: bar_rgb <= 24'h404040;
    endcase
end

endmodule
