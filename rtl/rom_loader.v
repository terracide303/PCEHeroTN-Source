//
// rom_loader.v - copy the HuCard from flash into SDRAM, then serve the CPU.
//
// Two jobs, one after the other, sharing `memory_ctrl`'s CPU port:
//
//   LOADING   read the ROM out of flash and write it into SDRAM. The core is
//             held in reset throughout.
//   RUNNING   answer the CPU's ROM_RD with a byte from SDRAM.
//
// Sharing the port serially rather than arbitrating is deliberate: the two
// phases never overlap, so there is no arbiter to get wrong.
//
// WHY ROM_RDY IS THE EASY PART
// ----------------------------
// pce_top wires ROM_RDY into the CPU's WAIT_N, so holding it low stalls the
// CPU until the byte arrives. That is the opposite of the VDC's VRAM port,
// which cannot be stalled at all and had to be phase-aligned instead. Latency
// here is free, which is why the ROM was always going to be the easy half of
// the memory work.
//
// ADDRESS MAP
// -----------
// memory_ctrl takes bank from ram_addr[22:21], and VRAM already lives in
// bank 3. So the ROM goes at 0x000000 -- bank 0 -- well clear of it.
//
// A 256 KB HuCard is addressed by ROM_A[17:0]; the core drives ROM_A[21:0],
// so larger cards would work unchanged if the flash held them.
//
// UNTESTED. No Gowin build has been run.
//

module rom_loader #(
    // Where the ROM sits in the Tang's flash. 0x400000 is clear of the
    // bitstream (below 0x0E0000) and of MSXHeroTN's BIOS pack and settings,
    // so a board can hold both without either caring.
    parameter [23:0] FLASH_BASE = 24'h400000,
    parameter [23:0] ROM_BYTES  = 24'h040000,   // 256 KB
    parameter [22:0] SDRAM_BASE = 23'h000000,   // bank 0; VRAM is bank 3

    // First byte of the ROM image, for the sanity check on rom_ok.
    // R-Type II (Hong Kong) starts 62 c2 80 01 62 64 ...
    parameter [7:0]  FIRST_BYTE = 8'h62,

    // **WORD_WRITE MUST DEFAULT TO 0.** `build_rom.tcl` / `pcehero_rom_top.v`
    // pair this with `memory_ctrl`, which takes byte writes on `ram_din`.
    // The nano build opts in with `WORD_WRITE(1)`: pair each even byte with its
    // odd partner and push a full 16-bit word with DQM 00, exactly as
    // `source/mist/sdram.v` and `source/mister/sdram.v` load the ROM. This was
    // in the nano build (BUILD_NOTES "build 27's word-write fix") and was
    // dropped by 3ac5307 when this file was reverted to its lean form -- #75,
    // the deterministic `$0138 = $CC` byte, is the regression from that.
    parameter        WORD_WRITE = 0
) (
    input  wire        clk,
    input  wire        rstn,

    // SDRAM initialisation done. **Starting without this was the bug.**
    //
    // memory_ctrl issues no access at all until its init sequence completes at
    // ~73 ms, but it still handshakes ram_busy throughout. The loader started
    // at 3 ms and finished the 256 KB copy by ~55 ms, so ALL 262144 writes were
    // acknowledged and discarded, and the verify read ran before init too.
    //
    // rom_ok stayed lit because that checks the flash side, which was always
    // fine. Only sdram_ok could see it, and it is the one that never lit.
    input  wire        mem_ready,

    // flash
    output wire        mspi_sclk,
    output wire        mspi_cs,
    output wire        mspi_mosi,
    input  wire        mspi_miso,

    // memory_ctrl's CPU port
    output reg  [22:0] ram_addr,
    output reg  [7:0]  ram_din,
    // WORD_WRITE: the assembled 16-bit word and the flag that tells
    // pce_sdram_ctrl to drive DQM 00. Tied off (0 / low) when WORD_WRITE = 0.
    output reg  [15:0] ram_din16,
    output reg         ram_wword,
    output reg         ram_req,
    output reg         ram_write,
    input  wire [7:0]  ram_dout,
    input  wire [31:0] ram_dout_w,
    // #wideline: the burst's second word (rom_addr+1, i.e. the line's upper
    // 4 bytes). Only meaningful when the caller wires this to a WIDE_LINE=1
    // client (pce_sdram_bank2_client.v) -- see that module's own header.
    input  wire [31:0] ram_dout_w2,
    input  wire        ram_busy,

    // #31 round 21: the SD write-catcher's own request into this module's
    // shared ram_addr/ram_din/ram_req/ram_write registers, replacing an
    // external top-level mux (pcehero_nano_top.v's round 7 arbiter) that
    // measured a real ~5 MHz clk_sys Fmax cost (round 20) sitting between
    // two already-existing flops. See S_SDCWRITE/S_SDCWRITE2 below. Held,
    // not pulsed -- this module acks whenever it gets around to it, same
    // "wait indefinitely for a grant" contract the old external arbiter
    // documented.
    input  wire        sdc_want_write,
    input  wire [22:0] sdc_write_addr,
    input  wire [7:0]  sdc_write_din,
    output reg         sdc_write_ack,

    // the core's ROM interface
    input  wire [21:0] rom_a,
    input  wire        rom_rd,

    // ROM_CLKEN. **This is not optional and ignoring it was a bug.**
    //
    // rom_rd is a LEVEL, held across many clk_sys cycles -- the CPU runs at
    // 7.16 MHz against clk_sys's 43.2, so one CPU read spans six or more.
    // Triggering on rom_rd alone therefore re-fetches continuously and
    // re-stalls the CPU on every cycle, and it never completes a read.
    //
    // MiSTer gates on this exactly the same way:
    //     .rd(use_sdr & (rom_rd | cd_ram_rd) & ce_rom)
    // where ce_rom is ROM_CLKEN. It marks the one cycle where a ROM access
    // is meaningful.
    // Unused since the deadlock fix below -- kept so the port list still
    // matches pce_top's ROM_CLKEN and the instantiations do not change.
    input  wire        rom_clken,
    output wire [7:0]  rom_do,
    output wire        rom_rdy,

    // #31: a mid-session SD-card game load has just overwritten this same
    // SDRAM region with a DIFFERENT ROM's bytes -- this module's own line
    // cache (line_data/pf_data) has no way to know that on its own and would
    // otherwise keep serving the OLD ROM's stale cached bytes forever, even
    // after the CPU is reset and starts fetching from $001FFE again. One
    // pulse, any width -- clears line_valid/pf_valid only, does NOT reset
    // `state` (must NOT re-trigger S_START/the flash copy, which would
    // immediately overwrite the very SD-loaded content this exists to
    // protect). Tied 0 by every caller that never does SD loading.
    input  wire        cache_invalidate,

    // The cached line actually covers rom_a. **Needed for any diagnostic that
    // compares rom_do against a known value**: rom_rdy is ~loading & ~fetching,
    // so it is high even when the cache holds a DIFFERENT line, and rom_do is
    // then another address's byte. A checker sampling on rom_rdy alone reports
    // corruption that is not there -- which is exactly what happened.
    output wire        rom_hit,

    // Held high until the ROM is in SDRAM. Drives the core's reset, so the
    // CPU never sees an empty memory.
    output reg         loading,

    // Did the flash actually return the ROM?
    //
    // Nothing else here checks. If the SPI pins are misconfigured the reader
    // happily copies 256 KB of 0x00 or 0xFF into SDRAM, `loading` drops on
    // schedule, and the CPU executes garbage -- a failure that looks exactly
    // like a working loader feeding a broken core.
    //
    // So the first byte is compared against a known value from the ROM image.
    // One byte is not a checksum, but it distinguishes "read real data" from
    // "read nothing", which is the distinction that matters here.
    output reg         rom_ok,

    // Did SDRAM actually keep it?
    //
    // rom_ok proves the FLASH read is good. It says nothing about whether the
    // byte survived the write into SDRAM -- the CPU port writes single bytes
    // using DQM byte-selects, and if that is wrong the ROM in memory is
    // corrupt while rom_ok still lights.
    //
    // So after the copy, address 0 is read straight back and compared. This is
    // the same bisection that found the flash path was fine: prove the next
    // link rather than guess at the one after it.
    output reg         sdram_ok
);

wire [7:0]  fl_dout;
wire        fl_valid, fl_busy, fl_done;
wire [23:0] fl_index;
reg         fl_start;

// **Declared before the flash_reader instantiation on purpose.** Its `hold`
// input is driven from `state != S_COPY`, and Gowin rejects a localparam
// forward reference outright (ERROR EX3884) -- it is not a warning. This
// cost build 28 a full round-trip to the build machine (see 3ac5307).
localparam S_START   = 3'd0;
localparam S_COPY    = 3'd1;   // waiting for a byte from flash
localparam S_WRITE   = 3'd2;   // pushing it into SDRAM
localparam S_WRDONE  = 3'd3;
localparam S_RUN     = 3'd4;   // serving the CPU
localparam S_FETCH   = 3'd5;
localparam S_FETCHED = 3'd6;
localparam S_VERIFY  = 3'd7;   // read address 0 back out of SDRAM
localparam S_PREFETCH  = 4'd8; // background fetch of line_tag+1, CPU NOT stalled
localparam S_PREFETCHED = 4'd9;
localparam S_SDCWRITE   = 4'd10; // #31 round 21: writing one SD-catcher byte
localparam S_SDCWRITE2  = 4'd11;

reg [3:0] state;

// **BACK-PRESSURE, restored 2026-09-04 (#75).** Both original cores
// flow-control the ROM download (source/mist/sdram.v, source/mister/ddram.sv
// use a we_req/we_ack handshake); this reader had none -- it pulsed
// dout_valid for ONE cycle and started the next SPI transfer immediately, so
// any byte arriving while the loader was in S_WRITE/S_WRDONE was silently
// dropped. `3ac5307` measured this exactly: 153 wrong bytes per 8 KB without
// hold, 0 with it -- "a missed EVEN byte leaves hold_lo stale and the word is
// written anyway, with a wrong low half," which is precisely round-10b's
// $0C04 (= {ROM[$0139], stale ROM[$0136]}) and byte-mode's $CC at $0138. It
// was reverted by `15c9949` after breaking a DIFFERENT build (`memory_ctrl.v`
// + `pce_slots.v`, replaced since by `pce_sdram_ctrl.v` / the #72/#72b CDC
// fix) -- that confound no longer applies to this controller.
flash_reader reader (
    .clk        (clk),
    .rstn       (rstn),
    .sclk       (mspi_sclk),
    .cs_n       (mspi_cs),
    .mosi       (mspi_mosi),
    .miso       (mspi_miso),
    .start      (fl_start),
    .hold       (state != S_COPY),
    .base_addr  (FLASH_BASE),
    .length     (ROM_BYTES),
    .dout       (fl_dout),
    .dout_valid (fl_valid),
    .dout_index (fl_index),
    .busy       (fl_busy),
    .done       (fl_done)
);

reg [7:0] hold_byte;
reg [7:0] hold_lo;      // WORD_WRITE: the even byte, waiting for its odd partner
reg [15:0] hold_word;   // WORD_WRITE: {odd byte, even byte}
reg [22:0] hold_addr;
reg       verified;

// Which ROM address the byte in rom_do was fetched for, and whether it is
// valid at all. ROM_RDY is derived from these rather than from state, so the
// CPU can never be told stale data is ready.


// A fetch is in flight. **ROM_RDY is derived from this, not from addr_match.**
//
// Readiness must mean NOT BUSY and must be HIGH AT RESET. HUC6280.vhd only
// pulses its clock enable while WAIT_N is high, pce_top wires WAIT_N to
// ROM_RDY, and ROM_RD comes from CPU_PRE_RD -- which a stopped CPU never
// asserts. So a low-at-reset ROM_RDY freezes the CPU before it can request
// anything, and no fetch trigger of any kind can rescue it. Dropping the
// rom_clken gate did not help for exactly this reason.
//
// MiSTer ties ROM_RDY to its SDRAM's rd_rdy, which is high when idle. This is
// the same thing.
reg        fetching;

// A ONE-LINE ROM CACHE. **This is the fix for CPU starvation.**
//
// Every SDRAM read returns 32 bits and memory_ctrl used to discard three of
// the four bytes. Torlus's FPGAPCE returns 64 bits per ROM read for exactly
// this reason: one access feeds many CPU bytes, so the CPU never waits on
// memory for sequential code.
//
// Our VDC cannot take Torlus's req/ack arbitration -- huc6270 has no ack or
// busy input and expects fixed-latency VRAM, which is why the phase alignment
// has to stay. But the ROM half of his design ports over unchanged, and it is
// the half that was starving the CPU.
//
// A 6502-family CPU fetches almost entirely sequentially, so roughly three of
// every four reads hit this line and need NO SDRAM access at all. rom_rdy
// stays high through a hit, so the CPU does not stall.
//
// No invalidation: the ROM is read-only after loading.
//
// #wideline (2026-09-22): widened from one 32-bit word to one 64-bit,
// 8-byte-aligned BURST of 2 words -- pce_sdram_bank2.v now issues a real
// SDR SDRAM burst-length-2 read (BURST_LENGTH="001") instead of a single
// beat, so one SDRAM round trip already returns twice as much sequential
// code before the next real access is needed, on top of whatever the
// read-ahead below buys further. This is Torlus's own fix (rom_loader.v's
// header above), ported for real this time -- his 16-bit bus needs a
// 4-beat burst for 64 bits, ours is 32-bit so 2 beats already matches.
// Line tag now covers rom_a[21:3] (8-byte granularity), one bit narrower
// than the old rom_a[21:2] (4-byte).
reg [63:0] line_data;
reg [18:0] line_tag;
reg        line_valid;

wire line_hit = line_valid && (rom_a[21:3] == line_tag);

// READ-AHEAD: a second line, fetched in the BACKGROUND while the CPU is
// still hitting `line_data`/`line_tag`, so a sequential cross into the next
// line is a free promotion instead of a stall. Ours is the only client left
// on this SDRAM bus (WRAM_BRAM=1 and VRAM_BRAM=1 both took their traffic
// off it, pcehero_nano_top.v), so the bus sits idle between misses -- this
// spends that idle bandwidth instead of leaving it on the table.
//
// `prefetching` is deliberately NOT `fetching`: it must never gate rom_rdy.
// The CPU is still being served out of `line_data` the whole time a
// prefetch is in flight; only a genuine miss on BOTH lines may stall it.
//
// Known, accepted cost, not hidden: if a real demand miss (a branch to a
// line neither cached nor being prefetched) lands WHILE S_PREFETCH/
// S_PREFETCHED is running, the miss isn't serviced until the FSM is back in
// S_RUN -- one wasted prefetch round trip on top of the demand fetch that
// would have happened anyway. There is only ever one request in flight
// (rom_loader owns a single ram_req/ram_busy channel), so a clean mid-flight
// abort isn't free and isn't attempted. Bounded by construction: the
// prefetch window is one SDRAM round trip (~11 clk_ram cycles) inside
// however long the CPU dwells in a line before its next branch -- narrow,
// and never worse than one extra round trip versus having no prefetch at
// all for that access.
// #wideline: widened to match line_data/line_tag above -- a prefetched
// line is now also one 8-byte burst, one line_tag unit ahead.
//
// RE-ENABLED 2026-09-22: #wideline's burst-2 change validated in isolation
// first (Dennis's call) -- full 262144-byte ROM, sequential AND adversarial
// -DJUMPY patterns, 0 mismatches, 0 protocol violations, both short and
// full-size runs. Combining the wider line with the read-ahead now.
localparam ENABLE_PREFETCH = 1;

reg [63:0] pf_data;
reg [18:0] pf_tag;
reg        pf_valid;
reg        prefetching;

wire pf_hit = ENABLE_PREFETCH && pf_valid && (rom_a[21:3] == pf_tag);


always @(posedge clk or negedge rstn) begin
    if (!rstn) begin
        state     <= S_START;
        loading   <= 1'b1;
        fl_start  <= 1'b0;
        ram_req   <= 1'b0;
        ram_write <= 1'b0;
        ram_addr  <= 23'd0;
        ram_din   <= 8'd0;
        ram_din16 <= 16'd0;
        ram_wword <= 1'b0;
        hold_lo   <= 8'd0;
        hold_word <= 16'd0;
        line_valid <= 1'b0;
        line_tag   <= 19'd0;
        line_data  <= 64'd0;
        pf_valid    <= 1'b0;
        pf_tag      <= 19'd0;
        pf_data     <= 64'd0;
        prefetching <= 1'b0;
        fetching   <= 1'b0;
        rom_ok    <= 1'b0;
        sdram_ok  <= 1'b0;
        verified  <= 1'b0;
        sdc_write_ack <= 1'b0;
    end else begin
        // #31 round 21: default-cleared every cycle, pulsed for exactly one
        // cycle in S_SDCWRITE2 -- same "clear at top, set in the state that
        // means it" idiom rom_sdc_loader.v's own arbiter uses for rstart/
        // core_req_done_r.
        sdc_write_ack <= 1'b0;

        case (state)

        S_START: begin
            // Held, not pulsed: flash_reader latches start when it is idle,
            // and a one-cycle request can be missed. CoreSwitch lost a build
            // to exactly that with flash_rw.v.
            //
            // Gated on mem_ready so the copy cannot begin until SDRAM will
            // actually accept it.
            if (mem_ready) fl_start <= 1'b1;
            if (fl_busy) begin
                fl_start <= 1'b0;
                state    <= S_COPY;
            end
        end

        S_COPY: begin
            if (fl_valid) begin
                hold_byte <= fl_dout;
                // WORD_WRITE (restored -- dropped by 3ac5307): hold the even
                // byte, and on its odd partner form the word and write both at
                // once with DQM 00. ROM_BYTES is even, so no dangling byte.
                if (WORD_WRITE) begin
                    if (!fl_index[0]) begin
                        hold_lo <= fl_dout;
                    end else begin
                        hold_addr <= SDRAM_BASE + {fl_index[22:1], 1'b0};
                        hold_word <= {fl_dout, hold_lo};
                        state     <= S_WRITE;
                    end
                end else begin
                    // memory_ctrl's path: one byte per write, unchanged.
                    hold_addr <= SDRAM_BASE + fl_index[22:0];
                    state     <= S_WRITE;
                end
                // Prove the flash is really being read, not just clocked.
                if (fl_index == 24'd0 && fl_dout == FIRST_BYTE)
                    rom_ok <= 1'b1;
            end else if (fl_done) begin
                // Read address 0 back before releasing the core, so a corrupt
                // SDRAM write cannot masquerade as a broken CPU.
                ram_addr  <= SDRAM_BASE;
                ram_write <= 1'b0;
                ram_wword <= 1'b0;      // the verify read stays byte-wide
                ram_req   <= 1'b1;
                state     <= S_VERIFY;
            end
        end

        S_WRITE: begin
            ram_addr  <= hold_addr;
            ram_din   <= hold_byte;      // unused while ram_wword is set
            ram_din16 <= hold_word;      // {odd byte, even byte}
            ram_wword <= WORD_WRITE[0];  // DQM 00 only when word-writing
            ram_write <= 1'b1;
            ram_req   <= 1'b1;
            if (ram_busy) state <= S_WRDONE;
        end

        S_WRDONE: begin
            // memory_ctrl's sequencer returns to idle only once ram_req drops,
            // so it must be released before the next request.
            ram_req <= 1'b0;
            if (!ram_busy) state <= S_COPY;
        end

        S_VERIFY: begin
            if (ram_busy) ram_req <= 1'b0;
            else if (!ram_req) begin
                if (ram_dout == FIRST_BYTE) sdram_ok <= 1'b1;
                verified <= 1'b1;
                loading  <= 1'b0;       // release the core either way
                state    <= S_RUN;
            end
        end

        // --- serving the CPU ------------------------------------------------
        //
        // ROM_RDY means "the byte on ROM_DO belongs to the address you are
        // asking for", NOT "I am not busy". Those are different, and getting
        // it backwards is silently fatal.
        //
        // MiSTer wires ROM_RDY to its SDRAM's rd_rdy -- read-ready, i.e. the
        // data for this request is valid. The first version here held rom_rdy
        // HIGH by default and only dropped it after noticing rom_rd, which is
        // a level seen one clock late. For that one clock the CPU is told its
        // data is ready while ROM_DO still holds the PREVIOUS byte. A CPU
        // reading its reset vector one byte stale jumps somewhere random.
        //
        // So readiness is now derived from the address: ready only while the
        // byte being held was fetched for the address currently on rom_a.
        //
        // ROM_CLKEN IS SAFE HERE ONLY BECAUSE ROM_RDY IS HIGH WHEN IDLE.
        //
        // Gating on rom_clken while rom_rdy was low-at-reset was a deadlock:
        // HUC6280.vhd pulses CE only while WAIT_N is high, WAIT_N is ROM_RDY,
        // and ROM_CLKEN comes from CPU_CE -- so the loader waited for a pulse
        // its own not-ready signal was suppressing.
        //
        // Removing the gate did not fix it, because the trigger still waits on
        // rom_rd, and rom_rd comes from CPU_PRE_RD, which a stopped CPU never
        // asserts either. **The gate was never the problem; ROM_RDY was.**
        //
        // With rom_rdy high when idle the CPU is always running, CE pulses
        // freely, and rom_clken does its intended job of marking the one cycle
        // where a ROM access is meaningful -- rom_rd being a level that is held
        // for many clk_sys cycles. MiSTer gates the same way:
        //     .rd(use_sdr & (rom_rd | cd_ram_rd) & ce_rom)
        S_RUN: begin
            ram_write <= 1'b0;
            ram_wword <= 1'b0;      // reads are always byte-wide
            // **rom_clken deliberately NOT required here.** It comes from
            // CPU_CE, and HUC6280.vhd:98 only pulses CPU_CE while WAIT_N is
            // high. WAIT_N is rom_rdy, and rom_rdy now drops on a miss -- so
            // requiring rom_clken would mean the fetch that clears the miss
            // waits on a pulse the miss itself suppresses. That is the exact
            // deadlock recorded in the comment above, and it is why the
            // previous attempt at an address-derived rom_rdy was reverted.
            //
            // Safe without it: rom_a is valid whenever rom_rd is asserted, and
            // the state machine leaves S_RUN on the first matching cycle, so a
            // level held for many clk_sys cycles cannot retrigger.
            if (rom_rd && !line_hit) begin
                if (pf_hit) begin
                    // Free promotion -- the line the CPU just crossed into
                    // was already sitting in the read-ahead buffer. No
                    // SDRAM access, no stall: line_hit covers rom_a again
                    // starting next cycle.
                    line_data  <= pf_data;
                    line_tag   <= pf_tag;
                    line_valid <= 1'b1;
                    pf_valid   <= 1'b0;
                end else begin
                    // Fetch the ALIGNED 8-byte burst-2 line containing this
                    // byte (#wideline -- was a single 4-byte word).
                    ram_addr <= SDRAM_BASE + {1'b0, rom_a[21:3], 3'b000};
                    ram_req  <= 1'b1;
                    fetching <= 1'b1;
                    state    <= S_FETCH;
                end
            end else if (ENABLE_PREFETCH && rom_rd && line_hit && !pf_valid && !prefetching) begin
                // CPU is being served out of line_data with cycles to
                // spare -- spend the otherwise-idle bus on the NEXT line
                // before it's actually needed. See the header comment by
                // pf_data/pf_tag for what this deliberately does not
                // handle (a demand miss arriving mid-prefetch).
                //
                // **`rom_rd` IS REQUIRED HERE, NOT OPTIONAL.** ROM_A is a
                // continuous, unlatched copy of CPU_A (source/mister/
                // pce_top.vhd:573, `ROM_A <= ...CPU_A...`) -- it is NOT
                // held at the last real ROM address between ROM cycles,
                // it tracks whatever CPU_A is doing THIS cycle, ROM read
                // or not. Without this gate, a work-RAM/register/VDC cycle
                // whose CPU_A value happens to alias line_tag fires a real
                // speculative SDRAM request off an address that was never
                // a ROM read to begin with -- caught in review after the
                // first hardware trial black-screened; the testbench never
                // exercised this because it holds rom_rd asserted for the
                // entire readback loop, never modelling a real interleaved
                // non-ROM cycle. Every OTHER branch in this state machine
                // already gates on rom_rd; this one has to as well.
                ram_addr    <= SDRAM_BASE + {1'b0, (line_tag + 19'd1), 3'b000};
                pf_tag      <= line_tag + 19'd1;
                ram_req     <= 1'b1;
                prefetching <= 1'b1;
                state       <= S_PREFETCH;
            end else if (sdc_want_write) begin
                // #31 round 21: absorbed the top-level SD/ROM arbiter into
                // this module's own case-statement-driven ram_addr/ram_din/
                // ram_req/ram_write registers instead of an external mux
                // appended after them -- the select becomes one more input
                // to a mux network the synthesizer already builds for
                // S_FETCH/S_PREFETCH/S_WRITE, not a brand-new stage in
                // series (round 20's measured cost of the old external
                // mux: clk_sys Fmax 46.858 -> 41.873 MHz, -4.985 MHz).
                // Lowest priority here, same as the old arbiter's own
                // contract: a real CPU fetch/prefetch dispatch this same
                // cycle always wins, and the SD side is content to wait
                // (sdc_want_write just stays asserted) since it only ever
                // needs a slot roughly once per dozens of clk_sys cycles
                // (rom_sdc_loader.v's own header: one SD-electrical byte
                // per SD_CLK_DIV-scaled bit clock).
                ram_addr  <= sdc_write_addr;
                ram_din   <= sdc_write_din;
                ram_write <= 1'b1;
                ram_req   <= 1'b1;
                state     <= S_SDCWRITE;
            end
        end

        S_SDCWRITE: if (ram_busy) state <= S_SDCWRITE2;

        S_SDCWRITE2: begin
            ram_req   <= 1'b0;
            ram_write <= 1'b0;
            if (!ram_busy) begin
                sdc_write_ack <= 1'b1;
                state         <= S_RUN;
            end
        end

        S_FETCH: if (ram_busy) state <= S_FETCHED;

        S_FETCHED: begin
            ram_req <= 1'b0;
            if (!ram_busy) begin
                // #wideline: {second word, first word} -- ram_dout_w2 is
                // ram_addr+1's 4 bytes (the burst's second beat), matching
                // rom_do's byte-select mux below (offsets 4-7 -> [63:32]).
                line_data  <= {ram_dout_w2, ram_dout_w};
                line_tag   <= ram_addr[21:3] - SDRAM_BASE[21:3];
                line_valid <= 1'b1;
                fetching   <= 1'b0;
                state     <= S_RUN;
            end
        end

        S_PREFETCH: if (ram_busy) state <= S_PREFETCHED;

        S_PREFETCHED: begin
            ram_req <= 1'b0;
            if (!ram_busy) begin
                pf_data     <= {ram_dout_w2, ram_dout_w};  // #wideline
                pf_valid    <= 1'b1;
                prefetching <= 1'b0;
                state       <= S_RUN;
            end
        end

        default: state <= S_START;

        endcase

        // #31: applied AFTER the case above, deliberately -- so an
        // invalidate pulse always wins over whatever the state machine did
        // this same cycle (S_FETCHED/S_PREFETCHED setting line_valid/
        // pf_valid), rather than racing it. In practice the CPU is held in
        // its own reset during this pulse (see pcehero_nano_top.v's
        // sdc_soft_reset), so state is idle in S_RUN with no fetch in
        // flight regardless -- this ordering is a correctness guarantee,
        // not a fix for an observed collision.
        if (cache_invalidate) begin
            line_valid <= 1'b0;
            pf_valid   <= 1'b0;
        end
    end
end

// Ready means THE BYTE ON rom_a IS THE BYTE ON rom_do -- not merely "not busy".
//
// **This was the bug.** `~loading & ~fetching` is high for at least one clock
// after a cache MISS, because `fetching` does not assert until the next edge.
// During that window the CPU is told its data is ready while `rom_do` still
// holds a byte from the PREVIOUS cache line. If CPU_CE happens to pulse there,
// the CPU latches a stale byte; if it does not, the boot is fine. Hence a
// fault that varies from power-up to power-up with nothing else changing.
//
// Measured on hardware: reads of $001FFE/$001FFF returning bytes other than
// 27/e1, sometimes at reset (boot dies immediately, no VDC init) and sometimes
// mid-execution (boot survives, game misbehaves later). One fault, both
// symptoms. See docs/DIAGNOSTICS.md.
//
// The comment block above S_RUN already described this exact failure and said
// readiness was "derived from the address". It was not -- that fix was
// reverted as a regression and the broken form came back.
//
// **Why the earlier fix regressed, and why this one does not.** A purely
// address-derived ready also goes low when the CPU is not reading at all.
// HUC6280.vhd only pulses CE while WAIT_N is high, WAIT_N is ROM_RDY, and the
// loader's trigger needs rom_clken which comes from CPU_CE -- so the loader
// waited for a pulse its own not-ready signal was suppressing. Deadlock.
//
// The `~rom_rd |` term is what avoids it: ready stays HIGH whenever no read is
// outstanding, so CE keeps pulsing and the CPU is never frozen. It drops only
// on an actual miss, which is exactly the window that must not be advertised
// as ready.
//
// MiSTer wires ROM_RDY to its SDRAM's rd_rdy -- read-ready for THIS request --
// which is the same guarantee expressed a different way.
//
// On a cache hit this still never drops, so the CPU runs without stalling at
// all. That is the whole point: most reads are hits.
assign rom_rdy = ~loading & ~fetching & (~rom_rd | line_hit);
assign rom_hit = line_hit;

// The requested byte, selected out of the cached 8-byte line (#wideline --
// was a 4-byte word, rom_a[1:0]). memory_ctrl stores the byte for address A
// in lane A[1:0] within a word; the burst's second word simply continues
// that same lane convention one word higher, at line_data[63:32].
assign rom_do = (rom_a[2:0] == 3'd0) ? line_data[7:0]   :
                (rom_a[2:0] == 3'd1) ? line_data[15:8]  :
                (rom_a[2:0] == 3'd2) ? line_data[23:16] :
                (rom_a[2:0] == 3'd3) ? line_data[31:24] :
                (rom_a[2:0] == 3'd4) ? line_data[39:32] :
                (rom_a[2:0] == 3'd5) ? line_data[47:40] :
                (rom_a[2:0] == 3'd6) ? line_data[55:48] :
                                       line_data[63:56];

endmodule
