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

    CMD 1, STATUS: sdc_read_sector() (the file-browser path) sends this and
    reads back exactly ONE byte before ending its own transaction (checked
    sdc.c directly). That single-byte read is still all browsing ever
    needs. #31 round 8 ADDS a second, real STATUS consumer this file now
    also has to answer correctly: src/sdc.c's own sdc_handle_event() (the
    CORE_RW path, see below) reads SIX bytes every time it polls -- byte 0
    the same card_ready/type byte as always, bytes 1-5 a real per-drive
    request bitmask + logical sector. #30's own original design choice
    ("exactly one core client and no CORE_RW/interrupt path, so DIRECT-only
    is enough") turned out not to hold on real hardware with a real,
    possibly-fragmented SD card -- see rtl/rom_sdc_loader.v's own core
    sequencer header for the real hardware report that found it.

    CMD 2, CORE_RW: the MCU's reply to a STATUS-reported request -- see
    core_rw_want/core_rw_lsector/core_rw_reply_toggle's own port comments
    below for the real protocol (fetched and read directly from src/sdc.c,
    not guessed).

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
    input  [1:0] card_type,

    // #31 round 8: CORE_RW -- the general, works-regardless-of-fragmentation
    // sector-request protocol #30 deliberately left out (this file's own
    // earlier header explains why that was fine until now; it no longer
    // is -- Dennis, real-world SD cards will not always hold a game file
    // contiguously, and DIRECT-only silently does nothing when they don't).
    // Real protocol, fetched and read directly from FPGA-Companion's own
    // src/sdc.c (sdc_handle_event(), not guessed): STATUS's response grows
    // from 1 byte to 6 when the core has a pending request -- byte 1 is a
    // per-drive request BITMASK (this project has exactly one drive, so
    // just {7'b0, core_rw_want}), bytes 2-5 are the LOGICAL sector number,
    // MSB first. The MCU replies with a NEW command, CMD_CORE_RW (cmd 2,
    // MCU-to-core direction this time -- decoded below, sdc.v's own INSERTED/
    // DIRECT decode is core-to-MCU only and cannot carry this), 4 bytes of
    // the REAL PHYSICAL sector (already resolved against the file's own,
    // possibly-fragmented, cluster chain -- the whole reason this exists),
    // then the SAME transaction keeps polling with dummy bytes, reading a
    // busy bit (LSB) back, until the core's own local SD read of that
    // physical sector actually completes.
    //
    // want/lsector: already synchronised into this clock domain by the
    // caller (rtl/rom_sdc_loader.v), same "quasi-static level, plain
    // 2-flop resync" reasoning as card_ready above -- want is asserted for
    // the whole round trip, lsector held steady underneath it.
    input        core_rw_want,
    input  [31:0] core_rw_lsector,

    // reply_toggle: this module's own output, clk_pixel domain, toggles
    // the cycle the 4th physical-sector byte lands -- caller resyncs and
    // edge-detects it the same way rom_sdc_loader.v already does for
    // direct_strobe/inserted_strobe above.
    output reg        core_rw_reply_toggle,
    output reg [31:0] core_rw_reply_psector,

    // local_busy: already synchronised into this clock domain by the
    // caller, same reasoning as card_ready/core_rw_want -- reflects
    // whether rom_sdc_loader.v's own local SD read of the resolved
    // physical sector is still in flight. Drives the busy-poll bit CMD 2's
    // own real protocol keeps reading after the 5-byte header, in the SAME
    // open SPI transaction (see this file's own top header for MCU_READ's
    // near-identical shape -- this reuses it, not a new pattern).
    input        core_rw_local_busy
);

localparam [7:0] CMD_STATUS   = 8'd1;
localparam [7:0] CMD_CORE_RW  = 8'd2;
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

// #31 round 8: CMD 2/CORE_RW's own incoming physical-sector bytes, same
// shape as pending_sector above (MCU_READ's own logical-sector bytes).
reg [31:0] pending_psector;

always @(posedge clk) begin
    mcu_read_ready_toggle_d <= mcu_read_ready_toggle;

    if (reset) begin
        command        <= 8'd0;
        byte_cnt       <= 4'd0;
        data_out       <= 8'h00;
        buf_addr       <= 9'd0;
        mcu_streaming  <= 1'b0;
        data_ready     <= 1'b0;
        mcu_read_req_toggle  <= 1'b0;
        core_rw_reply_toggle <= 1'b0;
    end else begin
        if (mcu_read_ready_toggle != mcu_read_ready_toggle_d)
            data_ready <= 1'b1;

        if (data_in_strobe) begin
        if (data_in_start) begin
            command  <= data_in;
            byte_cnt <= 4'd0;

            // #31 round 19: real bit-level ground truth (sim/tb_sdc_spi_
            // ground_truth.v, driving the ACTUAL mcu_spi.v engine, no
            // hand-modeled timing) proved a genuine one-PHYSICAL-SPI-BYTE
            // output lag: mcu_spi.v is full-duplex and shifts each
            // response out WHILE the next command byte is still being
            // clocked in, so a response this module computes while
            // processing byte N is only ever seen by the MCU during byte
            // N+1's transfer, never byte N's own. The OLD code only wrote
            // data_out from the non-start branch below, so CMD_STATUS's
            // card_ready/card_type byte was always one transfer late --
            // invisible for sdc_init()'s own repeated 2-byte poll (a
            // STATIC value read one poll stale is indistinguishable from
            // fresh, confirmed by the same ground-truth test), but a real,
            // reproducible bug for round 8's extended 6-byte CORE_RW poll:
            // it shifted the whole reply one byte, landing this status
            // byte on the transfer sdc_handle_event()'s own `request`
            // read expects the bitmask on (ground truth: request came
            // back 0x84 -- exactly this status byte -- not the bitmask),
            // and dropping the sector's own last byte entirely. Fix: emit
            // the status byte HERE, on the command/start transfer itself,
            // so it's ready one transfer earlier -- exactly matching when
            // sdc_handle_event() actually samples it (the byte right after
            // the command byte, which it calls "dummy" and discards only
            // because on real hardware this reply was always one stale
            // poll behind, not because the byte truly carries nothing).
            if (data_in == CMD_STATUS)
                data_out <= { card_ready, 3'b000, card_type, 2'b00 };
        end else begin
            if (byte_cnt != 4'd15) byte_cnt <= byte_cnt + 4'd1;

            // ---- CMD 1: STATUS. The card_ready/card_type byte now comes
            // from the start branch above (round 19 fix) -- byte_cnt here
            // only carries the real per-drive request bitmask (one drive)
            // and the logical sector number MSB first, one position
            // earlier than before (byte_cnt 0-4, not 1-5), matching the
            // SAME one-transfer lag verified in sim/tb_sdc_spi_ground_
            // truth.v: whatever this case computes while processing
            // byte_cnt==N is what shows up on the transfer AFTER this one,
            // same as the status byte above.
            if (command == CMD_STATUS) begin
                case (byte_cnt)
                    4'd0: data_out <= { 7'b0, core_rw_want };
                    4'd1: data_out <= core_rw_lsector[31:24];
                    4'd2: data_out <= core_rw_lsector[23:16];
                    4'd3: data_out <= core_rw_lsector[15:8];
                    4'd4: data_out <= core_rw_lsector[7:0];
                    default: ;
                endcase
            end

            // ---- CMD 2: CORE_RW -- the MCU's reply to a STATUS-reported
            // request, MCU-to-core direction (the mirror image of MCU_READ
            // below, which is core-to-MCU). 4 bytes of the real physical
            // sector, MSB first, THEN the transaction stays open -- every
            // poll after that reads a live busy bit (LSB) back, matching
            // MCU_READ's own already-proven "keep polling until 0x00"
            // shape below, reused rather than reinvented. The actual local
            // SD read is triggered by core_rw_reply_toggle's edge, in the
            // clk_sys domain (rtl/rom_sdc_loader.v) -- this module only
            // ever reports on it via core_rw_local_busy, already
            // resynchronised by the caller.
            if (command == CMD_CORE_RW) begin
                case (byte_cnt)
                    4'd0: pending_psector[31:24] <= data_in;
                    4'd1: pending_psector[23:16] <= data_in;
                    4'd2: pending_psector[15:8]  <= data_in;
                    4'd3: begin
                        pending_psector[7:0]  <= data_in;
                        core_rw_reply_psector <= { pending_psector[31:8], data_in };
                        core_rw_reply_toggle  <= ~core_rw_reply_toggle;
                    end
                    default: ;
                endcase

                if (byte_cnt <= 4'd3) data_out <= 8'hff;
                else                  data_out <= { 7'b0, core_rw_local_busy };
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
