// #31 round 19 -- CLOSES(sim) the round-18 investigation for real: the
// ground-truth SPI test round 18 started and could not finish (X-propagation,
// never debugged, RESUME_HERE.md "Where we stand -- 2026-09-24/25"). This
// drives the REAL bit-level SPI engine (source/fpga_companion/mcu_spi_new.v,
// module mcu_spi) into sdc_mcu_read.v exactly the way the on-board BL616 MCU
// does -- target-select byte, then command/data bytes, mode-1 clocking, full
// duplex -- with NO hand-modeled byte-lag assumption anywhere. Every prior
// sim (tb_sdc_mcu_read.v, tb_sdc_mcu_read_corerw_status.v) drives
// sdc_mcu_read.v's data_in_strobe/data_in_start/data_in directly and never
// exercised mcu_spi.v's own byte-strobe generation -- including the hidden
// target-select byte mcu_spi.v consumes and never forwards, and the real
// register lag between a byte being received and sdc_mcu_read.v's response
// for it actually reaching the physical MISO line.
//
// RESULT: settled round 18's own (a)/(b)/(c) question -- (a), the byte-lag
// theory (docs/FINDINGS_2026-09-24_sdc_status_byte_offset.md) was correct.
// Getting this test running (fixing two real testbench bugs along the way --
// mcu_spi.v's own bit/byte counters need a genuine posedge-ss priming pulse
// before first use, and a same-instant race between a negedge and the next
// bit's own din write, both explained where fixed below) proved the extended
// CORE_RW STATUS poll landed its `request` read on the card-ready/type byte
// (0x84, not the bitmask) exactly as hypothesized, while the SAME lag stayed
// invisible on the plain sdc_init() STATUS retry loop because it polls a
// STATIC value repeatedly. sdc_mcu_read.v was fixed (emit the status byte on
// the command/start transfer itself, one transfer earlier -- see its own
// header comment) and this test now PASSES against the fix, with no hand
// modeling anywhere in the path from bit to verdict.
//
// Scenario: the exact real byte sequences src/sdc.c sends, fetched and read
// directly (same as sim/tb_sdc_mcu_read_corerw_status.v's own header) --
// Transaction 0: sdc_init()'s own repeated simple STATUS poll (target
// select, CMD_STATUS, 1 dummy read, loop). Transaction 1: the extended
// STATUS poll (target select, CMD_STATUS, 1 dummy, request, 4 rsector
// bytes). Transaction 2: the CORE_RW reply (target select, CMD_CORE_RW, 4
// physical-sector bytes, busy-poll). sdc_spi_begin()/end() wraps each
// command separately -- the target-select byte is sent fresh every time.
//
// Build / run: sh sim/run_sdc_spi_ground_truth.sh
`timescale 1ns/1ps

module tb_sdc_spi_ground_truth;

    // ---- clk_pixel, same period as the other sdc_mcu_read testbenches ----
    reg clk  = 0;
    reg rstn = 0;
    always #17 clk = ~clk;

    // ---- the real bit-level SPI bus between "MCU" (this testbench) and
    // the FPGA's mcu_spi engine. Mode 1 (CPOL=0/CPHA=1): both sides change
    // their output on the LEADING (rising) edge and sample the other side's
    // line on the TRAILING (falling) edge -- exactly what mcu_spi.v's own
    // two always blocks do (posedge drives spi_io_dout, negedge samples
    // spi_io_din), so the master below mirrors it rather than inventing a
    // separate convention.
    reg  spi_io_ss  = 1'b1;   // idle/deselected -- mcu_spi.v's own reset condition
    reg  spi_io_clk = 1'b0;   // idles low
    reg  spi_io_din = 1'b0;   // MOSI, MCU -> FPGA
    wire spi_io_dout;         // MISO, FPGA -> MCU

    // half-period of the SPI bit clock -- deliberately >> clk_pixel's own
    // 34ns period (about 18x per half-bit) so the byte-ready 2-flop
    // synchronizer inside mcu_spi.v always has clean margin, no
    // metastability modelling needed in behavioural sim.
    localparam SPI_HALF = 300;

    // ---- mcu_spi.v: the real bit-level engine, unmodified ----
    wire mcu_sys_strobe, mcu_hid_strobe, mcu_osd_strobe, mcu_sdc_strobe;
    wire mcu_start;
    wire [7:0] mcu_dout;
    wire [7:0] mcu_sdc_din;

    mcu_spi mcu (
        .clk  (clk),
        .reset(~rstn),

        .spi_io_ss (spi_io_ss),
        .spi_io_clk(spi_io_clk),
        .spi_io_din(spi_io_din),
        .spi_io_dout(spi_io_dout),

        .mcu_sys_strobe(mcu_sys_strobe),
        .mcu_hid_strobe(mcu_hid_strobe),
        .mcu_osd_strobe(mcu_osd_strobe),
        .mcu_sdc_strobe(mcu_sdc_strobe),
        .mcu_start(mcu_start),
        .mcu_sys_din(8'h00),
        .mcu_hid_din(8'h00),
        .mcu_osd_din(8'h00),
        .mcu_sdc_din(mcu_sdc_din),
        .mcu_dout(mcu_dout)
    );

    // ---- sdc_mcu_read.v: unmodified, wired EXACTLY as source/fpga_
    // companion/fpga_companion.v's own real instantiation does ----
    reg         core_rw_want    = 1'b0;
    reg  [31:0] core_rw_lsector = 32'h0000_0000;
    wire        core_rw_reply_toggle;
    wire [31:0] core_rw_reply_psector;
    reg         core_rw_local_busy = 1'b0;

    reg        card_ready = 1'b1;
    reg  [1:0] card_type  = 2'b01;

    wire        mcu_read_req_toggle;
    wire [31:0] mcu_read_sector;
    reg         mcu_read_ready_toggle = 1'b0;
    wire [8:0]  buf_addr;
    reg  [7:0]  buf_dout = 8'hEE;   // not this test's job -- would show up
                                     // wrong if it leaked into a byte this
                                     // test DOES check

    sdc_mcu_read dut (
        .clk  (clk),
        .reset(~rstn),

        .data_in_strobe(mcu_sdc_strobe),
        .data_in_start (mcu_start),
        .data_in       (mcu_dout),
        .data_out      (mcu_sdc_din),

        .mcu_read_req_toggle  (mcu_read_req_toggle),
        .mcu_read_sector      (mcu_read_sector),
        .mcu_read_ready_toggle(mcu_read_ready_toggle),
        .buf_addr             (buf_addr),
        .buf_dout             (buf_dout),

        .card_ready(card_ready),
        .card_type (card_type),

        .core_rw_want         (core_rw_want),
        .core_rw_lsector      (core_rw_lsector),
        .core_rw_reply_toggle (core_rw_reply_toggle),
        .core_rw_reply_psector(core_rw_reply_psector),
        .core_rw_local_busy   (core_rw_local_busy)
    );

    // ============================================================
    // real bit-level SPI master -- mode 1, MSB first, one continuous
    // SS-low window per transaction, exactly matching sdc_spi_begin()/
    // sdc_spi_end()'s own shape (fetched from FPGA-Companion's real
    // src/sdc.c, not guessed).
    // ============================================================
    task spi_bit;
        input      mosi_bit;
        output     miso_bit;
        begin
            spi_io_din = mosi_bit;
            #(SPI_HALF);
            spi_io_clk = 1'b1;         // leading edge: FPGA updates MISO
            #(SPI_HALF);
            miso_bit = spi_io_dout;    // sample FPGA's bit before it changes again
            spi_io_clk = 1'b0;         // trailing edge: FPGA samples MOSI
            // settle gap -- without this, the NEXT bit's spi_io_din write
            // (the very first statement of the next spi_bit call) lands in
            // the SAME zero-delay instant as this negedge. Found by tracing
            // mcu.spi_sr_in bit-for-bit: the DUT's own negedge-triggered
            // always block sometimes sampled the FOLLOWING bit's value one
            // slot early (a real event-ordering race between two processes
            // changing/reading spi_io_din/spi_io_clk at the same instant,
            // not a device bug) -- e.g. sending 8'd3 arrived as 8'd6 (the
            // whole byte shifted left one bit) because the trailing 1,1
            // pair leaked in one negedge ahead of where it belonged.
            #(SPI_HALF / 4);
        end
    endtask

    task spi_byte;
        input  [7:0] mosi_byte;
        output [7:0] miso_byte;
        integer i;
        reg mb;
        begin
            for (i = 7; i >= 0; i = i - 1) begin
                spi_bit(mosi_byte[i], mb);
                miso_byte[i] = mb;
            end
        end
    endtask

    task spi_begin;   // select the SDC target -- physical byte 0 of a new
                       // transaction, consumed by mcu_spi.v as spi_target,
                       // NEVER forwarded to sdc_mcu_read.v at all
        reg [7:0] junk;
        begin
            spi_io_ss = 1'b0;
            spi_byte(8'd3, junk);   // SPI_TARGET_SDC
        end
    endtask

    task spi_end;
        begin
            spi_io_clk = 1'b0;
            spi_io_din = 1'b0;
            // let the LAST byte's strobe finish crossing mcu_spi.v's own
            // 2-flop readyD synchronizer AND become visible to sdc_mcu_
            // read.v (one more clk_pixel edge for spi_in_strobe itself,
            // an inter-module NBA delay) BEFORE deselecting -- found by
            // tracing dut.command/byte_cnt: the CORE_RW reply's 4th
            // (LAST) sector byte was silently dropped because spi_io_ss's
            // posedge (spi_in_cnt<=0) landed before this chain settled,
            // while bytes 1-3 were fine because the NEXT byte's own
            // #(SPI_HALF) gave the synchronizer time incidentally. ~3
            // clk_pixel cycles is the real minimum; this is generous.
            repeat (8) @(posedge clk);
            spi_io_ss  = 1'b1;
            #(SPI_HALF * 4);        // real idle gap between transactions
        end
    endtask

    integer errors = 0;
    reg [7:0] resp;
    reg [7:0] request;
    reg [31:0] rsector;
    integer poll_count;

    initial begin
        repeat (8) @(posedge clk);
        rstn = 1'b1;
        repeat (8) @(posedge clk);

        // ---- prime mcu_spi.v's own bit/byte counters (spi_cnt, spi_in_cnt)
        // before the real transaction. Both are plain `reg`s with no
        // initializer and no `reset`-port dependency at all -- they only
        // reach a known value via a genuine `posedge spi_io_ss` event
        // (mcu_spi.v's own reset branch). `reg spi_io_ss = 1'b1;`'s
        // declaration-time initial value is NOT an edge, so without this
        // explicit low->high pulse spi_cnt starts and stays X forever
        // (X+1 is X), which is exactly the X-propagation round 18 hit and
        // never debugged. Every later transaction self-heals via spi_end's
        // own SS-high, so this priming is only needed once, up front.
        spi_io_ss  = 1'b1;
        spi_io_clk = 1'b0;
        #(SPI_HALF);
        spi_io_ss  = 1'b0;
        #(SPI_HALF);
        spi_io_ss  = 1'b1;    // the real posedge -- resets spi_cnt/spi_in_cnt
        #(SPI_HALF * 2);

        // ============================================================
        // Transaction 0: the SIMPLE 1-byte STATUS poll -- sdc_init()'s own
        // real shape (src/sdc.c, sdc_read_sector()/sdc_init(): sdc_spi_
        // begin(); mcu_hw_spi_tx_u08(SPI_SDC_STATUS); resp = mcu_hw_spi_tx_
        // u08(0); sdc_spi_end(); repeated until (resp&0xf0)==0x80) -- a
        // FRESH target-select + command + one dummy read EVERY poll, not
        // one held transaction. This is the flow Dennis has confirmed
        // genuinely works on real hardware (OSD browsing).
        //
        // Before the round 19 fix below, ground truth showed the real
        // one-transfer output lag WAS present here too (poll 0 read back
        // 0x00, the RTL's reset value, only converging to the real 0x84
        // from poll 1 onward) -- invisible on real hardware only because
        // sdc_init()'s own retry loop re-polls a STATIC value, so a
        // one-poll-stale read is indistinguishable from a fresh one. This
        // is the resolution to round 18's own (a)/(b)/(c) question: (a),
        // the lag is real, and it stays hidden here specifically because
        // of the retry shape, not because it doesn't exist.
        //
        // With the fix (sdc_mcu_read.v now emits the status byte on the
        // command/start transfer itself, one transfer earlier), the lag is
        // gone for real: poll 0 must already read the correct status, no
        // retry needed.
        // ============================================================
        begin : status_only_poll
            integer p;
            reg [7:0] r;
            reg [7:0] first_r;
            reg got_first;
            got_first = 1'b0;
            for (p = 0; p < 4; p = p + 1) begin
                spi_begin;
                spi_byte(8'd1, r);     // CMD_STATUS, command byte
                spi_byte(8'h00, r);    // dummy -- the byte sdc_init() actually reads
                spi_end;
                if (!got_first) begin
                    first_r = r;
                    got_first = 1'b1;
                end
                $display("  status-only poll %0d: resp=%02h", p, r);
            end
            if (first_r !== 8'h84) begin
                errors = errors + 1;
                $display("  FAIL status-only: poll 0 got %02h want %02h -- fix should make even the FIRST poll correct, no retry needed", first_r, 8'h84);
            end else
                $display("  pass status-only: poll 0 already correct (%02h) -- the one-transfer lag is gone", first_r);
            if (r !== 8'h84) begin
                errors = errors + 1;
                $display("  FAIL status-only: later poll got %02h want %02h", r, 8'h84);
            end else
                $display("  pass status-only: stays correct across repeated polls (%02h)", r);
        end

        // ---- drive a real pending CORE_RW request, same non-degenerate
        // value as sim/tb_sdc_mcu_read_corerw_status.v so the two tests are
        // directly comparable ----
        core_rw_want    = 1'b1;
        core_rw_lsector = 32'h1122_3344;
        repeat (4) @(posedge clk);

        // ============================================================
        // Transaction 1: the extended STATUS poll -- src/sdc.c's own
        // sdc_handle_event(), fetched and read directly:
        //   sdc_spi_begin();                                // target byte
        //   mcu_hw_spi_tx_u08(SPI_SDC_STATUS);               // command, start
        //   mcu_hw_spi_tx_u08(0);                            // dummy, discarded
        //   request = mcu_hw_spi_tx_u08(0);                  // captured
        //   for (i=0;i<4;i++) rsector = (rsector<<8)|mcu_hw_spi_tx_u08(0);
        //   sdc_spi_end();
        // ============================================================
        spi_begin;
        spi_byte(8'd1, resp);         // CMD_STATUS, command byte (start)
        spi_byte(8'h00, resp);        // dummy -- discarded for real
        spi_byte(8'h00, resp);
        request = resp;
        rsector = 32'd0;
        spi_byte(8'h00, resp); rsector = (rsector << 8) | resp;
        spi_byte(8'h00, resp); rsector = (rsector << 8) | resp;
        spi_byte(8'h00, resp); rsector = (rsector << 8) | resp;
        spi_byte(8'h00, resp); rsector = (rsector << 8) | resp;
        spi_end;

        if (^request === 1'bx) begin
            errors = errors + 1;
            $display("  FAIL request: X-propagation, got %b -- ground truth setup still broken", request);
        end else if (request !== 8'h01) begin
            errors = errors + 1;
            $display("  FAIL request: got %02h want %02h (real SPI-level byte offset)", request, 8'h01);
        end else
            $display("  pass request: %02h", request);

        if (^rsector === 1'bx) begin
            errors = errors + 1;
            $display("  FAIL rsector: X-propagation, got %h", rsector);
        end else if (rsector !== core_rw_lsector) begin
            errors = errors + 1;
            $display("  FAIL rsector: got %08h want %08h", rsector, core_rw_lsector);
        end else
            $display("  pass rsector: %08h", rsector);

        // ============================================================
        // Transaction 2: the CORE_RW reply, same real function, second half:
        //   sdc_spi_begin();
        //   mcu_hw_spi_tx_u08(SPI_SDC_CORE_RW);
        //   mcu_hw_spi_tx_u08((dsector>>24)&0xff); ... 4 bytes MSB first
        //   while (mcu_hw_spi_tx_u08(0) & 1) { ... }        // busy poll
        //   sdc_spi_end();
        // ============================================================
        core_rw_local_busy = 1'b1;
        spi_begin;
        spi_byte(8'd2,  resp);        // CMD_CORE_RW, command byte (start)
        spi_byte(8'hAA, resp);        // dsector[31:24]
        spi_byte(8'hBB, resp);        // dsector[23:16]
        spi_byte(8'hCC, resp);        // dsector[15:8]
        spi_byte(8'hDD, resp);        // dsector[7:0]

        // same synchronizer-settle margin as spi_end's own fix -- this
        // check samples core_rw_reply_psector directly, not through
        // another SPI byte, so it needs its own wait rather than
        // inheriting spi_end's.
        repeat (8) @(posedge clk);

        if (core_rw_reply_psector !== 32'hAABB_CCDD) begin
            errors = errors + 1;
            $display("  FAIL reply_psector: got %08h want %08h", core_rw_reply_psector, 32'hAABB_CCDD);
        end else
            $display("  pass reply_psector: %08h", core_rw_reply_psector);

        // busy poll, still in flight -- must read busy (bit0=1)
        spi_byte(8'h00, resp);
        if (^resp === 1'bx) begin
            errors = errors + 1;
            $display("  FAIL busy poll (still busy): X-propagation, got %b", resp);
        end else if (resp[0] !== 1'b1) begin
            errors = errors + 1;
            $display("  FAIL busy poll (still busy): got %02h want bit0=1", resp);
        end else
            $display("  pass busy poll (still busy): %02h", resp);

        core_rw_local_busy = 1'b0;
        spi_byte(8'h00, resp);
        if (^resp === 1'bx) begin
            errors = errors + 1;
            $display("  FAIL busy poll (done): X-propagation, got %b", resp);
        end else if (resp[0] !== 1'b0) begin
            errors = errors + 1;
            $display("  FAIL busy poll (done): got %02h want bit0=0", resp);
        end else
            $display("  pass busy poll (done): %02h", resp);
        spi_end;

        $display("============================================================");
        $display(" tb_sdc_spi_ground_truth RESULT: %s (%0d error%0s)",
                  (errors == 0) ? "PASS" : "FAIL", errors, (errors == 1) ? "" : "s");
        $display("============================================================");
        if (errors != 0) $fatal(1, "tb_sdc_spi_ground_truth failed");
        $finish;
    end

    // safety net -- if a real setup bug hangs the transaction (no edge
    // ever seen where one was expected), don't let the sim run forever
    initial begin
        #2_000_000;
        $display("  FAIL: global timeout -- transaction never completed");
        $fatal(1, "tb_sdc_spi_ground_truth timed out");
    end

endmodule
