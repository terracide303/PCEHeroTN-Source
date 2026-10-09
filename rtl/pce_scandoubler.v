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

    // #207: the value ox is set to at the synced source line start, i.e. where
    // the output rows sit against the writer. See "READ PHASE" below.
    parameter H_RD_ALIGN      = 190,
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
    output reg         vsync,

    // #133: CRT-Lite beam kernel on (1) or plain line doubling (0). clk_pixel,
    // quasi-static (an OSD option); sampled once per output line.
    input  wire        crt_en
);

// ---------------------------------------------------------------------------
// Line buffer (#133): a RING of 4 lines x LBUF_DEPTH dots x 9 bits {r,g,b} in
// TWO 18 Kbit blocks (was one, half empty). Written on clk_sys, read on
// clk_pixel; a genuine CDC, safe because the writer is always in a lane the
// reader is not.
//
// Two SDPX9B, each MIXED width: port A writes 9 bits (2K x 9), port B reads 18
// bits (1K x 18). Block j holds lanes 2j and 2j+1, entry {dot, lane[0]} = 9-bit
// word 2*dot + lane[0], so ONE read at `dot` returns both of its lanes. The two
// blocks together give all four lanes per read: that is how the CRT-Lite kernel
// gets its three taps (line above, this line, line below) per output pixel.
//
// NOT one block read 36 wide: UG285 Table 2-4 (semi-dual port, 18 Kbit) allows
// port B only 2K x 9 or 1K x 18. e45d8e0 did write-9/read-36 in one block --
// it synthesised with no warning and prim_sim.v simulated it, and on silicon
// the taps came back scrambled (Dennis 2026-09-30: "scanlines far apart like
// shadows ... on the left it was different from the right"). write-9/read-18 is
// a "Yes" in that table.
// Instantiated, not inferred: Gowin does not infer mixed-width RAM.
localparam integer LB_AW = 9;             // 512 dots per lane

reg [LBUF_AW:0] wr_dot    = 0;
reg             hbl_d     = 1'b1;
reg             vs_d      = 1'b0;
reg             wr_sel    = 1'b0;         // toggles per source line: the CDC line-start
reg  [1:0]      wr_lane   = 2'd0;         // lane being written
reg             fs_toggle = 1'b0;
// #171: the dot clock each lane was WRITTEN in. The VCE reloads DCC at its
// line wrap (huc6260.vhd:236), long before HBL falls, so the value sampled
// here is the mode of the line about to be written. A game may switch mode on
// any line (huc6260 MULTIRES), so the reader must use the lane's own mode, not
// the live dcc.
reg  [7:0]      lane_dcc  = 8'd0;         // lane k in [2k+1:2k]
// #160: whether each lane's line is inside the VCE's shown window (VIDEO_VBL,
// set by ReducedVBL = the OSD Overscan option). huc6260 moves VBL at the line
// wrap (V_CNT changes at H_CNT = LINE_CLOCKS-1) and HBL falls 456 clocks later,
// through the same CLKEN pipeline, so the value sampled here is this line's.
// MiSTer crops these lines through VBlank -> video_mixer; our output raster is
// fixed, so a blanked line is drawn black instead.
reg  [3:0]      lane_vbl  = 4'hF;

wire line_begin = hbl_d && !hbl;          // blank -> active: new source line
wire lb_we      = !line_begin && ce && !hbl && (wr_dot < LBUF_DEPTH);
wire [LB_AW-1:0] wr_dot9 = wr_dot[LBUF_AW-1:0];   // zero-extends when LBUF_AW < 9
wire [1:0]      wr_next = wr_lane + 2'd1;

always @(posedge clk_sys) begin
    hbl_d <= hbl;
    vs_d  <= vs;

    if (line_begin) begin
        wr_sel  <= ~wr_sel;
        wr_lane <= wr_next;
        wr_dot  <= 0;
        lane_dcc[2*wr_next +: 2] <= dcc;  // entering lane wr_next
        lane_vbl[wr_next]        <= vbl;
    end else if (lb_we)
        wr_dot <= wr_dot + 1'b1;

    if (vs && !vs_d)                      // new source frame
        fs_toggle <= ~fs_toggle;
end

// ---------------------------------------------------------------------------
// clk_pixel: 2-FF synchronise the two toggles (edge-detected) and the per-lane
// dot-clock / VBL tags (#171/#160). A lane's tags change only when the writer
// enters that lane, i.e. when the reader is nowhere near it, and then hold for
// a whole source line -- the reader samples them once per output line, at the
// content-window start, long after they settled.
reg wsel_m = 1'b0, wsel_s = 1'b0, wsel_sd = 1'b0;
reg fs_m   = 1'b0, fs_s   = 1'b0, fs_sd   = 1'b0;
reg [7:0] ldcc_m = 8'd0, ldcc_s = 8'd0;
reg [3:0] lvbl_m = 4'hF, lvbl_s = 4'hF;

always @(posedge clk_pixel) begin
    wsel_m <= wr_sel;    wsel_s <= wsel_m;   wsel_sd <= wsel_s;
    fs_m   <= fs_toggle; fs_s   <= fs_m;     fs_sd   <= fs_s;
    ldcc_m <= lane_dcc;  ldcc_s <= ldcc_m;
    lvbl_m <= lane_vbl;  lvbl_s <= lvbl_m;
end

wire line_start_p  = wsel_s ^ wsel_sd;    // a new source line began (synced)
wire frame_start_p = fs_s   ^ fs_sd;      // a new source frame began (synced)

// The writer's lane, as the reader sees it: wr_lane itself, Gray-coded on
// clk_sys (one bit changes per line) and 2-FF synced -- it changes in step with
// wr_sel, so it is settled by the time line_start_p fires.
//
// NOT a local counter stepped by line_start_p (round 2, 73bea5b): that only
// agrees with wr_lane if both clocks start on the same line. They come from
// different PLL outputs; if clk_pixel starts 2 or 3 lines late the count is off
// for good, the kernel reads the lane being written and lines two apart, and
// Dennis saw exactly that ("far apart like a shadow and uneven from left and
// right"). Reproduced in sim with PIX_LATE_LINES = 2/3: 480/480 taps wrong.
reg  [1:0] wr_lane_g = 2'd0;
always @(posedge clk_sys) wr_lane_g <= wr_lane ^ (wr_lane >> 1);
reg  [1:0] wlg_m = 2'd0, wlg_s = 2'd0;
always @(posedge clk_pixel) begin wlg_m <= wr_lane_g; wlg_s <= wlg_m; end
wire [1:0] rd_wlane = {wlg_s[1], wlg_s[1] ^ wlg_s[0]};

// Which lane is displayed. Plain doubling shows the newest finished line
// (wlane-1), exactly as the old ping-pong did. CRT-Lite needs the line BELOW as
// well, and the newest finished one is the only one it can be -- the writer's
// own line is still being written. So with CRT-Lite on, the picture is one
// source line later (2 output rows lower).
wire [1:0] rd_bank = rd_wlane - 2'd1 - {1'b0, crt_en};

// ---------------------------------------------------------------------------
// READ PHASE (#207). Port B reads 18-bit word rd_dot of BOTH blocks on every
// clk_pixel, and one of them always holds the writer's lane (its partner lane
// is one the reader needs). UG285 3.3 note [1]: a read and a write to the same
// address at the same time is not allowed. With ox realigned to 0 at the line
// start (as through 93e1e32), the reader's first row started 95 clocks after the
// writer, ran faster and overtook it ~13% in: one same-word read/write per
// source line, every mode, Scanlines Off too (sim/tb_sd_collide.v: 78-82 per 80
// lines; the cae4529 doubler, which never reads the writer's bank: 0).
//
// So the rows are placed where they never meet the writer's dot. In clk_pixel,
// writer dot d of a line lands at 1440*d/n after the line start (n = dots), the
// reader walks the content window in 720 clocks, rows OLINE = 910 apart. With
// the first row's content starting T0 after the line start, the reader stays
// ahead in that row iff T0 < 0, and does not catch the writer in the second row
// iff T0 + 910 + 720 > 1440, i.e. T0 > -190. ox := H_RD_ALIGN at the line start
// puts T0 = H_CONT_START - H_RD_ALIGN = -95, mid-range: ~35 dots clear at the
// tightest point. The rows held at the last dot between windows ([T0+720,
// T0+910) and [T0+1630, T0+1820)) miss the writer's last dot at 1440 too.
//
// The line start therefore falls mid-row: it only re-phases ox; rows begin at
// the ox wrap, the first one after a line start is row 0 of the pair. oy is
// zeroed once per frame, after the synced source VSYNC edge, on a row-0
// boundary, so output lines 2M and 2M+1 always show the same source line.
reg [11:0] ox = 0;
reg [9:0]  oy = 0;
reg        vs_pending = 1'b0;
reg        pair_row   = 1'b0;
reg        ls_seen    = 1'b0;   // a line start since the last row boundary

wire oline_start = (ox == OLINE-1);

always @(posedge clk_pixel) begin
    if (frame_start_p) vs_pending <= 1'b1;

    if (oline_start) begin
        ox       <= 12'd0;
        pair_row <= !ls_seen;
        ls_seen  <= line_start_p;
        if (vs_pending && ls_seen) begin
            oy         <= 10'd0;
            vs_pending <= 1'b0;
        end else begin
            oy <= oy + 1'b1;
        end
    end else begin
        if (line_start_p) ls_seen <= 1'b1;
        ox <= line_start_p ? H_RD_ALIGN[11:0] : ox + 1'b1;
    end
end

// ---------------------------------------------------------------------------
// clk_pixel: raster output.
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

// Everything the line needs is latched with the acc reset, one pixel before
// the content window, and then holds for the whole window: the mode and VBL of
// the displayed lane (#171/#160), which lanes are the line above / below, and
// whether each neighbour can be used (#133).
wire [1:0]  prv_bank = rd_bank - 2'd1;
wire [1:0]  nxt_bank = rd_bank + 2'd1;
wire [1:0]  rd_dcc   = ldcc_s[2*rd_bank +: 2];
wire        rd_vbl   = lvbl_s[rd_bank];

reg  [1:0]  line_dcc  = 2'b0;
reg         line_vbl  = 1'b1;
reg  [1:0]  line_own  = 2'd0, line_prv = 2'd0, line_nxt = 2'd0;
reg         line_crt  = 1'b0;
reg         line_row  = 1'b0;
// A neighbour is black when its line was VBL-blanked (that is what the screen
// shows there), and is replaced by this line when it was written in another
// dot-clock mode -- its columns do not line up with ours, and repeating our own
// line is the model's edge clamp.
reg         prv_black = 1'b0, nxt_black = 1'b0;
reg         prv_self  = 1'b0, nxt_self  = 1'b0;

wire [21:0] step = (line_dcc == 2'b00) ? STEP0[21:0] :
                   (line_dcc == 2'b01) ? STEP1[21:0] : STEP2[21:0];

reg  [21:0] acc = 0;
wire [LBUF_AW-1:0] rd_dot = acc[FRAC + LBUF_AW - 1 -: LBUF_AW];

always @(posedge clk_pixel) begin
    // acc restarts one pixel before the content window so rd_dot == 0 on the
    // first content pixel, then walks the mode's dot span across H_CONT_W.
    if (ox == H_CONT_START - 1) begin
        acc       <= 22'd0;
        line_dcc  <= rd_dcc;
        line_vbl  <= rd_vbl;
        line_own  <= rd_bank;
        line_prv  <= prv_bank;
        line_nxt  <= nxt_bank;
        line_crt  <= crt_en;
        line_row  <= pair_row;
        prv_black <= lvbl_s[prv_bank];
        nxt_black <= lvbl_s[nxt_bank];
        prv_self  <= ldcc_s[2*prv_bank +: 2] != rd_dcc;
        nxt_self  <= ldcc_s[2*nxt_bank +: 2] != rd_dcc;
    end else if (ox >= H_CONT_START && ox < H_CONT_START + H_CONT_W)
        acc <= acc + step;
end

// The blocks. Port B's output register is the pipeline stage the old
// `pix <= linebuf[...]` was: lb_q is valid one clock after rd_dot. lb_q keeps
// lane k in [9k+8:9k].
wire [35:0] lb_q;
wire [LB_AW-1:0] rd_dot9 = rd_dot;        // zero-extends when LBUF_AW < 9

genvar lj;
generate for (lj = 0; lj < 2; lj = lj + 1) begin : g_lb
    wire [35:0] q;
    SDPX9B #(
        .READ_MODE   (1'b0),              // bypass: one clock, as before
        .BIT_WIDTH_0 (9),                 // A: write 9 bits, 2K deep
        .BIT_WIDTH_1 (18),                // B: read 18 bits = 2 lanes, 1K deep
        .BLK_SEL_0   (3'b000),
        .BLK_SEL_1   (3'b000),
        .RESET_MODE  ("SYNC")
    ) linebuf (
        .CLKA    (clk_sys),
        .CEA     (lb_we && (wr_lane[1] == lj)),
        .ADA     ({1'b0, wr_dot9, wr_lane[0], 3'b000}),  // 9-bit port: [13:3]
        .DI      ({27'd0, r, g, b}),
        .BLKSELA (3'b000),
        .RESETA  (1'b0),
        .CLKB    (clk_pixel),
        .CEB     (1'b1),
        .ADB     ({1'b0, rd_dot9, 4'b0000}),             // 18-bit port: [13:4]
        .DO      (q),
        .BLKSELB (3'b000),
        .RESETB  (1'b0),
        .OCE     (1'b1)
    );
    assign lb_q[18*lj +: 18] = q[17:0];
end endgenerate

wire [8:0] q_own = lb_q[9*line_own +: 9];
wire [8:0] q_prv = lb_q[9*line_prv +: 9];
wire [8:0] q_nxt = lb_q[9*line_nxt +: 9];

// kernel taps (#133), probed by the testbench
wire [8:0] k_own = q_own;
wire [8:0] k_prv = prv_black ? 9'd0 : prv_self ? q_own : q_prv;
wire [8:0] k_nxt = nxt_black ? 9'd0 : nxt_self ? q_own : q_nxt;

// CRT-Lite (#133): the vertical beam kernel for this output row, KLAT = 5
// clocks (rtl/crt_lite_px.v, vendored from CRTLiteTN). Its output replaces the
// widened pixel on content pixels of a line latched with crt_en; everything
// else takes the plain path, delayed by the same amount so the raster does not
// move when the option toggles.
localparam integer KLAT = 5;
wire [23:0] k_rgb;

crt_lite_px crt (
    .clk   (clk_pixel),
    .ce    (1'b1),
    .phase (line_row),
    .prev  (k_prv),
    .own   (k_own),
    .next  (k_nxt),
    .rgb   (k_rgb)
);

reg         de_d, in_cont_d;
reg  [23:0] rgb_p;                        // the plain path, as before #133
reg         de_p, hs_p, vs_p, use_k_p;

always @(posedge clk_pixel) begin
    de_d      <= in_h && in_v;
    in_cont_d <= in_cont && in_h && in_v && !line_vbl;   // #160: blanked line -> black

    de_p    <= de_d;
    hs_p    <= ~h_pulse;
    vs_p    <= ~v_pulse;
    use_k_p <= de_d && in_cont_d && line_crt;

    if (!de_d)
        rgb_p <= 24'h000000;
    else if (in_cont_d)
        // 3 bits/channel -> 8: replicate so full-scale stays full-scale.
        rgb_p <= { {q_own[8:6], q_own[8:6], q_own[8:7]},
                   {q_own[5:3], q_own[5:3], q_own[5:4]},
                   {q_own[2:0], q_own[2:0], q_own[2:1]} };
    else if (BORDER_BARS != 0)
        rgb_p <= bar_rgb;
    else
        rgb_p <= 24'h000000;
end

// rgb_p is one clock after the taps, k_rgb is KLAT: delay the plain path by
// KLAT-1 and pick per pixel in the final register.
reg [23:0]     rgb_q [0:KLAT-2];
reg [KLAT-2:0] de_q = 0, hs_q = 0, vs_q = 0, usek_q = 0;
integer qi;
always @(posedge clk_pixel) begin
    rgb_q[0] <= rgb_p;
    for (qi = 1; qi < KLAT-1; qi = qi + 1) rgb_q[qi] <= rgb_q[qi-1];
    de_q   <= {de_q[KLAT-3:0],   de_p};
    hs_q   <= {hs_q[KLAT-3:0],   hs_p};
    vs_q   <= {vs_q[KLAT-3:0],   vs_p};
    usek_q <= {usek_q[KLAT-3:0], use_k_p};

    de    <= de_q[KLAT-2];
    hsync <= hs_q[KLAT-2];
    vsync <= vs_q[KLAT-2];
    rgb   <= usek_q[KLAT-2] ? k_rgb : rgb_q[KLAT-2];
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
