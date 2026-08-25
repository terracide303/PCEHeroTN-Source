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
    parameter [7:0]  FIRST_BYTE = 8'h62
) (
    input  wire        clk,
    input  wire        rstn,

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
    input  wire        rom_clken,
    output reg  [7:0]  rom_do,
    output reg         rom_rdy,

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
    .dout       (fl_dout),
    .dout_valid (fl_valid),
    .dout_index (fl_index),
    .busy       (fl_busy),
    .done       (fl_done)
);

localparam S_START   = 3'd0;
localparam S_COPY    = 3'd1;   // waiting for a byte from flash
localparam S_WRITE   = 3'd2;   // pushing it into SDRAM
localparam S_WRDONE  = 3'd3;
localparam S_RUN     = 3'd4;   // serving the CPU
localparam S_FETCH   = 3'd5;
localparam S_FETCHED = 3'd6;
localparam S_VERIFY  = 3'd7;   // read address 0 back out of SDRAM

reg [2:0] state;
reg [7:0] hold_byte;
reg [22:0] hold_addr;
reg       verified;

always @(posedge clk or negedge rstn) begin
    if (!rstn) begin
        state     <= S_START;
        loading   <= 1'b1;
        fl_start  <= 1'b0;
        ram_req   <= 1'b0;
        ram_write <= 1'b0;
        ram_addr  <= 23'd0;
        ram_din   <= 8'd0;
        rom_rdy   <= 1'b0;
        rom_do    <= 8'd0;
        rom_ok    <= 1'b0;
        sdram_ok  <= 1'b0;
        verified  <= 1'b0;
    end else begin
        case (state)

        S_START: begin
            // Held, not pulsed: flash_reader latches start when it is idle,
            // and a one-cycle request can be missed. CoreSwitch lost a build
            // to exactly that with flash_rw.v.
            fl_start <= 1'b1;
            if (fl_busy) begin
                fl_start <= 1'b0;
                state    <= S_COPY;
            end
        end

        S_COPY: begin
            if (fl_valid) begin
                hold_byte <= fl_dout;
                hold_addr <= SDRAM_BASE + fl_index[22:0];
                state     <= S_WRITE;
                // Prove the flash is really being read, not just clocked.
                if (fl_index == 24'd0 && fl_dout == FIRST_BYTE)
                    rom_ok <= 1'b1;
            end else if (fl_done) begin
                // Read address 0 back before releasing the core, so a corrupt
                // SDRAM write cannot masquerade as a broken CPU.
                ram_addr  <= SDRAM_BASE;
                ram_write <= 1'b0;
                ram_req   <= 1'b1;
                state     <= S_VERIFY;
            end
        end

        S_WRITE: begin
            ram_addr  <= hold_addr;
            ram_din   <= hold_byte;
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
        S_RUN: begin
            rom_rdy   <= 1'b1;         // not stalling
            ram_write <= 1'b0;
            if (rom_rd && rom_clken) begin
                rom_rdy  <= 1'b0;      // stall the CPU while we fetch
                ram_addr <= SDRAM_BASE + {1'b0, rom_a};
                ram_req  <= 1'b1;
                state    <= S_FETCH;
            end
        end

        S_FETCH: if (ram_busy) state <= S_FETCHED;

        S_FETCHED: begin
            ram_req <= 1'b0;
            if (!ram_busy) begin
                rom_do  <= ram_dout;
                rom_rdy <= 1'b1;       // release the CPU
                state   <= S_RUN;
            end
        end

        default: state <= S_START;

        endcase
    end
end

endmodule
