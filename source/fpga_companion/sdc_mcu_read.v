/*
    sdc_mcu_read.v

    SDC (SPI target 3) interface to the IO MCU -- MCU-initiated direction,
    the half #30 deliberately left out because the core-initiated DIRECT
    path didn't need it. Turns out something else does: the companion's
    OWN file browser (and its config.ini save/load) reads the SD card by
    asking the FPGA to read a raw sector for it (SPI_SDC_STATUS then
    SPI_SDC_MCU_READ, FPGA-Companion's own src/sdc.c, sdc_read_sector()) --
    confirmed on real hardware, #31: F12's file picker opened, but every
    folder showed empty ("no disk") because nothing here ever answered
    those two commands. Ported from a second real, working reference this
    time (NanoMig's src/misc/sd_card.v, Dennis's own suggestion to check
    it) -- CMD 1/3's exact byte protocol below is that file's own code,
    read directly, not re-derived from spec.

    CMD 1, STATUS: sdc_read_sector() sends this and reads back exactly ONE
    byte before ending the transaction (checked sdc.c directly -- it never
    reads bytes 1-6 sd_card.v's own real code also returns there). That one
    byte's bit 0x02 tells the MCU "the core is mid-read, wait" in the full
    reference (which arbitrates 8 core drives against the MCU). This
    project has exactly one core client and no CORE_RW/interrupt path (#30's
    own real design choice, not this file's to relitigate) -- so this
    always answers "not busy" (0x00), matching sd_card.v's own
    `direct_enable ? 0 : ...` case, which is what a contiguous, DIRECT-mode
    image (the only kind #30 supports) collapses to anyway.

    CMD 3, MCU_READ: sector number in (4 bytes, MSB first), then the host
    polls with dummy bytes until it sees 0x00 (not 0x01/busy), then reads
    512 more bytes -- sd_card.v's own real timing, including the exact
    "0x00 the cycle transfer starts, buffered data from the NEXT poll
    onward" shape, reused here rather than invented.

    Lives on clk_pixel, same as sdc.v/fpga_companion_inst and for the same
    reason (matches every other companion-SPI consumer in this project).
    The actual sector read happens on clk_sys (wondertang/sd_reader.sv's
    own domain, shared with the core's own DIRECT-mode reads through a real
    arbiter -- rtl/rom_sdc_loader.v) -- crossed with the same toggle-and-
    resync pulse technique already proven in that file, in both directions
    this time (a request out, a ready-pulse back), not just one.
*/

module sdc_mcu_read (
    input        clk,        // clk_pixel
    input        reset,

    input        data_in_strobe,
    input        data_in_start,
    input  [7:0] data_in,
    output reg [7:0] data_out,

    // to the clk_sys-domain arbiter (rtl/rom_sdc_loader.v) -- a toggle,
    // not a level: that file synchronises and edge-detects it, the same
    // pattern already proven there for direct_strobe/inserted_strobe
    output reg        mcu_read_req_toggle,   // reset explicitly below --
                                              // Gowin's SystemVerilog mode
                                              // rejects an initializer on
                                              // a port declaration (real
                                              // warning, not cosmetic:
                                              // EX2478)
    output reg [31:0] mcu_read_sector,

    // from the clk_sys-domain arbiter, already synchronised into this
    // clock domain by the caller -- a toggle in, not a raw level, this
    // module does its own edge-detect below
    input        mcu_read_ready_toggle,

    // sdc_mcu_buffer's clk_pixel-side read port (registered read, one
    // cycle of latency between address and data -- matched below the same
    // way sd_card.v's own mcu_tx_cnt timing already does)
    output reg [8:0] buf_addr,
    input      [7:0] buf_dout,

    // #31: real hardware finding -- the companion's own sdc_init() waits
    // for STATUS's response to show status&0xF0==0x80 before it will even
    // attempt to browse (src/sdc.c, fetched and read directly). This is
    // already synchronised into this clock domain by the caller
    // (rtl/rom_sdc_loader.v) -- a level, not a toggle: it's quasi-static
    // (set once, held), a plain 2-flop resync is enough, no edge-detect
    // needed the way the toggle signals above need.
    input        card_ready,
    input  [1:0] card_type
);

localparam [7:0] CMD_STATUS   = 8'd1;
localparam [7:0] CMD_MCU_READ = 8'd3;

reg [7:0] command;
reg [3:0] byte_cnt;   // saturates at 15, matches sd_card.v's own reg width/behaviour

reg [31:0] pending_sector;

// each SPI poll (one data_in_strobe pulse) is a full SPI byte transaction
// apart from the next -- many clk_pixel cycles, always far more than the
// buffer's own 1-cycle registered-read latency. So: set buf_addr on one
// poll, trust buf_dout on any LATER poll -- no fine-grained same-cycle
// pipelining to get right, unlike sd_card.v's own tighter mcu_tx_cnt
// timing (which this deliberately does not try to replicate cycle-for-
// cycle -- verified correct in sim instead, see sim/tb_sdc_mcu_read.v).

// ---- clk_sys ready-toggle -> a level this module can poll across many
// SPI byte-polls, cleared when a new read request goes out. ONE always
// block owns data_ready (both the "set on toggle edge" and "clear on new
// request" writes) -- a real bug this file first shipped with had these
// split across two always blocks, which simulated fine (Icarus didn't
// flag it, and the two writes never actually raced in sim) but Gowin's
// synthesis correctly refused as an illegal multi-driver net. Order
// matters here: the ready-toggle check runs first in program order, the
// new-request clear (inside the main case below) runs later, so on the
// rare cycle both would apply at once, the new request wins -- a stale
// ready can never leak into it.
reg mcu_read_ready_toggle_d;
reg data_ready;
reg mcu_streaming;   // 1 once the "ready" byte (0x00) has been sent once

always @(posedge clk) begin
    mcu_read_ready_toggle_d <= mcu_read_ready_toggle;

    if (reset) begin
        command        <= 8'd0;
        byte_cnt       <= 4'd0;
        data_out       <= 8'h00;
        buf_addr       <= 9'd0;
        mcu_streaming  <= 1'b0;
        data_ready     <= 1'b0;
        mcu_read_req_toggle <= 1'b0;
    end else begin
        if (mcu_read_ready_toggle != mcu_read_ready_toggle_d)
            data_ready <= 1'b1;

        if (data_in_strobe) begin
        if (data_in_start) begin
            command  <= data_in;
            byte_cnt <= 4'd0;
        end else begin
            if (byte_cnt != 4'd15) byte_cnt <= byte_cnt + 4'd1;

            // ---- CMD 1: STATUS -- one byte. Bit 1 (busy) always clear,
            // see this file's own top comment for why that's correct here
            // (no CORE_RW, no per-sector negotiation to be busy about).
            // Bits [7:4] carry "card ready", per the real, hardware-found
            // requirement this file's own port comment explains -- NOT a
            // bare 0x00, that was the actual bug (see #31's own ticket
            // note): sdc_init() waits for exactly status&0xF0==0x80 and
            // never proceeds without it.
            if (command == CMD_STATUS) begin
                if (byte_cnt == 4'd0)
                    data_out <= { card_ready, 3'b000, card_type, 2'b00 };
            end

            // ---- CMD 3: MCU_READ ----
            if (command == CMD_MCU_READ) begin
                case (byte_cnt)
                    4'd0: pending_sector[31:24] <= data_in;
                    4'd1: pending_sector[23:16] <= data_in;
                    4'd2: pending_sector[15:8]  <= data_in;
                    4'd3: begin
                        pending_sector[7:0] <= data_in;
                        mcu_read_sector      <= { pending_sector[31:8], data_in };
                        mcu_read_req_toggle  <= ~mcu_read_req_toggle;   // new request
                        data_ready           <= 1'b0;   // a stale ready from a PRIOR
                                                          // request can't be mistaken
                                                          // for this one
                        mcu_streaming        <= 1'b0;
                    end
                    default: ;
                endcase

                if (byte_cnt <= 4'd3) begin
                    data_out <= 8'hff;
                end else if (!data_ready) begin
                    data_out <= 8'h01;               // busy -- sector not read yet
                end else if (!mcu_streaming) begin
                    data_out      <= 8'h00;          // ready, exactly once
                    buf_addr      <= 9'd0;
                    mcu_streaming <= 1'b1;
                end else begin
                    data_out <= buf_dout;             // buf_addr set on an earlier poll
                    if (buf_addr != 9'd511) buf_addr <= buf_addr + 9'd1;
                end
            end
        end
        end
    end
end

endmodule
