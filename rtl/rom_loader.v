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

    // **A throwaway read between the ROM copy and the verify.**
    //
    // Measured on hardware 2026-08-30 (docs/SDRAM_PORT.md): the FIRST read
    // after a long burst of writes comes back wrong. Deterministic, exactly
    // one read, reproduced on both an unshifted and a 270-degree shifted SDRAM
    // clock. It is the data-bus turnaround -- the FPGA stops driving the lines
    // and the chip starts.
    //
    // S_VERIFY's read of address 0 IS that read. So `sdram_ok`, a self-check
    // this project has trusted since 2026-08-25, has been measured on the one
    // unreliable access in the whole design and can report a false failure.
    // Sixth instrument here found unsound, and the first found by accident
    // rather than by suspecting it.
    //
    // With DUMMY_READ = 1 an extra read is issued first and its result thrown
    // away, so the verify -- and the CPU's first fetch behind it -- land on
    // reliable accesses.
    //
    // **Defaults to 0 so build_rom.tcl's reference design is bit-identical.**
    // Only pcehero_nano_top.v passes 1.
    parameter        DUMMY_READ = 0,

    // **The original core does not do this at all.**
    //
    // `source/src/pc_engine/pce_top.vhd`, the DE0-Nano boot state machine:
    // BOOT_READ_1 -> BOOT_READ_2 -> BOOT_WRITE_1/2 -> ... -> BOOT_REL, and
    // BOOT_REL simply does `ROM_RESET_N <= '1'` once `CPU_CLKRST` is high.
    // **It copies and releases. It never reads anything back.**
    //
    // S_VERIFY is ours -- a self-check invented for this port. It is also the
    // FIRST READ pce_sdram_ctrl ever performs (the whole copy is writes), and
    // the loader hangs in it on hardware.
    //
    // With VERIFY_READ = 0 the loader releases the core straight after the
    // copy, exactly as the original does. Cost: `sdram_ok` never sets -- a
    // diagnostic the original never had either.
    //
    // **Why we do NOT also copy the original's CPU_CLKRST wait.** Checked, and
    // it cannot be copied -- the original's release is:
    //
    //     when BOOT_REL =>
    //         if CPU_CLKRST = '1' then ROM_RESET_N <= '1';
    //
    // `CPU_CLKRST` comes from the ORIGINAL's `huc6280.vhd`, where `CLKDIV_HI`
    // increments on every clock unconditionally and `CLKRST_FF` pulses when it
    // wraps to zero. It is a FREE-RUNNING phase marker: it fires whether or not
    // the CPU is in reset and whether or not ROM_RDY is high. Waiting on it is
    // therefore always safe there.
    //
    // **Our CPU is MiSTer's HUC6280, which has no such output.** The nearest
    // signal is `rom_clken`, from `CPU_CE` -- and HUC6280.vhd only pulses CE
    // while `WAIT_N` is high, `WAIT_N` is `ROM_RDY`, and `rom_rdy` is low while
    // `loading` is high. So waiting for it before releasing would wait forever
    // on a pulse our own not-ready signal suppresses. **That is the exact
    // deadlock this project hit twice** -- see the ROM_CLKEN and ROM_RDY
    // comments below.
    //
    // So: release immediately after the copy. Same behaviour as the original
    // minus a phase alignment our CPU cannot provide, and the alternative is a
    // guaranteed hang rather than a possible one.
    //
    // Defaults to 1 so build_rom.tcl's reference design is unchanged.
    parameter        VERIFY_READ = 1,

    // **A 16-BIT CACHE LINE INSTEAD OF 32.**
    //
    // The 32-bit line requires the controller to stitch two 16-bit accesses
    // together by hand, and that hand-rolled assembly is the prime suspect for
    // the CPU executing wrongly: memory demonstrably moves data (>=256 accesses
    // complete) but the game never finishes its VDC init, which is what wrong
    // BYTES look like rather than absent ones.
    //
    // The byte mapping has been traced twice and looks correct, which is
    // precisely when to delete the mechanism rather than keep debugging it.
    // 16 bits is the port's native width: one access, no assembly, nothing to
    // get backwards.
    //
    // Cost: the line covers 2 bytes instead of 4, so a sequential fetch misses
    // every other byte instead of every fourth. The CPU is stallable and the
    // controller has bandwidth to spare, so this buys correctness with speed we
    // are not short of. If it proves to be the fix, the RIGHT answer afterwards
    // is not to reinstate this assembly but to set `CHIP48_BURST = 1` and take
    // `p2_dout48` -- 64 bits in ONE access, which is what Torlus's core does and
    // is a parameter on the controller we already use.
    //
    // Defaults to 0 (32-bit line) so build_rom.tcl is unchanged.
    parameter        LINE16 = 0,

    // **FULL-IMAGE VERIFY.** Checksum every byte coming out of flash, read all
    // of SDRAM back, checksum that, and compare -- per 32 KB block, so a
    // failure says which eighth of the ROM is wrong instead of just "wrong".
    //
    // Two bytes of a 256 KB ROM have ever been verified. Everything else is
    // assumed, and the CPU demonstrably executes real code across the reset
    // bank while never reaching the hardware, which is what wrong bytes in an
    // unverified region would look like.
    //
    // Costs ~50 ms once, at boot. Defaults off so build_rom.tcl is unchanged.
    parameter        FULL_VERIFY = 0,

    // **WORD_WRITE MUST DEFAULT TO 0. `build_rom.tcl` DEPENDS ON IT.**
    //
    // pcehero_rom_top.v instantiates this module with NO parameter overrides,
    // and pairs with memory_ctrl, which takes byte writes on `ram_din`. When the
    // pairing below was unconditional, that build wrote only the ODD byte of
    // each pair at the EVEN address and never wrote odd addresses at all --
    // silently breaking the one configuration that has ever put a picture on
    // screen. Its 26-Aug bitstream still worked because it predates the change;
    // a rebuild would not have.
    //
    // .protected lists memory_ctrl.v, pce_slots.v, build_rom.tcl,
    // pcehero_rom_top.v and clocks.v -- but NOT this file, which that build
    // depends on. A shared module is part of every build that includes it.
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
    output reg         ram_req,
    output reg         ram_write,
    input  wire [7:0]  ram_dout,
    input  wire [31:0] ram_dout_w,
    input  wire        ram_busy,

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
    output reg         sdram_ok,

    // Reached the verify at all -- the flash read and the whole 256 KB copy
    // completed. Distinct from sdram_ok, which additionally requires the byte
    // to have matched. Diagnostic only; nothing depends on it, and the old top
    // simply does not connect it.
    output reg         verified_out,

    // --- FULL_VERIFY results. Meaningless unless FULL_VERIFY = 1. ------------
    //
    // rom_match and any_bad are deliberately separate signals rather than one
    // bit and its inverse: both lit or both dark means the instrument itself
    // did not run, and that reading is otherwise indistinguishable from a pass.
    // Pass 2 is the verdict. Pass 1 runs immediately after a 262144-byte write
    // burst, so its first read is the documented unreliable turnaround read --
    // which lands in block 0 and cannot be told apart from block 0 being
    // genuinely corrupt. Pass 2 follows a read, not a write, so it is clean of
    // that artefact. If pass 2 disagrees with pass 1, the MEASUREMENT was wrong,
    // not the memory.
    // **One byte, read back through the whole chain, compared to a value we
    // already know is right.** rom_ok proves flash delivers $62; this proves
    // SDRAM gives it back. It is the smallest possible check on the memory
    // path, and it is deliberately independent of the block checksums -- which
    // are now the prime suspect, because memory_ctrl does masked single-byte
    // writes for every ROM byte in the build that puts a picture on screen.
    // **WORD WRITES FOR THE ROM LOAD -- what the original core does.**
    //
    // source/mist/sdram.v has TWO write paths, separated by one flag:
    //
    //     if (we_ack != we_req || we) begin
    //         data <= din;      // 16-bit
    //         b    <= we;       // <-- the BYTE flag
    //     end
    //     ...
    //     SDRAM_A <= {~a[0]&wr&b, a[0]&wr&b, ...};   // DQM = 00 when b = 0
    //
    // `we` is the RUNNING CPU writing work RAM -- b = 1, one byte, DQM masks
    // the other. The ROM download uses the we_req/we_ack handshake with `we`
    // low, so b = 0 and **DQM is 00: a full 16-bit word.**
    //
    // Neither original core byte-masks the ROM load. We did, 262144 times.
    // memory_ctrl tolerated it at ~50%; sdram.sv does not. And the standalone
    // 8 MB test that passed 865 million reads used p2_ds = 2'b00 -- it was
    // accidentally testing the ORIGINAL's path, not ours.
    output reg  [15:0] ram_din16,
    output reg         ram_wword,

    // Unambiguous "the scan finished". Build 26 read all-dark and could not be
    // told apart from "the core never ran", because LED 5 carried two meanings.
    output reg         scan_done,

    output reg         first_ok,
    output reg  [7:0]  first_byte_rd,   // what address 0 ACTUALLY returned

    // **The self-check that build 26 lacked.** Set when the verify read has
    // COMPLETED, so "the byte was 0x00" and "the read never happened" are
    // different readings instead of the same one.
    output reg         verify_ran,

    output reg         rom_match,   // pass 2: every block matched
    output reg  [3:0]  bad_cnt,     // pass 2: HOW MANY blocks did not (0-8)
    output reg         any_bad,     // pass 1: at least one block did not
    output reg  [2:0]  bad_blk,     // pass 1: the first one that did not

    // **The state itself.** Four bits, and it ends the guessing: it says which
    // step the loader is sitting in rather than letting it be inferred from
    // downstream flags. Diagnostic only, purely observational.
    output wire [3:0]  state_out
);

wire [7:0]  fl_dout;
wire        fl_valid, fl_busy, fl_done;
wire [23:0] fl_index;
reg         fl_start;

// **Declared before the flash_reader instantiation on purpose.** Its `hold`
// input is driven from `state != S_COPY`, and Verilog localparams must exist
// before they are referenced -- Gowin rejects the forward reference outright
// (ERROR EX3884), it is not a warning.

localparam S_START   = 3'd0;
localparam S_COPY    = 3'd1;   // waiting for a byte from flash
localparam S_WRITE   = 3'd2;   // pushing it into SDRAM
localparam S_WRDONE  = 3'd3;
localparam S_RUN     = 3'd4;   // serving the CPU
localparam S_FETCH   = 3'd5;
localparam S_FETCHED = 3'd6;
localparam S_VERIFY  = 3'd7;   // read address 0 back out of SDRAM
// Reuses S_START's encoding is NOT safe -- give the dummy read its own.
localparam S_DUMMY   = 4'd8;
localparam S_DUMMYW  = 4'd9;
localparam S_VSCAN   = 4'd10;  // read the whole image back
localparam S_VSCANW  = 4'd11;  // settle, then release

reg [3:0] state;

flash_reader reader (
    .clk        (clk),
    .rstn       (rstn),
    .sclk       (mspi_sclk),
    .cs_n       (mspi_cs),
    .mosi       (mspi_mosi),
    .miso       (mspi_miso),
    .start      (fl_start),
    .base_addr  (FLASH_BASE),
    .length     (ROM_BYTES),
    // Only S_COPY can accept a byte. Everywhere else the reader must wait --
    // the originals' we_req/we_ack handshake, in the shape this reader has.
    .hold       (state != S_COPY),
    .dout       (fl_dout),
    .dout_valid (fl_valid),
    .dout_index (fl_index),
    .busy       (fl_busy),
    .done       (fl_done)
);

assign state_out = state;
reg [7:0]  hold_byte;
reg [7:0]  hold_lo;      // even byte, waiting for its partner
reg [15:0] hold_word;

// Order-sensitive checksum: rotate left, then XOR the byte in. A plain sum
// would not notice a transposition or a block repeated in the wrong place,
// and a repeated block is exactly what a stuck address bit produces.
reg [15:0] wr_sum;         // running, over bytes coming out of flash
reg [15:0] rd_sum;         // running, over bytes read back
reg [15:0] wr_blk [0:7];   // per-32 KB totals from the write pass
reg [17:0] scan_addr;
reg        pass;           // 0 = first read-back, 1 = the verdict pass

wire [15:0] wr_acc = (fl_index[14:0] == 15'd0)
                   ? {8'd0, fl_dout}
                   : ({wr_sum[14:0], wr_sum[15]} ^ {8'd0, fl_dout});

wire [15:0] rd_acc = (scan_addr[14:0] == 15'd0)
                   ? {8'd0, ram_dout}
                   : ({rd_sum[14:0], rd_sum[15]} ^ {8'd0, ram_dout});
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
reg [31:0] line_data;
reg [19:0] line_tag;
reg        line_valid;

// With LINE16 the tag covers a 2-byte line, so only rom_a[21:1] identifies it.
wire line_hit = line_valid &&
                (LINE16 ? (rom_a[21:1] == line_tag[19:1])
                        : (rom_a[21:2] == line_tag));


always @(posedge clk or negedge rstn) begin
    if (!rstn) begin
        state     <= S_START;
        loading   <= 1'b1;
        fl_start  <= 1'b0;
        ram_req   <= 1'b0;
        ram_write <= 1'b0;
        ram_addr  <= 23'd0;
        ram_din   <= 8'd0;
        line_valid <= 1'b0;
        line_tag   <= 20'd0;
        line_data  <= 32'd0;
        fetching   <= 1'b0;
        rom_ok    <= 1'b0;
        wr_sum    <= 16'd0;
        rd_sum    <= 16'd0;
        scan_addr <= 18'd0;
        rom_match <= 1'b0;
        any_bad   <= 1'b0;
        bad_blk   <= 3'd0;
        bad_cnt   <= 4'd0;
        pass      <= 1'b0;
        first_ok  <= 1'b0;
        scan_done <= 1'b0;
        first_byte_rd <= 8'd0;
        verify_ran    <= 1'b0;
        ram_din16 <= 16'd0;
        ram_wword <= 1'b0;
        sdram_ok  <= 1'b0;
        verified_out <= 1'b0;
        verified  <= 1'b0;
    end else begin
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
                // Even byte: hold it and take another. Odd byte: form the word
                // and write both at once, DQM 00, exactly as the original does.
                // ROM_BYTES is even, so there is never a dangling byte.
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
                // Accumulate, and keep the running total in the block's slot.
                // The last byte of a block leaves that block's total behind.
                //
                // **Gated so it truly vanishes when FULL_VERIFY is off.** These
                // were unconditional; with the scan gone nothing reads wr_blk,
                // but relying on the synthesiser to notice an unread 8x16 array
                // is a guess, and this build is 0.073 MHz under the floor.
                if (FULL_VERIFY) begin
                    wr_sum                  <= wr_acc;
                    wr_blk[fl_index[17:15]] <= wr_acc;
                end
            end else if (fl_done) begin
                // Read address 0 back before releasing the core, so a corrupt
                // SDRAM write cannot masquerade as a broken CPU.
                //
                // With DUMMY_READ, burn one read first -- the turnaround read
                // is unreliable and this is exactly where it lands.
                if (VERIFY_READ) begin
                    ram_addr  <= SDRAM_BASE;
                    ram_write <= 1'b0;
                    ram_req   <= 1'b1;
                    state     <= DUMMY_READ ? S_DUMMY : S_VERIFY;
                end else if (FULL_VERIFY) begin
                    scan_addr <= 18'd0;
                    ram_addr  <= SDRAM_BASE;
                    ram_write <= 1'b0;
                    ram_wword <= 1'b0;   // reads stay byte-wide
                    ram_req   <= 1'b1;
                    state     <= S_VSCAN;
                end else begin
                    // The original's BOOT_REL: copy done, release the core.
                    verified     <= 1'b1;
                    verified_out <= 1'b1;
                    loading      <= 1'b0;
                    state        <= S_RUN;
                end
            end
        end

        S_WRITE: begin
            ram_addr  <= hold_addr;      // even byte address -> word address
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

        // The throwaway. Same shape as S_VERIFY but the result is discarded
        // and nothing is latched from it.
        S_DUMMY: begin
            if (ram_busy) ram_req <= 1'b0;
            else if (!ram_req) begin
                ram_addr  <= SDRAM_BASE;
                ram_write <= 1'b0;
                ram_req   <= 1'b1;
                state     <= S_DUMMYW;
            end
        end

        // One cycle of separation so ram_req is seen high before S_VERIFY
        // starts testing ram_busy -- without it the verify could observe the
        // dummy read's own busy and finish immediately on stale data.
        S_DUMMYW: state <= S_VERIFY;

        // Read every byte back. Same handshake as S_VERIFY, which is the one
        // that has worked: assert req, drop it when busy rises, take the data
        // when both are low. Re-asserting req in the same state is safe --
        // ram_req is high on the next cycle, so the take-branch cannot fire on
        // stale data. That is what S_DUMMYW existed to prevent across states.
        S_VSCAN: begin
            if (ram_busy) ram_req <= 1'b0;
            else if (!ram_req) begin
                rd_sum <= rd_acc;
                // Pass 2 only: pass 1's first read is the turnaround read.
                if (pass && scan_addr == 18'd0) begin
                    first_byte_rd <= ram_dout;
                    if (ram_dout == FIRST_BYTE) first_ok <= 1'b1;
                end
                if (scan_addr[14:0] == 15'h7FFF
                    && rd_acc != wr_blk[scan_addr[17:15]]) begin
                    if (!pass) begin
                        if (!any_bad) begin
                            any_bad <= 1'b1;
                            bad_blk <= scan_addr[17:15];
                        end
                    end else begin
                        // Pass 2 counts rather than locates: one bad block is a
                        // local fault, eight is the whole copy, and those want
                        // completely different next moves.
                        bad_cnt <= bad_cnt + 4'd1;
                    end
                end
                if (scan_addr == (ROM_BYTES[17:0] - 18'd1)) begin
                    if (!pass) begin
                        // Straight into pass 2. No write in between, so its
                        // first read is not a turnaround read.
                        pass      <= 1'b1;
                        scan_addr <= 18'd0;
                        ram_addr  <= SDRAM_BASE;
                        ram_req   <= 1'b1;
                    end else begin
                        state <= S_VSCANW;
                    end
                end else begin
                    scan_addr <= scan_addr + 18'd1;
                    ram_addr  <= SDRAM_BASE + {5'd0, scan_addr} + 23'd1;
                    ram_req   <= 1'b1;
                end
            end
        end

        // One cycle later, so the final block's verdict has landed in any_bad.
        S_VSCANW: begin
            scan_done <= 1'b1;
            if (bad_cnt == 4'd0) rom_match <= 1'b1;
            verified     <= 1'b1;
            verified_out <= 1'b1;
            loading      <= 1'b0;      // release the core either way
            state        <= S_RUN;
        end

        S_VERIFY: begin
            if (ram_busy) ram_req <= 1'b0;
            else if (!ram_req) begin
                // **REPORT THE VALUE, NOT THE VERDICT.** sdram_ok alone is one
                // bit that has never read true; first_byte_rd says WHICH byte
                // came back, and the byte names its own failure mode.
                first_byte_rd <= ram_dout;
                verify_ran    <= 1'b1;
                if (ram_dout == FIRST_BYTE) sdram_ok <= 1'b1;
                verified <= 1'b1;
                verified_out <= 1'b1;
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
                // Fetch the ALIGNED word containing this byte.
                ram_addr <= LINE16 ? (SDRAM_BASE + {2'b0, rom_a[21:1], 1'b0})
                                   : (SDRAM_BASE + {1'b0, rom_a[21:2], 2'b00});
                ram_req  <= 1'b1;
                fetching <= 1'b1;
                state    <= S_FETCH;
            end
        end

        S_FETCH: if (ram_busy) state <= S_FETCHED;

        S_FETCHED: begin
            ram_req <= 1'b0;
            if (!ram_busy) begin
                line_data  <= ram_dout_w;
                line_tag   <= LINE16 ? {(ram_addr[21:1] - SDRAM_BASE[21:1]), 1'b0}
                                     : (ram_addr[21:2] - SDRAM_BASE[21:2]);
                line_valid <= 1'b1;
                fetching   <= 1'b0;
                state     <= S_RUN;
            end
        end

        default: state <= S_START;

        endcase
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

// The requested byte, selected out of the cached word. memory_ctrl stores the
// byte for address A in lane A[1:0], so the same select applies here.
// With a 16-bit line only rom_a[0] selects, and the controller returns the
// word in the low half -- no stitching, so no lane ordering to get wrong.
assign rom_do = LINE16 ? (rom_a[0] ? line_data[15:8] : line_data[7:0])
                       : ((rom_a[1:0] == 2'd0) ? line_data[7:0]   :
                          (rom_a[1:0] == 2'd1) ? line_data[15:8]  :
                          (rom_a[1:0] == 2'd2) ? line_data[23:16] :
                                                 line_data[31:24]);

endmodule
