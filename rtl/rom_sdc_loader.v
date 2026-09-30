//
// rom_sdc_loader.v -- #30/#31: the shared SD-card engine. Two clients
// share one physical wondertang/sd_reader.sv instance, arbitrated:
//
//   1. the CORE'S OWN sequential read -- once the OSD picks a contiguous
//      file, copy it straight into SDRAM (#30's original job).
//   2. the MCU-INITIATED read -- the companion's own file system reading
//      raw sectors through the FPGA, for browsing folders and (later)
//      config.ini (source/fpga_companion/sdc_mcu_read.v's job, #31).
//
// WHY BOTH, WHY SHARED
// ----------------------
// #30 shipped with only #1, on the reasoning that a contiguous file lets
// the core read sequentially with "no further companion involvement" --
// true for the GAME BYTES, but real hardware immediately showed the gap:
// F12's file picker opened and every folder came back "no disk", because
// the companion's OWN file browser has nothing to do with #30's path at
// all -- it reads the SD card's directory structure by asking the FPGA to
// read raw sectors for IT (FPGA-Companion's own src/sdc.c,
// sdc_read_sector(): SPI_SDC_STATUS then SPI_SDC_MCU_READ), a completely
// separate command pair #30 never implemented. Confirmed on real
// hardware, not assumed -- Dennis: "I cannot browse the sd card."
//
// Both directions ultimately want the same physical SD card, so they
// share the same sd_reader_inst below -- checked against a second real,
// working reference before building this (Dennis's own suggestion):
// NanoMig's src/misc/sd_card.v does exactly this, one shared engine
// arbitrated between its own 8 core drive-clients and the MCU, and its
// real byte-level CMD 1 (STATUS) / CMD 3 (MCU_READ) protocol is what
// source/fpga_companion/sdc_mcu_read.v's own header cites directly. This
// project only ever has ONE core client, so the arbitration below is a
// straight two-way priority (MCU first -- it's an interactive browse, not
// a background bulk load) rather than NanoMig's own 8-way scheme.
//
// CLOCK DOMAINS -- now crossed in BOTH directions
// --------------------------------------------------
// sdc.v/sdc_mcu_read.v/fpga_companion_inst live on clk_pixel; this
// module's SD engine and SDRAM port are clk_sys (see the file's own
// original note on why that split is real, not incidental). #30 only
// needed one crossing (a request going clk_pixel -> clk_sys). The MCU-read
// path needs the SAME toggle-and-resync technique again, PLUS a second
// crossing the other way (clk_sys -> clk_pixel, "the sector you asked for
// is ready") -- both real, both handled the same proven way, not
// invented fresh. The 512-byte sector buffer itself crosses domains
// without a byte-by-byte CDC at all: sdc_mcu_buffer.v is a true dual-clock
// dual-port RAM, one port per domain, safe here because the two domains'
// own state machines are what keep them from touching it at the same
// time (matching NanoMig's own single-buffer-shared-by-both-sides
// design), not a synchronizer on the data itself.
//
// SDRAM PORT SHAPE
// -----------------
// #31 round 21: this module no longer drives a memory_ctrl-shaped port of
// its own. It used to (mirroring rom_loader.v's own ram_addr[22:0]/
// ram_din[7:0]/ram_req/ram_write/ram_busy req-then-busy-then-drop
// handshake byte for byte), arbitrated onto the shared SDRAM port by an
// external top-level mux in pcehero_nano_top.v (round 7) -- that mux cost
// a real ~5 MHz of clk_sys Fmax margin the one time it was actually built
// live (round 20), sitting between two already-existing flops. Now this
// module just asks (sdc_want_write/sdc_write_addr/sdc_write_din) and waits
// for rom_loader.v's own sdc_write_ack -- rom_loader.v does the arbitration
// internally, as one more case in the same register set it already drives
// for S_FETCH/S_PREFETCH/S_WRITE, not a new external stage. SDRAM_BASE
// defaults to 0 (bank 0), matching rom_loader.v's own default and the
// address map note in that file's header.
//
// LAST-SECTOR OVERSPILL, noted not solved
// -----------------------------------------
// sd_reader.sv always reads a full 512-byte sector; if the file size is
// not a multiple of 512, the tail sector's unused bytes still get written
// past the true end of the ROM. Harmless for a load-once-at-boot bank-0
// ROM region as long as nothing meaningful sits immediately after it and
// the CPU-side reader never addresses past ROM_BYTES -- #31's problem to
// check against whatever it puts next in SDRAM, not solved here.
//
// CLOSES(sim): the CORE-read path (sim/tb_rom_sdc_loader.v) was PASS, 0
// errors before this file grew the MCU-read arbiter -- re-verify after,
// same test, since the core sequencer's own OBSERVABLE behaviour is meant
// to be unchanged even though it now goes through the shared arbiter
// rather than driving rstart/rsector directly. The MCU-read half needs
// its own new testbench (sim/tb_sdc_mcu_read.v) before this can be called
// closed for real -- written, not yet run, as of this comment.
//
// NOT YET instantiated anywhere in rtl/pcehero_nano_top.v or
// build_nano.tcl (no SD pins in pcehero_nano.cst yet either) -- no Gowin
// build with this module included, no hardware trial for the MCU-read
// half yet.
//

module rom_sdc_loader #(
    parameter [22:0] SDRAM_BASE  = 23'h000000,  // bank 0, matches rom_loader.v
    parameter [2:0]  SD_CLK_DIV  = 3'd2,        // clk is 25~50 MHz (clk_sys ~43.2 MHz)
    // sd_reader.sv's own SIMULATE: shrinks its init-clock divider and CMD0/
    // CMD16 wait counts by roughly 10x/100x. **MUST be 0 for real hardware**
    // -- only a testbench should ever set this to 1, or the real card won't
    // get the wait time SD spec's own power-up sequence needs.
    parameter        SD_SIMULATE = 0,

    // #31 round 11 DIAGNOSTIC: real hardware report -- the OSD crashes
    // after a real ~256KB (512-sector) file transfer completes
    // end-to-end (round 10's own trace: load_done DID fire, every sector
    // individually interrupt-serviced and replied to correctly -- the
    // protocol itself works). The real remaining question is whether
    // firing ~512 real interrupts back-to-back in a few seconds is itself
    // what the companion firmware can't survive (a resource leak, an
    // unserviced watchdog, a counter overflow -- something that only
    // shows up under repetition), as opposed to a per-request logic bug.
    // 0 = real behaviour (every real sector, unchanged). Any other value
    // caps sectors_total_r at that many sectors regardless of the real
    // file's own size -- a short burst of interrupts instead of ~512, to
    // separate "crashes no matter what" from "crashes only under real
    // repetition". Diagnostic only, not a real feature -- a real fix
    // needs the actual transfer to complete, not to always be capped
    // short.
    parameter [15:0] DIAGNOSTIC_MAX_SECTORS = 16'd0
) (
    input  wire        clk,        // clk_sys -- SD read + SDRAM write domain
    input  wire        rstn,

    input  wire        mcu_clk,    // clk_pixel -- matches sdc.v/fpga_companion_inst

    // physical SD card pins (Tang Nano 20K onboard slot: sd_sclk=83,
    // sd_cmd=82, sd_dat0=84, sd_dat1=85, sd_dat2=80, sd_dat3=81 -- real
    // numbers from MSXnano-MiSTle's own working tang9k.cst, not yet added
    // to pcehero_nano.cst since nothing instantiates this module yet)
    output wire        sd_sclk,
    inout               sd_cmd,
    inout               sd_dat0,
    output wire         sd_dat1,   // tied high -- keeps the card OUT of native
    output wire         sd_dat2,   // 4-bit SD-bus mode, per sd_reader.sv's own
    output wire         sd_dat3,   // upstream comment (this design only uses
                                    // sdclk/sdcmd/sddat0)

    // source/fpga_companion/sdc.v's outputs, mcu_clk (clk_pixel) domain --
    // do NOT sample these directly in the clk domain below, see header
    input  wire         mcu_direct_strobe,
    input  wire [31:0]  mcu_direct_start_sector,
    input  wire         mcu_inserted_strobe,
    input  wire [31:0]  mcu_inserted_size,

    // source/fpga_companion/sdc_mcu_read.v's own interface, mcu_clk
    // (clk_pixel) domain -- see that file's own header for the real
    // protocol this implements (FPGA-Companion's own src/sdc.c,
    // sdc_read_sector())
    input  wire         mcu_read_req_toggle,
    input  wire [31:0]  mcu_read_sector,
    output reg          mcu_read_ready_toggle,   // reset explicitly below --
                                                  // Gowin's SystemVerilog
                                                  // mode rejects an
                                                  // initializer on a port
                                                  // declaration (real
                                                  // warning, not cosmetic:
                                                  // EX2478)
    input  wire [8:0]   mcu_buf_addr,   // pass-through to sdc_mcu_buffer's port A
    output wire [7:0]   mcu_buf_dout,   // (mcu_clk domain throughout, no CDC needed here)

    // #31 round 22: a plain want/ack request, consumed by
    // pcehero_nano_top.v's own sdc_write_bridge_inst, which converts it to
    // the req/busy contract feeding this write-catcher's OWN dedicated port
    // into pce_sdram_bank2.v (sdcw_*) -- arbitrated inside that engine's own
    // per-bank request latch, not by any client-side RTL. This module's own
    // interface is unchanged since round 21 (still just ask and wait, same
    // as it already waits on the SD engine's own rd_busy elsewhere in this
    // file) -- only what sits on the OTHER end of sdc_write_ack changed.
    // History: round 7 drove a memory_ctrl-shaped port through an external
    // top-level arbiter mux (~5 MHz clk_sys Fmax cost, round 20); round 21
    // moved that arbitration inside rom_loader.v's own registers instead
    // (better timing, but it corrupted real hardware -- round 21's own
    // regression, docs/RESUME_HERE.md); round 22 removed the client-side mux
    // entirely, per two independent working references (see
    // pce_sdram_bank2.v's own sdcw_* port comment).
    output reg          sdc_want_write,
    output reg  [22:0]  sdc_write_addr,
    output reg  [7:0]   sdc_write_din,
    input  wire         sdc_write_ack,

    // diagnostics -- cheap to expose, useful for jcapture2 self-verification
    // later (#30's own CLOSES text) without adding a second probe module
    output wire         loading,        // a file is being read right now
    output wire         load_done,      // one-cycle pulse: file fully written
    output wire         ejected,        // #174: one-cycle pulse: INSERTED with size 0 (OSD 'No game')
    output wire [15:0]  sectors_total,
    output wire [15:0]  sector_idx_out,
    // #137: sectors_total minus the skipped copier header (if any) -- the
    // ROM image's own size, what ROM_SZ must be decoded from
    output wire [15:0]  rom_sectors,
    output wire         header_skipped,
    output wire  [3:0]  sd_card_stat,   // sd_reader.sv's own card_stat
    output wire  [1:0]  sd_card_type,   // 0=unknown,1=SDv1,2=SDv2,3=SDHCv2

    // #31: real hardware finding, not sim -- the companion's own
    // sdc_init() waits for a specific "card ready" bit pattern
    // (status&0xF0==0x80) before it will even attempt to browse, per
    // src/sdc.c fetched and read directly. sd_reader.sv's own card_stat
    // port is a raw internal FSM state number (its own case-statement
    // index, 0-18), not a ready/not-ready flag -- passing it through
    // directly, or returning a bare 0x00, both leave that bit permanently
    // clear and the companion spins in sdc_init() forever ("no disk" is
    // the visible result). This is the one clean signal the engine
    // already has for "the card's initial power-up finished at least
    // once": once E_INIT is left, the state machine has no path back to
    // it except a real reset -- naturally sticky already, no extra
    // register needed.
    output wire         sd_card_ready,

    // #31 round 8: CORE_RW, the general sector-request protocol -- see
    // source/fpga_companion/sdc_mcu_read.v's own port comments for the
    // full real-protocol story (fetched and read directly from
    // FPGA-Companion's own src/sdc.c, not guessed). This module is the
    // REQUESTER here: want/lsector go OUT (clk_sys domain, crossed into
    // clk_pixel by the caller with a plain level resync, same simple
    // pattern sd_card_ready already crosses the other direction), the
    // reply comes back as a toggle this module resyncs and edge-detects
    // itself (same pattern as direct_pulse/inserted_pulse above).
    output reg          core_rw_want,
    output reg [31:0]   core_rw_lsector,
    input  wire         core_rw_reply_toggle,
    input  wire [31:0]  core_rw_reply_psector,
    output wire         core_rw_local_busy
);

// ---------------------------------------------------------------------
// mcu_clk -> clk pulse synchronizers. Toggle-on-strobe in the source
// domain, 2-flop resync + edge-detect in the destination domain -- the
// standard safe pattern for crossing a single-cycle pulse between two
// clocks with no fixed phase relationship. The accompanying data
// (direct_start_sector/inserted_size/mcu_read_sector) is read
// combinationally, NOT resynchronised bit-by-bit: each is quasi-static
// (written once per request, held afterward), so by the time the
// synchronized pulse below has resolved (multiple clk cycles after the
// source toggle), the source register has long since settled -- the
// standard exception to needing a full bus synchronizer. See this file's
// own header for why the crossing can't just be eliminated by matching
// clocks, unlike #32's CDC bug.
// ---------------------------------------------------------------------

reg direct_toggle_mcu = 1'b0, inserted_toggle_mcu = 1'b0;
always @(posedge mcu_clk) begin
    if (mcu_direct_strobe)   direct_toggle_mcu   <= ~direct_toggle_mcu;
    if (mcu_inserted_strobe) inserted_toggle_mcu <= ~inserted_toggle_mcu;
end

reg [2:0] direct_sync   = 3'b000;
reg [2:0] inserted_sync = 3'b000;
reg [2:0] mcu_read_req_sync = 3'b000;
// #31 round 8: core_rw_reply_toggle is already a real clk_pixel-domain
// toggle (source/fpga_companion/sdc_mcu_read.v), same shape as
// direct_toggle_mcu/inserted_toggle_mcu above -- same 2-flop-resync-then-
// edge-detect treatment, not a new pattern.
reg [2:0] core_rw_reply_sync = 3'b000;
always @(posedge clk) begin
    direct_sync        <= {direct_sync[1:0],        direct_toggle_mcu};
    inserted_sync       <= {inserted_sync[1:0],       inserted_toggle_mcu};
    mcu_read_req_sync   <= {mcu_read_req_sync[1:0],   mcu_read_req_toggle};
    core_rw_reply_sync  <= {core_rw_reply_sync[1:0],  core_rw_reply_toggle};
end
wire core_rw_reply_pulse = core_rw_reply_sync[2] ^ core_rw_reply_sync[1];
// #31 round 8: direct_pulse is decoded but genuinely unused below now --
// the core sequencer triggers on inserted_pulse and resolves every sector
// via CORE_RW, contiguous or not (see that sequencer's own header). Left
// wired rather than removed: a real, cheap future optimization is using
// DIRECT as a fast path when it DOES arrive (skip the CORE_RW round trip,
// walk start_sector..start_sector+N-1 directly, exactly as this used to)
// while keeping CORE_RW as the always-correct fallback -- not built
// tonight, correctness over speed was the actual ask.
wire direct_pulse       = direct_sync[2]       ^ direct_sync[1];
wire inserted_pulse     = inserted_sync[2]     ^ inserted_sync[1];
wire mcu_read_req_pulse = mcu_read_req_sync[2] ^ mcu_read_req_sync[1];

// latched once, on inserted_pulse -- held until the next one
reg [31:0] file_size = 32'd0;
always @(posedge clk) if (inserted_pulse) file_size <= mcu_inserted_size;

// #174: the de-select req_pending ignores below -- the companion's
// 'No game' (size 0). Exposed so the top can unload the cart on OSD Reset.
assign ejected = inserted_pulse && (mcu_inserted_size == 32'd0);

// ---------------------------------------------------------------------
// wondertang/sd_reader.sv -- vendored, real, working reference
// (MSXnano-MiSTle's own CAPABILITY.md: "working, CMD24 writes included"),
// SPI mode only (sdclk/sdcmd/sddat0), see source/fpga_companion/
// wondertang/ for the license notes (BSD-2-Clause + a separately-licensed
// LGPL crc16.v dependency it instantiates internally).
//
// SHARED between the core sequencer and the MCU-read sequencer below --
// only the arbiter (further down) is allowed to touch rstart/rsector.
// ---------------------------------------------------------------------

wire        rd_busy, rd_done;
wire        outen;
wire [8:0]  outaddr;
wire [7:0]  outbyte;
reg         rstart;
reg  [31:0] rsector;

sd_reader #(
    .CLK_DIV (SD_CLK_DIV),
    .SIMULATE(SD_SIMULATE)
) sd_reader_inst (
    .rstn         (rstn),
    .clk          (clk),
    .sdclk        (sd_sclk),
    .sdcmd        (sd_cmd),
    .sddat0       (sd_dat0),
    .card_stat    (sd_card_stat),
    .card_type    (sd_card_type),
    .rstart       (rstart),
    .rsector      (rsector),
    .rbusy        (rd_busy),
    .rdone        (rd_done),
    .outen        (outen),
    .outaddr      (outaddr),
    .outbyte      (outbyte),
    .wstart       (1'b0),          // read-only client -- this loader never writes the card
    .inbyte       (8'h00),
    .c_size       (),
    .c_size_mult  (),
    .read_bl_len  (),
    .mid          (),
    .oid          (),
    .pnm          (),
    .psn          (),
    .crc_error    (),
    .timeout_error(),
    .init         (1'b1)   // only ever consulted in STANDBY (sd_reader.sv's own
                            // case statement) -- tying it high starts the one
                            // real init sequence at reset release and is then
                            // ignored, no separate one-shot needed
);

assign sd_dat1 = 1'b1;
assign sd_dat2 = 1'b1;
assign sd_dat3 = 1'b1;

// ---------------------------------------------------------------------
// sdc_mcu_buffer.v -- the 512-byte dual-clock bridge. Port A (mcu_clk) is
// pure pass-through to/from sdc_mcu_read.v; port B (clk) is driven by the
// MCU-read sequencer below, filled one byte at a time from the shared SD
// engine's own outen/outaddr/outbyte while the arbiter has granted it to
// the MCU side.
// ---------------------------------------------------------------------

reg        mcu_buf_we_b;
reg [8:0]  mcu_buf_addr_b;
reg [7:0]  mcu_buf_din_b;

sdc_mcu_buffer sdc_mcu_buffer_inst (
    .clk_a  (mcu_clk),
    .addr_a (mcu_buf_addr),
    .din_a  (8'd0),
    .we_a   (1'b0),          // read-only from the companion side
    .dout_a (mcu_buf_dout),

    .clk_b  (clk),
    .addr_b (mcu_buf_addr_b),
    .din_b  (mcu_buf_din_b),
    .we_b   (mcu_buf_we_b),
    .dout_b ()               // unused -- clk-side never needs to read its own writes back
);

// ---------------------------------------------------------------------
// Shared engine arbiter -- MCU read requests take priority over the
// core's own sequential read (an interactive browse should not wait
// behind a multi-second bulk game load). One sector at a time either
// way; the core sequencer below simply parks (core_req_pending stays
// high) until the arbiter grants it, exactly the same shape rom_loader.v
// already uses for its own req/busy handshakes.
// ---------------------------------------------------------------------

localparam E_INIT       = 3'd0;   // waiting for the card's own power-on init
localparam E_IDLE       = 3'd1;
localparam E_MCU_START  = 3'd2;
localparam E_MCU_WAIT   = 3'd3;
localparam E_CORE_START = 3'd4;
localparam E_CORE_WAIT  = 3'd5;

// E_INIT is a real fix, not defensive padding -- found by simulation:
// without it, a request granted while the card is still mid-init (STANDBY
// through CMD7, rd_busy already high for unrelated reasons) asserts
// rstart during a state sd_reader.sv's own IDLING-only rstart check
// silently ignores, then the card's own init completing gets mistaken for
// "the read finished" -- rd_busy really did go low, just never because of
// anything this arbiter asked for. Zero outen pulses, "ready" reported
// anyway. The core sequencer already had its own version of this gate
// (S_INIT, below); the MCU-read path had none, because nothing stopped a
// request from arriving before this engine ever saw one before.
reg [2:0]  engine_state = E_INIT;
reg        mcu_read_pending = 1'b0;
reg [31:0] mcu_read_sector_r;
reg        core_req_pending = 1'b0;
reg [31:0] core_req_sector;
reg        core_req_done_r;   // one-cycle pulse back to the core sequencer

always @(posedge clk) begin
    rstart          <= 1'b0;
    core_req_done_r <= 1'b0;
    mcu_buf_we_b    <= 1'b0;

    if (!rstn) begin
        engine_state          <= E_INIT;
        mcu_read_pending      <= 1'b0;
        mcu_read_ready_toggle <= 1'b0;
        // core_req_pending is the core sequencer's own reg (driven only
        // by that always block, below) -- not reset here too, that would
        // be a second driver
    end else begin
        // latch a new MCU read request regardless of engine_state -- the
        // request can legitimately arrive while the engine is mid-grant
        // to the core, same "don't drop it, park it" reasoning as the
        // core sequencer's own req_pending below
        if (mcu_read_req_pulse) begin
            mcu_read_pending  <= 1'b1;
            mcu_read_sector_r <= mcu_read_sector;
        end

        // capture each outbyte pulse into the MCU buffer while the MCU
        // owns the engine -- decoupled from engine_state's own req/wait
        // split the same way rom_loader.v's own write-catcher pattern
        // decouples from its req state, just simpler here: one register
        // write, no handshake needed, sdc_mcu_buffer.v accepts a write
        // every clk cycle
        if ((engine_state == E_MCU_START || engine_state == E_MCU_WAIT) && outen) begin
            mcu_buf_we_b   <= 1'b1;
            mcu_buf_addr_b <= outaddr;
            mcu_buf_din_b  <= outbyte;
        end

        case (engine_state)
            E_INIT: if (!rd_busy) engine_state <= E_IDLE;

            E_IDLE: begin
                if (mcu_read_pending) begin
                    rsector      <= mcu_read_sector_r;
                    engine_state <= E_MCU_START;
                // #31 round 8: `&& !core_req_done_r` is real, not
                // defensive padding -- found by this round's own sim, not
                // by inspection. core_req_pending is cleared by the core
                // sequencer's OWN always block (below), one cycle after it
                // sees this same core_req_done_r pulse -- so for that one
                // cycle, core_req_pending can still read stale-true right
                // when engine_state has just returned to E_IDLE. Without
                // this guard, E_IDLE re-grants immediately using whatever
                // core_req_sector still holds (the PREVIOUS request's
                // physical sector, since the S_RW_REQ->S_REQ path that
                // updates it for the NEXT request hasn't run yet) --
                // harmless for the OLD DIRECT sequencer (which recomputed
                // core_req_sector fresh on every S_REQ entry), but a real
                // spurious-extra-grant / request-mixup hazard for CORE_RW,
                // where core_req_sector is set once, from a different
                // state, per logical sector.
                end else if (core_req_pending && !core_req_done_r) begin
                    rsector      <= core_req_sector;
                    engine_state <= E_CORE_START;
                end
            end

            E_MCU_START: begin
                rstart <= 1'b1;
                if (rd_busy) engine_state <= E_MCU_WAIT;
            end

            E_MCU_WAIT: if (!rd_busy) begin
                mcu_read_pending      <= 1'b0;
                mcu_read_ready_toggle <= ~mcu_read_ready_toggle;
                engine_state          <= E_IDLE;
            end

            E_CORE_START: begin
                rstart <= 1'b1;
                if (rd_busy) engine_state <= E_CORE_WAIT;
            end

            E_CORE_WAIT: if (!rd_busy) begin
                // core_req_pending is cleared by the core sequencer itself
                // (below), on seeing this same done pulse -- not here too,
                // that would be a second driver
                core_req_done_r <= 1'b1;
                engine_state    <= E_IDLE;
            end

            default: engine_state <= E_IDLE;
        endcase
    end
end

// ---------------------------------------------------------------------
// Core sequencer -- waits for the card to come out of its power-on init
// (rd_busy is high from STANDBY through the whole CMD0..CMD7 sequence,
// sd_reader.sv's own rbusy = sdcmd_stat != IDLING), then waits for a real
// (non-zero-size) file selection, then walks LOGICAL sector 0 ..
// sectors_total-1, resolving each one to a REAL PHYSICAL sector via
// CORE_RW (S_RW_REQ, below) before requesting it from the arbiter above
// (which may service one or more MCU reads first each time).
//
// #31 round 8: this used to trigger on direct_pulse and walk
// start_sector..start_sector+N-1 directly -- DIRECT only fires when the
// companion's own firmware finds the file in ONE contiguous run on the SD
// card (src/sdc.c's own sdc_image_open(), fetched and read directly:
// `if(start_sector) sdc_image_enable_direct(...)`, start_sector only ever
// set from a single-entry link table). A real, ordinary SD card with a
// real game collection on it will not always lay files out contiguously,
// and DIRECT silently never arriving means this sequencer silently never
// starts -- confirmed as the real cause of a real hardware report (Dennis:
// "i can select the game but there is no way to reset it so it runs the
// game"), not a hypothetical. CORE_RW is the general mechanism the
// companion already implements for exactly this case -- it resolves each
// LOGICAL sector against the file's own (possibly fragmented) cluster
// chain on the MCU side, every time, and hands back a real physical
// sector this module reads exactly the same way DIRECT's sectors always
// were. Triggering on inserted_pulse instead of direct_pulse means this
// now works regardless of fragmentation -- the whole point.
// ---------------------------------------------------------------------

localparam S_INIT   = 3'd0;   // waiting for the card's own power-on init
localparam S_IDLE   = 3'd1;   // ready, waiting for a request
localparam S_RW_REQ = 3'd2;   // resolving the current logical sector via CORE_RW
localparam S_REQ    = 3'd3;   // parked on the arbiter, waiting for its grant
localparam S_NEXT   = 3'd4;   // advance to the next sector or finish

reg [2:0]  state = S_INIT;
reg [15:0] sectors_total_r;
reg [15:0] sector_idx;
reg [22:0] sector_base_addr;   // SDRAM_BASE + sector_idx*512, held for the
                                // write-catcher below
reg        load_done_r;
reg        hdr_r = 1'b0;         // #137: this load skipped a 512-byte header

// req_pending latches an inserted_pulse (real size, not a de-select)
// REGARDLESS of state -- found by simulation, not by inspection, back
// when this looked at direct_pulse the same way: the companion MCU can
// legitimately send INSERTED before the SD card's own power-on init has
// finished, since the two are on unrelated timelines. Without this latch,
// a pulse arriving during S_INIT (a one-shot pulse) is simply gone by the
// time S_IDLE is reached, and the load never starts -- this actually
// happened in this file's own first testbench run, not a hypothetical.
reg        req_pending = 1'b0;
reg [31:0] req_file_size;

always @(posedge clk) begin
    if (!rstn) begin
        req_pending <= 1'b0;
    end else if (inserted_pulse && (mcu_inserted_size != 32'd0)) begin
        req_pending   <= 1'b1;
        req_file_size <= mcu_inserted_size;
    end else if (state == S_IDLE && req_pending) begin
        req_pending <= 1'b0;   // consumed below, same cycle
    end
end

// #31 round 17: DIRECT as the fast path when the file IS contiguous --
// this project's own original, proven-working round 6/7 trigger,
// restored as an optimization now that CORE_RW's own reply is a real,
// still-open mystery (rounds 10-16: interrupt fires, sequencer starts,
// no reply ever comes back, on real hardware, root cause not yet found).
// CORE_RW stays the always-correct fallback below for when DIRECT never
// arrives (a genuinely fragmented file).
//
// Latched the same way req_pending/file_size latch inserted_pulse above,
// because direct_pulse can arrive several MCU-poll cycles AFTER
// inserted_pulse for the SAME selection: src/sdc.c's own sdc_image_open()
// (fetched and read directly) sends INSERTED first, then only calls
// sdc_image_enable_direct() afterward, once it has finished walking the
// file's own link table and found it contiguous. By the time that second,
// later command arrives, this sequencer may already be sitting in
// S_RW_REQ having just asked for CORE_RW resolution -- direct_valid is
// checked EVERY cycle in S_RW_REQ below, not just on entry, so a
// late-arriving DIRECT still pre-empts an already-in-flight CORE_RW ask
// that (per rounds 10-16) would never get a reply anyway.
reg        direct_valid = 1'b0;
reg [31:0] direct_start_sector;
always @(posedge clk) begin
    if (!rstn) begin
        direct_valid <= 1'b0;
    end else begin
        // written in this order deliberately: if direct_pulse and
        // inserted_pulse ever land in the same cycle (not expected from
        // real firmware timing, but not relied upon either), the SET
        // below is the later non-blocking assignment and wins -- a
        // genuinely contiguous file's own DIRECT is never lost to a
        // same-cycle race with its own preceding INSERTED.
        if (inserted_pulse) direct_valid <= 1'b0;   // new selection -- any prior DIRECT is stale
        if (direct_pulse && (mcu_direct_start_sector != 32'd0)) begin
            direct_start_sector <= mcu_direct_start_sector;
            direct_valid        <= 1'b1;
        end
    end
end

always @(posedge clk) begin
    load_done_r <= 1'b0;

    if (!rstn) begin
        state            <= S_INIT;
        core_req_pending <= 1'b0;
        core_rw_want     <= 1'b0;
    end else begin
        case (state)
            S_INIT: if (!rd_busy) state <= S_IDLE;

            S_IDLE: if (req_pending) begin
                // ceil(file_size / 512), capped by DIAGNOSTIC_MAX_SECTORS
                // when that parameter is non-zero -- see its own comment
                // at the module's port list for why.
                if (DIAGNOSTIC_MAX_SECTORS != 16'd0 &&
                    DIAGNOSTIC_MAX_SECTORS < ((req_file_size[31:9]) + (|req_file_size[8:0])))
                    sectors_total_r <= DIAGNOSTIC_MAX_SECTORS;
                else
                    sectors_total_r <= (req_file_size[31:9]) + (|req_file_size[8:0]);
                // #137: a 512-byte copier header is detected exactly the
                // way MiSTer's TurboGrafx16.sv does it -- file size bit 9
                // set (it writes the whole file, then reads the ROM at
                // +0x200 when romwr_a[9]). The header is exactly one SD
                // sector, so here it is simply never read: start at
                // sector 1, landing at SDRAM_BASE. Same result, and the
                // SDRAM read path stays untouched.
                hdr_r            <= req_file_size[9];
                sector_idx       <= {15'd0, req_file_size[9]};
                sector_base_addr <= SDRAM_BASE;
                state            <= S_RW_REQ;
            end

            // #31 round 8: ask the MCU which REAL physical sector holds
            // this file's logical sector `sector_idx` -- held (not
            // pulsed) until the reply toggle's edge is seen, since the
            // MCU may not service this for a while (it is polled from its
            // own main loop, not driven by this module's own clock).
            //
            // #31 round 17: direct_valid (checked FIRST, every cycle this
            // state is active, not just on entry) skips this round trip
            // entirely -- the physical sector is already known, a plain
            // linear offset from direct_start_sector, exactly how this
            // sequencer computed it before round 8. Also self-corrects a
            // CORE_RW ask already in flight: if core_rw_want was asserted
            // on an earlier cycle in this same state and direct_valid
            // only becomes true afterward (DIRECT arriving later than
            // INSERTED, see direct_valid's own declaration above), the
            // else branch below already dropped out of by this same
            // cycle's if -- core_rw_want is deasserted here regardless.
            S_RW_REQ: begin
                if (direct_valid) begin
                    core_rw_want    <= 1'b0;
                    core_req_sector <= direct_start_sector + {16'd0, sector_idx};
                    state           <= S_REQ;
                end else begin
                    core_rw_want    <= 1'b1;
                    core_rw_lsector <= {16'd0, sector_idx};
                    if (core_rw_reply_pulse) begin
                        core_req_sector <= core_rw_reply_psector;
                        core_rw_want    <= 1'b0;
                        state           <= S_REQ;
                    end
                end
            end

            S_REQ: begin
                if (!core_req_pending) begin
                    core_req_pending <= 1'b1;
                end else if (core_req_done_r) begin
                    core_req_pending <= 1'b0;
                    state            <= S_NEXT;
                end
            end

            S_NEXT: begin
                if (sector_idx + 16'd1 >= sectors_total_r) begin
                    load_done_r <= 1'b1;
                    state       <= S_IDLE;
                end else begin
                    sector_idx       <= sector_idx + 16'd1;
                    sector_base_addr <= sector_base_addr + 23'd512;
                    state            <= S_RW_REQ;
                end
            end

            default: state <= S_INIT;
        endcase
    end
end

assign loading        = (state != S_INIT) && (state != S_IDLE);
assign load_done       = load_done_r;
assign sectors_total   = sectors_total_r;
assign sector_idx_out   = sector_idx;
assign rom_sectors      = sectors_total_r - {15'd0, hdr_r};
assign header_skipped   = hdr_r;
assign sd_card_ready   = (engine_state != E_INIT);

// #31 round 8: covers the WHOLE round trip for the current sector -- from
// asking for its physical location (S_RW_REQ) through actually finishing
// the local SD read of it (S_REQ, until core_req_done_r). Deliberately
// wider than just "the local read is running": the MCU's own real
// protocol (src/sdc.c's sdc_handle_event()) starts polling this busy bit
// in the SAME open SPI transaction as the command that carries the
// physical sector, before this module's own cross-domain reply has even
// had time to resolve -- reporting busy from the moment the request is
// made, not from when the reply arrives, is what keeps an early poll from
// ever reading a stale "not busy" left over from a previous request.
assign core_rw_local_busy = (state == S_RW_REQ) || (state == S_REQ);

// ---------------------------------------------------------------------
// SDRAM write-catcher -- turns each outen/outaddr/outbyte pulse from
// sd_reader_inst into one SDRAM write, same req-then-busy-then-drop
// handshake as rom_loader.v's S_WRITE/S_WRDONE. Only active while the
// arbiter has granted the engine to the CORE -- an MCU-owned read's own
// bytes go to sdc_mcu_buffer instead (above), never to SDRAM. Decoupled
// from the core sequencer's own S_REQ/S_NEXT states on purpose: outen
// pulses arrive on the SD card's own much slower electrical clock (one
// byte per 8 SD-bit-clocks, i.e. dozens of `clk` cycles at SD_CLK_DIV=2),
// so there is always ample slack for a several-cycle SDRAM round trip
// between bytes without a FIFO.
// ---------------------------------------------------------------------

localparam W_IDLE = 1'd0;   // waiting for the next outen pulse
localparam W_REQ  = 1'd1;   // want asserted, waiting for rom_loader.v's ack

reg        w_state = W_IDLE;

wire core_owns_engine = (engine_state == E_CORE_START) || (engine_state == E_CORE_WAIT);

always @(posedge clk) begin
    if (!rstn) begin
        w_state        <= W_IDLE;
        sdc_want_write <= 1'b0;
    end else begin
        case (w_state)
            W_IDLE: if (outen && core_owns_engine) begin
                // outen is a single-cycle pulse -- latch address/data now,
                // the want/ack handshake below spans many more cycles than
                // outen stays high for
                sdc_write_addr <= sector_base_addr + {14'd0, outaddr};
                sdc_write_din  <= outbyte;
                sdc_want_write <= 1'b1;
                w_state        <= W_REQ;
            end

            W_REQ: if (sdc_write_ack) begin
                sdc_want_write <= 1'b0;
                w_state        <= W_IDLE;
            end

            default: w_state <= W_IDLE;
        endcase
    end
end

endmodule
