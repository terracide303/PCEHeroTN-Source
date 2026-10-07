// **#106 + #28: the console-timed DUAL-CLOCK scandoubler (rtl/pce_scandoubler.v).**
//
// #106 (vertical roll): the output frame (clk_pixel) tracks the source field
// (clk_sys) with ZERO accumulating drift across the 262/263 toggle and the 3:2
// clock crossing -- the property a rolling raster violates.
//
// #28 (horizontal width): the dot-clock-aware resampler. huc6260 keeps the
// active line a constant 2160-clk_sys window in every mode; only VIDEO_CE's
// rate changes (every 8/6/4), so the active-dot count is ~270/360/540. The
// resampler must map the FIXED output content window onto whatever count the
// live mode has, so all three fill the same width and rd_dot sweeps the whole
// dot span (v1 was hard-wired to 256 and cropped 320-dot R-Type II on the
// right).
//
// Geometry scaled ~9x. clk_pixel : clk_sys = 2 : 3.
//
// Checks:
//   1. FRAMES 1:1  -- one output vsync per source vsync.
//   2. NO DRIFT    -- 3*Sum(output clk_pixel ticks) == 2*Sum(source clk_sys
//                     ticks); every output frame OLINE*2*{NL_A,NL_B} ticks.
//   3. STABLE V    -- constant active DE-line count per frame.
//   4. BOUNDED oy  -- per-frame zeroing happens.
//   5. V-DOUBLE    -- content pixel identical on output lines 2M and 2M+1.
//   6. DCC SWEEP   -- for each of the three dot-clock modes, rd_dot runs 0 at
//                     the left of the content window to ~n_dots-1 at the right,
//                     and the content window itself does not move or resize.
//   7. MID-FRAME   -- #171: dcc changes on EVERY source line (rotating 00/01/10,
//                     switched at the line wrap as huc6260 reloads DOTCLOCK).
//                     Every output content line's rd_dot sweep (0 .. ~n-1) must
//                     match the mode its line-buffer bank was WRITTEN in, not
//                     the live one. 0 mismatches.
//   8. OVERSCAN    -- #160: VIDEO_VBL marks the lines outside the VCE's shown
//                     window (ReducedVBL). Run with the "visible" window, then a
//                     narrower "hidden" one (top +2, bottom -3 source lines).
//                     Every content line must be black exactly when its bank's
//                     line had VBL high, lit otherwise. 0 mismatches, and the
//                     hidden window must blank more lines than the visible one.
//
// Run:  sh sim/run_pce_scandoubler.sh
`timescale 1ns/1ps

module tb_pce_scandoubler;
    // ---- scaled geometry -------------------------------------------
    localparam integer LINE  = 300;          // source line, clk_sys ticks (div by 3)
    localparam integer OLINE = (LINE*2/3)/2;  // 100 clk_pixel ticks / output line
    localparam integer HACT0 = 30, HACTW = 192;   // source active H (div by 8,6,4)
    localparam integer VACT0 = 4,  VACTH = 20;
    localparam integer HS0   = 4,  HSW   = 16;
    localparam integer VSL   = 2;
    localparam integer NL_A  = 28, NL_B = 29;

    // module horizontal params
    localparam integer HCS   = 10, HCW = 80;      // content window in the output line
    localparam integer ND0   = HACTW/8;           // 24
    localparam integer ND1   = HACTW/6;           // 32
    localparam integer ND2   = HACTW/4;           // 48

    reg clk_sys   = 0; always #10 clk_sys   = ~clk_sys;
    // #133 round 3: the two clocks come from different PLL outputs and need not
    // start together. PIX_LATE_LINES holds clk_pixel still for that many source
    // lines at power-up, so the reader misses the writer's first line starts
    // (round 2 lost track of the writer's lane exactly this way on hardware).
    parameter integer PIX_LATE_LINES = 0;
    reg pix_run = (PIX_LATE_LINES == 0);
    initial if (PIX_LATE_LINES != 0) #(PIX_LATE_LINES*LINE*20 + 7) pix_run = 1;
    reg clk_pixel = 0; always #15 if (pix_run) clk_pixel = ~clk_pixel;

    // ---- synthetic PC Engine (clk_sys) ---------------------------
    integer h_cnt = 0, v_cnt = 0, nl = NL_A;
    reg [2:0] sr = 0, sg = 0, sb = 0;
    reg       ce = 0, hs = 0, vs = 0, hbl = 1, vbl = 1;
    reg [1:0] dcc_fixed = 2'b01;              // dot-clock mode for checks 1-6
    reg       mixed = 0;                      // #171: per-line rotating mode
    reg       hidden = 0;                     // #160: narrower VBL window
    reg [1:0] dcc_line = 2'b00;
    wire [1:0] dcc = mixed ? dcc_line : dcc_fixed;   // current dot-clock mode
    integer   dotidx = 0;
    integer   ce_div;
    always @(*) ce_div = (dcc == 2'b00) ? 8 : (dcc == 2'b01) ? 6 : 4;

    always @(posedge clk_sys) begin
        if (h_cnt == LINE-1) begin
            h_cnt <= 0;
            if (v_cnt == nl-1) begin
                v_cnt <= 0;
                nl    <= (nl == NL_A) ? NL_B : NL_A;
            end else v_cnt <= v_cnt + 1;
            // #171: like the VCE, the mode reloads at the line wrap
            dcc_line <= (dcc_line == 2'b00) ? 2'b01 :
                        (dcc_line == 2'b01) ? 2'b10 : 2'b00;
        end else h_cnt <= h_cnt + 1;

        // dot strobe: one pulse every ce_div clk_sys, phase-aligned to the line
        ce  <= (h_cnt % ce_div == 0);
        hs  <= (h_cnt >= HS0) && (h_cnt < HS0 + HSW);
        vs  <= (v_cnt < VSL);
        hbl <= !((h_cnt >= HACT0) && (h_cnt < HACT0 + HACTW));
        vbl <= !((v_cnt >= VACT0 + (hidden ? 2 : 0)) &&
                 (v_cnt <  VACT0 + VACTH - (hidden ? 3 : 0)));

        if (h_cnt == LINE-1)
            dotidx <= 0;
        else if ((h_cnt % ce_div == 0) && (h_cnt >= HACT0) && (h_cnt < HACT0 + HACTW))
            dotidx <= dotidx + 1;

        sr <= v_cnt[2:0];
        sg <= dotidx[2:0];
        sb <= 3'b101;
    end

    // ---- DUT -----------------------------------------------------
    wire [23:0] rgb;
    wire        de, hsync, vsync;
    reg         crt = 0;                      // #133: CRT-Lite on/off

    pce_scandoubler #(
        .OLINE(OLINE), .HS_WIDTH(6), .VS_LINES_OUT(4),
        .H_ACT_START(4), .H_ACT_W(92),
        .V_ACT_START(4), .V_ACT_H(40),
        .H_CONT_START(HCS), .H_CONT_W(HCW),
        // #207: T0 = HCS - 36 = -26 clk_pixel, inside this geometry's
        // collision-free range (writer 128 - OLINE 100 - HCW 80 = -52, 0)
        .H_RD_ALIGN(36),
        .V_CONTENT_START(6), .SRC_H(20),
        .LBUF_DEPTH(64), .LBUF_AW(6),
        .NDOT0(ND0), .NDOT1(ND1), .NDOT2(ND2),
        .BORDER_BARS(0)
    ) dut (
        .clk_sys(clk_sys), .ce(ce), .r(sr), .g(sg), .b(sb),
        .hs(hs), .vs(vs), .hbl(hbl), .vbl(vbl), .dcc(dcc),
        .clk_pixel(clk_pixel),
        .rgb(rgb), .de(de), .hsync(hsync), .vsync(vsync),
        .crt_en(crt)
    );

    // ---- #106 observers ---------------------------------------
    integer cyc_sys = 0;  always @(posedge clk_sys)   cyc_sys <= cyc_sys + 1;
    integer cyc_pix = 0;  always @(posedge clk_pixel) cyc_pix <= cyc_pix + 1;

    reg     vs_d = 0;
    wire    src_fs = vs & ~vs_d;
    integer measuring = 0;

    integer src_edges = 0, last_src = -1, src_sum = 0, src_frames = 0;
    always @(posedge clk_sys) begin
        vs_d <= vs;
        if (src_fs) begin
            src_edges = src_edges + 1;
            if (measuring && last_src >= 0) begin
                src_sum    = src_sum + (cyc_sys - last_src);
                src_frames = src_frames + 1;
            end
            last_src = cyc_sys;
        end
    end

    reg     vsync_d = 1, de_d = 0;
    integer out_edges = 0, last_out = -1, out_sum = 0, out_frames = 0, out_bad = 0;
    integer de_lines = 0, de_lines_prev = -1, de_bad = 0;
    integer oy_max = 0;
    always @(posedge clk_pixel) begin
        vsync_d <= vsync;
        de_d    <= de;
        if (dut.oy > oy_max) oy_max = dut.oy;
        if (vsync_d & ~vsync) begin
            out_edges = out_edges + 1;
            if (measuring && last_out >= 0) begin
                out_sum    = out_sum + (cyc_pix - last_out);
                out_frames = out_frames + 1;
                if ((cyc_pix - last_out) != OLINE*2*NL_A &&
                    (cyc_pix - last_out) != OLINE*2*NL_B)
                    out_bad = out_bad + 1;
                if (de_lines_prev >= 0 && de_lines != de_lines_prev)
                    de_bad = de_bad + 1;
                de_lines_prev = de_lines;
            end
            last_out = cyc_pix;
            de_lines = 0;
        end
        if (de & ~de_d) de_lines = de_lines + 1;
    end

    // V-double
    integer vdbl_checks = 0, vdbl_bad = 0, prev_oy = -1;
    integer probe_ox = HCS + 20;
    reg [23:0] line_rgb; reg have_line = 0;
    always @(posedge clk_pixel) begin
        if (measuring && de && dut.ox == probe_ox && dut.oy >= 8 && dut.oy < 40) begin
            if (have_line && dut.oy == prev_oy + 1 && prev_oy[0] == 1'b0) begin
                vdbl_checks = vdbl_checks + 1;
                if (rgb !== line_rgb) vdbl_bad = vdbl_bad + 1;
            end
            line_rgb <= rgb; have_line <= 1; prev_oy <= dut.oy;
        end
    end

    // ---- #28 DCC sweep: rd_dot at the left / right of the content window ----
    integer i;
    reg pass = 1;
    integer rd_at_left = -1, rd_at_right = -1;
    always @(posedge clk_pixel) begin
        if (dut.oy > 8 && dut.oy < 30) begin
            if (dut.ox == HCS)          rd_at_left  <= dut.rd_dot;   // first content pixel
            if (dut.ox == HCS + HCW - 1) rd_at_right <= dut.rd_dot;  // last content pixel
        end
    end

    task check_mode;
        input [1:0] m;
        input integer ndot;
        begin
            dcc_fixed = m;
            rd_at_left = -1; rd_at_right = -1;
            repeat (6) @(posedge src_fs);          // let the mode settle + capture
            $display("  dcc=%02b ndot=%0d : rd_dot left=%0d right=%0d (want 0 .. ~%0d)",
                     m, ndot, rd_at_left, rd_at_right, ndot-1);
            if (rd_at_left != 0) begin
                $display("FAIL  dcc=%02b left rd_dot=%0d, want 0", m, rd_at_left); pass = 0;
            end
            if (rd_at_right < ndot-3 || rd_at_right > ndot-1) begin
                $display("FAIL  dcc=%02b right rd_dot=%0d, want ~%0d (full width not swept)",
                         m, rd_at_right, ndot-1); pass = 0;
            end
        end
    endtask
    // ---- #171 mid-frame: the mode each bank was written in (tb's own model) ----
    // #133: four lanes in a ring, the writer steps one lane per source line
    reg        hbl_tb_d = 1;
    reg [1:0]  tb_lane = 0;
    // #207: the writer's lane as the DUT latches it, one pixel before the content
    // window -- the second row of a pair now straddles the next line start.
    reg [1:0]  tb_lane_l = 0;
    always @(posedge clk_pixel) if (dut.ox == HCS - 1) tb_lane_l <= tb_lane;
    reg [1:0]  tb_mode [0:3];
    reg        tb_vbl  [0:3];                     // #160
    integer    tb_vline [0:3];                    // #133: source v_cnt held by each lane
    always @(posedge clk_sys) begin
        hbl_tb_d <= hbl;
        if (hbl_tb_d && !hbl) begin               // same line-start as the DUT
            tb_lane <= tb_lane + 2'd1;
            tb_mode[tb_lane + 2'd1]  <= dcc;
            tb_vbl[tb_lane + 2'd1]   <= vbl;
            tb_vline[tb_lane + 2'd1] <= v_cnt;
        end
    end
    function integer ndot_of; input [1:0] m;
        ndot_of = (m == 2'b00) ? ND0 : (m == 2'b01) ? ND1 : ND2;
    endfunction

    integer mf_on = 0, mf_lines = 0, mf_bad = 0, mf_left_bad = 0;
    integer mf_seen [0:2];
    integer mf_exp;
    initial begin mf_seen[0] = 0; mf_seen[1] = 0; mf_seen[2] = 0; end
    always @(posedge clk_pixel) begin
        if (mf_on && dut.oy >= 6 && dut.oy < 6 + 40) begin
            if (dut.ox == HCS && dut.rd_dot != 0) mf_left_bad = mf_left_bad + 1;
            if (dut.ox == HCS + HCW - 1) begin
                mf_exp   = ndot_of(tb_mode[dut.line_own]);
                mf_lines = mf_lines + 1;
                mf_seen[tb_mode[dut.line_own] == 2'b00 ? 0 :
                        tb_mode[dut.line_own] == 2'b01 ? 1 : 2] =
                    mf_seen[tb_mode[dut.line_own] == 2'b00 ? 0 :
                            tb_mode[dut.line_own] == 2'b01 ? 1 : 2] + 1;
                if (dut.rd_dot < mf_exp - 3 || dut.rd_dot > mf_exp - 1) begin
                    if (mf_bad < 4)
                        $display("  MISMATCH oy=%0d bank written dcc=%02b want ~%0d got rd_dot=%0d",
                                 dut.oy, tb_mode[dut.line_own], mf_exp - 1, dut.rd_dot);
                    mf_bad = mf_bad + 1;
                end
            end
        end
    end

    // ---- #160 overscan: black exactly on the lines the VCE blanked ----
    integer ov_on = 0, ov_lines = 0, ov_black = 0, ov_bad = 0;
    always @(posedge clk_pixel) begin
        if (ov_on && dut.oy >= 6 && dut.oy < 6 + 40 && dut.in_v && dut.ox == probe_ox) begin
            ov_lines = ov_lines + 1;
            if (rgb == 24'h000000) ov_black = ov_black + 1;
            if ((rgb == 24'h000000) != tb_vbl[dut.line_own]) begin
                if (ov_bad < 4)
                    $display("  MISMATCH oy=%0d bank vbl=%0d rgb=%06h",
                             dut.oy, tb_vbl[dut.line_own], rgb);
                ov_bad = ov_bad + 1;
            end
        end
    end
    integer ov_vis_lines, ov_vis_black, ov_vis_bad;

    // ---- #133 CRT-Lite: taps, row order, output alignment, a scanline exists ----
    // Sampled on the NEGEDGE, when every DUT register has settled. Line identity
    // rides in red (sr = v_cnt[2:0]); green is the dot index, equal in all three
    // taps when their lines share a dot clock.
    //   taps : own = the lane two behind the writer, prev/next either side; a
    //          VBL neighbour is 0; a neighbour in another dot-clock mode is own.
    //   rows : the first output line of a source line is row 0, the second row 1.
    //   out  : every kernel pixel leaving is the kernel's value from one clock
    //          before (no mis-alignment of the KLAT pipeline against the raster).
    //   scan : row 0 and row 1 of a pair differ somewhere (plain doubling never).
    integer cl_on = 0, cl_taps = 0, cl_tapbad = 0, cl_rows = 0, cl_rowbad = 0;
    integer cl_pix = 0, cl_pixbad = 0, cl_pairs = 0, cl_pairdiff = 0, cl_self = 0, cl_black = 0;
    integer cl_last_line = -1, cl_last_row = -1, cl_last_oy = -1;
    reg [23:0] cl_row0_rgb;
    reg        cl_usek_d = 0;
    reg [23:0] cl_krgb_d;
    reg [1:0]  e_own, e_prv, e_nxt;
    reg [8:0]  e_p, e_n;
    always @(negedge clk_pixel) begin
        if (cl_on) begin
            // out: rgb registered at the last posedge from the values seen here last time
            if (cl_usek_d) begin
                cl_pix = cl_pix + 1;
                if (rgb !== cl_krgb_d) begin
                    if (cl_pixbad < 4) $display("  MISMATCH #133 out rgb=%06h want kernel %06h", rgb, cl_krgb_d);
                    cl_pixbad = cl_pixbad + 1;
                end
            end
            if (dut.oy >= 6 && dut.oy < 6 + 40 && dut.ox == probe_ox) begin
                // taps
                e_own = tb_lane_l - 2'd2; e_prv = tb_lane_l - 2'd3; e_nxt = tb_lane_l - 2'd1;
                e_p = tb_vbl[e_prv] ? 9'd0 : (tb_mode[e_prv] != tb_mode[e_own]) ? dut.k_own
                    : {tb_vline[e_prv][2:0], dut.k_own[5:3], 3'b101};
                e_n = tb_vbl[e_nxt] ? 9'd0 : (tb_mode[e_nxt] != tb_mode[e_own]) ? dut.k_own
                    : {tb_vline[e_nxt][2:0], dut.k_own[5:3], 3'b101};
                if (tb_vbl[e_prv] || tb_vbl[e_nxt]) cl_black = cl_black + 1;
                if (tb_mode[e_prv] != tb_mode[e_own] || tb_mode[e_nxt] != tb_mode[e_own]) cl_self = cl_self + 1;
                cl_taps = cl_taps + 1;
                if (dut.line_own !== e_own || dut.k_own[8:6] !== tb_vline[e_own][2:0] ||
                    dut.k_own[2:0] !== 3'b101 || dut.k_prv !== e_p || dut.k_nxt !== e_n) begin
                    if (cl_tapbad < 4)
                        $display("  MISMATCH #133 taps oy=%0d lane=%0d want %0d | own=%03o prv=%03o nxt=%03o want own.r=%0d prv=%03o nxt=%03o",
                                 dut.oy, dut.line_own, e_own, dut.k_own, dut.k_prv, dut.k_nxt,
                                 tb_vline[e_own][2:0], e_p, e_n);
                    cl_tapbad = cl_tapbad + 1;
                end
                // rows
                cl_rows = cl_rows + 1;
                if (tb_vline[e_own] == cl_last_line && dut.oy == cl_last_oy + 1) begin
                    if (!(cl_last_row == 0 && dut.line_row == 1)) cl_rowbad = cl_rowbad + 1;
                end else if (dut.line_row != 0) cl_rowbad = cl_rowbad + 1;
                cl_last_line = tb_vline[e_own]; cl_last_row = dut.line_row; cl_last_oy = dut.oy;
            end
            // scan: the output pixel 10 dots right of the probe, row 0 vs row 1
            if (dut.oy >= 8 && dut.oy < 6 + 40 && dut.ox == probe_ox + 10 && de) begin
                if (dut.line_row == 0) cl_row0_rgb = rgb;
                else begin
                    cl_pairs = cl_pairs + 1;
                    if (rgb !== cl_row0_rgb) cl_pairdiff = cl_pairdiff + 1;
                end
            end
        end
        cl_usek_d = dut.usek_q[dut.KLAT-2];
        cl_krgb_d = dut.k_rgb;
    end

    initial begin
        dcc_fixed = 2'b01;
        for (i = 0; i < 4; i = i + 1) @(posedge src_fs);
        @(posedge clk_sys);
        measuring = 1; last_src = -1; last_out = -1;

        // #106 timing run (dcc 01)
        for (i = 0; i < 24; i = i + 1) @(posedge src_fs);
        repeat (OLINE*4) @(posedge clk_pixel);

        $display("==== pce_scandoubler (#106 + #28) ====");
        $display("src vs=%0d out vsync=%0d | 3*out_sum=%0d  2*src_sum=%0d",
                 src_edges, out_edges, 3*out_sum, 2*src_sum);
        $display("out frame len bad=%0d | DE-lines/frame=%0d bad=%0d | oy_max=%0d (<%0d)",
                 out_bad, de_lines_prev, de_bad, oy_max, 2*NL_B+2);
        $display("V-double checks=%0d bad=%0d", vdbl_checks, vdbl_bad);

        if (out_frames < 20) begin $display("FAIL  too few output frames"); pass = 0; end
        if ((3*out_sum - 2*src_sum) > 3 || (2*src_sum - 3*out_sum) > 3) begin
            $display("FAIL  DRIFT 3*out_sum=%0d != 2*src_sum=%0d", 3*out_sum, 2*src_sum); pass = 0;
        end
        if (out_bad != 0)              begin $display("FAIL  output frame len out of set"); pass = 0; end
        if (de_bad != 0 || de_lines_prev <= 0) begin $display("FAIL  DE-line count varies"); pass = 0; end
        if (oy_max >= 2*NL_B + 2)      begin $display("FAIL  oy runaway"); pass = 0; end
        if (vdbl_checks < 5 || vdbl_bad != 0) begin $display("FAIL  V-double"); pass = 0; end

        // #28 sweep, each dot-clock mode
        $display("---- #28 dot-clock resampler ----");
        check_mode(2'b00, ND0);
        check_mode(2'b01, ND1);
        check_mode(2'b10, ND2);

        // #171 mid-frame mode change, every source line
        $display("---- #171 mid-frame dot-clock change ----");
        mixed = 1;
        repeat (2) @(posedge src_fs);             // let the banks fill in mixed mode
        mf_on = 1;
        repeat (6) @(posedge src_fs);
        mf_on = 0;
        $display("  content lines checked=%0d (dcc00=%0d dcc01=%0d dcc1x=%0d) mismatches=%0d left!=0=%0d",
                 mf_lines, mf_seen[0], mf_seen[1], mf_seen[2], mf_bad, mf_left_bad);
        if (mf_lines < 100 || mf_seen[0] == 0 || mf_seen[1] == 0 || mf_seen[2] == 0) begin
            $display("FAIL  #171 too few mixed-mode lines checked"); pass = 0;
        end
        if (mf_bad != 0 || mf_left_bad != 0) begin
            $display("FAIL  #171 a line was read with a mode other than the one it was written in"); pass = 0;
        end

        // #160 overscan: visible window, then hidden
        $display("---- #160 overscan (VBL -> black lines) ----");
        mixed = 0; dcc_fixed = 2'b01; hidden = 0;
        repeat (2) @(posedge src_fs);
        ov_on = 1; repeat (4) @(posedge src_fs); ov_on = 0;
        ov_vis_lines = ov_lines; ov_vis_black = ov_black; ov_vis_bad = ov_bad;
        ov_lines = 0; ov_black = 0; ov_bad = 0;
        hidden = 1;
        repeat (2) @(posedge src_fs);
        ov_on = 1; repeat (4) @(posedge src_fs); ov_on = 0;
        $display("  visible: content lines=%0d black=%0d mismatches=%0d", ov_vis_lines, ov_vis_black, ov_vis_bad);
        $display("  hidden : content lines=%0d black=%0d mismatches=%0d", ov_lines, ov_black, ov_bad);
        if (ov_vis_lines < 100 || ov_lines < 100) begin
            $display("FAIL  #160 too few content lines checked"); pass = 0;
        end
        if (ov_vis_bad != 0 || ov_bad != 0) begin
            $display("FAIL  #160 a line was black/lit against its bank's VBL"); pass = 0;
        end
        if (!(ov_black > ov_vis_black && ov_vis_black < ov_vis_lines)) begin
            $display("FAIL  #160 hidden does not blank more lines than visible"); pass = 0;
        end

        // #133 CRT-Lite: fixed mode (visible, then hidden overscan), then mixed modes
        $display("---- #133 CRT-Lite ----");
        mixed = 0; dcc_fixed = 2'b01; hidden = 0; crt = 1;
        repeat (2) @(posedge src_fs);
        cl_on = 1; repeat (4) @(posedge src_fs);
        hidden = 1; repeat (4) @(posedge src_fs);
        hidden = 0; mixed = 1; repeat (4) @(posedge src_fs);
        cl_on = 0; mixed = 0; crt = 0;
        $display("  taps checked=%0d bad=%0d (neighbour black=%0d, other-mode=%0d) | rows=%0d bad=%0d",
                 cl_taps, cl_tapbad, cl_black, cl_self, cl_rows, cl_rowbad);
        $display("  kernel pixels out=%0d misaligned=%0d | pairs=%0d with row0!=row1: %0d",
                 cl_pix, cl_pixbad, cl_pairs, cl_pairdiff);
        if (cl_taps < 300 || cl_black == 0 || cl_self == 0) begin
            $display("FAIL  #133 too few tap checks, or the black / other-mode cases never ran"); pass = 0;
        end
        if (cl_tapbad != 0 || cl_rowbad != 0) begin
            $display("FAIL  #133 wrong lines or row order into the kernel"); pass = 0;
        end
        if (cl_pix < 10000 || cl_pixbad != 0) begin
            $display("FAIL  #133 kernel output not aligned with the raster"); pass = 0;
        end
        if (cl_pairs < 50 || cl_pairdiff == 0) begin
            $display("FAIL  #133 no scanline: the two rows of a pair never differ"); pass = 0;
        end

        $display("============================================================");
        if (pass) $display("PASS  #106 raster locked, zero drift; #28 resampler sweeps the full dot span at all three dot clocks; #171 every line read in its own written mode; #160 blanked lines black; #133 CRT-Lite taps, rows and output aligned");
        else      $display("FAIL  see lines above");
        $finish;
    end

    initial begin
        #30_000_000;
        $display("FAIL  watchdog timeout (src_vs=%0d out_vs=%0d)", src_edges, out_edges);
        $finish;
    end
endmodule
