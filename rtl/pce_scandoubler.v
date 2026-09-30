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
// SCOPE (#106 was the vertical roll -- fixed). Horizontal width now tracks the
// dot clock via VIDEO_DCC + the resampler below (#28): 5.37 / 7.16 MHz modes
// fill the same output window; the 10.74 MHz (512-wide) mode's last ~28 border
// dots fall outside the 512-deep line buffer, as they did for pce_video.v.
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
    parameter V_ACT_H          = 480,

    // The source content fills a FIXED output window [H_CONT_START, +H_CONT_W),
    // regardless of dot-clock mode -- a real PC Engine fills the same screen
    // width in all three modes (#28/#29). A per-mode resampler (below) maps that
    // window onto the mode's active-dot count. Default = the whole DE window.
    parameter H_CONT_START    = 95,
    parameter H_CONT_W        = 720,
    parameter V_CONTENT_START = 40,
    parameter SRC_H           = 240,

    parameter LBUF_DEPTH      = 512,   // max source dots buffered per line
    parameter LBUF_AW         = 9,     // clog2(LBUF_DEPTH)

    // Active-dot count per dot-clock mode (huc6260: 2160 clk_sys / {8,6,4}).
    // NDOT2 is clamped to LBUF_DEPTH internally.
    parameter NDOT0           = 270,   // dcc 00  - 5.37 MHz
    parameter NDOT1           = 360,   // dcc 01  - 7.16 MHz
    parameter NDOT2           = 540,   // dcc 1x  - 10.74 MHz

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
    input  wire        vbl,       // VIDEO_VBL - 1 = line outside the VCE's shown window (#160)
    input  wire [1:0]  dcc,       // VIDEO_DCC - dot clock: 00=5.37 01=7.16 1x=10.74 MHz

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
// #171: the dot clock each bank was WRITTEN in. The VCE reloads DCC at its
// line wrap (huc6260.vhd:236), long before HBL falls, so the value sampled
// here is the mode of the line about to be written. A game may switch mode on
// any line (huc6260 MULTIRES), so the reader must use the bank's own mode, not
// the live dcc -- that is one source line newer than the line being read.
reg [1:0]       bank_dcc0 = 2'b0, bank_dcc1 = 2'b0;
// #160: whether each bank's line is inside the VCE's shown window (VIDEO_VBL,
// set by ReducedVBL = the OSD Overscan option). huc6260 moves VBL at the line
// wrap (V_CNT changes at H_CNT = LINE_CLOCKS-1) and HBL falls 456 clocks later,
// through the same CLKEN pipeline, so the value sampled here is this line's.
// MiSTer crops these lines through VBlank -> video_mixer; our output raster is
// fixed, so a blanked line is drawn black instead.
reg             bank_vbl0 = 1'b1, bank_vbl1 = 1'b1;

always @(posedge clk_sys) begin
    hbl_d <= hbl;
    vs_d  <= vs;

    if (hbl_d && !hbl) begin              // blank -> active: new source line
        wr_sel <= ~wr_sel;
        wr_dot <= 0;
        if (wr_sel) begin bank_dcc0 <= dcc; bank_vbl0 <= vbl; end  // entering bank 0
        else        begin bank_dcc1 <= dcc; bank_vbl1 <= vbl; end  // entering bank 1
    end else if (ce && !hbl && wr_dot < LBUF_DEPTH) begin
        linebuf[{wr_sel, wr_dot[LBUF_AW-1:0]}] <= {r, g, b};
        wr_dot <= wr_dot + 1'b1;
    end

    if (vs && !vs_d)                      // new source frame
        fs_toggle <= ~fs_toggle;
end

// ---------------------------------------------------------------------------
// clk_pixel: 2-FF synchronise the two toggles (edge-detected) and the two
// per-bank dot-clock values (#171). A bank's dcc changes only when the writer
// enters that bank, i.e. as the reader leaves it (in horizontal blanking), and
// then holds for a whole source line -- the resampler samples it once per
// output line, at the content-window start, long after it settled.
reg wsel_m = 1'b0, wsel_s = 1'b0, wsel_sd = 1'b0;
reg fs_m   = 1'b0, fs_s   = 1'b0, fs_sd   = 1'b0;
reg [1:0] bdcc0_m = 2'b0, bdcc0_s = 2'b0;
reg [1:0] bdcc1_m = 2'b0, bdcc1_s = 2'b0;
reg bvbl0_m = 1'b1, bvbl0_s = 1'b1, bvbl1_m = 1'b1, bvbl1_s = 1'b1;   // #160

always @(posedge clk_pixel) begin
    wsel_m  <= wr_sel;    wsel_s  <= wsel_m;   wsel_sd <= wsel_s;
    fs_m    <= fs_toggle; fs_s    <= fs_m;     fs_sd   <= fs_s;
    bdcc0_m <= bank_dcc0; bdcc0_s <= bdcc0_m;
    bdcc1_m <= bank_dcc1; bdcc1_s <= bdcc1_m;
    bvbl0_m <= bank_vbl0; bvbl0_s <= bvbl0_m;
    bvbl1_m <= bank_vbl1; bvbl1_s <= bvbl1_m;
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

wire        in_cont = (ox >= H_CONT_START) && (ox < H_CONT_START + H_CONT_W)
                   && (oy >= V_CONTENT_START) && (oy < V_CONTENT_START + SRC_H*2);

// ---------------------------------------------------------------------------
// Dot-clock-aware horizontal resampler (#28). huc6260 keeps the active line a
// constant 2160 clk_sys window in every mode; only VIDEO_CE's rate changes
// (every 8 / 6 / 4 clk_sys), so the active-dot count is ~270 / 360 / 540.
// Map the FIXED output window (H_CONT_W wide) onto that count with a fixed-
// point step accumulator -- so all three modes fill the same screen width and
// a mid-game mode switch neither jumps nor resizes the picture.
//
//   step = round(n_dots * 2^FRAC / H_CONT_W)   (elaboration-time constants)
//   rd_dot = acc >> FRAC,  acc += step per output pixel, reset each line.
//
// n_dots is the mode's active-dot count, clamped to LBUF_DEPTH for the 10.74
// MHz mode (512-wide games are out of scope, as they were for pce_video.v --
// the last ~28 border dots fall outside the buffer).
localparam integer FRAC   = 12;
localparam integer NDOT2C = (NDOT2 > LBUF_DEPTH) ? LBUF_DEPTH : NDOT2;
localparam integer STEP0  = (NDOT0  * (1 << FRAC) + H_CONT_W/2) / H_CONT_W;
localparam integer STEP1  = (NDOT1  * (1 << FRAC) + H_CONT_W/2) / H_CONT_W;
localparam integer STEP2  = (NDOT2C * (1 << FRAC) + H_CONT_W/2) / H_CONT_W;

// #171: the mode of the line being READ (its bank's write-time dcc), latched
// with the acc reset so it is fixed for the whole content window.
wire [1:0]  rd_dcc = rd_bank ? bdcc1_s : bdcc0_s;
reg  [1:0]  line_dcc = 2'b0;
wire        rd_vbl = rd_bank ? bvbl1_s : bvbl0_s;   // #160, latched with line_dcc
reg         line_vbl = 1'b1;
wire [21:0] step = (line_dcc == 2'b00) ? STEP0[21:0] :
                   (line_dcc == 2'b01) ? STEP1[21:0] : STEP2[21:0];

reg  [21:0] acc = 0;
wire [LBUF_AW-1:0] rd_dot = acc[FRAC + LBUF_AW - 1 -: LBUF_AW];

reg  [8:0]  pix;
reg         de_d, in_cont_d;

always @(posedge clk_pixel) begin
    // acc restarts one pixel before the content window so rd_dot == 0 on the
    // first content pixel, then walks the mode's dot span across H_CONT_W.
    if (ox == H_CONT_START - 1) begin
        acc      <= 22'd0;
        line_dcc <= rd_dcc;
        line_vbl <= rd_vbl;
    end else if (ox >= H_CONT_START && ox < H_CONT_START + H_CONT_W)
        acc <= acc + step;

    pix       <= linebuf[{rd_bank, rd_dot}];
    de_d      <= in_h && in_v;
    in_cont_d <= in_cont && in_h && in_v && !line_vbl;   // #160: blanked line -> black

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
