//
// pce_sdram_ctrl.v - the PC Engine's two memory clients, on NanoMig's controller.
//
// Replaces rtl/memory_ctrl.v + rtl/pce_slots.v. Same job, different design:
// see docs/SDRAM_PORT.md for why, and source/nanomig/README.md for the four
// choices this gets right that memory_ctrl got wrong.
//
// **The port list is memory_ctrl's, plus one input.** That is deliberate --
// everything upstream (rom_loader, pce_top, the VDC) is unchanged, so the only
// new code in this build is this file. `vram_rd` is the addition; see below.
//
//
// WHAT SITS ON WHICH PORT
// -----------------------
//   chipset port  <- the VDC's VRAM. Cannot be stalled, so it gets priority
//                    and a fixed latency.
//   cpu port (p2) <- rom_loader: the ROM copy, then the CPU's fetches.
//                    ROM_RDY stalls the HuC6280, so latency here is free.
//
// That split is the whole point. memory_ctrl had one shared port and the two
// clients fought over it for a week.
//
//
// SYNC = VIDEO_CE, WITH A FREE-RUNNING FAILSAFE   (#86, 2026-09-06)
// ----------------------------------------------------------------
// NanoMig drives `sync` from the Amiga's chipset clock enable:
//
//     wire sdram_sync = clk7_en;
//
// clk7_en is the Amiga chipset's OWN clock enable, so sync and the chipset it
// serves cannot drift. Our analogue is `video_ce` (= huc6260 CLKEN = the VDC's
// dot strobe): it tracks whatever dot clock the game selects. That is the
// property that matters -- a sync SLOWER than the VDC's dot clock structurally
// under-serves it (HuC6270 VDC Manual: the VRAM schedule is one 1-dot slot per
// character cycle).
//
// The previous design recovered `sync` from `video_dhclk`/`video_dlclk`, which
// in pcehero_nano_top.v came from a FREE-RUNNING frp_* generator fixed at
// 16 clk_108m (~5.37 MHz). #86 (sim/tb_sync.v, rungs 1-2-3) measured that at
// the 7.16 MHz dot clock R-Type II selects: access coverage 0.81, ~1/4 of the
// VDC's VRAM writes lost -> garbled tiles. Any VIDEO_CE-tracking source: 0
// wrong words.
//
// A raw VIDEO_CE tap, though, dies on a stall: VIDEO_CE stops every
// end-of-line (CLKEN freeze) and for the whole ~6 ms boot VRAM-clear pass (the
// VDC is held in core_reset). With sync gone the controller and its refresh
// die with it -- the "sync-death" deadlock, GAO round 5. So:
//
//     sync = video_ce edge   OR   (failsafe timer >= FAILSAFE_CLKRAM)
//
// The failsafe free-runs sync only while `video_ce` is quiet. FAILSAFE_CLKRAM
// (20 clk_108m, ~4.1 MHz) is > the 9-clk_108m access cycle and slower than the
// slowest real dot clock (16 clk_108m = 5.37 MHz), so a slow-but-live dot
// clock is never fought; under-counting sync only makes refresh MORE frequent,
// which is safe. #86 verified: forced 600-dot VIDEO_CE stall -> 343 failsafe
// syncs, VRAM coherent throughout, sim completes.
//
// Note what sync does NOT do: it does not make the memory cycle wait. The
// controller derives its own schedule and begins at the next sync. A sync that
// arrives mid-cycle is MISSED, not deadlocked -- throughput drops, the machine
// keeps running. At 86.4 MHz a cycle is 9 clocks (104 ns) and a dot at
// 10.74 MHz is 93 ns, so that mode runs at one access per two dots. Slower,
// not frozen.
//
//
// WHY `vram_rd` HAD TO BE ADDED
// -----------------------------
// **The one port memory_ctrl did not have, and the reason it wasted half the
// memory bandwidth.**
//
// memory_ctrl issued a VRAM access in EVERY VDP slot whether the VDC wanted one
// or not -- it had no way to know, because nothing told it. NanoMig serves one
// port per sync, chipset first, so doing that here would mean the VDC claims
// every slot and the CPU never gets one.
//
// **CORRECTED 2026-08-30, after hardware.** This comment used to claim that
// most slots are genuinely idle -- inferred from INTEGRATION.md's "one access
// per 199 ns" demand figure -- and that wiring VRAM0_RD through would therefore
// let idle slots fall to the CPU. **That is wrong.** `huc6270.vhd` line 1659
// asserts `RAM_RD` as the DEFAULT of its slot decoder and clears it only in the
// `others` case, so the VDC asks in nearly every slot. Wiring VRAM0_RD through
// is still right -- it skips the genuinely idle slots -- but it is nowhere near
// enough on its own, and the CPU starved in S_FETCH until the fairness flag
// below was added. Inference from a budget figure, contradicted by the source.
//
// `pce_top_extram.vhd` already exposes VRAM0_RD and the top already carries it
// as `o_vram0_rd` -- it simply was never connected to the memory controller.
//
//
// THE CPU PORT IS BYTE-ADDRESSED AND WANTS 32 BITS
// ------------------------------------------------
// rom_loader speaks memory_ctrl's language: a 23-bit BYTE address, single-byte
// writes, and a 32-bit `ram_dout_w` that feeds its one-line cache.
//
// NanoMig's port is 16-bit word addressed. So:
//
//   write  one access.  p2_addr = ram_addr[22:1]
//                       p2_din  = {ram_din, ram_din}   (replicated)
//                       p2_ds   = the byte mask -- ACTIVE HIGH, 0 = write this
//                                 byte. Getting that backwards is silent.
//
//   read   ONE wide access via CHIP48_BURST=1. For a 4-byte-aligned address
//          (addr_0=0) sdram.sv delivers beat0's 32 bits split as
//          p2_dout (hi 16) + p2_dout48[47:32] (lo 16); C_RD1 reassembles
//          ram_dout_w = {p2_dout48[47:32], p2_dout} in the loader's byte order.
//
// **The 2-access stitch (C_RD0 -> C_RD1A -> C_RD1) was removed 2026-09-02.**
// It LIVELOCKED C_RD1 on hardware -- Instrument A2-min read cst_stuck = C_RD1
// (state 3) on 10/10 cold power-ups, the CPU never made forward progress past
// its first fetch, so the reset vector was never fetched. The C_RD1A cycle that
// dropped p2_cs mid-read is the suspect. Single wide read is what every
// reference design does. sim/tb_romload.v: 0/8192 and 0/262144 with burst.
//
//
// `ram_busy` MEANS EXACTLY WHAT IT MEANT BEFORE
// ---------------------------------------------
// rom_loader's protocol, unchanged and load-bearing:
//
//     assert ram_req  ->  busy rises (accepted)
//     drop ram_req    ->  busy falls (DONE, and ram_dout/ram_dout_w are valid)
//
// Data valid on the FALLING edge of busy. memory_ctrl latched its result in the
// same cycle it cleared busy, and rom_loader reads `ram_dout_w` when it sees
// `!ram_busy`. Reproduced exactly here. Getting this half a cycle wrong is what
// "every read was stale" looked like on 2026-08-25.
//
//
// Read path: 2-access stitch -> CHIP48_BURST single wide read, 2026-09-02
// (sim clean; hardware pending).
//

module pce_sdram_ctrl #(
    // Forwarded to sdram.sv. Delays the internal cycle-start (`sync_i`) by
    // SYNC_DELAY-1 clk_108m after the internal dot edge. #86 picked 3 (was 4):
    // the sim access-window is [2,4] at the 7.16 MHz dot clock, so 3 leaves one
    // dot-cycle of margin where 4 had none. sim/tb_vram.v / tb_sync.v sweep it.
    parameter SYNC_DELAY = 3,
    // Failsafe sync period, clk_108m cycles. While `video_ce` is quiet the
    // failsafe free-runs `sync` at this rate so the controller and its refresh
    // survive a VIDEO_CE stall (end-of-line CLKEN freeze; the boot VRAM clear).
    // 20 > the 9-clk access cycle and slower than the slowest real dot
    // (16 clk = 5.37 MHz), so a live dot clock is never fought. #86.
    // sim/tb_sync.v raises it to disable the failsafe for the sync-death case.
    parameter FAILSAFE_CLKRAM = 20,
    // #101 EXPERIMENT KNOB, default 0 = no behaviour change. When 1, the chipset
    // (VDC) read is un-gated from `sync`: `ch_cs` asserts as soon as a request
    // is pending (here), and sdram.sv's STATE_RAS launches CMD_ACTIVE on `cs`
    // without waiting for its sync edge (forwarded below). The refresh time base
    // and the CPU/p2 port stay sync-gated. sim/tb_vram91.v drives it; the real
    // build never sets it. See PCEHeroTN #101.
    parameter UNGATE_CHIPSET = 0
) (
    input  wire        clk_27m,      // clk_sys, 43.2 MHz -- name kept from memory_ctrl
    input  wire        clk_108m,     // clk_ram, 86.4 MHz -- the controller's logic
    input  wire        clk_sdram,    // clk_ram_sdram, 86.4 MHz shifted 270 deg
    input  wire        bus_reset_n,

    // **Word-write mode for the ROM load.** source/mist/sdram.v -- the core we
    // are porting -- loads the ROM with DQM 00, a full 16-bit word, and reserves
    // byte masking for the running CPU writing work RAM. Our loader byte-masked
    // all 262144 ROM writes, which no original does.
    input  wire [15:0] ram_din16,
    input  wire        ram_wword,

    // The VDC's dot strobe (huc6260 CLKEN, clk_27m domain). The sync source --
    // see the SYNC header. Replaces video_dhclk/video_dlclk off the frp_* gen.
    input  wire        video_ce,

    // CPU / ROM port -- byte addressed
    input  wire [7:0]  ram_din,
    input  wire        ram_req,
    input  wire        ram_write,
    input  wire [22:0] ram_addr,
    output reg  [7:0]  ram_dout,
    output reg  [31:0] ram_dout_w,
    output reg         ram_busy,

    // VDC / VRAM port -- 16-bit word addressed, unstallable
    input  wire [15:0] vram_din,
    input  wire        vram_write,
    input  wire        vram_rd,      // **the addition.** See the header.
    input  wire [16:0] vram_addr,
    output reg  [15:0] vram_dout,

    input  wire        bus_rfsh_n,   // unused: this controller refreshes itself
    output wire        mem_ready,

    // A clk_27m-domain copy of the internal `sync` pulse, for consumers on that
    // clock -- the top's VRAM-clear counter, which used to count video_dlclk
    // edges. `sync` is one clk_108m wide and a clk_27m reader can fall between
    // two; this crosses a toggle and edge-detects, so every sync yields exactly
    // one clk_27m tick (failsafe-backed, so it keeps ticking through the clear).
    output wire        sync_tick_27m,

    // **The controller's own state.** The ROM copy is 262144 WRITES; the verify
    // is the first READ this controller has ever performed, and reads take two
    // chained accesses -- a path that had never executed until the loader hung
    // on it. Rule 0: what in this design has never been executed?
    output wire [2:0]  cstate_out,
    output wire        dbg_sync,     // GAO: the sync pulse sdram.sv gates STATE_RAS on
    output wire [3:0]  dbg_sdst,     // GAO: sdram.sv's own FSM state
    output wire        dbg_p2ack,    // GAO: p2_ack from sdram.sv (p2_done edge-detects this)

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

// VRAM lives in the top quarter of the chip, well clear of the ROM at 0.
// 32K words is the PC Engine's whole VRAM; vram_addr[16] is unused because the
// address is already in words.
localparam [21:0] VRAM_BASE = 22'h300000;

// ---------------------------------------------------------------------------
// SYNC -- the VDC dot edge (video_ce) with a free-running failsafe. See the
// SYNC header for why. #86, 2026-09-06 (sim/tb_sync.v).
//
// video_ce comes from the VDC on clk_27m, which is the SAME PLL as clk_108m at
// an exact 1:2, edge-aligned (clocks.v) -- so this is a related-clock sample,
// not a true CDC. One clk_108m FF + edge-detect catches the pulse the cycle it
// arrives, matching the latency the old video_dlclk `dot_d` FF had. The extra
// clk_108m of a 2-FF synchroniser here shifts the access window and was
// measured to break coherence (tb_vram bad_final -> 0 with 1 FF).
reg video_ce_d = 1'b0;
always @(posedge clk_108m) video_ce_d <= video_ce;
wire video_ce_edge = video_ce & ~video_ce_d;

// Failsafe: free-run sync only while video_ce is quiet. fs_cnt counts clk_108m
// since the last sync; at FAILSAFE_CLKRAM it fires one sync and clears.
localparam FS_W = $clog2(FAILSAFE_CLKRAM + 1);
reg  [FS_W-1:0] fs_cnt = {FS_W{1'b0}};
wire fs_fire = (fs_cnt >= FAILSAFE_CLKRAM);
wire sync = video_ce_edge | fs_fire;
always @(posedge clk_108m) begin
    if (sync)          fs_cnt <= {FS_W{1'b0}};
    else if (!fs_fire) fs_cnt <= fs_cnt + 1'b1;
end

// clk_27m-domain copy of `sync` (see the port comment): a toggle crossed with
// 2 FFs and edge-detected on clk_27m. sync's minimum spacing is ~4 clk_27m
// (a real dot period), well inside what a toggle+2FF resolves.
reg sync_tog = 1'b0;
always @(posedge clk_108m) if (sync) sync_tog <= ~sync_tog;
reg st_s1 = 1'b0, st_s2 = 1'b0, st_s3 = 1'b0;
always @(posedge clk_27m) begin
    st_s1 <= sync_tog;
    st_s2 <= st_s1;
    st_s3 <= st_s2;
end
assign sync_tick_27m = st_s2 ^ st_s3;

// ---------------------------------------------------------------------------
// The controller.
wire        sd_cke, sd_cs, sd_we, sd_ras, sd_cas;
wire [10:0] sd_addr;
wire [3:0]  sd_dqm;
wire [1:0]  sd_ba;

// chipset port -- the VDC
reg  [21:0] ch_addr;
reg  [15:0] ch_din;
reg         ch_cs, ch_we;
wire [15:0] ch_dout;
wire        ch_ack;

// cpu port -- rom_loader
reg  [22:0] p2_addr;
reg  [15:0] p2_din;
reg  [1:0]  p2_ds;
reg         p2_cs, p2_we;
wire [15:0] p2_dout;
wire [47:0] p2_dout48;   // CHIP48_BURST: beat0 low half is p2_dout48[47:32]
wire        p2_ack;

sdram #(
    .DATA_WIDTH       (32),
    .RAS_WIDTH        (11),
    .CAS_WIDTH        (8),
    .RAM_CLOCK_SPEED  (86_400_000),
    // The SLOWEST dot clock, not the nominal one. This feeds only the refresh
    // divider, which counts sync pulses: under-estimating the sync rate makes
    // refresh happen MORE often than needed, which is safe. Over-estimating
    // loses data, and refresh has already been silently off once here.
    .SYNC_CLOCK_SPEED (5_370_000),
    .CHIP48_BURST     (1),   // single wide CPU read -- see C_RD1
    .SYNC_DELAY       (SYNC_DELAY),
    .UNGATE_CHIPSET   (UNGATE_CHIPSET)   // #101
) ram (
    .clk       (clk_108m),
    .reset_n   (bus_reset_n),
    .ready     (mem_ready),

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
    .refresh   (1'b0),      // the controller's own timer handles it

    .din       (ch_din),
    .dout      (ch_dout),
    .dout48    (),
    .addr      (ch_addr),
    .ds        (2'b00),     // VRAM is always a full 16-bit word
    .cs        (ch_cs),
    .we        (ch_we),
    .ack       (ch_ack),

    .p2_din    (p2_din),
    .p2_dout   (p2_dout),
    .p2_dout48 (p2_dout48),
    .p2_addr   (p2_addr),
    .p2_ds     (p2_ds),
    .p2_cs     (p2_cs),
    .p2_we     (p2_we),
    .p2_ack    (p2_ack)
);

// **The chip gets the SHIFTED clock; the controller runs on clk_108m.**
// Unshifted, the chip samples on the same edge our logic switches on, with no
// margin -- measured as one bad word in millions. See clocks.v.
assign O_sdram_clk   = clk_sdram;
assign O_sdram_cke   = sd_cke;
assign O_sdram_cs_n  = sd_cs;
assign O_sdram_ras_n = sd_ras;
assign O_sdram_cas_n = sd_cas;
assign O_sdram_wen_n = sd_we;
assign O_sdram_addr  = sd_addr;
assign O_sdram_ba    = sd_ba;
assign O_sdram_dqm   = sd_dqm;

// ---------------------------------------------------------------------------
// ack is a TOGGLE, not a level. Reading it as a level hangs on the first
// access and looks exactly like a dead controller.
reg ch_ack_d = 0;
always @(posedge clk_108m) ch_ack_d <= ch_ack;
wire ch_done = (ch_ack != ch_ack_d);

// **ticket #72 -- the CPU-port FSM below runs on clk_27m (= clk_sys), like
// memory_ctrl.v:135 and rom_loader itself.** That removes the 7-wire
// ram_req/ram_busy/ram_dout_w handshake crossing entirely: rom_loader and this
// FSM are now the same clock. What is left is the p2_* interface to sdram.sv,
// which is the clk_27m <-> clk_108m boundary -- fed held-stable data, exactly
// the split memory_ctrl.v already ships (its sdram_seq on clk_27m, its command
// engine on clk_108m).
//
// p2_ack is a 1-clk_108m-wide TOGGLE pulse; a half-rate clk_27m consumer can
// fall entirely between two of its edges and miss it. So 2-FF synchronise the
// toggle into clk_27m and edge-detect there (p2_done_sys).
//
// **#72b -- the read-data return needs a SETTLE WAIT, not an immediate latch.**
// The pre-#72 comment here claimed sdram.sv "registers p2_dout / p2_dout48 at
// STATE_READ_0, one clk_108m BEFORE it flips p2_ack". That is BACKWARDS:
// sdram.sv:386-388 writes p2_dout and toggles p2_ack on the SAME clk_108m edge
// (STATE_READ_0), and for a 4-byte-aligned CPU read p2_dout48[31:0] is written
// a further clk_108m later at STATE_READ_1 (sdram.sv:428-432, addr_0=0 branch).
// So the clk_108m -> clk_27m data return is NOT long-settled when p2_done_sys
// lands -- and round 8 (2026-09-03, S1 presses 1-2) showed it: non-deterministic
// single-/multi-bit wrong ROM bytes, error count swinging 4 <-> 18 boot to boot,
// the reset vector itself corrupted once. #72 (FSM onto clk_27m) killed the
// wrong-ADDRESS cache-line corruption; this is the wrong-BIT residual on the
// data return that #71's "does not prove" line flagged.
//
// memory_ctrl.v -- the protected reference -- never latches on the completing
// edge: memory_ctrl.v:239 gates `ram_dout <= RamDbi` on `wait3 >= 2`, an
// explicit 2-clk_27m settle after its clk_108m command engine is done, and its
// comment (memory_ctrl.v:196-217) records that latching early "captured the
// PREVIOUS transaction's data ... Every read was stale". The NanoMig port
// dropped that wait. C_RDS below is the port of it: p2_done_sys -> wait
// P2_SETTLE clk_27m -> THEN read {p2_dout48[47:32], p2_dout} directly. By that
// edge the clk_108m registers have held their values for p2_done_sys latency
// (2-3 clk_27m) + P2_SETTLE more -- ~5 clk_27m, many clk_108m -- so the clk_27m
// capture never lands near a clk_108m update of them. Costs P2_SETTLE clk_27m
// (~46 ns) per cache miss; ROM_RDY stalls the CPU on a miss anyway, so CPU-port
// latency here is free (see the module header).
localparam [1:0] P2_SETTLE = 2'd2;   // == memory_ctrl.v:239 `wait3 >= 2`
reg [1:0] p2_wait = 2'd0;

reg p2_ack_s1 = 0, p2_ack_s2 = 0, p2_ack_s3 = 0;
always @(posedge clk_27m or negedge bus_reset_n) begin
    if (!bus_reset_n) begin
        p2_ack_s1 <= 1'b0;
        p2_ack_s2 <= 1'b0;
        p2_ack_s3 <= 1'b0;
    end else begin
        p2_ack_s1 <= p2_ack;
        p2_ack_s2 <= p2_ack_s1;
        p2_ack_s3 <= p2_ack_s2;
    end
end
wire p2_done_sys = (p2_ack_s2 != p2_ack_s3);

// ---------------------------------------------------------------------------
// THE VDC. Request captured at the dot edge, because the VDC drives its address
// and write-enable COMBINATIONALLY for one dot period and there is nothing to
// stall. Held until served; the controller samples cs continuously while it
// waits for its slot, exactly as NanoMig drives it.
// **FAIRNESS. Without this the CPU never gets a single memory slot.**
//
// `sdram.sv` serves the chipset port first, unconditionally:
//
//     if (cs && !refresh) ... else if (refreshcnt == 0) ... else if (p2_cs) ...
//
// And `huc6270.vhd` asserts `RAM_RD` as the DEFAULT of its slot decoder
// (line 1659), clearing it only in the `others` case. So the VDC asks for a
// read in nearly every slot, takes every one, and `rom_loader` sits in
// `S_FETCH` forever waiting for a `ram_busy` that never rises.
//
// Measured exactly that on hardware: loader completed, core released, state 5.
//
// **`memory_ctrl` alternated rather than ranking**, which is why the old design
// worked at all -- and it is the one thing the old design got right that this
// one did not. Strict alternation costs the VDC half its slots though, so this
// only yields when the CPU is ACTUALLY waiting: the VDC keeps every slot it
// asks for until the CPU has a request outstanding, and then gives up one.
//
// The CPU misses its line cache on roughly one fetch in four, so the VDC loses
// far fewer slots than a fixed alternation would take from it.
// **Take two.** The first attempt guarded the ASSERTION of ch_cs:
//
//     if (sync && !ch_cs && (vram_rd||vram_write) && !(cpu_pending && ch_had_last))
//
// and it did nothing, because `ch_cs` is HELD until `ch_done` and a chipset
// access runs ~9 clk_ram against a ~12-cycle dot. So `ch_cs` is high across
// most syncs, `!ch_cs` makes the whole condition false, and `sdram.sv` -- which
// only ever looks at `cs` -- serves the chipset regardless. The yield never got
// a chance to happen. Measured: still S_FETCH.
//
// **So make the yield explicit rather than a side effect of assertion.** When an
// access completes and the CPU is waiting, claim the NEXT sync for it: `ch_cs`
// is already low at that point, and simply not re-asserting means `sdram.sv`
// sees only `p2_cs` and must serve it.
reg yield_next = 1'b0;
// The CPU-port state machine's encoding, declared here because the
// arbitration below needs to know what state it is in.
localparam C_IDLE = 3'd0,
           C_WR   = 3'd1,
           C_RD0  = 3'd2,
           C_RD1  = 3'd3,
           C_DONE = 3'd4,
           C_RD1A = 3'd5,   // one cycle with p2_cs LOW between the two halves
           C_RDS  = 3'd6;   // #72b: settle wait before latching the read data
                            // (== memory_ctrl.v:239 `wait3 >= 2`)
reg [2:0]  cstate = C_IDLE;
assign cstate_out = cstate;
assign dbg_sync   = sync;
assign dbg_sdst   = ram.state;
assign dbg_p2ack  = p2_ack;

// **`p2_cs` is the wrong signal to key the yield off.** It says "a request is
// asserted right now"; what the arbiter needs is "the CPU still wants memory".
//
// Those differ for exactly one cycle -- `C_RD1A`, which drops `p2_cs` on purpose
// so the second half of a read is an independent transaction. If the VDC
// happens to finish during that cycle, the CPU looks idle, no yield is granted,
// and the VDC (which asserts a read in nearly every slot) takes every slot from
// then on. Measured: the controller sits in `C_RD1` and the second half is
// never served.
//
// An interaction between the two most recent fixes, and neither is wrong on its
// own. Keying on the state machine's intent rather than its instantaneous
// output removes the coupling entirely.
wire cpu_pending = (cstate != C_IDLE) && (cstate != C_DONE);

// **#72: cstate now lives in clk_27m; this arbiter is clk_108m.** Synchronise
// the single DERIVED bit into clk_108m -- not the raw 3-bit cstate, so a
// state caught mid-transition cannot momentarily decode to a bogus value. The
// yield decision then lags the real cstate by <=2 clk_108m (~23 ns, well
// inside a dot period): worst case the CPU waits one extra dot for a slot,
// which is the same "throughput drops, machine keeps running" trade the
// header describes.
reg cpu_pending_s1 = 1'b0, cpu_pending_ram = 1'b0;
always @(posedge clk_108m or negedge bus_reset_n) begin
    if (!bus_reset_n) begin
        cpu_pending_s1  <= 1'b0;
        cpu_pending_ram <= 1'b0;
    end else begin
        cpu_pending_s1  <= cpu_pending;
        cpu_pending_ram <= cpu_pending_s1;
    end
end

always @(posedge clk_108m or negedge bus_reset_n) begin
    if (!bus_reset_n) begin
        ch_cs       <= 1'b0;
        ch_we       <= 1'b0;
        ch_addr     <= 22'd0;
        ch_din      <= 16'd0;
        vram_dout   <= 16'd0;
        yield_next  <= 1'b0;
    end else begin
        // #101: the guard widens to also fire between syncs when the knob is on
        // and a chipset request is pending and we are not mid-yield. At
        // UNGATE_CHIPSET=0 this is exactly `if (sync)`.
        if (sync || (UNGATE_CHIPSET && !yield_next && !ch_cs
                     && (vram_rd || vram_write))) begin
            if (yield_next) begin
                // This sync belongs to the CPU. ch_cs is already low, and not
                // re-asserting it is what actually hands the slot over.
                yield_next <= 1'b0;
            end else if (!ch_cs && (vram_rd || vram_write)) begin
                ch_addr <= VRAM_BASE + {6'd0, vram_addr[15:0]};
                ch_din  <= vram_din;
                ch_we   <= vram_write;
                ch_cs   <= 1'b1;
            end
        end

        // Completion is checked independently of the arbitration above -- an
        // `else if` here would drop an ack that lands on the same cycle as a
        // sync, and that is a stall you would spend a build finding.
        if (ch_done) begin
            ch_cs <= 1'b0;
            if (!ch_we) vram_dout <= ch_dout;
            // The VDC just had a slot. If the CPU is waiting, it gets the next
            // one -- exactly one, so the CPU can never hold the port either.
            if (cpu_pending_ram) yield_next <= 1'b1;
        end
    end
end

// ---------------------------------------------------------------------------
// THE CPU / ROM PORT.
//
// A write is one access. A read is two, assembling the 4-byte line rom_loader
// caches. `ram_busy` follows memory_ctrl's contract exactly: high on accept,
// low when the data is valid.
//
// **#72: this FSM runs on clk_27m (= clk_sys), the same clock as rom_loader,
// exactly as memory_ctrl.v:135 runs its sdram_seq.** ram_req / ram_addr /
// ram_din / ram_write / ram_busy / ram_dout / ram_dout_w therefore no longer
// cross a clock boundary at all. The only crossing on this port is now
// FSM <-> sdram.sv (p2_cs / p2_addr / p2_din / p2_ds / p2_we out, p2_ack /
// p2_dout / p2_dout48 back) -- clk_27m <-> clk_108m, related 2:1 off one PLL,
// with p2_addr/din/ds/we held for the whole transaction and p2_ack 2-FF
// synchronised in above (p2_done_sys).

reg [15:0] word0;

always @(posedge clk_27m or negedge bus_reset_n) begin
    if (!bus_reset_n) begin
        cstate     <= C_IDLE;
        p2_cs      <= 1'b0;
        p2_we      <= 1'b0;
        p2_ds      <= 2'b11;
        p2_addr    <= 23'd0;
        p2_din     <= 16'd0;
        ram_busy   <= 1'b0;
        ram_dout   <= 8'd0;
        ram_dout_w <= 32'd0;
        word0      <= 16'd0;
        p2_wait    <= 2'd0;
    end else begin
        case (cstate)

        C_IDLE:
            if (ram_req && mem_ready) begin
                ram_busy <= 1'b1;          // accepted
                if (ram_write) begin
                    p2_addr <= {1'b0, ram_addr[22:1]};
                    p2_din  <= ram_wword ? ram_din16 : {ram_din, ram_din};
                    // DQM: 0 = write this byte. Even byte -> mask the high one.
                    p2_ds   <= ram_wword ? 2'b00
                                         : (ram_addr[0] ? 2'b01 : 2'b10);
                    p2_we   <= 1'b1;
                    p2_cs   <= 1'b1;
                    cstate  <= C_WR;
                end else begin
                    // **TWO accesses, assembling the full 32-bit cache line.**
                    //
                    // `rom_loader.v` (lean, post-3ac5307) has a 32-bit / 4-byte
                    // line: `line_data[31:0]`, tag on `rom_a[21:2]`, and `rom_do`
                    // selects the byte out of all 32 bits. It expects a full
                    // 32-bit word on `ram_dout_w`.
                    //
                    // The single-16-bit-read version here (`ram_dout_w <=
                    // {16'd0, p2_dout}`) was written against a "LINE16 = 1"
                    // loader that never existed -- rom_loader was reverted to
                    // the 32-bit line and the two edits never met. Result:
                    // `rom_do` for `rom_a[1:0]` in {2,3} read the zero upper
                    // half. sim/tb_romload.v: 3921 of 8192 bytes wrong, every
                    // one at addr%4 in {2,3}. Fixed 2026-09-01, sim clean.
                    //
                    // First half at addr_0 = 0; C_RD0 fetches the second at
                    // addr_0 = 1 and C_RD1 stitches them.
                    // SINGLE wide read. CHIP48_BURST=1 makes sdram.sv drive
                    // 4 beats; for a 4-byte-aligned addr (addr_0=0) beat0's
                    // 32 bits arrive split as p2_dout (hi 16) + p2_dout48[47:32]
                    // (lo 16). No 2-access stitch, no C_RD1A p2_cs drop -- that
                    // livelocked C_RD1 on hardware (A2-min, 9/9 boots).
                    p2_addr <= {1'b0, ram_addr[22:2], 1'b0};
                    p2_ds   <= 2'b00;
                    p2_we   <= 1'b0;
                    p2_cs   <= 1'b1;
                    cstate  <= C_RD1;
                end
            end

        C_WR:
            if (p2_done_sys) begin
                p2_cs  <= 1'b0;
                cstate <= C_DONE;
            end

        // **Measured on hardware: the controller hung in C_RD1.** LED reading
        // was loader done, core out of reset, controller state 3. The first
        // half acked and the second never did.
        //
        // The old version held `p2_cs` HIGH across both halves and only changed
        // the address, assuming `sdram.sv` would re-latch it in STATE_RAS and
        // issue a second access. **Nothing else in this design does that.**
        // Every one of the 262144 writes raises the request, completes, and
        // drops it. The two-access read was the only code holding a request
        // across a completion, and it is the only code that hung.
        //
        // So make the second half an independent transaction, exactly like the
        // first: drop `p2_cs`, set the new address, take one clean cycle, then
        // request again. One cycle slower per cache miss, and provably the same
        // shape as the path that has already moved a quarter of a million words.
        C_RD0:
            if (p2_done_sys) begin
                word0   <= p2_dout;
                p2_cs   <= 1'b0;
                p2_addr <= {1'b0, ram_addr[22:2], 1'b1};
                cstate  <= C_RD1A;
            end

        C_RD1A: begin
            p2_cs  <= 1'b1;
            cstate <= C_RD1;
        end

        // **#72b: the completing edge only tells us the clk_108m side is
        // DONE -- it is NOT when we read the data.** Drop p2_cs, arm the
        // settle counter, and hand off to C_RDS. p2_dout / p2_dout48 hold
        // their values (sdram.sv writes them only at the NEXT access's
        // STATE_READ_*, which cannot start until C_RD1 re-asserts p2_cs),
        // so waiting is safe and the values do not move under us.
        C_RD1:
            if (p2_done_sys) begin
                p2_cs   <= 1'b0;
                p2_wait <= 2'd0;
                cstate  <= C_RDS;
            end

        // **Port of memory_ctrl.v:239-245 (`wait3 >= 2`).** Wait P2_SETTLE
        // clk_27m, THEN read {p2_dout48[47:32], p2_dout} directly. By this
        // edge those clk_108m registers have been stable for the p2_done_sys
        // sync latency (2-3 clk_27m) + P2_SETTLE more -- the clk_27m capture
        // is nowhere near a clk_108m edge that updates them, which is the
        // structural slack #72 dropped and round 8 needed.
        //
        // beat0 32-bit SDRAM word = {p2_dout, p2_dout48[47:32]} in
        // {hi16, lo16} order. The write path put ROM bytes 0,1 in the low 16
        // and 2,3 in the high 16 (sdram.sv WIDTH32 DQM), so:
        //   p2_dout          = {ROM1, ROM0}
        //   p2_dout48[47:32] = {ROM3, ROM2}
        // rom_loader wants line_data[7:0]=ROM0 .. [31:24]=ROM3:
        C_RDS:
            if (p2_wait >= P2_SETTLE) begin
                ram_dout_w <= {p2_dout48[47:32], p2_dout};
                ram_dout   <= (ram_addr[1:0] == 2'd0) ? p2_dout[7:0]      // ROM0
                            : (ram_addr[1:0] == 2'd1) ? p2_dout[15:8]     // ROM1
                            : (ram_addr[1:0] == 2'd2) ? p2_dout48[39:32]  // ROM2
                            :                           p2_dout48[47:40]; // ROM3
                cstate     <= C_DONE;
            end else
                p2_wait <= p2_wait + 2'd1;

        C_DONE: begin
            // Data is valid now. ram_dout_w was written in C_RDS after the
            // settle wait, this same clk_27m domain -- clearing busy here
            // hands rom_loader a fully-settled word on the same clock (its
            // S_FETCHED reads on `!ram_busy`). Latching half a cycle late is
            // what made every read stale on 2026-08-25; #72 removed the
            // handshake crossing, #72b restores the reference's settle wait.
            ram_busy <= 1'b0;
            if (!ram_req) cstate <= C_IDLE;
        end

        default: cstate <= C_IDLE;

        endcase
    end
end

endmodule
