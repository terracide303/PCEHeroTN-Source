//
// pce_video.v - phase 1.2: the PC Engine's video into the HDMI path.
//
// Two problems to solve, and they are separate:
//
//   1. The PC Engine draws ~256x240 at its own dot clock, on clk_sys.
//      HDMI wants 720x480 at 27 MHz. Different rates, different clocks.
//   2. Nothing keeps the two frame timings aligned, so the picture would
//      drift and tear.
//
// (1) is a ping-pong line buffer: the PCE writes a line while HDMI reads the
// previous one. The rates work out exactly -- the PC Engine's line rate is
// 15.7 kHz and 480p's is 31.5 kHz, so each source line is displayed twice and
// 240 lines become 480. Vertical scaling is free.
//
// (2) was copied from MSXHeroTN's v9958_top -- compare the source's position
// against the library's cx/cy at frame start and pulse the library's reset if
// they disagree -- and **it is now off by default, because it broke the
// picture entirely.**
//
// MSXHeroTN can do that because its VDP is built to match 480p. Ours is not,
// yet: with the VDC unprogrammed its frame rate is whatever its reset defaults
// give, the two never agree, the resync fires every frame, and the HDMI
// counters restart mid-frame so the sink never locks. Black screen, no bars.
//
// Free-running costs tearing. Resyncing to a source that does not match the
// sink costs the entire signal. See the RESYNC parameter.
//
// Horizontal is 2x as well, so 256 becomes 512, centred in 720 with a black
// border either side -- pillarboxed, which is what the 4:3 source deserves on
// a 16:9 panel anyway.
//
// **The 320 and 512 wide modes are not handled yet.** The PC Engine can switch
// dot clock mid-frame, which is the thing most likely to fight a fixed scaler,
// and VIDEO_DCC reports which mode is live. Phase 1.2's job is to get a stable
// picture from the common 256 case; widening comes after that works. A 512
// mode picture will currently be clipped, not corrupted.
//
// UNTESTED. No Gowin build has been run.
//

module pce_video #(
    parameter H_ACTIVE   = 720,   // HDMI
    parameter V_ACTIVE   = 480,
    parameter SRC_WIDTH  = 256,   // PC Engine, in the common mode
    parameter SRC_HEIGHT = 240,
    // Fill the pillarbox with colour bars rather than black. On during
    // bring-up so a blank picture area cannot be mistaken for a dead display
    // path. Turn off once real pictures appear.
    parameter BORDER_BARS = 1,

    // Align the HDMI timing generator to the source by pulsing its reset.
    // **OFF by default** -- other builds (build_rom etc.) leave it 0.
    //
    // #106 history: a *plain* RESYNC=1 (reset whenever cx/cy != 0 at source
    // frame start) fired on every frame and cost the whole HDMI signal, twice --
    // once with an unprogrammed VDC (2026-09-07 before this rewrite) and once
    // with the game running on route B's ~1.7%-slow clock. Two bugs, both fixed
    // here:
    //   1. src_frame_start crossed clk_sys->clk_pixel as a ~1-clk_sys pulse
    //      (~24 ns) sampled by a 37 ns clk_pixel -- narrower than the sample
    //      period, so it was missed on a random ~1/3 of frames. Now a TOGGLE
    //      that flips once per source frame: a level, cannot be missed.
    //   2. no drift tolerance -- ANY misalignment reset the generator, so a
    //      steady frame-rate mismatch reset it every frame and no frame ever
    //      completed. Now gated by RESYNC_GUARD: resync only when the HDMI
    //      generator is more than RESYNC_GUARD lines from a frame boundary at
    //      source frame start. RESYNC_GUARD MUST exceed the per-frame drift
    //      (~9 HDMI lines/frame on route B's 42.1875 MHz clk_sys) or alternate
    //      frames still never complete. Once #105 lands (clk_sys back to
    //      ~43.4) the drift is <1 line/frame and this fires only on real jitter.
    parameter RESYNC       = 0,
    parameter RESYNC_GUARD = 20
) (
    // --- source side, PC Engine clock ---------------------------------------
    input  wire        clk_sys,
    input  wire        video_ce,      // one pulse per source pixel
    input  wire [2:0]  video_r,
    input  wire [2:0]  video_g,
    input  wire [2:0]  video_b,
    input  wire        video_hbl,
    input  wire        video_vbl,

    // --- sink side, HDMI pixel clock ----------------------------------------
    input  wire        clk_pixel,
    input  wire [9:0]  cx,
    input  wire [9:0]  cy,
    input  wire [9:0]  frame_height,  // total lines incl. blanking (525 @ 480p);
                                      // the cy wrap point, for the resync guard
    output reg  [23:0] rgb,

    // Pulses when the two timing generators have drifted apart. Feed to the
    // hdmi module's reset, ORed with the ordinary power-on reset.
    output reg         hdmi_resync
);

localparam X_OFFSET = (H_ACTIVE - SRC_WIDTH*2) / 2;   // 104 for 256 -> 512

// ---------------------------------------------------------------------------
// Line buffer. Two lines of 512 pixels at 9 bits: one being written by the
// PC Engine, one being read by HDMI. 9216 bits, well within one block RAM.
//
// Written on clk_sys, read on clk_pixel -- a genuine clock-domain crossing,
// which is safe here only because the ping-pong means the two sides never
// touch the same line at the same time.
reg [8:0] linebuf [0:1023];
reg       wr_sel = 0;

// --- write side, clk_sys ---------------------------------------------------
reg [9:0] wr_x   = 0;
reg       hbl_d  = 1;
reg       vbl_d  = 1;
reg       fs_toggle = 0;      // flips once per source frame; a level, not a pulse

always @(posedge clk_sys) begin
    hbl_d <= video_hbl;
    vbl_d <= video_vbl;

    // Falling edge of horizontal blanking is the start of an active line.
    if (hbl_d && !video_hbl) begin
        wr_x   <= 0;
        wr_sel <= ~wr_sel;
    end else if (video_ce && !video_hbl && wr_x < SRC_WIDTH) begin
        linebuf[{wr_sel, wr_x[8:0]}] <= {video_r, video_g, video_b};
        wr_x <= wr_x + 1'b1;
    end

    // Falling edge of vertical blanking is the start of a frame. Flip a toggle
    // rather than emitting a pulse -- clk_sys is faster than clk_pixel, so a
    // 1-cycle pulse can be missed by the reader's sampler; a level cannot.
    if (vbl_d && !video_vbl)
        fs_toggle <= ~fs_toggle;
end

// ---------------------------------------------------------------------------
// read side, clk_pixel
//
// Each source line is shown on two HDMI lines, so the source line index is
// cy>>1, and the buffer to read is whichever the writer is NOT using.
wire [9:0] src_x = (cx >= X_OFFSET) ? ((cx - X_OFFSET) >> 1) : 10'd0;
wire       in_picture = (cx >= X_OFFSET) && (cx < X_OFFSET + SRC_WIDTH*2)
                     && (cy < SRC_HEIGHT*2);

reg [8:0] pix;
always @(posedge clk_pixel) begin
    pix <= linebuf[{~wr_sel, src_x[8:0]}];

    // 3 bits per channel out of the PC Engine, 8 per channel into HDMI.
    // Replicate rather than shift, so full-scale stays full-scale: 3'b111
    // becomes 8'hFF, not 8'hE0.
    rgb <= in_picture
         ? { {pix[8:6], pix[8:6], pix[8:7]},
             {pix[5:3], pix[5:3], pix[5:4]},
             {pix[2:0], pix[2:0], pix[2:1]} }
         : border_rgb;
end

// ---------------------------------------------------------------------------
// The pillarbox is not black, it is a diagnostic. This matters for bring-up.
//
// With no ROM the CPU never programs the VDC, so the picture area will very
// likely be black -- and a black screen is indistinguishable from a broken
// connection, which is exactly the ambiguity phase 1.1 was built to remove.
// Filling the borders with colour bars makes the HDMI path prove itself every
// frame, whatever the PC Engine is or is not doing.
//
// Bars at the edges say "the display path is alive"; the centre says what the
// VDC is emitting. Set BORDER_BARS = 0 once real pictures appear.
reg [23:0] border_rgb;
always @(posedge clk_pixel) begin
    if (BORDER_BARS == 0)
        border_rgb <= 24'h000000;
    else case (cy[7:5])
        3'd0: border_rgb <= 24'hFFFFFF;
        3'd1: border_rgb <= 24'hFFFF00;
        3'd2: border_rgb <= 24'h00FFFF;
        3'd3: border_rgb <= 24'h00FF00;
        3'd4: border_rgb <= 24'hFF00FF;
        3'd5: border_rgb <= 24'hFF0000;
        3'd6: border_rgb <= 24'h0000FF;
        3'd7: border_rgb <= 24'h404040;
    endcase
end

// ---------------------------------------------------------------------------
// Resync, after MSXHeroTN's v9958_top -- rebuilt for #106.
//
// The source frame start (fs_toggle) crosses clk_sys -> clk_pixel through a
// two-flop synchroniser; a flip of the synced toggle is "a new source frame
// just started" on this side. It is a level crossing, so unlike the old
// 1-clk_sys pulse it cannot be dropped by the slower clk_pixel sampler.
//
// On that event, look at where the HDMI generator is. If cy is within
// RESYNC_GUARD lines of a frame boundary -- near the top (cy small) or near the
// wrap (cy close to frame_height) -- the two are aligned closely enough, do
// nothing. Only if it has drifted further than that do we pulse the generator's
// synchronous reset, snapping cx/cy back to (0,0). One clk_pixel pulse; the
// hdmi module ORs it into its reset.
//
// The guard is what stops a steady frame-rate mismatch from resetting every
// frame (which truncates every frame and kills the signal -- the #106 failure).
// It must be wider than the per-frame drift. It also means a persistent
// mismatch shows as a small periodic vertical hop of up to ~RESYNC_GUARD lines
// near the top of the picture, every (RESYNC_GUARD / drift-per-frame) frames --
// cosmetic, confined to the top, and it goes away when #105 matches the rates.
localparam [9:0] GUARD = RESYNC_GUARD;   // 10-bit copy of the parameter
reg fs_meta = 0, fs_sync = 0, fs_d = 0;
always @(posedge clk_pixel) begin
    fs_meta <= fs_toggle;
    fs_sync <= fs_meta;
    fs_d    <= fs_sync;

    hdmi_resync <= 1'b0;
    if (RESYNC != 0 && (fs_sync ^ fs_d)) begin
        // A new source frame started. Resync only if the HDMI generator has
        // drifted more than GUARD lines from BOTH boundaries -- i.e. cy is
        // neither near the top nor near the wrap. All unsigned; frame_height
        // is a constant 525 at 480p so frame_height - GUARD never underflows,
        // and the frame_height > 2*GUARD test makes that explicit.
        if (frame_height > (GUARD << 1)
            && cy > GUARD && cy < (frame_height - GUARD))
            hdmi_resync <= 1'b1;
    end
end

endmodule
