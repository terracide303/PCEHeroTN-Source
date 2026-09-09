// **#34 rung 3: the HDMI data-island layer (rtl/pce_hdmi_di.v).**
//
// pce_hdmi_di rebuilds a line-locked raster from the scandoubler's pipelined
// de/hsync/vsync and drives the 3 tmds_channel encoders with the full HDMI mode
// set + the TERC4 packet stream.  This bench feeds it a raster of the EXACT
// shape pce_scandoubler emits (real geometry: 910-tick line, active [95,815),
// active lines [38,518), hsync low in [0,64), vsync low in output lines [0,6))
// and checks the data-island TIMING -- what a build cannot tell us cheaply:
//
//   1. MODE RANGE   -- tmds_mode is always one of 0..4.
//   2. LOCAL RASTER -- pce_hdmi_di's rebuilt cx stays locked to the true raster
//                      position that de/hsync represent (== generator px-1).
//   3. VIDEO PERIOD -- tmds_mode==1 exactly tracks `de` delayed 2 (de ->
//                      video_data_period -> mode); nothing else lights mode 1.
//   4. DI PLACEMENT -- data_island_period / _guard live only in the front porch
//                      [815,910); the DI period is exactly 32 ticks (N=1);
//                      di_inst only ever asserts for cx in [825,857).
//   5. VIDEO GUARD  -- mode 2 is exactly 2 ticks wide and immediately precedes
//                      every run of mode 1; it sits at cx in [93,95).
//   6. PACKET RATE  -- packet_enable pulses exactly once per line, inside the DI
//                      period; the packet_picker stub hands out ~1 packet/line.
//   7. AUDIO CLOCK  -- the phase-accumulator clk_audio (mirror of
//                      pcehero_nano_top) has posedges at 48 kHz +/-2% vs
//                      clk_pixel; aud_tick is a 1-tick pulse, one per edge.
//   8. SYNC PASS    -- tmds_control_data[1:0] == {vsync,hsync} (delayed 2).
//
// Uses sim/hdmi_pkt_stub.v for packet_picker/packet_assembler (iverilog cannot
// elaborate the real packet_picker.sv -- 2D unpacked-array ports).  The timing
// under test is entirely pce_hdmi_di's; the stubs are only port-compatible.
//
// Run:  sh sim/run_hdmi_di.sh
`timescale 1ns/1ps

module tb_hdmi_di;
    // 1 = full data-island path (default rung 3).  0 = the #34 bisect: bare DVI
    // through the rebuilt cx + skew fix only.  Overridden per run:
    //   iverilog -Ptb_hdmi_di.TB_DI_ENABLE=0 ...
    parameter integer TB_DI_ENABLE = 1;

    localparam integer LINE   = 910;
    localparam integer H_LO   = 95,  H_HI = 815;
    localparam integer HS_W   = 64;
    localparam integer VA_LO  = 38,  VA_LINES = 480;
    localparam integer VS_LINES = 6;
    localparam integer FRAME_LINES = 525;

    localparam integer DI_PER_LO = H_HI + 10;   // 825
    localparam integer DI_PER_HI = H_HI + 42;   // 857  (N=1 * 32)

    reg clk_pixel = 0;
    always #17.777 clk_pixel = ~clk_pixel;      // 28.125 MHz

    // ---- raster generator ------------------------------------------
    integer px = 0, ly = 0, frames = 0;
    wire de_c    = (px >= H_LO) && (px < H_HI) && (ly >= VA_LO) && (ly < VA_LO+VA_LINES);
    wire hsync_c = !(px < HS_W);
    wire vsync_c = !(ly < VS_LINES);

    // pce_scandoubler pipelines `de` (and `rgb`) by TWO clk_pixel from its
    // raster counter, but `hsync`/`vsync` by only ONE -- model that skew here,
    // it is exactly the bug pce_hdmi_di has to absorb (#34, hardware 0xC0EB).
    reg        de = 0, de_1 = 0, hsync = 1, vsync = 1;
    reg [23:0] rgb = 0, rgb_1 = 0;
    always @(posedge clk_pixel) begin
        if (px == LINE-1) begin
            px <= 0;
            if (ly == FRAME_LINES-1) begin ly <= 0; frames <= frames + 1; end
            else                          ly <= ly + 1;
        end else px <= px + 1;
        de_1  <= de_c;    de  <= de_1;                        // delayed 2
        hsync <= hsync_c; vsync <= vsync_c;                   // delayed 1
        rgb_1 <= {8'h20, px[7:0], ly[7:0]}; rgb <= rgb_1;     // delayed 2, with de
    end
    // true raster position that `de` (and pce_hdmi_di's rebuilt cx) represent:
    // two behind px.  (hsync alone would be one behind -- the skew the DUT fixes.)
    wire [11:0] px_true = (px + LINE - 2) % LINE;

    // ---- clk_audio phase accumulator : mirror of pcehero_nano_top ----
    localparam integer         AUD_ACC_W = 25;
    localparam [AUD_ACC_W-1:0]  AUD_INC   = 25'd57266;
    reg [AUD_ACC_W-1:0] aud_acc = 0;
    reg clk_audio = 0, aud_tick = 0;
    always @(posedge clk_pixel) begin
        aud_acc   <= aud_acc + AUD_INC;
        clk_audio <= aud_acc[AUD_ACC_W-1];
        aud_tick  <= (clk_audio != aud_acc[AUD_ACC_W-1]);
    end

    // ---- DUT -----------------------------------------------------
    wire [2:0]  di_mode;
    wire [23:0] di_video;
    wire [5:0]  di_control;
    wire [11:0] di_island;

    pce_hdmi_di #(
        .LINE(LINE), .H_ACT_LO(H_LO), .H_ACT_HI(H_HI),
        .V_ACT_START(VA_LO), .V_ACT_LINES(VA_LINES), .DI_PACKETS(1),
        .DI_ENABLE(TB_DI_ENABLE),
        .VIDEO_RATE(28_125_000.0), .AUDIO_RATE(48_000), .AUDIO_BIT_WIDTH(16),
        .VIDEO_ID_CODE(2)
    ) dut (
        .clk_pixel(clk_pixel), .clk_audio(clk_audio), .reset(1'b0),
        .rgb(rgb), .de(de), .hsync(hsync), .vsync(vsync),
        .audio_word_l(16'h8000), .audio_word_r(16'h8000), .aspect_16_9(1'b0),
        .tmds_mode(di_mode), .tmds_video_data(di_video),
        .tmds_control_data(di_control), .tmds_island_data(di_island)
    );

    // ---- pipelines for the checks --------------------------------
    integer pass = 1, arm = 0;
    reg de_d1=0, de_d2=0;
    reg dip_d=0, dig_d=0, vg_d=0, vdp_d=0;
    reg [1:0] hs_sr=0, vs_sr=0;
    always @(posedge clk_pixel) begin
        de_d1 <= de;  de_d2 <= de_d1;
        dip_d <= dut.data_island_period;
        dig_d <= dut.data_island_guard;
        vg_d  <= dut.video_guard;
        vdp_d <= dut.video_data_period;
        hs_sr <= {hs_sr[0], hsync};
        vs_sr <= {vs_sr[0], vsync};
    end

    // 1. mode range -- 0..4 with the DI path, only 0/1 (bare DVI) with DI_ENABLE=0
    localparam [2:0] MODE_MAX = TB_DI_ENABLE ? 3'd4 : 3'd1;
    always @(posedge clk_pixel)
        if (arm && di_mode > MODE_MAX) begin
            $display("FAIL  tmds_mode=%0d out of range (max %0d) (px=%0d ly=%0d)", di_mode, MODE_MAX, px, ly); pass=0;
        end

    // 3b. RGB / MODE ALIGNMENT (#34).  The RGB emitted while mode==video must be
    //     the pixel that was active when `de` was high for it -- i.e. rgb delayed
    //     the same 2 clk_pixel that `de`->video_data_period->mode is delayed.
    //     Before the rgb_q fix, tmds_video_data led tmds_mode by one -> the first
    //     active pixel of every line went out as control and one blank as video.
    reg [23:0] rgb_a1 = 0, rgb_a2 = 0;
    integer vdata_bad = 0;
    always @(posedge clk_pixel) begin
        rgb_a1 <= rgb;  rgb_a2 <= rgb_a1;
        if (arm && di_mode == 3'd1 && di_video !== rgb_a2) begin
            vdata_bad = vdata_bad + 1;
            if (vdata_bad <= 5)
                $display("FAIL  mode=video: di_video=%h != rgb(2 ago)=%h (px=%0d ly=%0d)",
                         di_video, rgb_a2, px, ly);
        end
    end

    // 2. local raster lock: dut.cx must equal the true raster position
    integer cx_bad = 0;
    always @(posedge clk_pixel) if (arm) begin
        if (dut.cx !== px_true) begin
            cx_bad = cx_bad + 1;
            if (cx_bad <= 5) $display("FAIL  dut.cx=%0d != px_true=%0d (ly=%0d)", dut.cx, px_true, ly);
        end
    end

    // 3. video period == de delayed 2  (both directions)
    always @(posedge clk_pixel) if (arm) begin
        if (di_mode==3'd1 && !de_d2) begin
            $display("FAIL  mode=video, de(2 ago)=0  px=%0d ly=%0d", px, ly); pass=0; end
        if (de_d2 && di_mode!=3'd1) begin
            $display("FAIL  de(2 ago)=1, mode=%0d  px=%0d ly=%0d", di_mode, px, ly); pass=0; end
        if (di_mode==3'd1 && vdp_d!==1'b1) begin
            $display("FAIL  mode=video but video_data_period(reg) low  ly=%0d", ly); pass=0; end
    end

    // 4. DI placement + width
    integer di_run=0, di_runs=0, di_wbad=0, diinst_bad=0;
    always @(posedge clk_pixel) if (arm) begin
        // di_inst is combinational off cx -- must be exactly [825,857)
        if (dut.di_inst && !(dut.cx >= DI_PER_LO && dut.cx < DI_PER_HI)) begin
            diinst_bad = diinst_bad + 1;
            if (diinst_bad <= 3) $display("FAIL  di_inst at cx=%0d (want [%0d,%0d))",
                                          dut.cx, DI_PER_LO, DI_PER_HI);
        end
        // registered DI period / guard: only in the front porch, never on active
        if (dut.data_island_period && !(dut.cx > H_HI && dut.cx <= LINE)) begin
            $display("FAIL  data_island_period at cx=%0d (not front porch) ly=%0d", dut.cx, ly); pass=0;
        end
        if (dut.data_island_guard && !(dut.cx > H_HI && dut.cx <= LINE)) begin
            $display("FAIL  data_island_guard at cx=%0d ly=%0d", dut.cx, ly); pass=0;
        end
        if ((dut.data_island_period || dut.data_island_guard) && de_d1) begin
            $display("FAIL  DI while de active  cx=%0d ly=%0d", dut.cx, ly); pass=0;
        end
        // width of the mode-3 run
        if (di_mode==3'd3) di_run = di_run + 1;
        else if (di_run != 0) begin
            di_runs = di_runs + 1;
            if (di_run != 32) begin
                di_wbad = di_wbad + 1;
                if (di_wbad <= 3) $display("FAIL  DI period width=%0d want 32 (ly=%0d)", di_run, ly);
            end
            di_run = 0;
        end
    end

    // 5. video guard: exactly 2 ticks, at cx in {94,95}, CONTIGUOUS with video --
    //    a control tick slipping between guard and video is the 0xC0EB glitch
    //    (de lags the sync edges by 1 in pce_scandoubler; pce_hdmi_di absorbs it)
    integer vg_run=0, vg_runs=0, vg_bad=0;
    reg [2:0] mode_d = 3'd0;
    always @(posedge clk_pixel) if (arm && TB_DI_ENABLE) begin
        mode_d <= di_mode;
        if (dut.video_guard && !(dut.cx >= H_LO-1 && dut.cx <= H_LO)) begin
            $display("FAIL  video_guard(reg) at cx=%0d (want {%0d,%0d}) ly=%0d",
                     dut.cx, H_LO-1, H_LO, ly);
            pass=0;
        end
        if (di_mode==3'd2) vg_run = vg_run + 1;
        else begin
            if (vg_run != 0) begin
                vg_runs = vg_runs + 1;
                if (vg_run != 2) begin
                    vg_bad = vg_bad + 1;
                    if (vg_bad <= 3) $display("FAIL  video guard width=%0d want 2 (ly=%0d)", vg_run, ly);
                end
            end
            vg_run = 0;
        end
        // guard -> must be video next; video -> must have been guard just before
        if (mode_d==3'd2 && di_mode!=3'd2 && di_mode!=3'd1) begin
            vg_bad = vg_bad + 1;
            if (vg_bad <= 5) $display("FAIL  guard -> mode %0d (not video) cx=%0d ly=%0d", di_mode, dut.cx, ly);
        end
        if (di_mode==3'd1 && mode_d!=3'd1 && mode_d!=3'd2) begin
            vg_bad = vg_bad + 1;
            if (vg_bad <= 5) $display("FAIL  video not preceded by guard (prev mode %0d) cx=%0d ly=%0d", mode_d, dut.cx, ly);
        end
    end

    // 6. packet_enable once per line, inside di_inst
    integer pe_line=0, pe_bad=0, lines_cnt=0;
    always @(posedge clk_pixel) if (arm && TB_DI_ENABLE) begin
        if (dut.packet_enable) begin
            pe_line = pe_line + 1;
            if (!dut.di_inst) begin
                pe_bad = pe_bad + 1;
                if (pe_bad <= 3) $display("FAIL  packet_enable outside di_inst cx=%0d ly=%0d", dut.cx, ly);
            end
            // packet_enable MUST land on a 32-tick packet-slot boundary (the DI
            // period start for N=1) so packet_picker swaps packet_type exactly
            // as packet_assembler's counter wraps to 0.  hdl-util's ported
            // `cx + screen_width + 22` constant fired it 2 ticks late here
            // (H_ACT_HI=815 is 15 mod 16, not 0) -- #34 rung-2 diff 2026-09-08.
            if (((dut.cx - DI_PER_LO) % 32) != 0) begin
                pe_bad = pe_bad + 1;
                if (pe_bad <= 3) $display("FAIL  packet_enable at cx=%0d, not a 32-tick slot boundary (DI_PER_LO=%0d)", dut.cx, DI_PER_LO);
            end
        end
        if (px == 0) begin
            if (lines_cnt > 2 && pe_line != 1) begin
                pe_bad = pe_bad + 1;
                if (pe_bad <= 5) $display("FAIL  packet_enable x%0d on line %0d (want 1)", pe_line, ly);
            end
            pe_line = 0;
            lines_cnt = lines_cnt + 1;
        end
    end

    // 7. clk_audio rate + aud_tick shape.  aud_tick pulses once per clk_audio
    // TRANSITION (both edges, ~96 kHz) -- same as NanoMig; the hdmi module only
    // samples on posedge, so the extra falling-edge refresh is harmless.
    integer aud_pos=0, aud_trans=0, tick_edges=0, tick_wide=0, pix_cyc=0, arm_cyc=0;
    reg ca_d=0, at_d=0;
    always @(posedge clk_pixel) begin
        pix_cyc <= pix_cyc + 1;
        ca_d <= clk_audio; at_d <= aud_tick;
        if (arm && clk_audio && !ca_d)  aud_pos   = aud_pos + 1;      // posedges = sample rate
        if (arm && (clk_audio !== ca_d)) aud_trans = aud_trans + 1;   // both edges
        if (arm && aud_tick && at_d)     tick_wide  = tick_wide + 1;
        if (arm && aud_tick && !at_d)    tick_edges = tick_edges + 1;
    end

    // 8. sync pass-through -- di_control[1:0] is {vsync,hsync} registered once
    // to de's phase (hs_q) then once more in the mux = 2 clk_pixel behind the
    // tb's DUT input, i.e. hs_sr[1] here.
    integer sync_bad = 0;
    always @(posedge clk_pixel) if (arm) begin
        if (di_control[1:0] !== {vs_sr[1], hs_sr[1]}) begin
            sync_bad = sync_bad + 1;
            if (sync_bad <= 5)
                $display("FAIL  control[1:0]=%b want {vs,hs}=%b (px=%0d ly=%0d)",
                         di_control[1:0], {vs_sr[1], hs_sr[1]}, px, ly);
            pass=0;
        end
    end

    // 9. video_field_end (#34, 2026-09-09): must strobe EXACTLY once per frame,
    //    only at (cx==H_HI-1, cy==VA_LO+VA_LINES-1), and dut.cy must stay bounded
    //    below V_TOTAL.  Before the free-running-cy fix, cy was rebuilt purely
    //    from the external vsync edge and GowinSynthesis could not prove this
    //    pulse ever fires -> the packet_picker InfoFrame / audio-sample builders
    //    were swept.  The tb can't show the synth sweep, but it holds the timing
    //    contract the fix rests on.
    localparam integer VFE_CY = VA_LO + VA_LINES - 1;
    localparam integer V_TOTAL_TB = 525;
    integer vfe_cnt = 0, vfe_bad = 0, cy_oob = 0;
    always @(posedge clk_pixel) if (arm) begin
        if (dut.cy >= V_TOTAL_TB) begin
            cy_oob = cy_oob + 1;
            if (cy_oob <= 3) $display("FAIL  dut.cy=%0d >= V_TOTAL=%0d (ly=%0d)", dut.cy, V_TOTAL_TB, ly);
        end
        if (dut.video_field_end) begin
            vfe_cnt = vfe_cnt + 1;
            if (!(dut.cx == H_HI-1 && dut.cy == VFE_CY)) begin
                vfe_bad = vfe_bad + 1;
                if (vfe_bad <= 3) $display("FAIL  video_field_end at cx=%0d cy=%0d (want %0d,%0d)",
                                           dut.cx, dut.cy, H_HI-1, VFE_CY);
            end
        end
    end

    initial begin
        @(posedge clk_pixel);
        wait (frames == 2); arm = 1; arm_cyc = pix_cyc;
        wait (frames == 5); arm = 0;
        @(posedge clk_pixel);

        $display("==== pce_hdmi_di (#34 rung 3)  DI_ENABLE=%0d ====", TB_DI_ENABLE);
        $display("armed %0d clk_pixel cycles / 3 frames", pix_cyc - arm_cyc);
        $display("cx-lock errors=%0d", cx_bad);
        $display("rgb/mode align errors=%0d", vdata_bad);
        $display("DI periods=%0d  width!=32:%0d  di_inst misplaced:%0d", di_runs, di_wbad, diinst_bad);
        $display("video guards=%0d  bad=%0d", vg_runs, vg_bad);
        $display("lines=%0d  packet_enable errors=%0d", lines_cnt, pe_bad);
        $display("video_field_end strobes=%0d (want 3)  misplaced=%0d  cy-out-of-bounds=%0d", vfe_cnt, vfe_bad, cy_oob);
        $display("clk_audio posedges=%0d  transitions=%0d  aud_tick=%0d (>1 wide:%0d)",
                 aud_pos, aud_trans, tick_edges, tick_wide);
        begin : ac
            real exp; exp = 48000.0 * (pix_cyc - arm_cyc) / 28_125_000.0;
            $display("clk_audio expected ~%0d posedges", $rtoi(exp));
            if (aud_pos < $rtoi(exp*0.98) || aud_pos > $rtoi(exp*1.02)) begin
                $display("FAIL  clk_audio rate off (%0d vs ~%0d)", aud_pos, $rtoi(exp)); pass=0;
            end
        end

        if (cx_bad != 0)        begin $display("FAIL  local raster not locked"); pass=0; end
        if (vdata_bad != 0)     begin $display("FAIL  rgb not aligned to mode"); pass=0; end
        if (tick_wide != 0)     begin $display("FAIL  aud_tick > 1 tick wide"); pass=0; end
        if (tick_edges < aud_trans-2 || tick_edges > aud_trans+2)
                                begin $display("FAIL  aud_tick count != clk_audio transitions"); pass=0; end
        if (sync_bad != 0)      begin $display("FAIL  sync pass-through"); pass=0; end
        if (cy_oob != 0)        begin $display("FAIL  dut.cy not bounded by V_TOTAL"); pass=0; end
        if (vfe_bad != 0)       begin $display("FAIL  video_field_end misplaced"); pass=0; end
        if (vfe_cnt != 3)       begin $display("FAIL  video_field_end strobed %0d times, want 3 (once/frame)", vfe_cnt); pass=0; end
        if (TB_DI_ENABLE) begin
            if (di_runs < 100)      begin $display("FAIL  too few DI periods"); pass=0; end
            if (di_wbad != 0 || diinst_bad != 0) begin $display("FAIL  DI window"); pass=0; end
            if (vg_runs < 100)      begin $display("FAIL  too few video guards"); pass=0; end
            if (vg_bad != 0)        begin $display("FAIL  video guard"); pass=0; end
            if (pe_bad != 0)        begin $display("FAIL  packet_enable cadence"); pass=0; end
        end else begin
            if (di_runs != 0 || vg_runs != 0) begin
                $display("FAIL  DI_ENABLE=0 but saw %0d DI periods / %0d guards", di_runs, vg_runs); pass=0;
            end
        end

        $display("============================================================");
        if (pass && TB_DI_ENABLE)
            $display("PASS  #34 rung 3: cx locked; rgb aligned to mode; DI in the front porch, N=1 x 32; guards 2-wide before video; 1 packet/line; clk_audio 48 kHz");
        else if (pass)
            $display("PASS  #34 rung 3 (DI_ENABLE=0 bisect): cx locked; rgb aligned to mode; mode only ever 0/1 (bare DVI); no guard/preamble/island; clk_audio 48 kHz");
        else
            $display("FAIL  see lines above");
        $finish;
    end

    initial begin
        #500_000_000;
        $display("FAIL  watchdog (frames=%0d)", frames);
        $finish;
    end
endmodule
