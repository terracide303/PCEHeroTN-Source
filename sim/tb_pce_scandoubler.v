// **#106: the console-timed DUAL-CLOCK scandoubler (rtl/pce_scandoubler.v).**
//
// The failed genlock approaches reset source/hdmi/hdmi.sv's raster counter; the
// first scandoubler put the whole encoder on clk_sys and failed timing.
// pce_scandoubler now splits: line-buffer WRITE on clk_sys, read + raster +
// encode on a separate clk_pixel = clk_sys * 2/3 (frequency-locked). This bench
// feeds a synthetic PC Engine stream and proves the property a rolling raster
// violates: the output frame (clk_pixel) tracks the source field (clk_sys) with
// ZERO accumulating drift, across the 262/263-line artifact-bit toggle and
// across the 3:2 clock-domain crossing.
//
// Geometry scaled ~9x so 24 frames run fast. Only the ratios matter:
//   clk_pixel : clk_sys = 2 : 3   (28.125 : 42.1875 MHz)
//   OLINE (clk_pixel) = source line (clk_sys) * 2/3 / 2
//
// Source model (huc6260.vhd, DOTCLOCK="00"):
//   line = LINE clk_sys ticks;  field = NL lines, NL alternates NL_A <-> NL_B
//   VIDEO_HS / VIDEO_VS active HIGH;  VIDEO_HBL / VIDEO_VBL 1 = blank
//   VIDEO_CE one pulse every 8 clk_sys
//
// Checks:
//   1. FRAMES 1:1  -- one output vsync per source vsync.
//   2. NO DRIFT    -- 3 * Sum(output-frame clk_pixel ticks) == 2 * Sum(source-
//                     field clk_sys ticks) over the run, and every output frame
//                     is OLINE*2*NL_A or OLINE*2*NL_B ticks.
//   3. STABLE V    -- same number of active (DE) lines every frame.
//   4. BOUNDED oy  -- per-frame zeroing happens (no runaway).
//   5. V-DOUBLE    -- a sampled content pixel is identical on output line 2M
//                     and 2M+1 (each source line shown twice).
//
// Run:  sh sim/run_pce_scandoubler.sh
`timescale 1ns/1ps

module tb_pce_scandoubler;
    // ---- scaled geometry ---------------------------------------------
    localparam integer LINE  = 300;         // source line, clk_sys ticks (div by 3)
    localparam integer OLINE = (LINE*2/3)/2; // 100  clk_pixel ticks / output line
    localparam integer HACT0 = 40, HACTW = 200;   // source active H
    localparam integer VACT0 = 4,  VACTH = 20;    // source active V (lines)
    localparam integer HS0   = 4,  HSW   = 16;    // source hsync
    localparam integer VSL   = 2;                 // source vsync lines
    localparam integer NL_A  = 28, NL_B = 29;

    // clk_pixel : clk_sys = 2 : 3  ->  periods 30 : 20 ns
    reg clk_sys   = 0; always #10 clk_sys   = ~clk_sys;
    reg clk_pixel = 0; always #15 clk_pixel = ~clk_pixel;

    // ---- synthetic PC Engine (clk_sys) -----------------------------
    integer h_cnt = 0, v_cnt = 0, nl = NL_A;
    reg [2:0] sr = 0, sg = 0, sb = 0;
    reg       ce = 0, hs = 0, vs = 0, hbl = 1, vbl = 1;
    integer   dotidx = 0;

    always @(posedge clk_sys) begin
        if (h_cnt == LINE-1) begin
            h_cnt <= 0;
            if (v_cnt == nl-1) begin
                v_cnt <= 0;
                nl    <= (nl == NL_A) ? NL_B : NL_A;   // artifact-bit toggle
            end else v_cnt <= v_cnt + 1;
        end else h_cnt <= h_cnt + 1;

        ce  <= (h_cnt[2:0] == 3'b000);
        hs  <= (h_cnt >= HS0) && (h_cnt < HS0 + HSW);
        vs  <= (v_cnt < VSL);
        hbl <= !((h_cnt >= HACT0) && (h_cnt < HACT0 + HACTW));
        vbl <= !((v_cnt >= VACT0) && (v_cnt < VACT0 + VACTH));

        if (h_cnt == LINE-1)
            dotidx <= 0;
        else if ((h_cnt[2:0] == 3'b000) && (h_cnt >= HACT0) && (h_cnt < HACT0 + HACTW))
            dotidx <= dotidx + 1;

        sr <= v_cnt[2:0];
        sg <= dotidx[2:0];
        sb <= 3'b101;
    end

    // ---- DUT ------------------------------------------------------
    wire [23:0] rgb;
    wire        de, hsync, vsync;

    pce_scandoubler #(
        .OLINE(OLINE), .HS_WIDTH(6), .VS_LINES_OUT(4),
        .H_ACT_START(10), .H_ACT_W(80),
        .V_ACT_START(4),  .V_ACT_H(40),
        .H_CONTENT_START(20), .V_CONTENT_START(6),
        .SRC_W(20), .SRC_H(20),
        .LBUF_DEPTH(32), .LBUF_AW(5),
        .BORDER_BARS(0)
    ) dut (
        .clk_sys(clk_sys), .ce(ce), .r(sr), .g(sg), .b(sb),
        .hs(hs), .vs(vs), .hbl(hbl), .vbl(vbl),
        .clk_pixel(clk_pixel),
        .rgb(rgb), .de(de), .hsync(hsync), .vsync(vsync)
    );

    // ---- observers ---------------------------------------------
    integer cyc_sys = 0;  always @(posedge clk_sys)   cyc_sys <= cyc_sys + 1;
    integer cyc_pix = 0;  always @(posedge clk_pixel) cyc_pix <= cyc_pix + 1;

    reg     vs_d = 0;
    wire    src_fs = vs & ~vs_d;
    integer measuring = 0;

    // source field length (clk_sys)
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

    // output frame length (clk_pixel), DE-line count, oy
    reg     vsync_d = 1, de_d = 0;
    integer out_edges = 0, last_out = -1, out_sum = 0, out_frames = 0, out_bad = 0;
    integer de_lines = 0, de_lines_prev = -1, de_bad = 0;
    integer oy_max = 0;
    always @(posedge clk_pixel) begin
        vsync_d <= vsync;
        de_d    <= de;
        if (dut.oy > oy_max) oy_max = dut.oy;

        if (vsync_d & ~vsync) begin           // output vsync falling edge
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

    // V-double spot check: rgb at a fixed content X on output lines 2M and 2M+1
    integer vdbl_checks = 0, vdbl_bad = 0, prev_oy = -1;
    integer probe_ox = 20 + 2*5;              // H_CONTENT_START + 2*dot5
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

    // ---- sequence ----------------------------------------------
    integer i;
    reg pass = 1;
    initial begin
        for (i = 0; i < 4; i = i + 1) @(posedge src_fs);   // warm-up
        @(posedge clk_sys);
        measuring = 1; last_src = -1; last_out = -1;

        for (i = 0; i < 24; i = i + 1) @(posedge src_fs);  // measure 24 fields
        repeat (OLINE*6) @(posedge clk_pixel);

        $display("==== pce_scandoubler (dual-clock) ====");
        $display("src vs edges=%0d  out vsync edges=%0d", src_edges, out_edges);
        $display("src frames=%0d src_sum=%0d (clk_sys) | out frames=%0d out_sum=%0d (clk_pixel)",
                 src_frames, src_sum, out_frames, out_sum);
        $display("drift check: 3*out_sum=%0d  vs  2*src_sum=%0d", 3*out_sum, 2*src_sum);
        $display("out frame len out-of-set count=%0d", out_bad);
        $display("DE-lines/frame=%0d  (mismatch count=%0d)", de_lines_prev, de_bad);
        $display("oy_max=%0d  (expect < %0d)", oy_max, 2*NL_B + 2);
        $display("V-double checks=%0d bad=%0d", vdbl_checks, vdbl_bad);

        if (out_frames < 20 || out_edges < 20) begin
            $display("FAIL  too few output frames (%0d)", out_frames); pass = 0;
        end
        // exact ratio: 3*out_sum should equal 2*src_sum; allow +/-3 for the
        // frame-count window landing a cycle differently on each clock.
        if ((3*out_sum - 2*src_sum) > 3 || (2*src_sum - 3*out_sum) > 3) begin
            $display("FAIL  DRIFT: 3*out_sum=%0d != 2*src_sum=%0d", 3*out_sum, 2*src_sum); pass = 0;
        end
        if (out_bad != 0) begin
            $display("FAIL  %0d output frames not OLINE*2*{NL_A,NL_B} ticks", out_bad); pass = 0;
        end
        if (de_bad != 0 || de_lines_prev <= 0) begin
            $display("FAIL  active DE-line count varies (%0d changes)", de_bad); pass = 0;
        end
        if (oy_max >= 2*NL_B + 2) begin
            $display("FAIL  oy ran to %0d -- per-frame zeroing not happening", oy_max); pass = 0;
        end
        if (vdbl_checks < 5 || vdbl_bad != 0) begin
            $display("FAIL  V-double: %0d checks, %0d mismatched", vdbl_checks, vdbl_bad); pass = 0;
        end

        $display("============================================================");
        if (pass) $display("PASS  output frame tracks source field 1:1 across the 3:2 CDC, zero drift over the 262/263 toggle; stable DE lines; content doubled vertically");
        else      $display("FAIL  see lines above");
        $finish;
    end

    initial begin
        #20_000_000;
        $display("FAIL  watchdog timeout (src_vs=%0d out_vs=%0d)", src_edges, out_edges);
        $finish;
    end
endmodule
