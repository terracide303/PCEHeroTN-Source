//
// pcehero_sdtest2_top.v - #112 implementation-order step 2: hardware soak
// test for the new bank-interleaved SDRAM engine (rtl/pce_sdram_bank2.v).
//
// Same job as pcehero_sdtest_top.v (build 1-4, 2026-08-30): write a known,
// address-derived pattern, read it back forever, count mismatches on real
// silicon. Same harness shape, deliberately -- that harness already answered
// "does the reset/write/read/refresh sequence work on this chip", so nothing
// about its shape needs re-proving. **What is new here** is the engine under
// test and, for the first time, TWO INDEPENDENT client state machines driving
// TWO SDRAM BANKS CONCURRENTLY -- ROM's bank (0) and WRAM's bank (1), each
// with its own write-then-loop-read FSM, running with no coordination between
// them. That is the actual shape of #111/#112's problem (ROM and WRAM
// competing for the controller) and the thing sim (sim/tb_bank2.v's
// concurrent phase) already measured clean in a behavioural model with no
// tRC/tRCD timing (docs/captures/bank_interleave_spec.md S6's stated caveat).
// This build is what that caveat says is still needed: does BANK_DELAY=10 /
// BANK_WRITE_DELAY=12 hold on the real chip.
//
// **This build contains no PC Engine at all** -- same as its predecessor.
// No CPU, no VDC, no HDMI, no flash. Ticket #112's own gate 1 is this build
// soaking clean for at least as long as the standing 865-million-read-pass
// bar pcehero_sdtest_top.v (build 4) already cleared.
//
// WHY A SEPARATE TOP, NOT AN EDIT TO pcehero_sdtest_top.v
// ---------------------------------------------------------------------------
// Rule 16, one variable per build. pcehero_sdtest_top.v proved
// source/nanomig/sdram.sv (the OLD serial engine) clean; keeping it untouched
// keeps that result available as a fallback/reference build rather than
// overwriting it with the new engine's result under the same name.
//
// WHY NOT ALSO RE-SIMULATE THIS EXACT TOP BEFORE FLASHING
// ---------------------------------------------------------------------------
// pce_sdram_bank2.v itself is already sim-proven against randomised
// concurrent adversarial traffic, worse than anything this deterministic
// sweep can produce (sim/tb_bank2.v, PASS, negative control confirmed live).
// What's new in THIS file is wiring, not scheduling logic: two copies of the
// exact FSM shape pcehero_sdtest_top.v already proved on hardware across
// builds 1-4 (write full range, then loop-read forever, toggle-ack edge
// detect, address-folded pattern). The thing this build exists to answer --
// whether BANK_DELAY/BANK_WRITE_DELAY hold at real tRC/tRCD -- is exactly the
// class of question the gate reserves for hardware (sim/sdram_model.v is
// behavioural and provably cannot answer it, S6). Simulating the wiring
// again would re-prove what's already proven and skip past the one thing
// only hardware can say.
//
// TWO CLIENTS, TWO INDEPENDENT HEARTBEATS -- WHY NOT ONE
// ---------------------------------------------------------------------------
// A single combined heartbeat (toggling whenever EITHER client completes a
// pass) would keep blinking if only one of the two engines stalled -- exactly
// the silence-with-two-causes trap rule 11 warns about, and exactly the
// failure this build is most likely to expose if BANK_DELAY is too short for
// one bank under the other bank's concurrent pressure. Two lamps, two
// independent proofs of life, at the cost of coarser mismatch counts (2 bits
// per client instead of 4) -- see the LED map at the bottom.
//
// THE PATTERN IS ADDRESS-DERIVED AND CLIENT-DISTINGUISHED
// ---------------------------------------------------------------------------
// Same reasoning as the original build's header: a constant pattern cannot
// catch a stuck-at chip or an address decoder that aliases every row onto
// one. Folding the 19-bit per-bank address into all 32 bits catches both.
// The two clients additionally XOR a DIFFERENT constant (A5A5A5A5 vs
// 5A5A5A5A) so that if the bank-select wiring is wrong and a read from one
// client's bank is silently answered by the other's, the mismatch is
// guaranteed to be visible rather than accidentally passing.
//
// GAO ROUND 22 TAPS (#112 gate 1, 2026-09-16) -- ADDED, ENGINE UNCHANGED
// ---------------------------------------------------------------------------
// Rounds 20/21 cleared four named row sources by direct measurement (client
// address genuinely sweeps and isn't the frozen value; neither refresh
// counter ever equals it either) and this session's rung-2/3 work (diff vs
// sdram_amr.sv, a targeted sim on the exact hardware traffic shape) cleared
// the CAS_WIDTH/RAS_WIDTH slice math and the scheduling logic as simulated.
// What neither round has ever tapped is the per-bank request latch itself
// (bank_row0/bank_row1/bank_rfsh0/bank_rfsh1, rtl/pce_sdram_bank2.v:281-323)
// -- the ONE stage between refresh_addr_rom/wram (round 21, before it) and
// sd_addr (round 20, after it). The claim that the row and its refresh-vs-
// client tag "cannot desync" there is an RTL read, never independently
// measured on real silicon. New taps: dbg_bank_row0/1, dbg_bank_rfsh0/1.
//
// GAO ROUND 20 TAPS (#112 gate 1, 2026-09-15) -- ADDED, ENGINE UNCHANGED
// ---------------------------------------------------------------------------
// The BANK_WRITE_DELAY 12 and 28 soaks both came back corrupted, identically
// (docs/SDRAM_PORT.md, 2026-09-15) -- falsifying that parameter as the sole
// cause and ruling out the LED trap. Next instrument is GAO, not a third
// guessed number (CLAUDE.md). This top now also carries: a standalone
// mismatch-detected pulse per channel (mismatch_pulse_rom/wram, the same
// condition mism_rom/wram already use, pulled out so GAO can trigger on the
// event); and debug mirrors of pce_sdram_bank2.v's internal command/pipeline/
// refresh state (dbg_sd_cmd, dbg_ras1_port, dbg_cas1_port, dbg_bankbusy0/1,
// dbg_need_refresh_*, dbg_force_refresh_*). All purely combinational reads of
// existing signals -- no change to any state, FSM, or timing path already
// proven by sim/tb_bank2.v or the two hardware soaks. Full plan, signal list
// and Dennis procedure: docs/captures/r20_plan.md.
//

module pcehero_sdtest2_top (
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
    output wire [3:0]  O_sdram_dqm,

    // GAO round 20 keep-sink (#112 gate 1, 2026-09-15) -- see the gao_keep_ctr
    // block below. Not read by anything; its only job is being a real,
    // provably-non-constant top-level output so gowinsynthesis can't prune
    // whatever feeds it. pcehero_sdtest.cst pin 27 (silk "LCD_B7" / IOB8A) --
    // one of the board's 34 free header IOs (Sipeed datasheet v1.3 pinout),
    // unused by anything in this project, not a flash/BL616/WS2812/SD/clock
    // net (tang-nano-20k-debug-hazards).
    output wire        gao_keep_pin
);

// ---------------------------------------------------------------------------
// Clocks. Same PLL as build_rom.tcl and every golden build -- clk_ram 86.4
// MHz, clk_sys 43.2 MHz (rtl/clocks.v, unmodified/protected). Testing at a
// different rate would prove nothing about the one that matters, and
// pce_sdram_bank2.v's BANK_DELAY=10 is hardware-proven specifically at this
// rate (docs/captures/bank_interleave_spec.md S2).
wire clk_sys, clk_ram, clk_pixel, clk_pixel_x5, pll_locked;
wire clk_ram_sdram;

clocks clocks_inst (
    .clkin_27m   (ex_clk_27m),
    .clk_sys     (clk_sys),
    .clk_ram     (clk_ram),
    .clk_pixel   (clk_pixel),
    .clk_pixel_x5(clk_pixel_x5),
    .clk_ram_sdram(clk_ram_sdram),
    .locked      (pll_locked)
);

reg [17:0] rst_cnt = 0;
always @(posedge clk_ram) if (!rst_cnt[17]) rst_cnt <= rst_cnt + 1'b1;
wire rstn = rst_cnt[17];

// ---------------------------------------------------------------------------
// The engine under test.
wire        sd_cke, sd_cs, sd_we, sd_ras, sd_cas;
wire [10:0] sd_addr;
wire [3:0]  sd_dqm;
wire [1:0]  sd_ba;
wire        ram_ready;

reg  [18:0] rom_addr,  wram_addr;
reg  [31:0] rom_din,   wram_din;
wire [31:0] rom_dout,  wram_dout;
reg         rom_req,   wram_req;
reg         rom_we,    wram_we;
wire        rom_ack,   wram_ack;

// GAO round 20 (#112 gate 1, 2026-09-15) -- docs/captures/r20_plan.md.
// The `/* synthesis syn_keep=1 */` comment-form pragma below did NOT work
// either (confirmed 2026-09-15, @build `004f14d`: identical 167 PA2091
// errors, same 20 signal names, nothing about syn_keep anywhere in the
// synthesis log) -- ../Workshop/PARTS_CATALOGUE.md's nand2mario note was
// wrong for THIS toolchain/flow, or this specific dead-net-prune class isn't
// what that note was about. Left in place as a harmless no-op (a future
// Gowin version might honour it) but it is NOT what keeps these signals
// alive -- that is now gao_keep_ctr/gao_keep_pin below, real fanout to a
// physical pin, the only mechanism actually confirmed to work in this repo
// (the main core's own `gao_keep`-into-`heartbeat` idiom, adapted here onto
// a dedicated new pin because this top's own heartbeats, pass_tog_rom/wram,
// are toggle-once-per-pass stall detectors that must not absorb noise).
wire [2:0] dbg_sd_cmd            /* synthesis syn_keep=1 */;
wire [1:0] dbg_ras1_port         /* synthesis syn_keep=1 */;
wire [1:0] dbg_cas1_port         /* synthesis syn_keep=1 */;
wire [4:0] dbg_bankbusy0         /* synthesis syn_keep=1 */;
wire [4:0] dbg_bankbusy1         /* synthesis syn_keep=1 */;
wire       dbg_need_refresh_rom  /* synthesis syn_keep=1 */;
wire       dbg_need_refresh_wram /* synthesis syn_keep=1 */;
wire       dbg_force_refresh_rom /* synthesis syn_keep=1 */;
wire       dbg_force_refresh_wram /* synthesis syn_keep=1 */;
// GAO round 21, #112 gate 1 (2026-09-15) -- the refresh row-source counters
// themselves, per docs/SDRAM_PORT.md's "@design's next step": round 20 only
// ever saw the row/tag AFTER the bank_row0/1 latch, never these.
wire [10:0] dbg_refresh_addr_rom  /* synthesis syn_keep=1 */;
wire [10:0] dbg_refresh_addr_wram /* synthesis syn_keep=1 */;
// GAO round 22, #112 gate 1 (2026-09-16) -- the per-bank request latch
// itself (bank_row0/1, bank_rfsh0/1), never tapped by round 20 (sd_addr, one
// stage after) or round 21 (refresh_addr_rom/wram, one stage before). See
// rtl/pce_sdram_bank2.v's port comment for what each outcome would mean.
wire [10:0] dbg_bank_row0  /* synthesis syn_keep=1 */;
wire [10:0] dbg_bank_row1  /* synthesis syn_keep=1 */;
wire        dbg_bank_rfsh0 /* synthesis syn_keep=1 */;
wire        dbg_bank_rfsh1 /* synthesis syn_keep=1 */;

pce_sdram_bank2 #(
    .RAM_CLOCK_SPEED(86_400_000),  // rtl/clocks.v's real, unmodified output
    // DIAGNOSTIC OVERRIDE, 2026-09-15 -- NOT a confirmed value, do not carry
    // into pcehero_nano_top.v. The module's own default (12) was flagged from
    // the start as an unconfirmed placeholder (pce_sdram_bank2.v's own header,
    // "NOT hardware-validated the way BANK_DELAY is"), and the first hardware
    // soak (build 768b8bf) came back with BOTH channels' mismatch counters
    // pinned to their max (Dennis, 2026-09-15: LEDs 4/3/2/1 all lit) while
    // both heartbeats stayed alive -- corruption, not a stall. Mechanism read
    // (this top's own T_WR/T_WRACK loop, above): each of the 524,288 words
    // per bank is WRITTEN EXACTLY ONCE, then read forever in a loop with no
    // further writes -- so a too-short BANK_WRITE_DELAY corrupting some
    // fraction of the initial back-to-back writes would show up exactly this
    // way, immediately and permanently (every later read of a corrupted
    // address fails forever, not intermittently), on both channels
    // independently since both run the identical write-then-loop-read shape.
    // One variable (rule 16): BANK_DELAY stays at its hardware-validated-by-
    // reuse default (10, see that parameter's own header comment); only the
    // genuinely unconfirmed one moves. 12 -> 28 is a deliberately oversized
    // probe (not a tuned minimum) to test the hypothesis cheaply: if the
    // corruption clears, BANK_WRITE_DELAY was the cause and a tighter real
    // minimum can be found later if it matters; if it does NOT clear, this
    // hypothesis is falsified and the search moves to a GAO capture of the
    // actual SDRAM command/address bus rather than another guessed number.
    .BANK_WRITE_DELAY(28)
) ram (
    .clk     (clk_ram),
    .reset_n (rstn),
    .ready   (ram_ready),

    // Both clients always write/read all four byte lanes -- dqm tied low.
    .rom_addr(rom_addr), .rom_din(rom_din), .rom_dout(rom_dout),
    .rom_dqm (4'h0), .rom_req(rom_req), .rom_we(rom_we), .rom_ack(rom_ack),

    .wram_addr(wram_addr), .wram_din(wram_din), .wram_dout(wram_dout),
    .wram_dqm (4'h0), .wram_req(wram_req), .wram_we(wram_we), .wram_ack(wram_ack),

    .sd_data (IO_sdram_dq),
    .sd_addr (sd_addr),
    .sd_dqm  (sd_dqm),
    .sd_ba   (sd_ba),
    .sd_cke  (sd_cke),
    .sd_cs   (sd_cs),
    .sd_we   (sd_we),
    .sd_ras  (sd_ras),
    .sd_cas  (sd_cas),

    .dbg_sd_cmd   (dbg_sd_cmd),
    .dbg_ras1_port(dbg_ras1_port),
    .dbg_cas1_port(dbg_cas1_port),
    .dbg_bankbusy0(dbg_bankbusy0),
    .dbg_bankbusy1(dbg_bankbusy1),
    .dbg_need_refresh_rom  (dbg_need_refresh_rom),
    .dbg_need_refresh_wram (dbg_need_refresh_wram),
    .dbg_force_refresh_rom (dbg_force_refresh_rom),
    .dbg_force_refresh_wram(dbg_force_refresh_wram),
    .dbg_refresh_addr_rom  (dbg_refresh_addr_rom),
    .dbg_refresh_addr_wram (dbg_refresh_addr_wram),
    .dbg_bank_row0  (dbg_bank_row0),
    .dbg_bank_row1  (dbg_bank_row1),
    .dbg_bank_rfsh0 (dbg_bank_rfsh0),
    .dbg_bank_rfsh1 (dbg_bank_rfsh1)
);

// **THE CHIP GETS THE SHIFTED CLOCK, THE CONTROLLER GETS clk_ram** -- same
// #75-derived margin the original sdtest top and every golden build rely on.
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
// Two test engines, identical shape, independent state, one per client/bank.
//
// `*_ack` TOGGLES; edge-detected, not compared against a level -- reading it
// as a level would hang on the first access (pcehero_sdtest_top.v's own
// lesson, build 1).
localparam [18:0] LAST_ADDR = 19'h7FFFF;   // this bank's whole 2 MB (524,288 words)

localparam T_IDLE  = 3'd0,
           T_WR    = 3'd1,
           T_WRACK = 3'd2,
           T_RD    = 3'd3,
           T_RDACK = 3'd4;

// ---- ROM channel -----------------------------------------------------
reg ack_d_rom = 0;
always @(posedge clk_ram) ack_d_rom <= rom_ack;
wire ack_edge_rom = (rom_ack != ack_d_rom);

wire [31:0] rom_pattern = {rom_addr, rom_addr[12:0]} ^ 32'hA5A5A5A5;

reg [2:0] tstate_rom = T_IDLE;
reg [1:0] mism_rom   = 0;   // saturates at 3 -- see header, LED budget
reg       pass_tog_rom = 0;

always @(posedge clk_ram) begin
    if (!rstn) begin
        tstate_rom <= T_IDLE;
        rom_req    <= 1'b0;
        rom_we     <= 1'b0;
        rom_addr   <= 19'd0;
        rom_din    <= 32'd0;
        mism_rom   <= 2'd0;
        pass_tog_rom <= 1'b0;
    end else begin
        case (tstate_rom)
        T_IDLE:
            if (ram_ready) begin
                rom_addr <= 19'd0;
                tstate_rom <= T_WR;
            end
        T_WR: begin
            rom_din <= rom_pattern;
            rom_we  <= 1'b1;
            rom_req <= ~rom_req;
            tstate_rom <= T_WRACK;
        end
        T_WRACK:
            if (ack_edge_rom) begin
                if (rom_addr == LAST_ADDR) begin
                    rom_addr <= 19'd0;
                    tstate_rom <= T_RD;
                end else begin
                    rom_addr <= rom_addr + 1'b1;
                    tstate_rom <= T_WR;
                end
            end
        T_RD: begin
            rom_we  <= 1'b0;
            rom_req <= ~rom_req;
            tstate_rom <= T_RDACK;
        end
        T_RDACK:
            if (ack_edge_rom) begin
                if (rom_dout != rom_pattern && mism_rom != 2'd3)
                    mism_rom <= mism_rom + 1'b1;
                if (rom_addr == LAST_ADDR) begin
                    // Loop, never write again -- a location written wrongly
                    // fails every pass; a read race lands somewhere new each
                    // time; nothing rewriting the array makes this a refresh
                    // soak for as long as the board stays on.
                    pass_tog_rom <= ~pass_tog_rom;
                    rom_addr <= 19'd0;
                    tstate_rom <= T_RD;
                end else begin
                    rom_addr <= rom_addr + 1'b1;
                    tstate_rom <= T_RD;
                end
            end
        default: tstate_rom <= T_IDLE;
        endcase
    end
end

// GAO round 20 tap (#112 gate 1, 2026-09-15): the exact same condition that
// increments mism_rom above, pulled out to its own combinational signal so
// GAO can trigger on the failing-read EVENT itself instead of inferring it
// from the saturating counter's post-hoc value. No new state, no change to
// mism_rom's own logic.
wire mismatch_pulse_rom /* synthesis syn_keep=1 */ =
     (tstate_rom == T_RDACK) && ack_edge_rom && (rom_dout != rom_pattern);

// ---- WRAM channel ------------------------------------------------------
reg ack_d_wram = 0;
always @(posedge clk_ram) ack_d_wram <= wram_ack;
wire ack_edge_wram = (wram_ack != ack_d_wram);

wire [31:0] wram_pattern = {wram_addr, wram_addr[12:0]} ^ 32'h5A5A5A5A;

reg [2:0] tstate_wram = T_IDLE;
reg [1:0] mism_wram   = 0;
reg       pass_tog_wram = 0;

always @(posedge clk_ram) begin
    if (!rstn) begin
        tstate_wram <= T_IDLE;
        wram_req    <= 1'b0;
        wram_we     <= 1'b0;
        wram_addr   <= 19'd0;
        wram_din    <= 32'd0;
        mism_wram   <= 2'd0;
        pass_tog_wram <= 1'b0;
    end else begin
        case (tstate_wram)
        T_IDLE:
            if (ram_ready) begin
                wram_addr <= 19'd0;
                tstate_wram <= T_WR;
            end
        T_WR: begin
            wram_din <= wram_pattern;
            wram_we  <= 1'b1;
            wram_req <= ~wram_req;
            tstate_wram <= T_WRACK;
        end
        T_WRACK:
            if (ack_edge_wram) begin
                if (wram_addr == LAST_ADDR) begin
                    wram_addr <= 19'd0;
                    tstate_wram <= T_RD;
                end else begin
                    wram_addr <= wram_addr + 1'b1;
                    tstate_wram <= T_WR;
                end
            end
        T_RD: begin
            wram_we  <= 1'b0;
            wram_req <= ~wram_req;
            tstate_wram <= T_RDACK;
        end
        T_RDACK:
            if (ack_edge_wram) begin
                if (wram_dout != wram_pattern && mism_wram != 2'd3)
                    mism_wram <= mism_wram + 1'b1;
                if (wram_addr == LAST_ADDR) begin
                    pass_tog_wram <= ~pass_tog_wram;
                    wram_addr <= 19'd0;
                    tstate_wram <= T_RD;
                end else begin
                    wram_addr <= wram_addr + 1'b1;
                    tstate_wram <= T_RD;
                end
            end
        default: tstate_wram <= T_IDLE;
        endcase
    end
end

// GAO round 20 tap (#112 gate 1, 2026-09-15) -- same idiom as the ROM channel
// above.
wire mismatch_pulse_wram /* synthesis syn_keep=1 */ =
     (tstate_wram == T_RDACK) && ack_edge_wram && (wram_dout != wram_pattern);

// The GAO trigger: first failing read on EITHER channel. Two independent
// pulses OR'd, not a single shared one, because the two engines run
// unsynchronised (header, "why not one") -- collapsing them before the OR
// would lose which channel fired first, which is why both mismatch_pulse_rom
// and mismatch_pulse_wram are ALSO captured signals in their own right (see
// pcehero_sdtest2.gao), not just folded into this trigger term.
wire g20_mismatch_pulse /* synthesis syn_keep=1 */ =
     mismatch_pulse_rom | mismatch_pulse_wram;

// ---------------------------------------------------------------------------
// GAO round 20 keep-sink, attempt 3 (#112 gate 1, 2026-09-15). Attempt 1 (no
// keep mechanism) and attempt 2 (the syn_keep comment pragma above) both
// failed identically -- gowinsynthesis pruned every round-20 tap before
// GAO's post-synthesis attach step could bind to them (e92cd7a, 004f14d,
// both @build). The one mechanism already CONFIRMED to work in this repo
// (not a new idea) is the main core's own trick, `pcehero_nano_top.v`'s
// `gao_keep`/`heartbeat`: give every tap real fanout by XORing it into a
// register, then fold THAT into a wide free-running counter whose only job
// is driving a real, physical, unprunable output pin.
//
// NOT folded into pass_tog_rom/pass_tog_wram (this top's own heartbeats):
// those are single-bit TOGGLE-ONCE-PER-COMPLETED-PASS stall detectors
// Dennis's read procedure depends on (header, "one channel's LED frozen ->
// that engine stalled"); nudging them with tap noise would make a genuinely
// stalled engine's LED still blink. The main core's `heartbeat` is safe to
// nudge because it is a WIDE free-running counter with no other job -- this
// top has no such spare register, so a dedicated one is added here, driving
// a DEDICATED new pin (gao_keep_pin) rather than borrowing a meaningful LED.
//
// ATTEMPT 3's RESULT (@build, d550772): this fix resolved exactly the 12
// signals folded in the first time (167->143 errors, 24 bits, matches
// exactly) -- direct proof the fanout theory was right for THOSE 12. But 8
// OTHER, pre-existing signals (sd_addr, sd_ba, rom_dout, rom_pattern,
// wram_dout, wram_pattern, rstn, ram_ready) still failed the same way.
//
// ATTEMPT 4's RESULT (@build, d31c742): folding those exact 8 into gao_keep
// too -- the identical mechanism that just worked for the first 12 --
// changed NOTHING. Same 143 errors, same 8 names, same bit widths, not one
// bit resolved, despite them now provably being part of gao_keep's fan-in
// (which drives a real physical pin). **This falsifies "real fanout via
// gao_keep is sufficient," full stop** -- it worked for 12/12 purpose-built
// wires and did nothing for 8/8 pre-existing ones.
//
// The pattern across all four attempts, read plainly: the ONLY signals that
// have EVER resolved on the first try, zero fixes needed, are rom_addr,
// wram_addr, pass_tog_rom, pass_tog_wram -- plain `reg`s, names anchored to
// a real flip-flop. Every `wire` has needed help, and for these 8 the
// fanout-only help didn't work -- they are specifically a straight
// pass-through (sd_addr/sd_ba, a module-output wire with no logic of its
// own between it and O_sdram_addr/O_sdram_ba) or a simple combinational
// expression feeding one consumer (rom_pattern/wram_pattern/rstn) -- exactly
// the shape a technology-mapping pass absorbs into its consumer's logic
// cone, which @build's own retraction already pointed at (Gowin's `.vg`
// carries auto-generated post-optimization names, not RTL ones -- the NAME
// is what's disappearing, not the logic or its fanout).
//
// FIX, ATTEMPT 5: stop patching wires and use the one mechanism that has
// gone 4-for-4 the whole time -- make every round-20 capture signal a real
// register. `cap20_*` below is a dedicated capture bank: one always block,
// one clk_ram edge, every signal of interest (the 4 already-working regs
// included, so the WHOLE trace stays on one uniform 1-cycle-behind-live
// timebase rather than mixing delayed and undelayed columns) latched into
// its own FF-anchored name. `gao_keep` now folds the `cap20_*` registers
// themselves (not their sources) -- a register with no reader is exactly as
// prunable as attempt 1's wires were, so this still needs the fanout half
// of the fix too, just applied to the new registers instead of the old
// wires.
//
// ATTEMPT 5's RESULT (@build, 7a607fc): big improvement, not full -- 167 ->
// 65 errors, 15/20 signals now fully clean (all 4 original regs, all 12
// attempt-3 taps, and 3 of the 8 stubborn ones: sd_addr, rom_dout,
// wram_dout). A NEW, different failure shape on the remaining 5: SPARSE
// PER-BIT gaps inside an otherwise-resolving signal, not whole-signal
// absence -- cap20_sd_ba fails only bit 1; cap20_rom_addr/cap20_wram_addr
// (19 bits each, genuine full-range 0..524287 counters, confirmed not
// compile-time-constant) fail 6 bits apiece, sharing {3,7,11} and diverging
// on the rest; cap20_rom_pattern/cap20_wram_pattern (32 bits each) fail 26
// of 32 bits apiece. Simple bit-for-bit inheritance from address into
// pattern was checked and ruled out (some resolving pattern bits sit behind
// failing address bits and vice versa).
//
// ONE OF THE FIVE IS FULLY EXPLAINED, NOT A SYNTHESIS QUIRK: cap20_sd_ba's
// bit 1 is a REAL, PERMANENT CONSTANT in this design -- grep every
// assignment to sd_ba/ras_ba/cas_ba in pce_sdram_bank2.v and the only
// values ever written are 2'd0/2'b00/2'b01 (banks 2/3 are never
// instantiated, per that module's own header). A register bit that is
// provably always 0 has nothing for GAO to bind to; dropping it from the
// capture costs zero information, not a compromise.
//
// THE OTHER FOUR (address/pattern bit subsets) are NOT fully explained --
// plausibly Gowin's technology mapper retiming/merging specific carry-chain
// or duplicate-register positions in a way that (unlike attempts 1-4)
// doesn't respond to more fanout, since these are now real, kept registers
// and still partially fail. Not chased further: `docs/captures/r20_plan.md`
// "Fix attempt 6" lays out why the diagnostic doesn't need a full guess at
// Gowin's internals to be sufficient -- rom_pattern/wram_pattern are cut
// entirely (pure deterministic functions of rom_addr/wram_addr, recomputable
// off-line), and rom_addr/wram_addr keep their resolving 13/19 bits each
// (a simple, proven +1-per-access counter -- the handful of missing bits per
// sample are reconstructable from the counter's own continuity across the
// capture window, not lost information, just not free).
reg [24:0] gao_keep_ctr = 0;
reg        gao_keep     = 0;
always @(posedge clk_ram)
    gao_keep_ctr <= gao_keep_ctr + 1'b1 + {24'd0, gao_keep};

reg [2:0]  cap20_sd_cmd;
reg [10:0] cap20_sd_addr;
reg [1:0]  cap20_sd_ba;
reg [1:0]  cap20_ras1_port, cap20_cas1_port;
reg [4:0]  cap20_bankbusy0, cap20_bankbusy1;
reg        cap20_need_refresh_rom,  cap20_need_refresh_wram;
reg        cap20_force_refresh_rom, cap20_force_refresh_wram;
reg [10:0] cap20_refresh_addr_rom, cap20_refresh_addr_wram;
// GAO round 22 (#112 gate 1, 2026-09-16) -- the per-bank request latch
// itself. Same cap20_ capture-bank prefix as round 21's additions (it names
// the register bank first built in round 20, not a "round 20 only" scope).
reg [10:0] cap20_bank_row0, cap20_bank_row1;
reg        cap20_bank_rfsh0, cap20_bank_rfsh1;
reg        cap20_mismatch_rom, cap20_mismatch_wram;
reg [18:0] cap20_rom_addr, cap20_wram_addr;
reg [31:0] cap20_rom_dout, cap20_wram_dout;
reg        cap20_pass_tog_rom, cap20_pass_tog_wram;
reg        cap20_rstn, cap20_ram_ready;

// cap20_rom_pattern/cap20_wram_pattern (the EXPECTED-data mirrors) were cut
// entirely from attempt 6 (#112 gate 1, 2026-09-15) -- see the block comment
// above this one for why: 26/32 bits of each failed GAO attach even as a
// register, a different and still-unexplained failure mode, and both are
// pure deterministic functions of rom_addr/wram_addr
// ({addr,addr[12:0]}^32'hA5A5A5A5) -- recomputable from the mostly-resolved
// address capture rather than worth its own probe budget and synthesis risk.

always @(posedge clk_ram) begin
    cap20_sd_cmd             <= dbg_sd_cmd;
    cap20_sd_addr            <= sd_addr;
    cap20_sd_ba               <= sd_ba;
    cap20_ras1_port           <= dbg_ras1_port;
    cap20_cas1_port           <= dbg_cas1_port;
    cap20_bankbusy0           <= dbg_bankbusy0;
    cap20_bankbusy1           <= dbg_bankbusy1;
    cap20_need_refresh_rom    <= dbg_need_refresh_rom;
    cap20_need_refresh_wram   <= dbg_need_refresh_wram;
    cap20_force_refresh_rom   <= dbg_force_refresh_rom;
    cap20_force_refresh_wram  <= dbg_force_refresh_wram;
    cap20_refresh_addr_rom    <= dbg_refresh_addr_rom;
    cap20_refresh_addr_wram   <= dbg_refresh_addr_wram;
    cap20_bank_row0           <= dbg_bank_row0;
    cap20_bank_row1           <= dbg_bank_row1;
    cap20_bank_rfsh0          <= dbg_bank_rfsh0;
    cap20_bank_rfsh1          <= dbg_bank_rfsh1;
    cap20_mismatch_rom        <= mismatch_pulse_rom;
    cap20_mismatch_wram       <= mismatch_pulse_wram;
    cap20_rom_addr            <= rom_addr;
    cap20_wram_addr           <= wram_addr;
    cap20_rom_dout            <= rom_dout;
    cap20_wram_dout           <= wram_dout;
    cap20_pass_tog_rom        <= pass_tog_rom;
    cap20_pass_tog_wram       <= pass_tog_wram;
    cap20_rstn                <= rstn;
    cap20_ram_ready           <= ram_ready;
end

always @(posedge clk_ram)
    gao_keep <= ^{ cap20_sd_cmd, cap20_sd_addr, cap20_sd_ba,
                   cap20_ras1_port, cap20_cas1_port,
                   cap20_bankbusy0, cap20_bankbusy1,
                   cap20_need_refresh_rom, cap20_need_refresh_wram,
                   cap20_force_refresh_rom, cap20_force_refresh_wram,
                   cap20_refresh_addr_rom, cap20_refresh_addr_wram,
                   cap20_bank_row0, cap20_bank_row1,
                   cap20_bank_rfsh0, cap20_bank_rfsh1,
                   cap20_mismatch_rom, cap20_mismatch_wram,
                   cap20_rom_addr, cap20_wram_addr,
                   cap20_rom_dout, cap20_wram_dout,
                   cap20_pass_tog_rom, cap20_pass_tog_wram,
                   cap20_rstn, cap20_ram_ready,
                   g20_mismatch_pulse };

// Bit 24, same choice as the main core's heartbeat: ~2.6 Hz at this build's
// clk_ram (129-146 MHz measured), slow enough that even if this pin somehow
// coupled noise into something (it drives nothing else on this board -- see
// the port comment), it would be nowhere near the LED-trap's MHz-range
// precondition. gao_keep folding in only occasionally adds 2 instead of 1 --
// negligible against a 25-bit counter, same reasoning as the main core's own
// comment on this exact idiom.
assign gao_keep_pin = gao_keep_ctr[24];

// ---------------------------------------------------------------------------
// LEDs. Active low: lit = true. His LED 6 is led[0], counting from the USB-C
// connector backwards -- same convention as every build in this repo.
//
//   his LED | bit    | meaning
//   --------|--------|------------------------------------------------------
//      6    | led[0] | ROM channel: BLINKS ONCE PER COMPLETED READ PASS.
//              |        | Marker + self-check for the ROM engine specifically.
//      5    | led[1] | WRAM channel: BLINKS ONCE PER COMPLETED READ PASS.
//              |        | Marker + self-check for the WRAM engine specifically.
//              |        | **Both 6 and 5 must be blinking for either count
//              |        | below to mean anything -- if one is frozen, that
//              |        | channel's engine stalled and its count is stale,
//              |        | not zero.**
//      4    | led[2] | ROM mismatch count, bit 0 (least significant)
//      3    | led[3] | ROM mismatch count, bit 1 (most significant, saturates at 3)
//      2    | led[4] | WRAM mismatch count, bit 0 (least significant)
//      1    | led[5] | WRAM mismatch count, bit 1 (most significant, saturates at 3)
//
// **Both counts are 2 bits, not 4 like the original build's.** Two lamps went
// to independent heartbeats instead (see header, "why not one") -- a
// deliberate trade of count resolution for stall-detection, because a stall
// on either bank under the other's concurrent load is exactly what this
// build exists to catch, and the original build's own headline number was 1.
// 3 ("11") means "3 or more" -- if it lands there, that is itself the finding
// and precision beyond it does not change the verdict.
//
// HOW TO READ THIS BOARD
// -----------------------------------------------------------------------
// 1. Check LEDs 6 AND 5 are both blinking, roughly once a second each (they
//    need not be in step -- the two channels run independently and are not
//    expected to complete passes at exactly the same rate). Each powers up
//    DARK (`pass_tog_*` resets to 0, and `led[n] = ~signal` -- confirmed
//    against `rtl/pcehero_nano_top.v:1889`'s own `assign led[5] = ~1'b0; //
//    his LED 1: OFF`, the least ambiguous reference in this repo for which
//    pin level is dark) and stays dark through its own first write+read pass
//    (~0.3 s, 2 MB per bank vs the original build's 8 MB) before it first
//    toggles lit. **`pcehero_sdtest_top.v`'s own "powers up LIT" claim for
//    this same idiom is wrong** -- same reset value, same `~signal`
//    expression, so same actual polarity; not fixed there as part of this
//    ticket (that build is retired, not part of #112), but do not trust that
//    comment if reading it for reference.
// 2. Read both counts.
// 3. Wait a minute, read both again.
//      * unchanged -> that channel's fault (if any) happened once, at
//        start-up, not recurring
//      * climbing  -> ongoing corruption on that channel
//      * one channel's LED frozen -> that engine stalled; its count is not
//        meaningful and the trial is over -- this is itself the ticket's
//        answer (BANK_DELAY too short, or a deadlock in the concurrent
//        case), not a reason to wait longer.
//
// Both counts zero, both heartbeats blinking, unchanged after a minute ->
// clean. Matches gate 1 once run at least as long as the standing 865-
// million-read-pass bar (each channel here does ~524,288 reads per pass, so
// ~1650 passes on EACH channel independently clears that bar for that
// channel; leave it running well past that, not just past the first sample).
assign led[0] = ~pass_tog_rom;
assign led[1] = ~pass_tog_wram;
assign led[2] = ~mism_rom[0];
assign led[3] = ~mism_rom[1];
assign led[4] = ~mism_wram[0];
assign led[5] = ~mism_wram[1];

endmodule
