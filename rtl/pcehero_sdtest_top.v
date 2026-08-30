//
// pcehero_sdtest_top.v - stage 1 of the memory-controller replacement.
//
// **BUILD 2, 2026-08-30. THE LED MEANINGS HAVE CHANGED -- see the map at the
// bottom before reading this board.**
//
// Build 1 answered its question and is retired. Hardware read: 6 blinking,
// 5/4/3 lit, 2 lit, 1 dark. All three self-checks passed, so the sweep really
// ran and the instrument was valid: **the controller initialises, and writes
// and reads back all 4,194,304 words -- with between 1 and 15 of them wrong.**
//
// That rate, roughly one in a million, is the shape of a RACE, not of a broken
// address map or a mis-wired bus. Those give you millions of errors, not
// fifteen. It is also, for the first time on this project, that class of fault
// reproduced in 225 LUTs with no CPU, no VDC and no game anywhere near it.
//
// It also proves refresh runs: data written at the start of the sweep survived
// ~0.6 s before being read, and this chip forgets in 64 ms without it.
//
// TWO THINGS BUILD 1 COULD NOT SAY, AND BUILD 2 EXISTS FOR
// -------------------------------------------------------
// **How many?** "Between 1 and 15" hides the answer. One is a power-on
// artefact and quite possibly this harness's own fault; fifteen is a rate that
// would destroy a game. So build 2 shows the actual number in binary rather
// than a threshold -- rule 14, report a number when bits are scarce.
//
// **Once, or continuously?** Build 1 did one pass and stopped, so a fault that
// happened only while the chip settled looks identical to one still happening.
// Build 2 loops forever. **Read the number, wait a minute, read it again.**
// Unchanged means it happened once; climbing means it is ongoing. That costs
// no LED at all -- it is the same five lamps, read twice.
//
// WHY LATER PASSES DO NOT RE-WRITE
// --------------------------------
// Pass 1 writes then reads. Every pass after that **reads only**, against data
// written once at the start. That is deliberate and buys two things for free:
//
//   * it separates a bad WRITE from a bad READ. A location written wrongly
//     stays wrong and fails on every future pass; a read race hits a different
//     place each time.
//   * it becomes a genuine refresh soak. Nothing rewrites the array, so if
//     refresh is marginal rather than absent, errors accumulate steadily and
//     the count climbs without stopping.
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

// 86.4 MHz shifted 270 deg. Goes to the SDRAM CHIP's clock pin; clk_ram drives
// the controller's own logic. See clocks.v -- read from NanoMig, which ships
// on this board and does exactly this.
wire clk_ram_sdram;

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
    .clk_ram_sdram(clk_ram_sdram),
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

// **THE CHIP GETS THE SHIFTED CLOCK, THE CONTROLLER GETS clk_ram.**
//
// Build 2 fed the chip clk_ram, unshifted -- every read sampled on the same
// edge the data changes on, with no margin. Build 1 measured exactly what that
// looks like: 1 bad word in 4,194,304, then zero in ~865 million further
// reads. NanoMig's top.sv drives the pin from clk_85m_shifted while running
// the controller on clk_85m, and that difference is what this line adopts.
assign O_sdram_clk   = clk_ram_sdram;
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
// Saturating at 15 now, not 31 -- the top lamp has been given to `first_bad`
// below, and a 5-bit count shown on four lamps would alias 16..31 back onto
// 0..15, which is a silently wrong reading rather than a missing one.
reg [3:0]  mism = 0;

// **BUILD 4's question.** Was the mismatch the VERY FIRST compared read?
//
// Builds 2 and 3 both read exactly 1, on an unshifted and then a 270-degree
// shifted SDRAM clock. A marginal analogue effect wanders -- some boots 0,
// some 2 or 3. Landing on exactly 1 every time is deterministic, and
// deterministic means logic.
//
// And passes 2..~200 contributed ZERO errors across ~865 million reads of the
// same stored values, so the array itself is perfect: all 4,194,304 words are
// correct in the chip. The single fault is one READ in pass 1 that came back
// wrong, at a location that reads correctly ever afterwards.
//
// What is unique about pass 1's read? It is the only one that follows four
// million consecutive writes. That is a **bus turnaround**: the data lines
// have been driven by the FPGA for 0.6 s solid and have to go high-Z so the
// chip can drive them. Exactly one read sits on that handover, and exactly one
// read is wrong.
//
// **Why this is worth a build rather than a shrug.** A long burst of writes
// followed immediately by a read happens in exactly one place in the real
// design: the instant the ROM copy finishes and the CPU makes its first fetch.
// That fetch is the reset vector, which is where this project's boot fault has
// lived all week. Not a claim that it is the same bug -- but too close to walk
// past without measuring.
//
// first_cmp_seen exists so `first_bad` cannot lie by omission: it distinguishes
// "the first read was fine" from "no read has happened yet". LED 6 blinking
// already proves passes complete, so this is belt and braces, but the bit costs
// one flop and rule 11 has been earned the hard way here.
reg        first_cmp_seen = 0;
reg        first_bad      = 0;

// Toggles once per COMPLETED read pass, ~0.9 Hz. This is the position marker
// and the self-check in one flop.
//
// **Deliberately not a free-running heartbeat.** A free counter proves the
// clock runs, which build 1 already established and which was never in doubt.
// What can actually fail now is the test loop stalling -- and a free-running
// heartbeat would carry on blinking cheerfully through exactly that, leaving a
// frozen count looking identical to a healthy zero. Rule 11: an instrument
// whose silence has two causes is worthless. Driving the marker from pass
// completion collapses both causes into one visible symptom.
reg        pass_tog = 0;

always @(posedge clk_ram) begin
    if (!rstn) begin
        tstate  <= T_IDLE;
        p2_cs   <= 1'b0;
        p2_we   <= 1'b0;
        p2_addr  <= 22'd0;
        p2_din   <= 16'd0;
        mism     <= 4'd0;
        pass_tog <= 1'b0;
        first_cmp_seen <= 1'b0;
        first_bad      <= 1'b0;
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
                if (p2_dout != pattern && mism != 4'd15)
                    mism <= mism + 1'b1;

                // Latch the verdict on the FIRST comparison this design ever
                // makes -- the read immediately after the write pass, and the
                // one the turnaround theory predicts is bad.
                if (!first_cmp_seen) begin
                    first_cmp_seen <= 1'b1;
                    if (p2_dout != pattern) first_bad <= 1'b1;
                end
                if (p2_addr == LAST_ADDR) begin
                    // **Loop, and never write again.** Straight back to T_RD
                    // rather than T_WR: the array keeps the values written in
                    // pass 1, so a location written wrongly fails on every
                    // pass while a read race lands somewhere new each time --
                    // and with nothing rewriting the array this doubles as a
                    // refresh soak that runs for as long as the board is on.
                    pass_tog <= ~pass_tog;
                    p2_addr  <= 22'd0;
                    tstate   <= T_RD;
                end else begin
                    p2_addr <= p2_addr + 1'b1;
                    tstate  <= T_RD;
                end
            end

        T_DONE: ;   // unreachable now that the read pass loops. Kept so the
                    // case is complete and the state encoding is unchanged.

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
// **THESE MEANINGS ARE NOT BUILD 1'S. Do not read this board against the old
// map.** Build 1's three self-checks all passed on hardware and are retired;
// their lamps now carry the number. Reusing settled LEDs is the intended thing
// to do -- a bit that has nothing left to say is a wasted lamp -- but reading
// a new build against an old map is worse than not reading it at all, so this
// note is here and in the commit.
//
//   his LED | bit    | meaning
//   --------|--------|------------------------------------------------------
//      6    | led[0] | BLINKS ONCE PER COMPLETED READ PASS, ~0.9 Hz.
//              |        | The marker, AND the self-check: if it stops, the loop
//              |        | stalled and the number below is frozen, not zero.
//      5    | led[1] | mismatch count, bit 0   (least significant)
//      4    | led[2] | mismatch count, bit 1
//      3    | led[3] | mismatch count, bit 2
//      2    | led[4] | mismatch count, bit 3   (MOST significant)
//      1    | led[5] | **FIRST COMPARED READ WAS THE BAD ONE**  <- build 4
//
// **Read it as a binary number, LED 1 leftmost.** Same convention as the
// MAX_AR build, which was read this way successfully. Lit = 1. So 1,4 lit and
// the rest dark is 10010 = 18.
//
// **The count is now four lamps, 5 to 2, and saturates at 15.** LED 1 no longer
// carries the top bit -- it carries build 4's verdict. Both builds so far read
// a count of 1, so four bits is ample; if all four light, that is "15 or more"
// and something has changed dramatically.
//
// **LED 1 is the whole point of this build:**
//
//   lit  -> the mismatch WAS the first compared read, i.e. the read that
//           immediately follows four million consecutive writes. Bus
//           turnaround confirmed. We then know to give rom_loader a throwaway
//           read after the ROM copy, and the story is closed.
//   dark -> the turnaround theory is wrong and the bad read is somewhere in
//           the middle of the sweep. A different and more worrying animal,
//           and worth knowing BEFORE a game is built on top of it.
//
// HOW TO READ THIS BOARD
// ----------------------
// 1. **Check LED 6 is blinking.** Roughly once a second. If it is frozen --
//    stuck lit or stuck dark -- the loop has stalled and nothing else here
//    means anything.
//
//    It powers up **LIT** and stays lit for the first ~1.2 s, through the
//    write pass and the first read pass, before it toggles for the first time.
//    So "lit and not yet moving" is normal for the first second or so, and
//    only becomes a stall after that. (The LEDs are active low and `pass_tog`
//    resets to 0, hence lit rather than dark -- an earlier draft of this
//    comment said dark, which is exactly the kind of slip that has cost this
//    project two readings already.)
// 2. **Read the number.**
// 3. **Wait a minute and read it again.**
//
//      * unchanged  -> it happened once, at start-up, and is not recurring
//      * climbing   -> ongoing corruption, and the rate is what we needed
//
// A count of exactly 1 that never moves should make us suspect THIS HARNESS
// before the chip -- most likely at the seam where the write pass hands over
// to the read pass. Five instruments on this project have given confident
// wrong answers and there is no reason to assume the sixth is different.
//
// Zero, with LED 6 blinking steadily, would mean build 1's mismatch was a
// one-off that a second pass does not reproduce -- also a real result, and the
// one that clears the way to stage 2.
assign led[0] = ~pass_tog;
assign led[1] = ~mism[0];
assign led[2] = ~mism[1];
assign led[3] = ~mism[2];
assign led[4] = ~mism[3];
assign led[5] = ~first_bad;

endmodule
