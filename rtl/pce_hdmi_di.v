//
// pce_hdmi_di.v - #34: the HDMI data-island layer for the console-timed
// scandoubler.  clk_pixel domain only.
//
// WHY THIS EXISTS
// ---------------
// #106 replaced hdl-util/hdmi's free-running 480p generator with
// rtl/pce_scandoubler.v feeding a BARE DVI encoder (3x tmds_channel, mode =
// de?1:0).  DVI carries video + control periods only: no data-island period, so
// no audio and no InfoFrames.  This module puts the data-island path back
// WITHOUT giving up the console-timed raster: it watches the scandoubler's
// pipelined de/hsync/vsync, rebuilds a line-locked pixel position, and drives
// the three tmds_channel encoders with the full HDMI mode set (video /
// video-guard / island / island-guard / control) and the TERC4 packet stream.
//
// The packet path -- packet_picker + packet_assembler + the audio-sample / ACR
// / InfoFrame builders -- is the STOCK hdl-util/hdmi code, instantiated
// unchanged.  Only the timing block from hdmi.sv's `true_hdmi_output` generate
// is ported here, with every cx/cy comparison rewritten for the scandoubler's
// geometry.
//
// GEOMETRY (clk_pixel, one output line = LINE ticks, from pce_scandoubler):
//   cx [0, 64)         hsync pulse                 -> control
//   cx [64, 95)        back porch                  -> control  (+ nothing)
//   cx [85, 93)        video preamble  (H_ACT_LO-10 .. -2)
//   cx [93, 95)        video guard     (H_ACT_LO-2  .. H_ACT_LO)
//   cx [95, 815)       active, de high (H_ACT_LO .. H_ACT_HI) -> video
//   cx [815, 823)      DI preamble     (H_ACT_HI .. +8)
//   cx [823, 825)      DI leading guard
//   cx [825, 825+32*N) DI period, N packets alongside  -> island
//   cx [.. +2)         DI trailing guard
//   cx [.. 910)        front porch                 -> control
//
// hdl-util's `true_hdmi_output` puts BOTH guard bands at the end of the line
// ([frame_width-10, frame_width)) because its active window starts at cx=0 with
// no back porch.  Ours has a 95-tick back porch, so the VIDEO preamble+guard
// are moved to sit immediately before H_ACT_LO (spec 5.2.2.1 -- the video guard
// band must be the two character-times right before the video data period).
// The DATA-ISLAND preamble/guard/period port directly: hdl-util's
// "after screen_width" region is our 95-tick front porch [815, 910).
//
// cx is rebuilt locally, zeroed on the FALLING edge of the pipelined `hsync`
// (which is low for cx in [0,64), so its 1->0 edge is the line start in the
// same pipeline phase as de/rgb) and set to 1 that cycle so it tracks the real
// pipelined position with no skew.  cy is zeroed on the falling edge of `vsync`
// and counts lines -- only used for coarse line-band gating and video_field_end.
//
// DI PACKET BUDGET (hdl-util's own conservative formula):
//   ((910-815) - 2 Vguard - 8 Vpreamble - 12 control - 2 DIguard - 2 DIstart
//    - 8 DIpreamble) / 32 = 1 packet alongside per line.
//   Audio load = 48000 / (28_125_000/910) ~= 1.55 samples/line; packet_picker
//   buffers 4 samples per audio-sample packet, so 1 packet/line sustains it.
//   Rung 3 (#34) checks this in sim/tb_pce_scandoubler.v.  If 1/line cannot
//   keep up the fix is a wider front porch in pce_scandoubler (regresses the
//   #106/#28 geometry) -- not this module.
//
// DI_ENABLE (#34 bisect, 2026-09-08)
// ----------------------------------
// Builds 0xB675 / 0xC0EB / 0x2642 still lose HDMI lock on Dennis's TV (0x2642,
// the de/hsync skew fix, only softened it: "sometimes I see a PART of the game
// running").  DI_ENABLE=0 collapses this module to BARE DVI -- video + control
// periods only, exactly what the known-good 0x3A37 build emits -- but still
// through this module's rebuilt cx and the hs_q/vs_q skew fix.  A stable picture
// with DI_ENABLE=0 puts the remaining glitch in the guard / preamble / island
// insertion; a still-broken one puts it in the cx reconstruction or the encoder
// drive.  Default 1 (full data-island path).
//
// RGB / MODE ALIGNMENT (#34, 2026-09-08 -- rung-2 diff vs the 0x3A37 bare path)
// ---------------------------------------------------------------------------
// hdl-util's true_hdmi_output registers `mode` TWICE off cx (cx -> guard/
// video_data_period -> mode) but `video_data` only ONCE off `rgb` -- it relies
// on the caller pre-delaying `rgb` by one clk_pixel relative to cx (a framebuffer
// read latency, in its usual use).  pce_scandoubler hands us `rgb` ALIGNED with
// the raster position cx tracks, not one ahead, so `tmds_video_data` landed one
// clk_pixel BEFORE `tmds_mode` -- the first active pixel of every line went out
// as a control symbol and one blank pixel as video.  0x3A37's bare path
// (`mode = de?1:0`, `video_data = rgb`, both combinational into tmds_channel)
// has them aligned.  Fix: register `rgb` once on entry (`rgb_q`) so
// `tmds_video_data` lands with `tmds_mode`.  Sync-token phase is left as-is --
// 0x3A37 runs it one ahead of video and is fine on a TV (a 1-px horizontal
// shift), it is mode-vs-video that breaks TMDS decode.
//
// PACKET_ENABLE ALIGNMENT (#34, 2026-09-08 -- rung-2 diff vs source/hdmi/hdmi.sv)
// ---------------------------------------------------------------------------
// hdl-util marks each packet-slot boundary with `5'(cx + screen_width + 22) == 0`,
// which coincides with the DI period start (screen_width + 10) only when
// screen_width is a multiple of 16 -- true for every CEA mode it ships, NOT for
// our H_ACT_HI = 815.  Ported verbatim it fired packet_enable 2 ticks late,
// desyncing packet_picker's packet_type swap from packet_assembler's counter, so
// every data island went out with its header + BCH ECC computed across two
// packets => sink drops audio / HDMI lock (0xB675/0xC0EB/0x2642).  Now anchored
// to DI_PER_LO.  See the inline comment on `packet_enable` below.
//
// PACKET-BUILDER SWEEP FIX (#34, 2026-09-09 -- rung-2 diff vs NanoMig,
// docs/captures/hdmi_audio_nanomig_diff.md)
// ---------------------------------------------------------------------------
// Builds 52-54 (DI_ENABLE=1) swept audio_sample_packet + the 3 InfoFrame
// builders.  The picker FSM is byte-identical to NanoMig's working one.  The
// cause: `video_field_end` (which re-arms packet_picker's InfoFrame `*_sent`
// latches and gates the audio-sample path) is built from cx/cy, and cx/cy were
// advanced off the EXTERNAL hsync/vsync edges -- which GowinSynthesis cannot
// prove ever fire, so it treated the counters as stuck and `video_field_end` as
// never-asserted, and pruned the four builders as feeding an unreachable
// packet_type.  Build 53's "free-running cy" still gated cy on `line_start`
// (external) so it did not help; build 54's syn_preserve/syn_noprune were
// ignored by GowinSynthesis.
// FIX (this file): cx free-runs every clk_pixel over the constant LINE
// (line_start only RE-ALIGNS it); cy advances on cx's wrap (frame_start only
// re-aligns) -- exactly hdl-util hdmi.sv's shape.  Both counters are now
// provably periodic, so `video_field_end` provably strobes once per frame.
// `packet_picker.reset` (`pp_reset = reset | frame_start`) is kept as a real
// per-frame pulse (NanoMig's `vreset`), belt-and-braces over the internal
// `video_field_end` re-arm.  pcehero.sdc keeps build 52's `create_clock -name
// clk_audio` (build 54 showed dropping it cost ~3 MHz of clk_sys design-wide).
//
// UNTESTED ON HARDWARE.  Sim: sim/tb_hdmi_di.v (rung 3, #34).
//

module pce_hdmi_di #(
    parameter integer LINE        = 910,   // pce_scandoubler OLINE
    parameter integer H_ACT_LO    = 95,    // first active cx  (scandoubler H_ACT_START)
    parameter integer H_ACT_HI    = 815,   // one past last active cx  (H_ACT_START + H_ACT_W)
    parameter integer V_ACT_START = 38,    // first active output line (scandoubler V_ACT_START)
    parameter integer V_ACT_LINES = 480,   // active output lines (scandoubler V_ACT_H)
    parameter integer V_TOTAL     = 525,   // total output lines per frame.  A COMPILE-TIME
                                           // CONSTANT so `cy` provably wraps once per
                                           // frame -- see the `cy` block and #34 /
                                           // docs/captures/hdmi_audio_nanomig_diff.md sec 2b.
                                           // The real per-frame edge (`frame_start`) still
                                           // re-aligns cy, so the exact value only needs to
                                           // be >= V_ACT_START+V_ACT_LINES; 525 = 480p.
    parameter integer DI_PACKETS  = 1,     // packets alongside per line -- see budget above
    parameter integer DI_ENABLE   = 1,     // 0 = bare DVI (no guard/preamble/island;
                                           // mode collapses to video_data_period?1:0),
                                           // through the rebuilt cx + skew fix only (#34)

    // packet_picker / ACR maths.  VIDEO_RATE = the real clk_pixel frequency.
    parameter real    VIDEO_RATE  = 28_125_000.0,
    parameter integer AUDIO_RATE  = 48_000,
    parameter integer AUDIO_BIT_WIDTH = 16,
    parameter integer VIDEO_ID_CODE  = 2,          // 720x480 4:3, hint only (AVI InfoFrame)
    parameter [8*8-1:0]  VENDOR_NAME  = { "PCEHero", 8'd0 },
    parameter [8*16-1:0] PRODUCT_DESCRIPTION = { "Tang Nano 20K", 24'd0 }
) (
    input  wire        clk_pixel,
    input  wire        clk_audio,     // ~2*AUDIO_RATE square wave, from the top-level phase accumulator
    input  wire        reset,         // sync, active high -- power-on only

    // pipelined pce_scandoubler outputs (all clk_pixel, mutually aligned)
    input  wire [23:0] rgb,
    input  wire        de,
    input  wire        hsync,         // high in active, low during the pulse
    input  wire        vsync,         // high in active, low during the pulse

    // 16-bit TWO'S COMPLEMENT samples, passed through unchanged from the PSG
    // (#119, 2026-09-14: the "signed-PCM trap" sign-bit flip this comment
    // used to describe was itself the bug -- IEC 60958 linear PCM is two's
    // complement, no offset-binary conversion involved; see the #34 comment
    // block in pcehero_nano_top.v for the full correction)
    input  wire [AUDIO_BIT_WIDTH-1:0] audio_word_l,
    input  wire [AUDIO_BIT_WIDTH-1:0] audio_word_r,
    input  wire        aspect_16_9,   // 0 = 4:3 (#109)

    // to the three tmds_channel encoders (slice in the parent)
    output reg  [2:0]  tmds_mode,
    output reg  [23:0] tmds_video_data,
    output reg  [5:0]  tmds_control_data,
    output reg  [11:0] tmds_island_data,

    // #34 GAO round 19 (docs/captures/r19_plan.md): sticky, clk_pixel domain,
    // never cleared (this module's `reset` is tied 1'b0 -- power-up value
    // only, same rule as the raster/tmds regs above).  Read from
    // `header`/`sub`, packet_picker's OWN output ports and already wires in
    // THIS file -- no tap goes inside the borrowed packet_picker.sv.
    output wire          dbg_hb0_acr_seen,    // header[7:0]==8'h01 ever -- self-check
    output wire          dbg_hb0_audio_seen   // header[7:0]==8'h02 ever -- the question
);

    // ---- align the sync inputs to `de`, THEN rebuild the raster position ----
    // pce_scandoubler pipelines `de` by TWO clk_pixel from its raster counter
    // (`de_d <= in_h && in_v; de <= de_d`) but `hsync`/`vsync` by only ONE
    // (`hsync <= ~h_pulse`).  So at this module's inputs, `de` lags the sync
    // edges by one tick.  If cx is rebuilt from the raw sync edges, the video
    // guard band (keyed off cx) and the video data period (keyed off `de`) end
    // up ONE tick apart -- a control period slips between guard and video and
    // the HDMI sink loses lock (glitch / screen on-off).  Found on hardware,
    // builds 0xB675 / 0xC0EB, 2026-09-08 (#34).  Fix: register hsync/vsync once
    // so they share `de`'s phase, and derive cx/cy and the sync tokens from
    // those registered copies.
    reg        hs_q  = 1'b1, vs_q  = 1'b1;
    reg        hs_qd = 1'b1, vs_qd = 1'b1;
    reg [11:0] cx = 12'd0;
    reg [11:0] cy = 12'd0;
    reg [23:0] rgb_q = 24'd0;           // rgb re-registered to land with tmds_mode (see header)

    wire line_start  = hs_qd & ~hs_q;   // de-phase hsync 1->0  == start of line
    wire frame_start = vs_qd & ~vs_q;   // de-phase vsync 1->0  == start of frame

    always @(posedge clk_pixel) begin
        hs_q <= hsync;  hs_qd <= hs_q;
        vs_q <= vsync;  vs_qd <= vs_q;
        rgb_q <= rgb;

        if (reset) begin
            cx <= 12'd0;
            cy <= 12'd0;
        end else begin
            // cx FREE-RUNS every clk_pixel over the compile-time constant LINE.
            // line_start (external hsync edge) only RE-ALIGNS it -- catch up to 1
            // because the true position is 0 the cycle the edge is seen.  So
            // GowinSynthesis can prove cx wraps at least every LINE ticks.
            cx <= line_start     ? 12'd1 :
                  (cx == LINE-1) ? 12'd0 : (cx + 12'd1);
            // cy advances on cx's WRAP, not on the external line_start edge, so
            // Gowin can prove it cycles 0..V_TOTAL-1 (cx provably wraps).
            // frame_start (external vsync edge) only RE-ALIGNS it, in vblank --
            // the same shape hdl-util's hdmi.sv uses (cx/cy free-run, `vreset`
            // only realigns).  Builds 52-54 advanced cy on line_start instead,
            // which Gowin could not prove ever fires -> cy looked stuck at 0 ->
            // `video_field_end` looked never-asserted -> the packet_picker
            // audio-sample / InfoFrame builders were swept
            // (#34, docs/captures/hdmi_audio_nanomig_diff.md sec 2b).
            if (frame_start)
                cy <= 12'd0;
            else if (cx == LINE-1)
                cy <= (cy == V_TOTAL-1) ? 12'd0 : (cy + 12'd1);
        end
    end

    // ---- line-band gates ---------------------------------------------------
    wire this_line_active = (cy >= V_ACT_START) && (cy < V_ACT_START + V_ACT_LINES);

    // ---- video preamble + guard : the two/eight ticks before H_ACT_LO -----
    localparam integer VG_LO = H_ACT_LO - 2;    // 93
    localparam integer VP_LO = H_ACT_LO - 10;   // 85

    reg video_guard   = 1'b0;
    reg video_preamble = 1'b0;
    always @(posedge clk_pixel) begin
        if (reset) begin
            video_guard    <= 1'b0;
            video_preamble <= 1'b0;
        end else begin
            video_guard    <= (DI_ENABLE != 0) && this_line_active && (cx >= VG_LO) && (cx < H_ACT_LO);
            video_preamble <= (DI_ENABLE != 0) && this_line_active && (cx >= VP_LO) && (cx < VG_LO);
        end
    end

    // ---- data-island window : hdl-util's block, screen_width -> H_ACT_HI ---
    // max_num_packets_alongside per hdmi.sv:5.2.3.1, then clamp to DI_PACKETS.
    localparam integer MAX_PKT =
        ((LINE - H_ACT_HI) - 2 /*Vguard*/ - 8 /*Vpreamble*/ - 12 /*control*/
         - 2 /*DI guard*/ - 2 /*DI start guard*/ - 8 /*DI preamble*/) / 32;
    localparam integer N_PKT = (DI_PACKETS < MAX_PKT) ? DI_PACKETS
                             : (MAX_PKT < 0) ? 0 : MAX_PKT;

    localparam integer DI_PRE_LO  = H_ACT_HI;              // 815
    localparam integer DI_GRD_LO  = H_ACT_HI + 8;          // 823
    localparam integer DI_PER_LO  = H_ACT_HI + 10;         // 825
    localparam integer DI_PER_HI  = H_ACT_HI + 10 + N_PKT*32;
    localparam integer DI_GRD2_HI = DI_PER_HI + 2;

    wire di_inst = (DI_ENABLE != 0) && (N_PKT > 0) && (cx >= DI_PER_LO) && (cx < DI_PER_HI);
    // One pulse at the head of each 32-tick packet slot, so packet_picker swaps
    // packet_type exactly as packet_assembler's `counter` wraps to 0.  hdl-util
    // writes this as `5'(cx + screen_width + 22) == 0` -- an identity that only
    // lands on the slot boundary (cx == screen_width+10) when screen_width is a
    // multiple of 16, which every CEA mode it ships is (640/720/1280/1920).  Our
    // DI window is anchored at H_ACT_HI = 815 = 15 mod 16, so that ported
    // constant fired packet_enable at cx=827 -- TWO ticks past DI_PER_LO (825).
    // packet_picker then updated packet_type 2 pixels into every 32-pixel slot
    // while packet_assembler.counter was already at 2, so each data-island
    // packet's header/subpacket bytes -- and the BCH ECC accumulated over them --
    // were assembled across the boundary between two packets.  A compliant sink
    // sees a continuous stream of ECC-failing islands and drops audio / HDMI
    // lock (builds 0xB675/0xC0EB/0x2642, "screen flashing on/off").  Anchor the
    // modulo to DI_PER_LO directly: exact for any H_ACT_HI, and for N_PKT>1 it
    // still pulses once at the head of each 32-tick slot.  (#34, rung-2 diff vs
    // source/hdmi/hdmi.sv true_hdmi_output, 2026-09-08.)
    wire packet_enable = di_inst && (((cx - DI_PER_LO) & 12'h01f) == 12'd0);

    reg data_island_guard    = 1'b0;
    reg data_island_preamble = 1'b0;
    reg data_island_period   = 1'b0;
    always @(posedge clk_pixel) begin
        if (reset) begin
            data_island_guard    <= 1'b0;
            data_island_preamble <= 1'b0;
            data_island_period   <= 1'b0;
        end else begin
            data_island_guard    <= (DI_ENABLE != 0) && (N_PKT > 0) &&
                (( (cx >= DI_GRD_LO)  && (cx < DI_PER_LO) ) ||
                 ( (cx >= DI_PER_HI)  && (cx < DI_GRD2_HI) ));
            data_island_preamble <= (DI_ENABLE != 0) && (N_PKT > 0) && (cx >= DI_PRE_LO) && (cx < DI_GRD_LO);
            data_island_period   <= di_inst;
        end
    end

    // ---- video data period : the scandoubler's own `de`, already aligned ---
    reg video_data_period = 1'b0;
    always @(posedge clk_pixel)
        video_data_period <= reset ? 1'b0 : de;

    // ---- packet path : STOCK hdl-util/hdmi --------------------------------
    wire video_field_end = (cx == H_ACT_HI - 1) &&
                           (cy == V_ACT_START + V_ACT_LINES - 1);

    // packet_picker.reset wants a REAL once-per-frame pulse (hdl-util drives it
    // from `vreset`).  Tied to a constant it lets GowinSynthesis fold the three
    // `*_sent` latches to constant-1 and prune the InfoFrame builders, and --
    // with `video_field_end` also unprovable in the old cy form -- prune
    // audio_sample_packet too (#34, hdmi_audio_nanomig_diff.md sec 2a).  The
    // module `reset` input stays power-on-only for the raster/tmds regs above;
    // only the packet FSM gets the per-frame re-arm.
    wire pp_reset = reset | frame_start;

    wire [AUDIO_BIT_WIDTH-1:0] audio_sample_word [1:0];
    assign audio_sample_word[0] = audio_word_l;
    assign audio_sample_word[1] = audio_word_r;

    wire [23:0] header;
    wire [55:0] sub [3:0];
    wire [4:0]  packet_pixel_counter;
    wire [8:0]  packet_data;

    packet_picker #(
        .VIDEO_ID_CODE   (VIDEO_ID_CODE),
        .VIDEO_RATE      (VIDEO_RATE),
        .IT_CONTENT      (1'b1),
        .AUDIO_RATE      (AUDIO_RATE),
        .AUDIO_BIT_WIDTH (AUDIO_BIT_WIDTH),
        .VENDOR_NAME     (VENDOR_NAME),
        .PRODUCT_DESCRIPTION (PRODUCT_DESCRIPTION),
        .SOURCE_DEVICE_INFORMATION (8'h00)
    ) packet_picker (
        .clk_pixel           (clk_pixel),
        .clk_audio           (clk_audio),
        .reset               (pp_reset),
        .video_field_end     (video_field_end),
        .packet_enable       (packet_enable),
        .packet_pixel_counter(packet_pixel_counter),
        .audio_sample_word   (audio_sample_word),
        .aspect_16_9         (aspect_16_9),
        .header              (header),
        .sub                 (sub)
    );

    // #34 GAO round 19: HB0 (header[7:0]) is the HDMI packet-type byte --
    // 8'h01 = Audio Clock Regeneration (build 58 already proved this class
    // reachable in synthesis; here it is the "did the tap/capture chain
    // itself work" self-check), 8'h02 = Audio Sample Packet, the swept
    // target (docs/PLAN.md #34, six builds 53-59 exhausted every RTL/synth
    // theory reachable by reading the RTL -- this is the one thing left that
    // only hardware can answer: does `sample_buffer_ready`'s real PSG data/
    // CDC chain, entirely internal to packet_picker.sv, ever actually fire).
    reg dbg_hb0_acr_seen_r   = 1'b0;
    reg dbg_hb0_audio_seen_r = 1'b0;
    always @(posedge clk_pixel) begin
        if (header[7:0] == 8'h01) dbg_hb0_acr_seen_r   <= 1'b1;
        if (header[7:0] == 8'h02) dbg_hb0_audio_seen_r <= 1'b1;
    end
    assign dbg_hb0_acr_seen   = dbg_hb0_acr_seen_r;
    assign dbg_hb0_audio_seen = dbg_hb0_audio_seen_r;

    packet_assembler packet_assembler (
        .clk_pixel         (clk_pixel),
        .reset             (reset),
        .data_island_period(data_island_period),
        .header            (header),
        .sub               (sub),
        .packet_data       (packet_data),
        .counter           (packet_pixel_counter)
    );

    // ---- mode + data mux : hdl-util true_hdmi_output, verbatim shape ------
    always @(posedge clk_pixel) begin
        if (reset) begin
            tmds_mode         <= 3'd2;
            tmds_video_data   <= 24'd0;
            tmds_control_data <= 6'd0;
            tmds_island_data  <= 12'd0;
        end else begin
            tmds_mode <= data_island_guard    ? 3'd4 :
                         data_island_period   ? 3'd3 :
                         video_guard          ? 3'd2 :
                         video_data_period    ? 3'd1 : 3'd0;
            tmds_video_data <= rgb_q;   // re-registered on entry -> lands with tmds_mode (#34)
            tmds_control_data <= { {1'b0, data_island_preamble},
                                   {1'b0, video_preamble || data_island_preamble},
                                   {vs_q, hs_q} };  // ctrl3,ctrl2, ctrl1,ctrl0, vsync,hsync
            tmds_island_data[11:4] <= packet_data[8:1];
            tmds_island_data[3]    <= (cx != 0);
            tmds_island_data[2]    <= packet_data[0];
            tmds_island_data[1:0]  <= {vs_q, hs_q};
        end
    end

endmodule
