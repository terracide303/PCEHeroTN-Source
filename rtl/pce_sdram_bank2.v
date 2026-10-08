//
// pce_sdram_bank2.v
//
// #112 -- bank-interleaved SDRAM engine, 2 clients (ROM, work RAM), each given
// its OWN SDRAM bank so their RAS/CAS pipeline stages can overlap instead of
// queueing behind one another the way source/nanomig/sdram.sv's single linear
// FSM does today. Sim-only for now -- docs/captures/bank_interleave_spec.md's
// implementation order, step 1. NOT wired into pcehero_nano_top.v yet.
//
// Scheduling architecture (bank ownership, 4-stage RAS/CAS/MASK/LATCH pipeline,
// per-bank manual refresh via ACTIVATE+auto-precharge, write-after-read DQ-bus
// spacing) ported from Alastair Robinson's source/turbografx16_fpga/sdram_amr.sv,
// GPLv3-or-later -- the real working bank-interleaved PC Engine controller this
// project vendored as its rung-2 reference (bank_interleave_spec.md S2). The
// DATAPATH is not ported: that reference is 16-bit wide (MiST board's chip);
// this chip (TN20k onboard) is 32-bit, so command encoding, DQM generation, the
// MODE register and CAS-latency-2 timing are reused from OUR OWN already-
// hardware-proven source/nanomig/sdram.sv instead (spec S2, "Important
// mismatch" / "Timing constants"). BANK_DELAY's default (10) is that file's own
// proven post-RAS budget, not a datasheet number -- see the parameter comment.
//
// FREE-RUNNING BY DESIGN (spec S1b): unlike sdram.sv, this engine takes no
// sync/video_ce input at all. sdram.sv's STATE_RAS gates EVERY transaction
// behind a video-sync edge -- vestigial now the VDC chipset port is idle (VRAM
// moved to block RAM, #103/#106) -- and would cap most of a pipelined engine's
// interleaving win if carried over. Neither client here is video-timed, and
// Robinson's own reference has no such input either.
//
// Bank ownership -- the ONE deliberate structural deviation from the reference
// (spec S3): Robinson shares ROM+WRAM on bank 0 (his bandwidth pressure was
// VRAM, not ROM/WRAM contention). Giving them SEPARATE banks is the entire
// point of this ticket -- it is what lets their RAS/CAS stages overlap.
//
//   bank 0 (BA=00) -- ROM, exclusively.
//   bank 1 (BA=01) -- work RAM, exclusively.
//   banks 2/3      -- unused, no refresh instance for either. Nothing is ever
//                     stored there, and refresh exists to preserve data, not
//                     to keep the chip "healthy" (spec S2).
//
// CLIENT PORT SHAPE -- deliberately NOT memory_ctrl.v's byte-addressed shape.
// This chip is natively 32-bit wide; every existing client (rom_loader,
// wram_sdram) was written against the 16-bit-word memory_ctrl/sdram.sv port
// and needs an adapter to sit on this engine -- exactly what pce_sdram_ctrl.v's
// p2 port already is for the old one. That adapter is implementation-order
// step 3 (wiring into pcehero_nano_top.v), not this step: this module's ports
// are the plain 32-bit-word shape the physical chip actually has, so there is
// no 16/32 stitching in the pipeline/timing code below to get wrong.
//
//   addr        19 bits: {row[10:0], col[7:0]} -- this client's OWN bank only,
//               a sub-address, NOT the chip's full BA+row+col address.
//   din/dout    32 bits, one beat per access -- no burst.
//   dqm         4 bits, ACTIVE LOW (0 = write this byte), same convention as
//               pce_sdram_ctrl.v's existing p2_ds/DQM generation. A read-only
//               access may leave this 4'hF (or anything, ignored on reads).
//   req/we/ack  req and ack are TOGGLE-style, same protocol as sdram.sv's own
//               ch_ack/p2_ack: ack TOGGLES once the access req/we/addr/din/dqm
//               currently describe has completed. A client changes those only
//               when it also flips req, and holds them stable until it sees
//               the matching ack toggle -- exactly sdram_amr.sv's port_state
//               contract, and the same "held stable for the whole transaction"
//               rule pce_sdram_ctrl.v already documents for its own p2 port.
//
`default_nettype none

module pce_sdram_bank2 #(
    // Reused, not re-derived (bank_interleave_spec.md S2 "Timing constants"):
    // source/nanomig/sdram.sv's own STATE_RAS..STATE_READ_4 is a fixed
    // 10-cycle post-RAS budget that has run correctly on this exact chip, at
    // CAS latency 2, with auto-precharge on every access, since that
    // controller shipped. That IS a hardware-validated BANK_DELAY for this
    // chip -- no datasheet needed. Re-derive only if CAS latency changes or
    // auto-precharge is dropped.
    parameter BANK_DELAY = 10,
    // NOT hardware-validated the way BANK_DELAY is -- spec S4 open question
    // #1. sdram.sv's read and write paths share that one fixed 10-cycle loop,
    // so it never isolated a write-specific tWR number. This default
    // (BANK_DELAY + 2) is a conservative placeholder margin, not a
    // measurement -- confirm the real tWR before the hardware soak test
    // (implementation order step 2), not before this sim testbench.
    parameter BANK_WRITE_DELAY = 12,
    // The actual clk_ram frequency this instance runs at -- feeds ONLY the
    // refresh_schedule instances' tREF-per-row arithmetic, nothing timing-
    // critical. Found wiring this into a real top (step 2): the default
    // below (78 MHz) was bank_interleave_spec.md's understanding of the
    // 2026-09-14 golden clk_ram from rtl/clocks_slow.v's OWN port-declaration
    // comments (`:129`) -- but those comments are stale. The #105 defparam
    // a few lines below them (`clocks_slow.v:171,184`) reverted clk_ram back
    // to the original 86.4 MHz ratio the same session, and nothing updated
    // the comments. Leaving this parameter at a wrong default only makes
    // refresh fire MORE often than strictly needed (shorter real period than
    // the calc assumes -- safe direction, same logic sdtest's own header
    // gives for SYNC_CLOCK_SPEED), never less -- not a data-loss risk either
    // way, but callers should pass the real figure rather than rely on this
    // default. rtl/pcehero_sdtest2_top.v does.
    parameter RAM_CLOCK_SPEED = 78_000_000,
    // #227: CAS latency, 2 or 3. EM638325 Table 16 allows CL2 only at
    // tCK >= 10 ns (<= 100 MHz); 129.6 MHz (7.716 ns) needs CL3. CL3 moves
    // the read data one clk_ram later, so: read DQM one cycle later (DQM
    // read latency is 2 at any CL), one more stage before latch1 (ack and
    // data stay in the same relation as at CL2), and writes held off one
    // more slot after a read so the write's DQ drive cannot overlap the
    // read's second beat. Default 2 = the shipped 86.4 MHz engine, unchanged.
    parameter CAS_LAT = 2
) (
    input  wire        clk,        // clk_ram. Free-running -- see header.
    input  wire        reset_n,
    output wire        ready,

    // ---- ROM client -- bank 0, exclusively -----------------------------
    input  wire [18:0] rom_addr,
    input  wire [31:0] rom_din,
    output wire [31:0] rom_dout,
    // #wideline: the burst's SECOND word (the next 4 bytes, rom_addr+1).
    // Valid by the time rom_ack's own CDC+SETTLE margin at the client lets
    // it be read -- see the header comment by BURST_LENGTH. WRAM's port is
    // deliberately NOT widened: its own request line is tied off whenever
    // WRAM_BRAM=1 (pcehero_nano_top.v), and giving it a second beat it
    // never asked for is scope this ticket doesn't need.
    output wire [31:0] rom_dout2,
    input  wire [3:0]  rom_dqm,
    input  wire        rom_req,
    input  wire        rom_we,
    output reg          rom_ack,

    // ---- SD write-catcher client -- bank 0, SHARED with the ROM client ---
    // #31 round 22: dedicated port, not a client-side mux. Two real working
    // references (Torlus's FPGAPCE sdram_controller.vhd and Alastair
    // Robinson's sdram_amr.sv, both cited in rom_loader.v's own header)
    // agree: give every client its own port into a proper multi-port
    // arbiter, arbitrated INSIDE the controller -- never mux client-side.
    // This is that shape, extended to a 3-way priority on bank 0's own
    // per-bank request latch (rom_addr client read > this write client >
    // refresh, same "a real CPU fetch always wins" contract round 21's
    // rom_loader.v-internal version already established, now enforced in
    // hardware instead of software). Always a write (the SD reload's whole
    // point is overwriting the SAME SDRAM region rom_addr reads from) --
    // no `we` input, no dout: see the request-latch code below.
    input  wire [18:0] sdcw_addr,
    input  wire [31:0] sdcw_din,
    input  wire [3:0]  sdcw_dqm,
    input  wire        sdcw_req,
    output reg          sdcw_ack,

    // ---- work-RAM client -- bank 1, exclusively ------------------------
    input  wire [18:0] wram_addr,
    input  wire [31:0] wram_din,
    output wire [31:0] wram_dout,
    input  wire [3:0]  wram_dqm,
    input  wire        wram_req,
    input  wire        wram_we,
    output reg          wram_ack,

    // ---- physical chip, same shape as source/nanomig/sdram.sv ---------
    inout  wire [31:0] sd_data,
    output reg  [10:0] sd_addr,
    output reg  [3:0]  sd_dqm,
    output reg  [1:0]  sd_ba,
    output reg         sd_cke,
    output wire        sd_cs,
    output wire        sd_we,
    output wire        sd_ras,
    output wire        sd_cas,

    // ---- GAO round 20 debug taps, #112 gate 1 diagnosis (2026-09-15) ------
    // Plain combinational mirrors of internal pipeline/refresh state, added
    // for GAO capture only -- docs/captures/r20_plan.md. No effect on any
    // existing signal or timing; every RHS below already exists in this
    // module. sd_addr/sd_ba need no mirror, already module outputs.
    output wire [2:0] dbg_sd_cmd,
    output wire [1:0] dbg_ras1_port,
    output wire [1:0] dbg_cas1_port,
    output wire [4:0] dbg_bankbusy0,
    output wire [4:0] dbg_bankbusy1,
    output wire       dbg_need_refresh_rom,
    output wire       dbg_need_refresh_wram,
    output wire       dbg_force_refresh_rom,
    output wire       dbg_force_refresh_wram,

    // ---- GAO round 21 debug taps, #112 gate 1 -- the row-source counters
    // themselves (docs/SDRAM_PORT.md 2026-09-15 "@design's next step"),
    // never tapped by round 20. Same plain mirror idiom as the taps above.
    // Width hardcoded to match RAS_WIDTH (11) the same way sd_addr's own
    // port declaration above does -- RAS_WIDTH is a body localparam, not
    // visible this early in an ANSI port list.
    output wire [10:0] dbg_refresh_addr_rom,
    output wire [10:0] dbg_refresh_addr_wram,

    // ---- GAO round 22 debug taps, #112 gate 1 (2026-09-16) -- the per-bank
    // request latch ITSELF (docs/SDRAM_PORT.md top LIVE TASK, 2026-09-15
    // close-out): round 20 tapped sd_addr (one stage AFTER this latch, at the
    // RAS-pick branch's own `sd_addr <= bank_row0/1` override) and round 21
    // tapped refresh_addr_rom/wram (one stage BEFORE it). Neither round has
    // ever read bank_row0/bank_row1/bank_rfsh0/bank_rfsh1 directly. The RTL
    // reading that ruled out "a stale refresh row behind a correct client
    // tag" (this file's own request-latch always blocks, lines ~289-323: row
    // and tag are written together, same branch, same cycle) is a claim
    // about THIS module's SOURCE -- never independently measured on real
    // silicon. This tap makes it a measurement: if bank_row0/1 already show
    // the frozen wrong value, the desync predates this latch's output
    // (contradicts the "set together" reading, or something upstream of it);
    // if bank_row0/1 track the client/refresh address correctly while
    // cap20_sd_addr still freezes downstream, the bug is specifically in the
    // `sd_addr <= bank_row0/1` RAS-pick assignment or how the toolchain
    // implements it -- a placement/netlist question, not an RTL logic one.
    output wire [10:0] dbg_bank_row0,
    output wire [10:0] dbg_bank_row1,
    output wire        dbg_bank_rfsh0,
    output wire        dbg_bank_rfsh1,

    // ---- #130 debug taps -- real-hardware test of #121's IO_sdram_dq
    // Setup-timing risk. sd_data_q is the register #121's own SDC comment
    // names directly ("one clk_ram behind the pins"); latch2_port/
    // latch2_addr are a NEW shadow pipeline (see the reg declarations
    // below) that track WHICH access's row+col address sd_data_q belongs to
    // on the same cycle it is consumed into rom_dout/wram_dout -- without
    // it, a clk_ram capture of sd_data_q alone can't be matched back to a
    // known-good expected value (e.g. the ROM file's own bytes) offline.
    output wire [31:0] dbg_sd_data_q,
    output wire [1:0]  dbg_latch2_port,
    output wire [18:0] dbg_latch2_addr,

    // ---- #130 round 3 -- tests the read-after-write bus-turnaround
    // hypothesis directly: was a WRITE issued at the CAS stage (cas_wr,
    // an existing signal -- see its own decl) within the last 4 clk_ram
    // cycles? A short shift-register history, visible at the SAME cycle
    // latch2_addr/latch2_port/sd_data_q are. Round 2's g10_dq_l cross-check
    // turned out to be dead in this build (gated on the INACTIVE engine's
    // own loader state, which never fires at SDRAM_BANK2=1) -- this
    // replaces it rather than repeating it.
    output wire [3:0]  dbg_write_recent
);

localparam RAS_WIDTH = 11;
localparam CAS_WIDTH = 8;

// ---------------------------------------------------------------------
// Command encoding + MODE register -- verbatim from source/nanomig/sdram.sv,
// the proven values for this chip at CAS latency 2.
localparam CMD_NOP          = 3'b111;
localparam CMD_ACTIVE       = 3'b011;
localparam CMD_READ         = 3'b101;
localparam CMD_WRITE        = 3'b100;
localparam CMD_PRECHARGE    = 3'b010;
localparam CMD_AUTO_REFRESH = 3'b001;
localparam CMD_LOAD_MODE    = 3'b000;

localparam BURST_LENGTH   = 3'b001;  // #wideline: burst of 2 (JEDEC SDR mode-register
                                     // encoding: 000=1, 001=2), ROM reads only -- WRITE
                                     // still terminates after one beat (NO_WRITE_BURST=1
                                     // below, a real chip feature for exactly this split).
                                     // Torlus's FPGAPCE (source/src/pc_engine) gets 64 bits
                                     // per ROM read this same way, on a 16-bit-wide bus (4
                                     // beats); our bus is 32-bit, so 2 beats already matches
                                     // his effective line size. rom_loader.v's own header
                                     // names this exact technique as the reference's fix for
                                     // "CPU starvation," never ported before now.
localparam ACCESS_TYPE    = 1'b0;    // sequential
localparam [2:0] CAS_LATENCY = (CAS_LAT == 3) ? 3'd3 : 3'd2;  // #227: was 3'd2
localparam OP_MODE        = 2'b00;
localparam NO_WRITE_BURST = 1'b1;
localparam [10:0] MODE = {3'b0, NO_WRITE_BURST, OP_MODE, CAS_LATENCY, ACCESS_TYPE, BURST_LENGTH};

reg [2:0] sd_cmd;
assign sd_cs  = 1'b0;      // chip select tied low -- sdram.sv's own convention
assign sd_ras = sd_cmd[2];
assign sd_cas = sd_cmd[1];
assign sd_we  = sd_cmd[0];

// ---------------------------------------------------------------------
// Port IDs threaded through the pipeline. PORT_REFRESH is distinct from
// PORT_ROM/PORT_WRAM (not a flag on top of them) purely so the ack/dout logic
// below can ignore it with a plain `default:` case arm, matching how
// sdram_amr.sv keeps its own PORT_REFRESH separate from the real clients.
// PORT_ROMW (#31 round 22) is bank 0's SECOND client (the SD write-catcher,
// sdcw_*) -- needs its own tag, distinct from PORT_ROM, so the ack logic
// below can route the toggle back to the right one of rom_ack/sdcw_ack. 3
// bits now (5 values), not 2 -- dbg_ras1_port/dbg_cas1_port/dbg_latch2_port
// stay 2 bits wide (unchanged jcapture bus format, #130) and simply cannot
// represent PORT_ROMW distinctly from PORT_NONE; see their own assigns
// below. Not a functional signal, debug-only.
localparam [2:0] PORT_NONE = 3'd0, PORT_ROM = 3'd1, PORT_WRAM = 3'd2,
                 PORT_REFRESH = 3'd3, PORT_ROMW = 3'd4;

// ---------------------------------------------------------------------
// Power-on init -- same shape as sdram_amr.sv's reset countdown: precharge
// all banks, 8 auto-refreshes for margin, load mode. Driven by BANK_DELAY
// rather than a tRC-derived constant, per the parameter comment above.
reg        init = 1'b1;
reg [4:0]  reset_cnt;
localparam [4:0] RESET_START = 5'd20;

wire init_done = ~init;
assign ready = init_done;

// ---------------------------------------------------------------------
// Per-bank busy counter. bank 0 = ROM, bank 1 = WRAM. Counts down the
// post-command delay (BANK_DELAY after ACTIVE, BANK_WRITE_DELAY after a
// write's CAS) before that bank may be re-activated. MSB is the ready flag,
// same trick sdram_amr.sv uses (`bankbusy[n][4]`).
reg [4:0] bankbusy0, bankbusy1;
wire      bankready0 = bankbusy0[4];
wire      bankready1 = bankbusy1[4];

// port_state -- edge-detects a NEW request exactly the way sdram_amr.sv does:
// a client "has a fresh request" precisely when its req input differs from
// the value we last serviced.
reg rom_port_state, wram_port_state, romw_port_state;

// ---------------------------------------------------------------------
// Per-bank refresh, gated on a window after that bank's OWN client's last
// request completes -- spec S3's "rom/aram pattern", the template for a bank
// with no video sync to hook.
localparam [3:0] REFRESH_ALLOW_CYCLES = 4'hf;

reg [3:0] romsync_ctr;   reg rom_req_d, romw_req_d;   reg allowrefresh_rom;
reg [3:0] wramsync_ctr;  reg wram_req_d;  reg allowrefresh_wram;

always @(posedge clk or negedge reset_n) begin
    if (!reset_n) begin
        allowrefresh_rom  <= 1'b0;
        allowrefresh_wram <= 1'b0;
        rom_req_d  <= 1'b0;
        romw_req_d <= 1'b0;
        wram_req_d <= 1'b0;
        romsync_ctr  <= 4'd0;
        wramsync_ctr <= 4'd0;
    end else begin
        rom_req_d  <= rom_req;
        romw_req_d <= sdcw_req;
        if (|romsync_ctr) romsync_ctr <= romsync_ctr - 4'd1;
        else allowrefresh_rom <= 1'b0;
        // #31 round 22: bank 0 now has TWO clients -- either one's request
        // toggling counts as "recent bank 0 activity" for the refresh-allow
        // window (spec S3's rom/aram pattern). sdcw_req is idle (constant)
        // whenever the SD path isn't writing, so this is a no-op then --
        // identical behaviour to before this round for pure-CPU-read traffic.
        if ((rom_req_d != rom_req) || (romw_req_d != sdcw_req)) begin
            allowrefresh_rom <= 1'b1;
            romsync_ctr      <= REFRESH_ALLOW_CYCLES;
        end

        wram_req_d <= wram_req;
        if (|wramsync_ctr) wramsync_ctr <= wramsync_ctr - 4'd1;
        else allowrefresh_wram <= 1'b0;
        if (wram_req_d != wram_req) begin
            allowrefresh_wram <= 1'b1;
            wramsync_ctr      <= REFRESH_ALLOW_CYCLES;
        end
    end
end

wire need_refresh_rom,  force_refresh_rom;
wire need_refresh_wram, force_refresh_wram;
wire [RAS_WIDTH-1:0] refresh_addr_rom, refresh_addr_wram;

// cas_ba/cas_refresh (defined below, with the pipeline stage regs) tell each
// instance when ITS bank's refresh cycle is the one completing at the CAS
// stage -- same signal shape as sdram_amr.sv's `cas2_port==PORT_REFRESH &&
// cas_ba==<bank>`.
refresh_schedule #(.ROWBITS(RAS_WIDTH), .RAM_CLOCK_SPEED(RAM_CLOCK_SPEED)) refresh_rom (
    .clk(clk), .reset_n(reset_n),
    .refreshing(cas2_port == PORT_REFRESH && cas2_ba == 2'b00),
    .allow(allowrefresh_rom),
    .refresh_req(need_refresh_rom), .refresh_force(force_refresh_rom),
    .addr(refresh_addr_rom)
);
refresh_schedule #(.ROWBITS(RAS_WIDTH), .RAM_CLOCK_SPEED(RAM_CLOCK_SPEED)) refresh_wram (
    .clk(clk), .reset_n(reset_n),
    .refreshing(cas2_port == PORT_REFRESH && cas2_ba == 2'b01),
    .allow(allowrefresh_wram),
    .refresh_req(need_refresh_wram), .refresh_force(force_refresh_wram),
    .addr(refresh_addr_wram)
);

// ---------------------------------------------------------------------
// Per-bank request latch. Since each bank has exactly ONE owning client,
// this is sdram_amr.sv's per-bank priority encoder collapsed to "the client,
// or -- if it doesn't want a slot -- a refresh if one is due": no
// arbitration needed, unlike the reference's shared bank 0 (rom+wram) or its
// multiple VRAM banks. force_refresh pre-empting a pending client request
// (rather than only firing when the client is idle) is the reference's own
// starvation guarantee, kept as-is.
reg                 bank_req0,  bank_req1;
reg                 bank_we0,   bank_we1;
reg                 bank_rfsh0, bank_rfsh1;
// #31 round 22: bank 0's second client tag -- 0 = rom_addr (CPU read), 1 =
// sdcw_addr (SD write). Only meaningful when !bank_rfsh0. Latched alongside
// bank_row0/etc below so the RAS-pick stage (which reads all of these
// together, one cycle later) knows which client to tag ras1_port/eventually
// ack for THIS transaction.
reg                 bank_owner0;
reg [CAS_WIDTH-1:0] bank_col0,  bank_col1;
reg [RAS_WIDTH-1:0] bank_row0,  bank_row1;
reg [31:0]          bank_wdata0, bank_wdata1;
reg [3:0]           bank_dqm0,  bank_dqm1;

// #31 round 22: 3-way priority, was 2-way (client-or-refresh). A real CPU
// fetch/prefetch dispatch always wins (unchanged from before this round);
// the SD write-catcher is now a hardware-arbitrated second priority instead
// of living inside rom_loader.v's own state machine (round 21, reverted --
// see docs/RESUME_HERE.md's own round 22 entry for why). Recomputed every
// cycle from current req/port_state exactly like the original 2-way form:
// if bankready0 is false this cycle, next cycle re-evaluates the SAME
// winning branch (its req^port_state hasn't changed, since port_state only
// updates once the RAS stage actually picks it up) -- no flapping between
// rom and sdcw mid-transaction.
always @(posedge clk) begin
    if (!force_refresh_rom && (rom_req ^ rom_port_state)) begin
        bank_req0   <= 1'b1;
        bank_rfsh0  <= 1'b0;
        bank_owner0 <= 1'b0;
        bank_we0    <= rom_we;
        bank_col0   <= rom_addr[CAS_WIDTH-1:0];
        bank_row0   <= rom_addr[18:CAS_WIDTH];
        bank_wdata0 <= rom_din;
        bank_dqm0   <= rom_dqm;
    end else if (!force_refresh_rom && (sdcw_req ^ romw_port_state)) begin
        bank_req0   <= 1'b1;
        bank_rfsh0  <= 1'b0;
        bank_owner0 <= 1'b1;
        bank_we0    <= 1'b1;               // sdcw is always a write
        bank_col0   <= sdcw_addr[CAS_WIDTH-1:0];
        bank_row0   <= sdcw_addr[18:CAS_WIDTH];
        bank_wdata0 <= sdcw_din;
        bank_dqm0   <= sdcw_dqm;
    end else begin
        bank_req0   <= need_refresh_rom;
        bank_rfsh0  <= 1'b1;
        bank_we0    <= 1'b0;
        bank_dqm0   <= 4'hF;
        bank_row0   <= refresh_addr_rom;
    end
end

always @(posedge clk) begin
    if (!force_refresh_wram && (wram_req ^ wram_port_state)) begin
        bank_req1   <= 1'b1;
        bank_rfsh1  <= 1'b0;
        bank_we1    <= wram_we;
        bank_col1   <= wram_addr[CAS_WIDTH-1:0];
        bank_row1   <= wram_addr[18:CAS_WIDTH];
        bank_wdata1 <= wram_din;
        bank_dqm1   <= wram_dqm;
    end else begin
        bank_req1   <= need_refresh_wram;
        bank_rfsh1  <= 1'b1;
        bank_we1    <= 1'b0;
        bank_dqm1   <= 4'hF;
        bank_row1   <= refresh_addr_wram;
    end
end

// ---------------------------------------------------------------------
// Write-after-read DQ-bus spacing (CL2: one empty slot is enough -- spec S4
// open question #4, "carry over as-is, a DQ-bus electrical constraint, not
// project-specific"). Ported verbatim from sdram_amr.sv's `readcycles`.
reg [1:0] readcycles;
reg       writeblocked;
always @(posedge clk) writeblocked <= |readcycles;

// ---------------------------------------------------------------------
// Pipeline stage registers -- RAS -> CAS -> MASK -> LATCH, one cycle each,
// same shape as sdram_amr.sv S2, trimmed to 2 banks and CL2 only (no CL3
// branch -- this chip never runs CL3).
// #31 round 22: PORT_* widened 2->3 bits (5 values now, see the localparam
// comment) -- every stage of this pipeline just carries whatever width the
// tag is, so widening it here is the only change these regs need.
reg [2:0]           ras1_port, ras2_port;
reg [1:0]           ras_ba;
reg [CAS_WIDTH-1:0] ras_col;
reg                 ras_wr;
reg [31:0]          ras_wdata;
reg [3:0]           ras_dqm;

reg [2:0]            cas1_port, cas2_port;
reg [1:0]            cas_ba, cas2_ba;
reg [RAS_WIDTH-1:0]  cas_addr;   // becomes sd_addr the FOLLOWING cycle
reg                  cas_wr;
reg [31:0]           cas_wdata;
reg [3:0]            cas_dqm;

reg [2:0] mask2_port;
reg       mask_wr;

// #130 round 3 debug tap: a short shift-register history of mask_wr,
// purely additive, no fan-out into any functional signal. See the
// dbg_write_recent port comment above.
reg [3:0] write_recent_sr;

reg [2:0] latch1_port, latch2_port;

// #wideline: latch3 is ONE clk_ram cycle behind latch2 -- exactly where the
// burst's SECOND word (rom_addr+1's 4 bytes) sits on sd_data. The existing
// latch1->latch2 timing (and the ack toggle that anticipates it) is
// UNTOUCHED by this; latch3 only ever reads latch2_port, it never feeds
// back into anything the first beat's own pipeline depends on.
reg [2:0] latch3_port;

// ---------------------------------------------------------------------
// #130 debug shadow pipeline -- row+col address, carried alongside the
// port-tag pipeline above (cas1_port -> cas2_port -> mask2_port ->
// latch1_port -> latch2_port) so latch2_addr is valid on the exact same
// cycle latch2_port/sd_data_q are. Purely additive: no fan-out into any
// functional signal (sd_cmd/sd_addr/ack/dout are all untouched), so this
// cannot change this module's timing-critical behaviour, only observe it.
// ba is deliberately NOT carried -- bank0 is always PORT_ROM or PORT_ROMW
// (#31 round 22 added the latter, same bank) and bank1 is always PORT_WRAM
// in this design (see the PORT_* localparams above), so latch2_port alone
// still disambiguates which bank latch2_addr names.
reg [RAS_WIDTH-1:0] ras_row;
reg [18:0] cas1_addr, cas2_addr, mask_addr, latch1_addr, latch2_addr;

reg        drive_dq;
reg [31:0] dq_reg;
assign sd_data = drive_dq ? dq_reg : {32{1'bz}};

// #wideline: see the CAS-stage comment -- extends sd_dqm's unmask by one
// cycle to cover the burst's second word.
reg dqm_extend_r;
reg dqm_extend2_r;              // #227 CL3 only
reg [2:0]  mask3_port;          // #227 CL3 only
reg [18:0] mask3_addr;          // #227 CL3 only

// #75-style: register the physical bus one clk_ram behind the pins, matching
// source/nanomig/sdram.sv's proven read-capture margin (CL+2 slack instead
// of sampling the pins combinationally at exactly CAS_LATENCY).
reg [31:0] sd_data_q;
always @(posedge clk) sd_data_q <= sd_data;

always @(posedge clk, negedge reset_n) begin
    if (!reset_n) begin
        sd_cmd          <= CMD_NOP;
        sd_cke          <= 1'b0;
        sd_addr         <= 11'd0;
        sd_ba           <= 2'd0;
        sd_dqm          <= 4'hF;
        rom_port_state  <= 1'b0;
        wram_port_state <= 1'b0;
        romw_port_state <= 1'b0;
        bankbusy0       <= 5'h1F;
        bankbusy1       <= 5'h1F;
        init            <= 1'b1;
        reset_cnt       <= RESET_START;
        readcycles      <= 2'd0;
        drive_dq        <= 1'b0;
        ras1_port <= PORT_NONE; ras2_port <= PORT_NONE;
        cas1_port <= PORT_NONE; cas2_port <= PORT_NONE;
        mask2_port  <= PORT_NONE;
        latch1_port <= PORT_NONE;
        dqm_extend_r <= 1'b0;  // #wideline
        dqm_extend2_r <= 1'b0; // #227
        mask3_port   <= PORT_NONE;  // #227
    end else begin
        sd_cke   <= 1'b1;
        drive_dq <= 1'b0;

        bankbusy0 <= bankready0 ? bankbusy0 : bankbusy0 - 5'd1;
        bankbusy1 <= bankready1 ? bankbusy1 : bankbusy1 - 5'd1;

        sd_addr <= cas_addr;   // default: the CAS-stage column address, one
                                // cycle staged -- overridden below on a RAS
                                // pick, exactly sdram_amr.sv's own ordering.
        sd_dqm  <= 4'hF;

        if (init) begin
            sd_cmd <= CMD_NOP;
            if (bankready0) begin
                case (reset_cnt)
                    5'd20: cas_addr[10] <= 1'b1;          // precharge-all, set in advance
                    5'd19: sd_cmd <= CMD_PRECHARGE;
                    5'd15: sd_cmd <= CMD_AUTO_REFRESH;
                    5'd14: sd_cmd <= CMD_AUTO_REFRESH;
                    5'd13: sd_cmd <= CMD_AUTO_REFRESH;
                    5'd12: sd_cmd <= CMD_AUTO_REFRESH;
                    5'd11: sd_cmd <= CMD_AUTO_REFRESH;
                    5'd10: sd_cmd <= CMD_AUTO_REFRESH;
                    5'd9:  sd_cmd <= CMD_AUTO_REFRESH;
                    5'd8:  sd_cmd <= CMD_AUTO_REFRESH;
                    5'd3:  cas_addr <= MODE;
                    5'd2:  begin sd_cmd <= CMD_LOAD_MODE; sd_ba <= 2'b00; end
                    default: ;
                endcase
                reset_cnt <= reset_cnt - 5'd1;
                bankbusy0 <= BANK_DELAY[4:0];
                if (reset_cnt == 5'd0) begin
                    init      <= 1'b0;
                    bankbusy0 <= 5'd0;
                    bankbusy1 <= 5'd0;
                end
            end
        end else begin
            sd_cmd <= CMD_NOP;

            // ---- RAS stage: pick a bank (client, or refresh), issue ACTIVE
            ras1_port <= PORT_NONE;
            ras2_port <= ras1_port;

            if (ras1_port == PORT_NONE && cas1_port == PORT_NONE) begin
                readcycles <= {1'b0, readcycles[1]};

                if (bank_req0 && bankready0 && !(writeblocked && bank_we0)) begin
                    readcycles[0]  <= ~bank_we0;
                    if (CAS_LAT == 3) readcycles[1] <= ~bank_we0;  // #227: one more slot
                    // #31 round 22: route the port_state update to whichever
                    // client this transaction actually belongs to -- getting
                    // this wrong would either starve one client's edge-detect
                    // (it never sees its own req serviced) or falsely clear
                    // the other's.
                    if (!bank_rfsh0) begin
                        if (bank_owner0) romw_port_state <= sdcw_req;
                        else             rom_port_state  <= rom_req;
                    end
                    bankbusy0 <= BANK_DELAY[4:0];
                    ras_ba    <= 2'b00;
                    ras_col   <= bank_col0;
                    ras_row   <= bank_row0;  // #130 debug tap, see reg decl
                    ras_wr    <= bank_we0;
                    ras_wdata <= bank_wdata0;
                    ras_dqm   <= bank_dqm0;
                    ras1_port <= bank_rfsh0 ? PORT_REFRESH :
                                 (bank_owner0 ? PORT_ROMW : PORT_ROM);
                    sd_cmd    <= CMD_ACTIVE;
                    sd_addr   <= bank_row0;
                    sd_ba     <= 2'b00;
                end else if (bank_req1 && bankready1 && !(writeblocked && bank_we1)) begin
                    readcycles[0]  <= ~bank_we1;
                    if (CAS_LAT == 3) readcycles[1] <= ~bank_we1;  // #227: one more slot
                    if (!bank_rfsh1) wram_port_state <= wram_req;
                    bankbusy1 <= BANK_DELAY[4:0];
                    ras_ba    <= 2'b01;
                    ras_col   <= bank_col1;
                    ras_row   <= bank_row1;  // #130 debug tap, see reg decl
                    ras_wr    <= bank_we1;
                    ras_wdata <= bank_wdata1;
                    ras_dqm   <= bank_dqm1;
                    ras1_port <= bank_rfsh1 ? PORT_REFRESH : PORT_WRAM;
                    sd_cmd    <= CMD_ACTIVE;
                    sd_addr   <= bank_row1;
                    sd_ba     <= 2'b01;
                end
            end

            // ---- RAS -> CAS prep: latch the column address + write data --
            // #112 (2026-09-16): the auto-precharge '1' was landing at bit CAS_WIDTH
            // (8), not bit 10 -- the real, fixed auto-precharge pin on this chip,
            // per source/nanomig/sdram.sv's own proven construction
            // (`sd_addr_cas[10] <= 1'b1;`, RAS_WIDTH(11)/CAS_WIDTH(8), same chip,
            // same parameters). Auto-precharge silently never fired on any
            // READ/WRITE; every second access onward ACTIVATEd a bank that was
            // still open from the previous one -- a real SDRAM protocol violation
            // invisible to sim/sdram_model.v (it had no "already open" state until
            // this same commit) but reproducible on every real hardware soak this
            // ticket has run (docs/SDRAM_PORT.md, GAO round 22 read).
            if (ras2_port != PORT_NONE) begin
                cas_addr <= {1'b1, {(RAS_WIDTH-CAS_WIDTH-1){1'b0}}, ras_col}; // bit 10 = auto-precharge
                cas_wr    <= ras_wr;
                cas_dqm   <= ras_dqm;
                cas_wdata <= ras_wdata;
                cas_ba    <= ras_ba;
            end
            cas1_port <= ras2_port;
            cas1_addr <= {ras_row, ras_col};  // #130 debug tap, see reg decl

            // ---- CAS stage: issue READ/WRITE ------------------------------
            if (cas1_port != PORT_NONE) begin
                sd_ba <= cas_ba;
                if (cas_wr) begin
                    sd_cmd    <= CMD_WRITE;
                    bankbusy0 <= (cas_ba == 2'b00) ? BANK_WRITE_DELAY[4:0] : bankbusy0;
                    bankbusy1 <= (cas_ba == 2'b01) ? BANK_WRITE_DELAY[4:0] : bankbusy1;
                    drive_dq  <= 1'b1;
                    dq_reg    <= cas_wdata;
                    sd_dqm    <= cas_dqm;
                    dqm_extend_r <= 1'b0;  // #wideline: writes never burst (NO_WRITE_BURST=1)
                end else begin
                    sd_cmd <= CMD_READ;
                    sd_dqm <= 4'h0;   // CL2: enable all four byte lanes for the read
                    dqm_extend_r <= 1'b1;  // #wideline: arm beat 2's unmask for next cycle
                end
            end else begin
                dqm_extend_r <= 1'b0;  // #wideline: no read issuing this cycle, don't extend
            end
            // #wideline: DQM has the same latency as the command itself (CL2), so the
            // value sampled one cycle after the READ command governs the burst's SECOND
            // word the same way the command cycle's own DQM governs the first. Placed
            // after the block above so it can win over the 4'hF default regardless of
            // whether cas1_port also happens to be issuing a new command this same cycle.
            if (dqm_extend_r) sd_dqm <= 4'h0;
            // #227 CL3: data beats arrive READ+3/+4, so DQM must be low at
            // READ+1/+2 -- one cycle past the CL2 pair above.
            dqm_extend2_r <= dqm_extend_r;
            if (CAS_LAT == 3 && dqm_extend2_r) sd_dqm <= 4'h0;
            cas2_port <= cas1_port;
            cas2_ba   <= cas_ba;
            cas2_addr <= cas1_addr;  // #130 debug tap, see reg decl

            // ---- pump the pipeline (CL2: mask folds into the same cycle) -
            mask2_port <= mask_wr ? PORT_NONE : cas2_port;
            mask_wr    <= cas_wr;
            mask_addr  <= cas2_addr;  // #130 debug tap, see reg decl
            write_recent_sr <= {write_recent_sr[2:0], cas_wr};  // #130 round 3 debug tap

            // #227: CL3 adds one stage here (mask3), so latch1 and everything
            // after it see the data one clk_ram later, same as the chip.
            mask3_port  <= mask2_port;
            mask3_addr  <= mask_addr;
            latch1_port <= (CAS_LAT == 3) ? mask3_port : mask2_port;
            latch1_addr <= (CAS_LAT == 3) ? mask3_addr : mask_addr;  // #130 debug tap, see reg decl
        end
    end
end

// ---------------------------------------------------------------------
// Acknowledge + data return.
//
// Writes ack as soon as the pipeline guarantees the command issues -- there
// is no data to wait for, and by the time ras_wr/ras2_port are visible here
// the write's data/dqm are already latched into cas_wdata/cas_dqm (the RAS->
// CAS prep block above), so the client is free to change its bus the very
// next cycle without losing the write. Reads ack once the LATCH stage
// reaches them -- the same cycle rom_dout/wram_dout below starts reading
// live sd_data_q. Both timings, and the two-stage mask/latch shift itself,
// are ported unchanged from sdram_amr.sv's own acknowledge block.
reg [31:0] rom_dout_r, wram_dout_r;
assign rom_dout  = (latch2_port == PORT_ROM)  ? sd_data_q : rom_dout_r;
assign wram_dout = (latch2_port == PORT_WRAM) ? sd_data_q : wram_dout_r;

// #wideline: the second beat. Same shape as rom_dout/rom_dout_r one stage
// behind -- latch3_port==PORT_ROM is the cycle sd_data_q holds the burst's
// second word, so this needs no combinational "still live" arm the way
// rom_dout has: by the time anything reads rom_dout2, latch3 has long since
// moved on and only the registered value is ever wanted.
reg [31:0] rom_dout2_r;
assign rom_dout2 = rom_dout2_r;

always @(posedge clk, negedge reset_n) begin
    if (!reset_n) begin
        rom_ack     <= 1'b0;
        wram_ack    <= 1'b0;
        sdcw_ack    <= 1'b0;
        latch2_port <= PORT_NONE;
        latch3_port <= PORT_NONE;
        rom_dout_r  <= 32'd0;
        wram_dout_r <= 32'd0;
        rom_dout2_r <= 32'd0;
    end else begin
        if (ras_wr) begin
            case (ras2_port)
                PORT_ROM:  rom_ack  <= rom_req;
                PORT_WRAM: wram_ack <= wram_req;
                // #31 round 22: sdcw is always a write (bank_we0 forced 1 in
                // the request-latch block above), so this early "write acks
                // as soon as the command issues" branch is the one that
                // actually fires for it -- same reasoning as PORT_ROM/WRAM's
                // own write case.
                PORT_ROMW: sdcw_ack <= sdcw_req;
                default: ;
            endcase
        end

        latch2_port <= latch1_port;
        latch2_addr <= latch1_addr;  // #130 debug tap, see reg decl
        latch3_port <= latch2_port;  // #wideline: one cycle behind latch2

        case (latch1_port)
            PORT_ROM:  rom_ack  <= rom_req;
            PORT_WRAM: wram_ack <= wram_req;
            // #31 round 22: mirrors the ras_wr-gated branch above, same
            // idiom PORT_ROM/WRAM already use for a write whose port tag is
            // still visible when it reaches latch1_port -- harmless re-
            // assertion of the same ack value, not a second real ack.
            PORT_ROMW: sdcw_ack <= sdcw_req;
            default: ;
        endcase

        case (latch2_port)
            PORT_ROM:  rom_dout_r  <= sd_data_q;
            PORT_WRAM: wram_dout_r <= sd_data_q;
            default: ;
        endcase

        // #wideline: the burst's second word, captured one cycle after the
        // first regardless of what latch2_port is doing that cycle -- reads
        // sd_data_q, not rom_dout/rom_dout_r, so it is unaffected by rom_dout's
        // own combinational "still on latch2" arm above.
        if (latch3_port == PORT_ROM) rom_dout2_r <= sd_data_q;
    end
end

// ---------------------------------------------------------------------
// GAO round 20 debug taps (#112 gate 1, 2026-09-15) -- see the port block
// above and docs/captures/r20_plan.md.
assign dbg_sd_cmd    = sd_cmd;
// #31 round 22: these taps stay 2 bits wide (unchanged jcapture bus format,
// #130) even though the internal port tag is now 3 bits -- PORT_ROMW (3'd4)
// truncates to 2'b00, aliasing PORT_NONE in this debug view only. Not a
// functional signal; the #130 investigation these bits were built for is
// already resolved and never needed to see this new value.
assign dbg_ras1_port = ras1_port[1:0];
assign dbg_cas1_port = cas1_port[1:0];
assign dbg_bankbusy0 = bankbusy0;
assign dbg_bankbusy1 = bankbusy1;
assign dbg_need_refresh_rom   = need_refresh_rom;
assign dbg_need_refresh_wram  = need_refresh_wram;
assign dbg_force_refresh_rom  = force_refresh_rom;
assign dbg_force_refresh_wram = force_refresh_wram;
assign dbg_refresh_addr_rom   = refresh_addr_rom;
assign dbg_refresh_addr_wram  = refresh_addr_wram;

// GAO round 22 debug taps (#112 gate 1, 2026-09-16) -- see the port block
// above.
assign dbg_bank_row0  = bank_row0;
assign dbg_bank_row1  = bank_row1;
assign dbg_bank_rfsh0 = bank_rfsh0;
assign dbg_bank_rfsh1 = bank_rfsh1;

// #130 debug taps -- see the port block and reg-decl comments above.
assign dbg_sd_data_q   = sd_data_q;
assign dbg_latch2_port = latch2_port[1:0];  // #31 round 22: see dbg_ras1_port comment
assign dbg_latch2_addr = latch2_addr;
assign dbg_write_recent = write_recent_sr;

endmodule

// ---------------------------------------------------------------------------
// Per-bank manual-refresh scheduler -- generic (rowbits-parameterised),
// adapted from sdram_amr.sv's own refresh_schedule but computed off a real
// clk_ram frequency (this build's clk_ram varies -- 78.0 MHz per the
// 2026-09-14 golden sample, docs/captures/bank_interleave_spec.md S3) rather
// than a `define'd tCK, using the same real-arithmetic idiom already proven
// to compile under this project's Icarus toolchain in source/nanomig/sdram.sv.
`ifdef YOSYS
`define BK2_ITOR(x) $itor(x)
`define BK2_RTOI(x) $rtoi(x)
`else
`define BK2_ITOR(x) (real'(int'(x)))
`define BK2_RTOI(x) (int'(real'(x)))
`endif

module refresh_schedule #(
    parameter ROWBITS          = 11,
    parameter RAM_CLOCK_SPEED  = 78_000_000,
    parameter real TREF_MS     = 64.0,
    // #125 (2026-09-17, a community member's refresh question): the chip's own
    // datasheet (docs/datasheets/EM638325_Rev-3.2.pdf, "AutoRefresh
    // command") states 4096 refresh cycles/64ms (tREFI 15.6us) as ITS
    // spec, not derived from 2**ROWBITS (2048 -- our own per-bank row
    // count). That datasheet figure is already 2x more conservative than
    // the physical per-row minimum (64ms/2048 rows = 31.25us), and 2x is
    // exactly the shortfall #124 measured under 100%-duty saturated
    // traffic (real interval ~2x TICKS_PER_REFRESH). Targeting the
    // datasheet's own number instead of the bare row-count derivation
    // gives that margin back -- refresh twice as often as strict row
    // coverage requires, absorbing #124's worst-case shortfall instead of
    // sitting exactly at the floor it eats into.
    //
    // 2026-09-17: 4096 (the full datasheet figure) REGRESSED boot on real
    // hardware (0xD126, Dennis: black screen 3-4/4 cold boots) at the
    // same clock that booted clean 16/16 at the OLD 2048 basis --
    // parked, not reverted, pending a real mechanism finding. Dennis's
    // call: try the midpoint, 3072, as a bisection data point before the
    // boot-time sim work that would otherwise come first. NOT yet
    // verified in sim at this value beyond the existing regression
    // benches (which check correctness/protocol, not boot-time timing).
    parameter integer REFRESH_CYCLES = 3072
) (
    input  wire clk,
    input  wire reset_n,
    input  wire refreshing,
    input  wire allow,
    output wire refresh_req,
    output wire refresh_force,
    output wire [ROWBITS-1:0] addr
);

localparam real CLK_PERIOD_NS = 1.0e9 / `BK2_ITOR(RAM_CLOCK_SPEED);
// Target REFRESH_CYCLES completions per TREF_MS (the chip's own datasheet
// spec), NOT 2**ROWBITS (our per-bank row count) -- see REFRESH_CYCLES
// comment above. addr_r still wraps mod 2**ROWBITS (unchanged below), so
// this only changes the PACE, not the addressing.
localparam integer TICKS_PER_REFRESH =
    `BK2_RTOI((TREF_MS * 1.0e6) / CLK_PERIOD_NS / `BK2_ITOR(REFRESH_CYCLES)) - 2;
localparam integer FORCE_TIME = TICKS_PER_REFRESH - 4;
localparam CNT_W = $clog2(TICKS_PER_REFRESH + 1);

reg [CNT_W-1:0]   refresh_count;
reg               need_refresh_r, force_refresh_r;
reg [ROWBITS-1:0] addr_r;

assign refresh_req   = (allow & need_refresh_r) | force_refresh_r;
assign refresh_force = force_refresh_r;
assign addr           = addr_r;

always @(posedge clk or negedge reset_n) begin
    if (!reset_n) begin
        addr_r          <= {ROWBITS{1'b0}};
        refresh_count   <= {CNT_W{1'b0}};
        need_refresh_r  <= 1'b0;
        force_refresh_r <= 1'b0;
    end else begin
        refresh_count <= refresh_count + 1'b1;

        if (refreshing) begin
            need_refresh_r  <= 1'b0;
            force_refresh_r <= 1'b0;
            addr_r          <= addr_r + 1'b1;
        end

        if (refresh_count == TICKS_PER_REFRESH[CNT_W-1:0]) begin
            need_refresh_r <= 1'b1;
            refresh_count  <= {CNT_W{1'b0}};
        end

        if (refresh_count == FORCE_TIME[CNT_W-1:0]) force_refresh_r <= need_refresh_r;
    end
end

endmodule
`default_nettype wire
