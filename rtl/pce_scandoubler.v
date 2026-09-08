//
// pce_scandoubler.v - #106: the PC Engine's video into HDMI, timed by the
// console instead of by a free-standing generator.
//
// WHY THIS EXISTS
// ---------------
// The old path (pce_video.v + source/hdmi/hdmi.sv) ran hdmi.sv's cx/cy raster
// counter off the 27 MHz crystal, asynchronous to clk_sys. The PC Engine frame
// (on clk_sys) and the HDMI frame (on the crystal) then drift, and the picture
// rolls vertically. pce_video.v tried to genlock by pulsing hdmi.sv's reset;
// every variant either did nothing or dropped the HDMI signal entirely (#106
// notes, builds 0x8CB7 / 0xB31C).
//
// The rung-2 diff (2026-09-08) showed no working core runs an independent
// display-timing generator: Torlus FPGAPCE (source/src/pc_engine/huc6260.vhd)
// puts a scandoubler INSIDE the VCE, on the same CLK as the core -- its VGA
// HS/VS *are* the console's, horizontally doubled, one clock domain, nothing
// to drift. This module is that idea as a boundary block: it takes the PC
// Engine's own HS/VS/HBL/VBL/CE/RGB (all clk_sys) and produces a progressive
// DE/HSYNC/VSYNC/RGB raster, also on clk_sys. clk_sys IS the output pixel
// clock; the bare TMDS encoder (source/hdmi/tmds_channel.sv + serializer.sv)
// runs on clk_sys + 5*clk_sys, replacing hdmi.sv.
//
// HOW IT STAYS LOCKED, WITHOUT EVER RESETTING THE ENCODER
// ------------------------------------------------------
//   * The output line is exactly OLINE = LINE_CLOCKS/2 clk_sys ticks, so two
//     output lines span one source line to the tick. The horizontal counter
//     `ox` free-runs on clk_sys and never needs a reset -- any power-on phase
//     offset is a fixed, harmless pixel shift.
//   * The output line counter `oy` is zeroed once per frame, at the source
//     VSYNC edge, DURING VERTICAL BLANKING. That absorbs the PC Engine's
//     262/263-line-per-field artifact-bit toggle so it can never accumulate.
//     It moves the picture by at most one line, at the very top, in blanking.
//   * The TMDS channels and serializer are NEVER reset by this. The pixel
//     clock, line rate and bit timing are pure clk_sys divisions and rock
//     stable, so an HDMI sink stays locked. That is the whole point vs the
//     failed hdmi.sv-reset genlock.
//
// Displayed frame rate == console frame rate by construction. A slow clk_sys
// (route B's clocks_slow.v, ~58.9 Hz) just runs the whole picture slow, which
// a TV locks (58-62 Hz).
//
// SCOPE: like the old pce_video.v this handles the common 256-dot mode (5.37
// MHz dot clock). 320/512 wide modes will be horizontally mis-scaled, not
// corrupted -- widening is #28/#29, not #106. #106 is the vertical roll.
//
// UNTESTED ON HARDWARE. Simulated in sim/tb_pce_scandoubler.v.
//

module pce_scandoubler #(
    // --- output raster, in clk_sys ticks / output lines ---------------------
    // OLINE = LINE_CLOCKS/2. huc6260.vhd LINE_CLOCKS = 2730 -> 1365. The 2x
    // vertical doubling (240 source lines -> 480) is free: two output lines
    // per source line.
    parameter OLINE         = 1365,
    parameter HS_WIDTH      = 96,    // output hsync pulse, clk_sys ticks (~PCE HS/2)
    parameter VS_LINES_OUT  = 6,     // output vsync pulse, output lines (PCE VS 3 lines * 2)

    // Data-enable window. Centred on the PCE's own active region:
    // huc6260 active H = [456, 2616) -> /2 -> [228, 1308); active V ~ line 19.
    parameter H_ACT_START   = 205,
    parameter H_ACT_W       = 1080,
    parameter V_ACT_START   = 40,
    parameter V_ACT_H       = 480,

    // Where the doubled source content sits inside the DE window. SRC_W source
    // dots shown at 2x -> SRC_W*2 output pixels; the rest of DE is pillarbox.
    parameter H_CONTENT_START = 426,
    parameter V_CONTENT_START = 42,
    parameter SRC_W         = 256,
    parameter SRC_H         = 240,

    parameter LBUF_DEPTH    = 512,   // max source dots buffered per line
    parameter LBUF_AW       = 9,     // clog2(LBUF_DEPTH)

    // Fill the pillarbox with colour bars instead of black. Bring-up aid; the
    // old pce_video.v shipped this on then turned it off once pictures showed.
    parameter BORDER_BARS   = 0
) (
    // --- source side: the PC Engine, all on clk_sys ------------------------
    input  wire        clk_sys,
    input  wire        ce,        // VIDEO_CE  - one pulse per source dot
    input  wire [2:0]  r,
    input  wire [2:0]  g,
    input  wire [2:0]  b,
    input  wire        hs,        // VIDEO_HS  - active HIGH (top passes ~HS_N)
    input  wire        vs,        // VIDEO_VS  - active HIGH
    input  wire        hbl,       // VIDEO_HBL - 1 = blanking
    input  wire        vbl,       // VIDEO_VBL - 1 = blanking

    // --- sink side: also clk_sys (clk_sys is the pixel clock) -------------
    output reg  [23:0] rgb,
    output reg         de,
    output reg         hsync,     // DVI/480p: high in active, low during pulse
    output reg         vsync
);

// ---------------------------------------------------------------------------
// Line buffer: two lines of LBUF_DEPTH dots at 9 bits {r,g,b}. One being
// written by the PC Engine, the other read out (twice) by the raster. Safe
// CDC only because it is single-clock here -- both sides are clk_sys.
reg [8:0] linebuf [0:(2*LBUF_DEPTH)-1];
reg       wr_sel = 1'b0;

// ---------------------------------------------------------------------------
// Write side: fill the current buffer with this source line's dots. wr_dot is
// one bit wider than the address so the "< LBUF_DEPTH" stop is exact.
reg [LBUF_AW:0] wr_dot = 0;
reg             hbl_d  = 1'b1;

always @(posedge clk_sys) begin
    hbl_d <= hbl;
    // blank -> active : a new source line begins. Swap buffers, rewind.
    if (hbl_d && !hbl) begin
        wr_sel <= ~wr_sel;
        wr_dot <= 0;
    end else if (ce && !hbl && wr_dot < LBUF_DEPTH) begin
        linebuf[{wr_sel, wr_dot[LBUF_AW-1:0]}] <= {r, g, b};
        wr_dot <= wr_dot + 1'b1;
    end
end

// ---------------------------------------------------------------------------
// Timing counters.
//
// An output line is OLINE = LINE_CLOCKS/2 clk_sys ticks, so there are exactly
// two per source line. `ox` is snapped to 0 at every source line start (HBL
// blank->active) AND self-wraps at OLINE-1 mid-line -- since OLINE*2 ==
// LINE_CLOCKS to the tick, the snap and the self-wrap agree, and `ox` is
// therefore phase-locked to the source line with no free-running offset. That
// alignment is what makes the read bank (~wr_sel, toggled per source line by
// the write side) stable for both output lines of a source line -- without it
// the bank flips mid-pair and adjacent output lines tear.
//
// `oy` increments once per output line and is zeroed once per frame at the
// source VSYNC edge, applied on the next line boundary so it lands cleanly
// between lines and inside vertical blanking. That single per-frame nudge
// absorbs the console's 262/263-line artifact-bit toggle; nothing downstream
// is ever reset.
reg [11:0] ox = 0;
reg [9:0]  oy = 0;
reg        hbl_d2 = 1'b1, vs_d = 1'b0;
reg        vs_pending = 1'b0;

wire       hbl_fall    = hbl_d2 & ~hbl;         // source line start
wire       oline_start = hbl_fall | (ox == OLINE-1);
wire       vs_rise     = vs & ~vs_d;

always @(posedge clk_sys) begin
    hbl_d2 <= hbl;
    vs_d   <= vs;

    if (vs_rise) vs_pending <= 1'b1;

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
// Raster output, one clk_sys of pipeline (like hdmi.sv / the old pce_video.v).
wire        h_pulse  = (ox < HS_WIDTH);
wire        v_pulse  = (oy < VS_LINES_OUT);
wire        in_h     = (ox >= H_ACT_START) && (ox < H_ACT_START + H_ACT_W);
wire        in_v     = (oy >= V_ACT_START) && (oy < V_ACT_START + V_ACT_H);

wire        in_cont  = (ox >= H_CONTENT_START) && (ox < H_CONTENT_START + SRC_W*2)
                    && (oy >= V_CONTENT_START) && (oy < V_CONTENT_START + SRC_H*2);
wire [11:0] cont_x   = ox - H_CONTENT_START;
wire [LBUF_AW-1:0] rd_dot = cont_x[LBUF_AW:1];   // >>1 : 2x horizontal

reg  [8:0]  pix;
reg         de_d, in_cont_d;

always @(posedge clk_sys) begin
    pix       <= linebuf[{~wr_sel, rd_dot}];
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
always @(posedge clk_sys) begin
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
