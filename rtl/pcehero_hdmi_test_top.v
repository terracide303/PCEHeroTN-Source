//
// pcehero_hdmi_test_top.v - phase 1.1: HDMI out, with a test pattern.
//
// **There is no PC Engine in this build.** That is the entire point.
//
// Going straight to VDC-on-HDMI and getting a black screen would leave four
// suspects -- the video chip, the scaler, the TMDS wiring, the clocks -- with
// no way to tell them apart. A colour-bar generator removes three of them in
// one build. If bars appear, the display path is sound and everything after
// this is about the PC Engine.
//
// 720x480p60 (VIDEO_ID_CODE 2), which is what MSXHeroTN drives on this same
// board through this same hdl-util/hdmi library. The pixel clock is the 27 MHz
// crystal itself -- exactly what 480p60 wants, a convenient accident of this
// board -- with 135 MHz from a PLL for the serialiser.
//
// DVI_OUTPUT = 1: no audio, no info frames, no packet machinery. Less to go
// wrong, and this build has nothing to say yet. Phase 1.4 turns it back on.
//
// UNTESTED. No Gowin build has been run.
//

module pcehero_hdmi_test_top (
    input  wire       ex_clk_27m,

    // HDMI, via Gowin's ELVDS output buffers
    output wire       tmds_clk_p,
    output wire       tmds_clk_n,
    output wire [2:0] tmds_data_p,
    output wire [2:0] tmds_data_n,

    output wire [5:0] led
);

wire clk_sys, clk_ram, clk_pixel, clk_pixel_x5, pll_locked;

clocks clocks_inst (
    .clkin_27m    (ex_clk_27m),
    .clk_sys      (clk_sys),
    .clk_ram      (clk_ram),
    .clk_pixel    (clk_pixel),
    .clk_pixel_x5 (clk_pixel_x5),
    .locked       (pll_locked)
);

// Synchronous reset, released once both PLLs are up.
reg [7:0] rst_cnt = 0;
always @(posedge clk_pixel or negedge pll_locked) begin
    if (!pll_locked)      rst_cnt <= 0;
    else if (!rst_cnt[7]) rst_cnt <= rst_cnt + 1'b1;
end
wire reset = ~rst_cnt[7];

// ---------------------------------------------------------------------------
// The HDMI library generates the timing and hands back the coordinate it wants
// a colour for. So the pattern is just a function of cx/cy.
wire [9:0] cx, cy;
wire [9:0] frame_width, frame_height, screen_width, screen_height;
wire [9:0] tmds_internal [2:0];

reg [23:0] rgb;

// Eight vertical colour bars across 720 pixels, 90 wide each, in the classic
// order. Plus a one-pixel white border, which is the useful part: it proves
// the picture is positioned correctly and not shifted or wrapped, which flat
// colour alone would not show.
wire [2:0] bar = cx[9:0] >= 630 ? 3'd7 :
                 cx[9:0] >= 540 ? 3'd6 :
                 cx[9:0] >= 450 ? 3'd5 :
                 cx[9:0] >= 360 ? 3'd4 :
                 cx[9:0] >= 270 ? 3'd3 :
                 cx[9:0] >= 180 ? 3'd2 :
                 cx[9:0] >=  90 ? 3'd1 : 3'd0;

wire at_border = (cx == 10'd0) || (cx == screen_width  - 10'd1) ||
                 (cy == 10'd0) || (cy == screen_height - 10'd1);

always @(posedge clk_pixel) begin
    if (at_border)
        rgb <= 24'hFFFFFF;
    else case (bar)
        3'd0: rgb <= 24'hFFFFFF;  // white
        3'd1: rgb <= 24'hFFFF00;  // yellow
        3'd2: rgb <= 24'h00FFFF;  // cyan
        3'd3: rgb <= 24'h00FF00;  // green
        3'd4: rgb <= 24'hFF00FF;  // magenta
        3'd5: rgb <= 24'hFF0000;  // red
        3'd6: rgb <= 24'h0000FF;  // blue
        3'd7: rgb <= 24'h000000;  // black
    endcase
end

// audio_sample_word is unused with DVI_OUTPUT = 1, but the port still exists.
wire [15:0] audio_sample_word [1:0];
assign audio_sample_word[0] = 16'd0;
assign audio_sample_word[1] = 16'd0;

hdmi #(
    .VIDEO_ID_CODE (2),          // 720x480p60
    .DVI_OUTPUT    (1),          // video only, no packets
    .VIDEO_REFRESH_RATE (59.94),
    .IT_CONTENT    (1),
    .AUDIO_RATE    (48000),
    .AUDIO_BIT_WIDTH (16),
    .START_X       (0),
    .START_Y       (0)
) hdmi_inst (
    .clk_pixel_x5      (clk_pixel_x5),
    .clk_pixel         (clk_pixel),
    .clk_audio         (1'b0),
    .reset             (reset),
    .rgb               (rgb),
    .audio_sample_word (audio_sample_word),
    .aspect_16_9       (1'b0),
    .cx                (cx),
    .cy                (cy),
    .frame_width       (frame_width),
    .frame_height      (frame_height),
    .screen_width      (screen_width),
    .screen_height     (screen_height),
    .tmds_internal     (tmds_internal)
);

wire [2:0] tmds;
serializer #(
    .NUM_CHANNELS (3),
    .VIDEO_RATE   (0)
) serializer_inst (
    .clk_pixel     (clk_pixel),
    .clk_pixel_x5  (clk_pixel_x5),
    .reset         (reset),
    .tmds_internal (tmds_internal),
    .tmds          (tmds),
    .tmds_clock    ()
);

// Gowin's differential output buffer, wired exactly as MSXHeroTN does: the
// pixel clock goes out as the TMDS clock alongside the three data lanes.
ELVDS_OBUF tmds_bufds [3:0] (
    .I  ({clk_pixel, tmds}),
    .O  ({tmds_clk_p, tmds_data_p}),
    .OB ({tmds_clk_n, tmds_data_n})
);

// ---------------------------------------------------------------------------
// LEDs, active low, read from the USB-C end:
//   0  vertical sync is running -- toggles once a frame, so ~60 Hz. This one
//      is meant to be SEEN blinking, unlike phase 0's anchor bits which turned
//      out to just look dim at 43 MHz.
//   1  a frame has completed at least once
//   2  reset released
//   3  PLLs locked
//   4  unused
//   5  unused
reg  frame_tick = 0;
reg  seen_frame = 0;
reg  vs_d = 0;
wire vsync = (cy == 10'd0) && (cx == 10'd0);
always @(posedge clk_pixel) begin
    vs_d <= vsync;
    if (vsync && !vs_d) begin
        frame_tick <= ~frame_tick;
        seen_frame <= 1'b1;
    end
end

assign led[0] = ~frame_tick;
assign led[1] = ~seen_frame;
assign led[2] = ~(~reset);
assign led[3] = ~pll_locked;
assign led[4] = 1'b1;
assign led[5] = 1'b1;

endmodule
