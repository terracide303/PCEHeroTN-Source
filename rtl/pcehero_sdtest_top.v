//
// pcehero_sdtest_top.v - stage 1 of the memory-controller replacement.
//
// **This build contains no PC Engine at all.** No CPU, no VDC, no HDMI, no
// flash. It is a memory test and nothing else: write a known pattern across
// the whole 8 MB SDRAM through NanoMig's controller, read it all back, and
// compare.
//
// WHY THIS EXISTS AS ITS OWN BUILD
// --------------------------------
// `docs/BUILD_NOTES.md` 2026-08-25 concluded that `memory_ctrl.v` + `pce_slots.v`
// are "wrong in principle, not in detail" and that NanoMig's controller is the
// design this project should have had. Replacing them is right -- but doing it
// in one build would swap a machine that works on 50% of boots for one that has
// never run at all, with every symptom ambiguous between "the new controller is
// wrong" and "the wiring to it is wrong".
//
// That is rule 16, one variable per build, and rule 0, verify what you just
// enabled before building on it. Phase 1 of this project was staged exactly
// this way -- 1.1 HDMI alone, then 1.2 the VDC, then 1.3 VRAM, then 1.4 the ROM
// -- and each stage ended with something unambiguous. This is the same shape.
//
// So: prove the controller in isolation first. If this build reports a clean
// sweep of 8 MB, every later failure is in our adaptation, not in the
// controller, and that is a search space worth an order of magnitude.
//
// WHAT IT PROVES, AND WHAT IT DOES NOT
// ------------------------------------
// PROVES: the controller initialises on this board; the address mapping we
// chose reaches all four banks and every row; writes land; reads return what
// was written; refresh holds data across a full sweep (~0.6 s per pass, far
// longer than the 64 ms retention limit, so a broken refresh cannot pass).
//
// DOES NOT PROVE: anything about the chipset port, about sync alignment to the
// VDC, or about two ports competing. Those arrive in stages 2 and 3. Written
// down here per rule 15, at the time the harness is built, so a clean result
// is not later reported as more than it is.
//
// THE PATTERN IS ADDRESS-DERIVED, DELIBERATELY
// --------------------------------------------
// A constant pattern passes against a chip that returns the same stuck value
// everywhere, and passes against an address decoder that aliases every row onto
// one. Mixing the high address bits into the data makes both of those fail.
// (The X68000 measurements hit the same trap from the other direction: constant
// stubs let the optimiser fold away the logic being measured.)
//

module pcehero_sdtest_top (
    input  wire ex_clk_27m,

    output wire [5:0] led,

    // Magic port names -- the GW2AR has the SDRAM in package and Gowin infers
    // the connection from these, so there are no .cst entries for them.
    output wire        O_sdram_clk,
    output wire        O_sdram_cke,
    output wire        O_sdram_cs_n,
    output wire        O_sdram_cas_n,
    output wire        O_sdram_ras_n,
    output wire        O_sdram_wen_n,
    inout  wire [31:0] IO_sdram_dq,
    output wire [10:0] O_sdram_addr,
    output wire [1:0]  O_sdram_ba,
    output wire [3:0]  O_sdram_dqm
);

// ---------------------------------------------------------------------------
// Clocks. Same PLL as every other build, so the SDRAM sees the 86.4 MHz it
// will see in the real design. Testing at a different rate would prove nothing
// about the one that matters.
wire clk_sys, clk_ram, clk_pixel, clk_pixel_x5, pll_locked;

// **Instance name is load-bearing.** pcehero.sdc addresses the PLL as
// `clocks_inst/rpll_inst/CLKOUT`; rename this and every generated-clock
// constraint silently stops matching, so the tool analyses the design with no
// clock definitions at all and reports timing that means nothing.
clocks clocks_inst (
    .clkin_27m   (ex_clk_27m),
    .clk_sys     (clk_sys),
    .clk_ram     (clk_ram),
    .clk_pixel   (clk_pixel),
    .clk_pixel_x5(clk_pixel_x5),
    .locked      (pll_locked)
);

// Power-on reset, released well after the PLL locks. Gating reset on
// `pll_locked` directly was a real bug on this project -- it restarted the
// design -- so this is a plain counter, as the working builds use.
reg [17:0] rst_cnt = 0;
always @(posedge clk_ram) if (!rst_cnt[17]) rst_cnt <= rst_cnt + 1'b1;
wire rstn = rst_cnt[17];

// ---------------------------------------------------------------------------
// SYNC.
//
// **The whole point of this controller.** It does not take phase corners; it
// takes one pulse and derives its own fixed schedule. A memory cycle is 9
// clocks of clk_ram, and STATE_RAS stretches until the next sync, so the sync
// period must be at least 9 clocks or pulses are simply missed (throughput
// halves -- it does not break, which is a far better failure mode than the one
// we have now).
//
// In the real design sync will come from VIDEO_CE so the VDC's transient
// address lands inside the window. Here there is no VDC, so it is a free
// running divider at 86.4/12 = 7.2 MHz -- deliberately the same rate as the
// 7.16 MHz dot clock R-Type II selects, so the test exercises the timing the
// real design will actually run at.
reg [3:0] syncdiv = 0;
reg       sync    = 0;
always @(posedge clk_ram) begin
    if (!rstn) begin
        syncdiv <= 0;
        sync    <= 1'b0;
    end else if (syncdiv == 4'd11) begin
        syncdiv <= 0;
        sync    <= 1'b1;
    end else begin
        syncdiv <= syncdiv + 1'b1;
        sync    <= 1'b0;
    end
end

// ---------------------------------------------------------------------------
// The controller.
//
// TN20k parameters, from sdram.sv's own header, Example 1:
//   32 data, 4 dqm, 11 RAS, 2 bank, 8 CAS -> 2^(11+2+8)*(32/8) = 8 MB
//   address map: BA:21..20  RAS:19..9  CAS:8..1  data mux: 0
//
// So `addr` is a 22-bit WORD address of 16-bit words, and addr[0] selects which
// half of the 32-bit bus. 4,194,304 words = 8 MB.
//
// SYNC_CLOCK_SPEED feeds only the refresh divider: refreshcnt counts sync
// pulses, and one refresh is due every 7500 ns. Set it to the SLOWEST dot clock
// the PC Engine can select (5.37 MHz) rather than the nominal one, because
// under-estimating the sync rate makes refresh happen MORE often than needed,
// which is safe, while over-estimating makes it happen less often, which loses
// data. Refresh has already been silently off once on this project.
wire        sd_cke, sd_cs, sd_we, sd_ras, sd_cas;
wire [10:0] sd_addr;
wire [3:0]  sd_dqm;
wire [1:0]  sd_ba;
wire        ram_ready;

reg  [21:0] p2_addr;
reg  [15:0] p2_din;
wire [15:0] p2_dout;
reg         p2_cs, p2_we;
wire        p2_ack;

sdram #(
    .DATA_WIDTH       (32),
    .RAS_WIDTH        (11),
    .CAS_WIDTH        (8),
    .RAM_CLOCK_SPEED  (86_400_000),
    .SYNC_CLOCK_SPEED (5_370_000),
    .CHIP48_BURST     (0),
    .SYNC_DELAY       (4)
) ram (
    .clk       (clk_ram),
    .reset_n   (rstn),
    .ready     (ram_ready),

    .sd_data   (IO_sdram_dq),
    .sd_addr   (sd_addr),
    .sd_dqm    (sd_dqm),
    .sd_ba     (sd_ba),
    .sd_cke    (sd_cke),
    .sd_cs     (sd_cs),
    .sd_we     (sd_we),
    .sd_ras    (sd_ras),
    .sd_cas    (sd_cas),

    .sync      (sync),
    .refresh   (1'b0),          // no chipset here to request one

    // chipset port -- unused in stage 1, tied off.
    .din       (16'd0),
    .dout      (),
    .dout48    (),
    .addr      (22'd0),
    .ds        (2'b11),         // DQM is active HIGH: 11 = both bytes masked
    .cs        (1'b0),
    .we        (1'b0),
    .ack       (),

    // cpu port -- the test engine drives this one.
    .p2_din    (p2_din),
    .p2_dout   (p2_dout),
    .p2_dout48 (),
    .p2_addr   ({1'b0, p2_addr}),
    .p2_ds     (2'b00),         // 0 = write this byte. Both bytes, always.
    .p2_cs     (p2_cs),
    .p2_we     (p2_we),
    .p2_ack    (p2_ack)
);

assign O_sdram_clk   = clk_ram;
assign O_sdram_cke   = sd_cke;
assign O_sdram_cs_n  = sd_cs;
assign O_sdram_ras_n = sd_ras;
assign O_sdram_cas_n = sd_cas;
assign O_sdram_wen_n = sd_we;
assign O_sdram_addr  = sd_addr;
assign O_sdram_ba    = sd_ba;
assign O_sdram_dqm   = sd_dqm;

// ---------------------------------------------------------------------------
// The test engine.
//
// `p2_ack` TOGGLES; it is not a level. So an edge detector, not a comparison
// against 1. Reading it as a level would hang on the first access, and would
// look exactly like a dead controller.
reg ack_d = 0;
always @(posedge clk_ram) ack_d <= p2_ack;
wire ack_edge = (p2_ack != ack_d);

// Address-derived, with the top bits folded in so row/bank aliasing cannot
// pass. See the header.
wire [15:0] pattern = p2_addr[15:0] ^ {p2_addr[21:16], 10'b0} ^ 16'hA5A5;

localparam LAST_ADDR = 22'h3FFFFF;   // all 4,194,304 words = the whole 8 MB

localparam T_IDLE  = 3'd0,
           T_WR    = 3'd1,
           T_WRACK = 3'd2,
           T_RD    = 3'd3,
           T_RDACK = 3'd4,
           T_DONE  = 3'd5;

reg [2:0]  tstate = T_IDLE;
reg        wr_done = 0, rd_done = 0;
reg [4:0]  mism = 0;             // saturating -- a count, not a flag (rule 14)

always @(posedge clk_ram) begin
    if (!rstn) begin
        tstate  <= T_IDLE;
        p2_cs   <= 1'b0;
        p2_we   <= 1'b0;
        p2_addr <= 22'd0;
        p2_din  <= 16'd0;
        wr_done <= 1'b0;
        rd_done <= 1'b0;
        mism    <= 5'd0;
    end else begin
        case (tstate)

        T_IDLE:
            // Nothing may be issued before the controller says it is ready.
            // Starting early is not a hypothetical: the ROM copy once ran
            // entirely before SDRAM init and all 262144 writes were discarded,
            // silently, while every other indicator stayed healthy.
            if (ram_ready) begin
                p2_addr <= 22'd0;
                tstate  <= T_WR;
            end

        T_WR: begin
            p2_din <= pattern;
            p2_we  <= 1'b1;
            p2_cs  <= 1'b1;
            tstate <= T_WRACK;
        end

        T_WRACK:
            if (ack_edge) begin
                // Drop cs before the controller returns to STATE_RAS, or it
                // latches this same address again and issues a second access.
                p2_cs <= 1'b0;
                if (p2_addr == LAST_ADDR) begin
                    wr_done <= 1'b1;
                    p2_addr <= 22'd0;
                    tstate  <= T_RD;
                end else begin
                    p2_addr <= p2_addr + 1'b1;
                    tstate  <= T_WR;
                end
            end

        T_RD: begin
            p2_we  <= 1'b0;
            p2_cs  <= 1'b1;
            tstate <= T_RDACK;
        end

        T_RDACK:
            if (ack_edge) begin
                p2_cs <= 1'b0;
                if (p2_dout != pattern && mism != 5'd31)
                    mism <= mism + 1'b1;
                if (p2_addr == LAST_ADDR) begin
                    rd_done <= 1'b1;
                    tstate  <= T_DONE;
                end else begin
                    p2_addr <= p2_addr + 1'b1;
                    tstate  <= T_RD;
                end
            end

        T_DONE: ;   // hold. Every LED is a level; nothing to keep running.

        default: tstate <= T_IDLE;

        endcase
    end
end

// ---------------------------------------------------------------------------
// LEDs. Active low: lit = true.
//
// Numbering is Dennis's, counting from the USB-C connector, which is the
// reverse of led[]. His LED 6 is led[0]. Position confusion has cost this
// project time twice, so exactly one LED blinks as the marker.
//
//   his LED | bit    | meaning
//   --------|--------|------------------------------------------------------
//      6    | led[0] | HEARTBEAT ~1.3 Hz -- the marker, and proof of life
//      5    | led[1] | controller reported READY          <- self-check A
//      4    | led[2] | write pass finished, all 8 MB      <- self-check B
//      3    | led[3] | read pass finished, all 8 MB       <- self-check C
//      2    | led[4] | ANY mismatch                       <- the measurement
//      1    | led[5] | 16 or more mismatches              <- magnitude
//
// **Read 5, 4 and 3 first.** All three must be lit before LED 2 means
// anything: a dark LED 2 with a dark LED 3 is "the test never finished", not
// "the memory is good". That is rule 11 -- an instrument whose silence has two
// causes is worthless.
//
// SUCCESS LOOKS LIKE: 6 blinking, 5 lit, 4 lit, 3 lit, 2 dark, 1 dark.
// Takes roughly 1.5 s from power-on -- two full sweeps of 4.2 M words at one
// access per 139 ns sync -- so give it a couple of seconds before reading.
//
// A LIT LED 2 IS ALSO A GOOD OUTCOME. It means the controller is reachable and
// something specific is wrong with the mapping, which is a far better position
// than the ambiguity we have now.
reg [24:0] heartbeat = 0;
always @(posedge clk_sys) heartbeat <= heartbeat + 1'b1;

assign led[0] = ~heartbeat[24];
assign led[1] = ~ram_ready;
assign led[2] = ~wr_done;
assign led[3] = ~rd_done;
assign led[4] = ~(mism != 5'd0);
assign led[5] = ~(mism >= 5'd16);

endmodule
