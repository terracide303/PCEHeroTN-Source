// #31 round 14 -- CLOSES(sim): does the REAL byte-serial SPI sequence
// src/sdc.c's own sdc_handle_event() actually sends -- BOTH directions --
// land on the byte_cnt entries sdc_mcu_read.v's own CMD_STATUS/CMD_CORE_RW
// cases expect. (1) STATUS poll: command byte, ONE dummy byte, then
// capture "request", then capture 4 "rsector" bytes -- the extended 6-byte
// response #31 round 8 added for CORE_RW. (2) CORE_RW reply: command byte,
// then 4 physical-sector bytes (no dummy gap this time -- firmware never
// reads a response during those), then a busy-bit dummy-poll loop. Neither
// direction had ever been simulated with the real byte sequence before:
// tb_sdc_mcu_read.v only exercises byte_cnt=0 (the original 1-byte
// card_ready/type poll, sdc_init()'s own shape) and ties
// core_rw_want/core_rw_lsector inert; tb_rom_sdc_loader_corerw.v drives
// core_rw_want/core_rw_lsector/core_rw_reply_toggle as internal RTL
// signals directly, bypassing this module's own SPI byte-serial decode
// entirely. Neither ever proved the byte_cnt alignment below is real.
// Motivated by finding, in THIS same file's own header (sim/tb_sdc_mcu_
// read.v), a precedent for exactly this failure class: a byte_cnt-indexed
// multi-byte field (MCU_READ's own sector number) once came out wrong/
// stale under the wrong send_byte edge convention while a simpler
// single-byte response still looked fine.
//
// Build / run: sh sim/run_sdc_mcu_read_corerw_status.sh
`timescale 1ns/1ps

module tb_sdc_mcu_read_corerw_status;

    reg clk  = 0;   // clk_pixel, matches sdc_mcu_read.v's own domain
    reg rstn = 0;
    always #17 clk = ~clk;

    reg        data_in_strobe = 0;
    reg        data_in_start  = 0;
    reg [7:0]  data_in        = 8'h00;
    wire [7:0] data_out;

    // not this test's job -- tied to values that would visibly show up
    // wrong if they leaked into the bytes this test DOES check
    wire       mcu_read_req_toggle;
    wire [31:0] mcu_read_sector;
    reg         mcu_read_ready_toggle = 1'b0;
    wire [8:0]  buf_addr;
    reg  [7:0]  buf_dout = 8'hEE;

    // the two real inputs this test drives for real, not tied inert
    reg         core_rw_want    = 1'b0;
    reg  [31:0] core_rw_lsector = 32'h0000_0000;
    wire        core_rw_reply_toggle;
    wire [31:0] core_rw_reply_psector;
    reg         core_rw_local_busy = 1'b0;

    reg  card_ready = 1'b1;
    reg [1:0] card_type = 2'b01;

    sdc_mcu_read dut (
        .clk     (clk),
        .reset   (~rstn),

        .data_in_strobe(data_in_strobe),
        .data_in_start (data_in_start),
        .data_in       (data_in),
        .data_out      (data_out),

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

    integer errors = 0;

    // same negedge-based send_byte convention as sim/tb_sdc_mcu_read.v --
    // #31 round 19: fixed to the real one-transfer output lag ground truth
    // proved (sim/tb_sdc_spi_ground_truth.v, the actual bit-level mcu_spi.v
    // engine, no hand-modeled timing) and sdc_mcu_read.v was fixed to match
    // (see its own header comment). `resp` for a call now reflects the
    // PRIOR call's processing, sampled before this call's own strobe goes
    // out -- real full-duplex SPI timing, not zero-lag.
    task send_byte;
        input is_start;
        input [7:0] b;
        output [7:0] resp;
        begin
            @(negedge clk);
            resp = data_out;        // what's already on the line from the PRIOR call
            data_in        = b;
            data_in_start  = is_start;
            data_in_strobe = 1'b1;
            @(negedge clk);
            data_in_strobe = 1'b0;
            data_in_start  = 1'b0;
        end
    endtask

    reg [7:0] resp;
    reg [7:0] request;
    reg [31:0] rsector;
    integer poll_i;

    initial begin
        repeat (4) @(posedge clk);
        rstn = 1;
        @(posedge clk);

        // ---- drive a real pending CORE_RW request, exactly what
        // rtl/rom_sdc_loader.v would present once it resolves a logical
        // sector: want=1, a real, non-trivial, non-zero-in-every-byte
        // lsector value chosen so a byte-order or byte_cnt-offset bug
        // cannot hide behind a coincidental repeat (0x11223344 -- every
        // byte distinct, none of them 0x00/0xff, which the transaction
        // uses as dummy/busy markers elsewhere in this same protocol).
        core_rw_want    = 1'b1;
        core_rw_lsector = 32'h1122_3344;
        @(posedge clk);

        // ---- the REAL byte sequence src/sdc.c's sdc_handle_event() sends,
        // read directly (sim/../RESUME_HERE.md round 13/14's own citation):
        //   mcu_hw_spi_tx_u08(SPI_SDC_STATUS);              // command, start
        //   mcu_hw_spi_tx_u08(0);                            // dummy, discarded
        //   request = mcu_hw_spi_tx_u08(0);                  // captured
        //   for (i=0;i<4;i++) rsector = (rsector<<8) | mcu_hw_spi_tx_u08(0);
        rsector = 32'd0;
        send_byte(1'b1, 8'd1, resp);        // CMD_STATUS, command byte
        send_byte(1'b0, 8'h00, resp);       // dummy -- discarded for real, same as firmware
        send_byte(1'b0, 8'h00, resp);
        request = resp;
        send_byte(1'b0, 8'h00, resp);
        rsector = (rsector << 8) | resp;
        send_byte(1'b0, 8'h00, resp);
        rsector = (rsector << 8) | resp;
        send_byte(1'b0, 8'h00, resp);
        rsector = (rsector << 8) | resp;
        send_byte(1'b0, 8'h00, resp);
        rsector = (rsector << 8) | resp;

        if (request !== 8'h01) begin
            errors = errors + 1;
            $display("  FAIL request: got %02h want %02h (core_rw_want never reached firmware's own byte)",
                      request, 8'h01);
        end else
            $display("  pass request: %02h", request);

        if (rsector !== core_rw_lsector) begin
            errors = errors + 1;
            $display("  FAIL rsector: got %08h want %08h", rsector, core_rw_lsector);
        end else
            $display("  pass rsector: %08h", rsector);

        // ---- the REAL byte sequence sdc_handle_event() sends back, once
        // it has resolved a physical sector (read directly, same
        // function): 4 bytes MSB-first, each response discarded, THEN
        // dummy-polls a busy bit (LSB) until 0. No dummy gap before the
        // sector bytes here (unlike STATUS above) -- firmware never reads
        // a response during those 4 sends, only starts checking on the
        // FIRST post-sector dummy poll.
        //   mcu_hw_spi_tx_u08(SPI_SDC_CORE_RW);              // command, start
        //   mcu_hw_spi_tx_u08((dsector>>24)&0xff); ... &0xff  // 4 bytes, MSB first
        //   while (mcu_hw_spi_tx_u08(0) & 1) { ... }          // busy poll
        core_rw_local_busy = 1'b1;   // local SD read still in flight -- busy bit must read 1
        send_byte(1'b1, 8'd2, resp);              // CMD_CORE_RW, command byte
        send_byte(1'b0, 8'hAA, resp);              // dsector[31:24]
        send_byte(1'b0, 8'hBB, resp);              // dsector[23:16]
        send_byte(1'b0, 8'hCC, resp);              // dsector[15:8]
        send_byte(1'b0, 8'hDD, resp);              // dsector[7:0] -- reply_toggle should flip HERE

        if (core_rw_reply_psector !== 32'hAABB_CCDD) begin
            errors = errors + 1;
            $display("  FAIL reply_psector: got %08h want %08h", core_rw_reply_psector, 32'hAABB_CCDD);
        end else
            $display("  pass reply_psector: %08h", core_rw_reply_psector);

        // #31 round 19: CMD_CORE_RW's own busy-bit output was NOT touched
        // by the STATUS fix above (sdc_mcu_read.v's header explains why
        // only CMD_STATUS needed it) -- it still has the SAME real
        // one-transfer output lag sim/tb_sdc_spi_ground_truth.v proved,
        // now correctly exposed by this task's fixed convention instead of
        // hidden by the old zero-lag one. This is functionally fine on
        // real hardware for the exact reason sdc_init()'s own STATUS poll
        // is: firmware polls busy in a genuine `while(...&1)` loop, not a
        // single check, so a one-poll-stale read self-corrects for free.
        // This test now polls the same way instead of asserting a single
        // read is already current.

        // flush the 0xff placeholder left over from the 4 sector-address
        // sends' own output (byte_cnt<=3 case) -- one-transfer lag, real,
        // unrelated to core_rw_local_busy itself.
        send_byte(1'b0, 8'h00, resp);

        // now the real busy bit -- local read still in flight, must read 1
        // within a couple of polls (the lag, not a hang)
        poll_i = 0;
        while (resp[0] !== 1'b1 && poll_i < 4) begin
            send_byte(1'b0, 8'h00, resp);
            poll_i = poll_i + 1;
        end
        if (resp[0] !== 1'b1) begin
            errors = errors + 1;
            $display("  FAIL busy poll (still busy): got %02h want bit0=1 after %0d polls", resp, poll_i);
        end else
            $display("  pass busy poll (still busy): %02h after %0d poll%0s", resp, poll_i, (poll_i == 1) ? "" : "s");

        // local read completes -- poll (same real loop shape) until the
        // lag clears and busy reads 0
        core_rw_local_busy = 1'b0;
        poll_i = 0;
        while (resp[0] !== 1'b0 && poll_i < 4) begin
            send_byte(1'b0, 8'h00, resp);
            poll_i = poll_i + 1;
        end
        if (resp[0] !== 1'b0) begin
            errors = errors + 1;
            $display("  FAIL busy poll (done): got %02h want bit0=0 after %0d polls", resp, poll_i);
        end else
            $display("  pass busy poll (done): %02h", resp);

        $display("============================================================");
        $display(" tb_sdc_mcu_read_corerw_status RESULT: %s (%0d error%0s)",
                  (errors == 0) ? "PASS" : "FAIL", errors, (errors == 1) ? "" : "s");
        $display("============================================================");
        if (errors != 0) $fatal(1, "tb_sdc_mcu_read_corerw_status failed");
        $finish;
    end

endmodule
