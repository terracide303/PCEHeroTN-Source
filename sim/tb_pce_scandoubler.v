// **#106: the console-timed scandoubler (rtl/pce_scandoubler.v) in simulation.**
//
// The failed genlock approaches all reset source/hdmi/hdmi.sv's raster counter.
// pce_scandoubler never resets an encoder -- it derives the whole output raster
// from the PC Engine's own HS/VS/HBL/VBL on clk_sys. This bench feeds it a
// synthetic PC Engine video stream and proves the property that matters for
// #106: the output frame tracks the source frame with ZERO accumulating drift,
// including across the console's 262/263-line-per-field artifact-bit toggle --
// which is what a rolling raster is the symptom of.
//
// Geometry is scaled ~10x so 24 frames run fast; only the ratios matter
// (OLINE = source line / 2, output vsync once per source vsync).
//
// Source model (huc6260.vhd, DOTCLOCK="00" common mode):
//   * line = LINE clk_sys ticks;  field = NL lines, NL alternates 26<->27
//   * VIDEO_HS / VIDEO_VS active HIGH (top passes ~HS_N / ~VS_N)
//   * VIDEO_HBL / VIDEO_VBL: 1 = blanking
//   * VIDEO_CE: one pulse every 8 clk_sys
//
// Checks:
//   1. FRAMES 1:1  -- one output vsync per source vsync.
//   2. NO DRIFT    -- sum of output-frame lengths == sum of source-frame
//                     lengths over the whole run (exact), and every output
//                     frame is LINE*26 or LINE*27 ticks, nothing in between.
//   3. STABLE V    -- the same number of active (DE) lines every frame.
//   4. BOUNDED oy  -- the per-frame zeroing actually happens (no runaway).
//   5. V-DOUBLE    -- a sampled content pixel is identical on output line oy
//                     and oy+1 (each source line shown twice).
//
// Run:  sh sim/run_pce_scandoubler.sh
`timescale 1ns/1ps

module tb_pce_scandoubler;
    // ---- scaled geometry ------------------------------------------------
    localparam integer LINE   = 280;          // source line, clk_sys ticks (even)
    localparam integer OLINE  = LINE/2;       // 140
    localparam integer HACT0  = 40;           // source active H start
    localparam integer HACTW  = 200;          // source active H width
    localparam integer VACT0  = 4;            // source active V start (lines)
    localparam integer VACTH  = 20;           // source active V height (lines)
    localparam integer HS0    = 4,  HSW = 16; // source hsync
    localparam integer VSL    = 2;            // source vsync lines
    localparam integer NL_A   = 26, NL_B = 27;

    reg clk_sys = 0; always #10 clk_sys = ~clk_sys;

    // ---- synthetic PC Engine ------------------------------------------
    integer h_cnt = 0, v_cnt = 0, nl = NL_A;
    reg [2:0] sr = 0, sg = 0, sb = 0;
    reg       ce = 0, hs = 0, vs = 0, hbl = 1, vbl = 1;
    integer   dotidx = 0;

    always @(posedge clk_sys) begin
        // counters
        if (h_cnt == LINE-1) begin
            h_cnt <= 0;
            if (v_cnt == nl-1) begin
                v_cnt <= 0;
                nl    <= (nl == NL_A) ? NL_B : NL_A;   // artifact-bit toggle
            end else begin
                v_cnt <= v_cnt + 1;
            end
        end else begin
            h_cnt <= h_cnt + 1;
        end

        // strobes / blanking (combinational value of the NEXT h_cnt/v_cnt is
        // close enough at this scale; registered here like the real core)
        ce  <= (h_cnt[2:0] == 3'b000);
        hs  <= (h_cnt >= HS0) && (h_cnt < HS0 + HSW);
        vs  <= (v_cnt < VSL);
        hbl <= !((h_cnt >= HACT0) && (h_cnt < HACT0 + HACTW));
        vbl <= !((v_cnt >= VACT0) && (v_cnt < VACT0 + VACTH));

        // dot index within the active line
        if (h_cnt == LINE-1)
            dotidx <= 0;
        else if ((h_cnt[2:0] == 3'b000) && (h_cnt >= HACT0) && (h_cnt < HACT0 + HACTW))
            dotidx <= dotidx + 1;

        // a checkable pattern: r = line#, g = dot#, b const
        sr <= v_cnt[2:0];
        sg <= dotidx[2:0];
        sb <= 3'b101;
    end

    // ---- DUT ---------------------------------------------------------
    wire [23:0] rgb;
    wire        de, hsync, vsync;

    pce_scandoubler #(
        .OLINE(OLINE), .HS_WIDTH(8), .VS_LINES_OUT(4),
        .H_ACT_START(20), .H_ACT_W(100),
        .V_ACT_START(4),  .V_ACT_H(40),
        .H_CONTENT_START(25), .V_CONTENT_START(6),
        .SRC_W(20), .SRC_H(20),
        .LBUF_DEPTH(32), .LBUF_AW(5),
        .BORDER_BARS(0)
    ) dut (
        .clk_sys(clk_sys), .ce(ce), .r(sr), .g(sg), .b(sb),
        .hs(hs), .vs(vs), .hbl(hbl), .vbl(vbl),
        .rgb(rgb), .de(de), .hsync(hsync), .vsync(vsync)
    );

    // ---- observers -------------------------------------------------
    integer cyc = 0;
    always @(posedge clk_sys) cyc <= cyc + 1;

    // source frame boundaries: vs rising edge
    reg     vs_d = 0;
    wire    src_fs = vs & ~vs_d;      // one-cycle pulse at each source field top
    integer src_vs_edges = 0, last_src_cyc = -1, src_len_sum = 0;
    integer src_frames_measured = 0;

    // output frame boundaries: vsync falling edge (start of output vsync pulse)
    reg     vsync_d = 1;
    integer out_vs_edges = 0, last_out_cyc = -1, out_len_sum = 0;
    integer out_frames_measured = 0;
    integer out_len_bad = 0;         // output frame length not LINE*26 or *27
    integer measuring = 0;           // start measuring after warm-up

    // DE lines per output frame
    reg     de_d = 0;
    integer de_lines_this = 0, de_lines_prev = -1, de_lines_bad = 0;

    // oy runaway
    integer oy_max = 0;

    always @(posedge clk_sys) begin
        vs_d    <= vs;
        vsync_d <= vsync;
        de_d    <= de;

        if (dut.oy > oy_max) oy_max = dut.oy;

        // ---- source frame length ----
        if (vs & ~vs_d) begin
            src_vs_edges = src_vs_edges + 1;
            if (measuring && last_src_cyc >= 0) begin
                src_len_sum = src_len_sum + (cyc - last_src_cyc);
                src_frames_measured = src_frames_measured + 1;
            end
            last_src_cyc = cyc;
        end

        // ---- output frame length + DE-line count ----
        if (vsync_d & ~vsync) begin
            out_vs_edges = out_vs_edges + 1;
            if (measuring && last_out_cyc >= 0) begin
                out_len_sum = out_len_sum + (cyc - last_out_cyc);
                out_frames_measured = out_frames_measured + 1;
                if ((cyc - last_out_cyc) != LINE*NL_A &&
                    (cyc - last_out_cyc) != LINE*NL_B)
                    out_len_bad = out_len_bad + 1;
                // DE lines from the frame just ended
                if (de_lines_prev >= 0 && de_lines_this != de_lines_prev)
                    de_lines_bad = de_lines_bad + 1;
                de_lines_prev = de_lines_this;
            end
            last_out_cyc = cyc;
            de_lines_this = 0;
        end
        if (de & ~de_d) de_lines_this = de_lines_this + 1;
    end

    // ---- V-doubling spot check -------------------------------------
    // sample rgb at a fixed content position on two consecutive output lines.
    integer vdbl_checks = 0, vdbl_bad = 0;
    integer probe_ox = 25 + 2*5;      // H_CONTENT_START + 2*dot5
    reg [23:0] line_rgb;
    reg        have_line = 0;
    integer    prev_oy = -1;
    always @(posedge clk_sys) begin
        if (measuring && de && dut.ox == probe_ox &&
            dut.oy >= 8 && dut.oy < 40) begin
            // A source line occupies output lines {2M, 2M+1}: compare only the
            // pair inside one source line (prev even, curr = prev+1). The
            // {2M+1, 2M+2} transition is a real line change and must NOT match.
            if (have_line && dut.oy == prev_oy + 1 && prev_oy[0] == 1'b0) begin
                vdbl_checks = vdbl_checks + 1;
                if (rgb !== line_rgb) vdbl_bad = vdbl_bad + 1;
            end
            line_rgb <= rgb;
            have_line <= 1;
            prev_oy  <= dut.oy;
        end
    end

    // ---- sequence -------------------------------------------------
    integer i;
    reg pass = 1;
    initial begin
        // warm-up: 4 source frames
        for (i = 0; i < 4; i = i + 1) @(posedge src_fs);
        @(posedge clk_sys);
        measuring = 1;
        last_src_cyc = -1;
        last_out_cyc = -1;

        // measure 24 source frames, then let the last output frame close
        for (i = 0; i < 24; i = i + 1) @(posedge src_fs);
        repeat (LINE*4) @(posedge clk_sys);

        $display("==== pce_scandoubler ====");
        $display("src vs edges=%0d  out vsync edges=%0d", src_vs_edges, out_vs_edges);
        $display("src frames measured=%0d sum=%0d | out frames measured=%0d sum=%0d",
                 src_frames_measured, src_len_sum, out_frames_measured, out_len_sum);
        $display("out frame len out-of-set count=%0d", out_len_bad);
        $display("DE-lines/frame = %0d  (mismatch count=%0d)", de_lines_prev, de_lines_bad);
        $display("oy_max=%0d  (expect < %0d)", oy_max, 2*NL_B + 2);
        $display("V-double checks=%0d bad=%0d", vdbl_checks, vdbl_bad);

        // 1. frames 1:1 (allow +/-1 for pipeline at the edges of the window)
        if (out_frames_measured < 20 ||
            (src_len_sum - out_len_sum) > 1 || (out_len_sum - src_len_sum) > 1) begin
            $display("FAIL  drift: source ticks %0d vs output ticks %0d over %0d frames",
                     src_len_sum, out_len_sum, out_frames_measured); pass = 0;
        end
        // 2. every output frame a whole source field
        if (out_len_bad != 0) begin
            $display("FAIL  %0d output frames were not LINE*26 or LINE*27 ticks", out_len_bad); pass = 0;
        end
        // 3. stable active-line count
        if (de_lines_bad != 0 || de_lines_prev <= 0) begin
            $display("FAIL  active DE-line count varies frame to frame (%0d changes)", de_lines_bad); pass = 0;
        end
        // 4. oy bounded
        if (oy_max >= 2*NL_B + 2) begin
            $display("FAIL  oy ran to %0d -- per-frame zeroing not happening", oy_max); pass = 0;
        end
        // 5. vertical doubling
        if (vdbl_checks < 5 || vdbl_bad != 0) begin
            $display("FAIL  V-double: %0d checks, %0d mismatched", vdbl_checks, vdbl_bad); pass = 0;
        end

        $display("============================================================");
        if (pass) $display("PASS  output frame tracks source field 1:1, zero drift across the 262/263 toggle; stable DE lines; content doubled vertically");
        else      $display("FAIL  see lines above");
        $finish;
    end

    initial begin
        #20_000_000;
        $display("FAIL  watchdog timeout (src_vs=%0d out_vs=%0d)", src_vs_edges, out_vs_edges);
        $finish;
    end
endmodule
