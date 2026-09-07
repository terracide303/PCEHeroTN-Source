// **The #106 HDMI genlock (pce_video.v RESYNC path), in simulation.**
//
// There was no bench for pce_video before -- the plain RESYNC=1 was flashed
// blind and killed the HDMI signal (twice). This models what pce_video sees:
//   * a free-running HDMI timing generator on clk_pixel, cx 0..FW-1 / cy
//     0..FH-1 like source/hdmi/hdmi.sv, with a synchronous reset driven from
//     pce_video's hdmi_resync (as pcehero_nano_top wires it via hdmi_reset);
//   * a source frame on clk_sys: video_vbl pulses low once per SRC_FRAME_SYS
//     clk_sys ticks.
//
// Geometry is scaled down ~10x so the sim runs fast; the genlock logic only
// cares about the clk_pixel:clk_sys ratio (25:16, = 42.1875 MHz : 27 MHz, the
// route-B numbers) and the guard band relative to FH.
//
// Checks:
//   1. TOGGLE CDC -- every source frame start is seen once on the clk_pixel
//      side (the old 1-clk_sys pulse was missed ~1/3 of the time).
//   2. LOCKED (rates matched) -- hdmi_resync stays quiet once aligned.
//   3. DRIFT (source slow, route-B-like) -- hdmi_resync corrects PERIODICALLY,
//      never on consecutive source frames, always with cy outside the guard
//      band, and at least one whole HDMI frame completes between corrections.
//      (The #106 failure was: reset every frame, no frame ever completed.)
//
// Run:  sh sim/run_pce_video.sh
`timescale 1ns/1ps

module tb_pce_video;
    localparam integer FW    = 88;   // HDMI frame width  (scaled)
    localparam integer FH    = 56;   // HDMI frame height (scaled)
    localparam integer GUARD = 4;    // passed to pce_video RESYNC_GUARD

    // clk_pixel : clk_sys = 27 : 42.1875 MHz  ->  periods 37.037 : 23.704 ns
    //                                          ->  ratio exactly 25:16
    reg clk_pixel = 0; always #18.5185 clk_pixel = ~clk_pixel;
    reg clk_sys   = 0; always #11.8519 clk_sys   = ~clk_sys;

    // matched source frame, in clk_sys ticks: FW*FH clk_pixel * 25/16
    localparam integer MATCHED_SYS = (FW*FH*25)/16;         // 88*56*25/16 = 7700
    integer SRC_FRAME_SYS = MATCHED_SYS;

    // ---- free-running HDMI generator (mirrors hdmi.sv counter_x/y) --------
    reg [9:0] cx = 0, cy = 0;
    wire      hdmi_resync;
    always @(posedge clk_pixel) begin
        if (hdmi_resync) begin
            cx <= 0; cy <= 0;
        end else begin
            cx <= (cx == FW-1) ? 10'd0 : cx + 1'b1;
            if (cx == FW-1)
                cy <= (cy == FH-1) ? 10'd0 : cy + 1'b1;
        end
    end

    // ---- source frame: video_vbl low for 4 clk_sys ticks per period ------
    integer src_cnt = 0;
    reg     video_vbl = 1;
    always @(posedge clk_sys) begin
        if (src_cnt >= SRC_FRAME_SYS-1) src_cnt <= 0;
        else                            src_cnt <= src_cnt + 1;
        video_vbl <= (src_cnt >= 4);          // low for the first 4 ticks
    end

    // ---- DUT ------------------------------------------------------------
    reg [2:0] vr = 0, vg = 0, vb = 0;
    reg       video_ce = 0, video_hbl = 1;
    wire [23:0] rgb;

    pce_video #(.RESYNC(1), .RESYNC_GUARD(GUARD)) dut (
        .clk_sys(clk_sys), .video_ce(video_ce),
        .video_r(vr), .video_g(vg), .video_b(vb),
        .video_hbl(video_hbl), .video_vbl(video_vbl),
        .clk_pixel(clk_pixel), .cx(cx), .cy(cy), .frame_height(FH[9:0]),
        .rgb(rgb), .hdmi_resync(hdmi_resync)
    );

    // ---- observers ---------------------------------------------------
    integer resync_count       = 0;
    integer hdmi_frames        = 0;   // total cy wraps
    integer frames_at_last_rsy = 0;
    integer min_frames_between = 1000000;
    integer in_band_bad        = 0;   // fired with cy inside the guard band
    integer consecutive_bad    = 0;
    integer srcframe_pix       = 0;   // source frames counted on the pixel side
    integer last_rsy_srcframe  = -100;

    reg [9:0] cy_d = 0;
    reg       fsd2 = 0;
    integer   fs_edges = 0;
    always @(posedge clk_pixel) begin
        cy_d <= cy;
        if (cy == 0 && cy_d == FH-1) hdmi_frames <= hdmi_frames + 1;

        fsd2 <= dut.fs_sync;
        if (dut.fs_sync ^ fsd2) begin
            fs_edges     <= fs_edges + 1;
            srcframe_pix <= srcframe_pix + 1;
        end

        if (hdmi_resync) begin
            resync_count <= resync_count + 1;
            if (resync_count > 0) begin
                if ((hdmi_frames - frames_at_last_rsy) < min_frames_between)
                    min_frames_between <= (hdmi_frames - frames_at_last_rsy);
            end
            frames_at_last_rsy <= hdmi_frames;
            if (!(cy > GUARD && cy < FH-GUARD)) in_band_bad <= in_band_bad + 1;
            if (srcframe_pix - last_rsy_srcframe <= 1) consecutive_bad <= consecutive_bad + 1;
            last_rsy_srcframe <= srcframe_pix;
        end
    end

    // source frame starts on the clk_sys side (truth for the CDC check)
    reg     vbl_d = 1;
    integer src_frame_starts = 0;
    always @(posedge clk_sys) begin
        vbl_d <= video_vbl;
        if (vbl_d && !video_vbl) src_frame_starts <= src_frame_starts + 1;
    end

    task snap_reset;
        begin
            resync_count = 0; in_band_bad = 0; consecutive_bad = 0;
            min_frames_between = 1000000; frames_at_last_rsy = hdmi_frames;
            src_frame_starts = 0; fs_edges = 0; last_rsy_srcframe = -100;
        end
    endtask

    integer i;
    reg pass = 1;
    initial begin
        // settle / let it align
        repeat (6) @(negedge video_vbl);

        // ---- PHASE A: LOCKED (rates matched) ----
        SRC_FRAME_SYS = MATCHED_SYS;
        snap_reset;
        for (i = 0; i < 25; i = i + 1) @(negedge video_vbl);
        $display("PHASE A (locked)  : src_frames=%0d fs_edges=%0d resyncs=%0d",
                 src_frame_starts, fs_edges, resync_count);
        if (fs_edges != src_frame_starts) begin
            $display("FAIL  toggle CDC missed frames: %0d src vs %0d seen", src_frame_starts, fs_edges); pass = 0;
        end
        if (resync_count > 2) begin
            $display("FAIL  locked but resynced %0d times", resync_count); pass = 0;
        end

        // ---- PHASE B: DRIFT (source frame ~4% longer) ----
        SRC_FRAME_SYS = MATCHED_SYS + (MATCHED_SYS*4)/100;
        snap_reset;
        for (i = 0; i < 90; i = i + 1) @(negedge video_vbl);
        $display("PHASE B (drift)   : src_frames=%0d fs_edges=%0d resyncs=%0d min_hdmi_frames_between=%0d in_band_bad=%0d consecutive_bad=%0d",
                 src_frame_starts, fs_edges, resync_count, min_frames_between, in_band_bad, consecutive_bad);
        if (fs_edges != src_frame_starts) begin
            $display("FAIL  toggle CDC missed frames under drift: %0d vs %0d", src_frame_starts, fs_edges); pass = 0;
        end
        if (resync_count == 0) begin
            $display("FAIL  drift but no resync -- genlock not correcting"); pass = 0;
        end
        if (consecutive_bad != 0) begin
            $display("FAIL  resynced on consecutive source frames x%0d -- HDMI frame never completes (the #106 kill)", consecutive_bad); pass = 0;
        end
        if (in_band_bad != 0) begin
            $display("FAIL  resynced x%0d with cy inside the guard band", in_band_bad); pass = 0;
        end
        if (resync_count > 1 && min_frames_between < 1) begin
            $display("FAIL  <1 whole HDMI frame between resyncs"); pass = 0;
        end

        $display("============================================================");
        if (pass) $display("PASS  toggle CDC lossless; quiet when locked; under drift corrects periodically, never every frame, always out-of-band");
        else      $display("FAIL  see lines above");
        $finish;
    end

    initial begin
        #40_000_000;
        $display("FAIL  watchdog timeout (resyncs=%0d hdmi_frames=%0d src_starts=%0d)",
                 resync_count, hdmi_frames, src_frame_starts);
        $finish;
    end
endmodule
