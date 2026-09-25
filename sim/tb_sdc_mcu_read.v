// #31 -- CLOSES(sim): source/fpga_companion/sdc_mcu_read.v (CMD 1 STATUS,
// CMD 3 MCU_READ) driven through rtl/rom_sdc_loader.v's own shared-engine
// arbiter against a real behavioural SD card (sim/vendor/sdModel.v, the
// same one #30's own tb_rom_sdc_loader.v already proved out). This is the
// real fix for "I cannot browse the sd card" -- confirms the FPGA can
// answer the companion's OWN sdc_read_sector() (src/sdc.c) the same way
// NanoMig's real sd_card.v does.
//
// Drives sdc_mcu_read.v's raw data_in_strobe/data_in_start/data_in the
// same way sim/tb_sdc.v already does for sdc.v -- that byte framing is
// already proven correct against real hardware (#32's F12/OSD fix), no
// need to re-derive it here.
//
// sim/vendor/testdata/ramdisk_test.hex plants byte[i]=i&0xff for i=0..1023
// starting at sector 100 (byte offset 0xC800) -- sector 100's own first
// 512 bytes are therefore 0,1,...,255,0,1,...,255 (wraps at 256), a
// simple, exact pattern to check byte-for-byte.
//
// Build / run: sh sim/run_sdc_mcu_read.sh
`timescale 1ns/1ps

module tb_sdc_mcu_read;

    reg clk     = 0;   // clk_sys
    reg mcu_clk = 0;   // clk_pixel
    reg rstn    = 0;

    always #11.5 clk     = ~clk;
    always #17   mcu_clk = ~mcu_clk;

    // ---- companion SPI byte framing into sdc_mcu_read.v, mcu_clk domain,
    // same convention as sim/tb_sdc.v ----
    reg        data_in_strobe = 0;
    reg        data_in_start  = 0;
    reg [7:0]  data_in        = 8'h00;
    wire [7:0] data_out;

    wire        mcu_read_req_toggle;
    wire [31:0] mcu_read_sector;
    wire        mcu_read_ready_toggle;
    wire [8:0]  mcu_buf_addr;
    wire [7:0]  mcu_buf_dout;

    sdc_mcu_read sdc_mcu_read_inst (
        .clk     (mcu_clk),
        .reset   (~rstn),

        .data_in_strobe(data_in_strobe),
        .data_in_start (data_in_start),
        .data_in       (data_in),
        .data_out      (data_out),

        .mcu_read_req_toggle  (mcu_read_req_toggle),
        .mcu_read_sector      (mcu_read_sector),
        .mcu_read_ready_toggle(mcu_read_ready_toggle),
        .buf_addr             (mcu_buf_addr),
        .buf_dout             (mcu_buf_dout),

        .card_ready(card_ready_sync2),
        .card_type (card_type_sync2),

        // #31 round 8: CORE_RW -- not this testbench's job (see
        // sim/tb_rom_sdc_loader_corerw.v), tied inert
        .core_rw_want         (1'b0),
        .core_rw_lsector      (32'd0),
        .core_rw_reply_toggle (),
        .core_rw_reply_psector(),
        .core_rw_local_busy   (1'b0)
    );

    // ---- SD physical bus ----
    wire       sd_sclk;
    wire       sd_cmd_net;
    wire [3:0] sd_dat_bus;

    wire loading, load_done;
    wire [15:0] sectors_total, sector_idx_out;
    wire [3:0]  sd_card_stat;
    wire [1:0]  sd_card_type;

    rom_sdc_loader #(
        .SDRAM_BASE (23'h000000),
        .SD_CLK_DIV (3'd2),
        .SD_SIMULATE(1)
    ) dut (
        .clk    (clk),
        .rstn   (rstn),
        .mcu_clk(mcu_clk),

        .sd_sclk (sd_sclk),
        .sd_cmd  (sd_cmd_net),
        .sd_dat0 (sd_dat_bus[0]),
        .sd_dat1 (sd_dat_bus[1]),
        .sd_dat2 (sd_dat_bus[2]),
        .sd_dat3 (sd_dat_bus[3]),

        // core-read path -- not this testbench's job (sim/tb_rom_sdc_loader.v),
        // tied inert
        .mcu_direct_strobe      (1'b0),
        .mcu_direct_start_sector(32'd0),
        .mcu_inserted_strobe    (1'b0),
        .mcu_inserted_size      (32'd0),

        .mcu_read_req_toggle  (mcu_read_req_toggle),
        .mcu_read_sector      (mcu_read_sector),
        .mcu_read_ready_toggle(mcu_read_ready_toggle),
        .mcu_buf_addr         (mcu_buf_addr),
        .mcu_buf_dout         (mcu_buf_dout),

        .sdc_want_write (),
        .sdc_write_addr (),
        .sdc_write_din  (),
        .sdc_write_ack  (1'b0),

        .loading        (loading),
        .load_done      (load_done),
        .sectors_total  (sectors_total),
        .sector_idx_out (sector_idx_out),
        .sd_card_stat   (sd_card_stat),
        .sd_card_type   (sd_card_type),
        .sd_card_ready  (sd_card_ready)
    );

    // #31: real hardware finding -- STATUS's response must carry a real
    // "card ready" bit (status&0xF0==0x80) or the companion's own
    // sdc_init() spins forever. Mirrors pcehero_nano_top.v's own 2-flop
    // clk_sys -> mcu_clk resync for this quasi-static signal, so this test
    // exercises the same crossing the real board does.
    wire sd_card_ready;
    reg card_ready_sync1 = 1'b0, card_ready_sync2 = 1'b0;
    reg [1:0] card_type_sync1 = 2'b00, card_type_sync2 = 2'b00;
    always @(posedge mcu_clk) begin
        card_ready_sync1 <= sd_card_ready;
        card_ready_sync2 <= card_ready_sync1;
        card_type_sync1  <= sd_card_type;
        card_type_sync2  <= card_type_sync1;
    end

    sdModel #(
        .ramdisk  ("sim/vendor/testdata/ramdisk_test.hex"),
        .log_file ("sim/sdc_mcu_read_sdmodel.log")
    ) card (
        .sdClk (sd_sclk),
        .cmd   (sd_cmd_net),
        .dat   (sd_dat_bus)
    );

    integer errors = 0;
    integer i;
    reg [7:0] got [0:511];

    // one SPI byte, mcu_clk domain -- negedge-based, matching sim/tb_sdc.v's
    // own proven convention -- NOT posedge, which raced the DUT's own
    // posedge-triggered sampling.
    //
    // #31 round 19: this task used to sample `resp` immediately AFTER the
    // SAME call's own strobe (zero-lag) -- convenient, but not what real
    // hardware does. sim/tb_sdc_spi_ground_truth.v drives the ACTUAL
    // bit-level mcu_spi.v engine (no hand-modeled timing at all) and
    // proved a genuine one-PHYSICAL-SPI-BYTE lag: mcu_spi.v is full-duplex,
    // so the byte the MCU reads back during transfer N is whatever
    // sdc_mcu_read.v computed while processing transfer N-1, never
    // transfer N's own input. sdc_mcu_read.v was fixed to this real timing
    // (see its own header comment on the CMD_STATUS start branch) -- this
    // task now matches it: `resp` for a call reflects the PRIOR call's
    // processing, sampled before this call's own strobe goes out, exactly
    // mirroring real full-duplex SPI (you read MISO while you clock out
    // this byte's own MOSI).
    task send_byte;
        input is_start;
        input [7:0] b;
        output [7:0] resp;
        begin
            @(negedge mcu_clk);
            resp = data_out;        // what's already on the line from the PRIOR call
            data_in       = b;
            data_in_start = is_start;
            data_in_strobe = 1'b1;
            @(negedge mcu_clk);
            data_in_strobe = 1'b0;
            data_in_start  = 1'b0;
        end
    endtask

    reg [7:0] resp;

    initial begin
        repeat (4) @(posedge clk);
        rstn = 1;

        // ---- CMD 1: STATUS -- one byte. #31: must carry the real "card
        // ready" bit (bit 7) or the companion's own sdc_init() never
        // proceeds -- not just "not busy" (0x00), the actual real-hardware
        // bug. sd_card_ready only asserts once rom_sdc_loader.v's arbiter
        // leaves E_INIT, which itself waits on sdModel's own real power-on
        // sequence (CMD0/CMD8/ACMD41 loop/...) -- same reason sdc_init()
        // in the real firmware POLLS status rather than checking once, so
        // this test does too, same loop shape as the MCU_READ ready-poll
        // below.
        i = 0;
        resp = 8'h00;
        while ((resp & 8'hf0) !== 8'h80) begin
            send_byte(1'b1, 8'd1, resp);        // command byte
            send_byte(1'b0, 8'h00, resp);       // dummy, response is the status byte
            i = i + 1;
            if (i > 200000) begin
                errors = errors + 1;
                $display("  FAIL STATUS: ready bit never set after %0d polls (last %02h)", i, resp);
                $display("============================================================");
                $display(" tb_sdc_mcu_read RESULT: FAIL (timeout)");
                $display("============================================================");
                $fatal(1, "tb_sdc_mcu_read timed out waiting for STATUS ready bit");
            end
        end
        if (resp !== { 1'b1, 3'b000, sd_card_type, 2'b00 }) begin
            errors = errors + 1;
            $display("  FAIL STATUS: got %02h want %02h (ready bit set, type=%0d)",
                      resp, { 1'b1, 3'b000, sd_card_type, 2'b00 }, sd_card_type);
        end else
            $display("  pass STATUS: %02h after %0d polls (ready bit set, type=%0d)", resp, i, sd_card_type);

        // ---- CMD 3: MCU_READ sector 100 ----
        send_byte(1'b1, 8'd3, resp);              // command byte
        send_byte(1'b0, 8'd0, resp);               // sector[31:24]
        send_byte(1'b0, 8'd0, resp);               // sector[23:16]
        send_byte(1'b0, 8'd0, resp);               // sector[15:8]
        send_byte(1'b0, 8'd100, resp);              // sector[7:0] -- triggers the read

        // poll with dummy bytes until the FPGA reports ready (0x00), same
        // loop shape as sdc.c's own sdc_read_sector()
        i = 0;
        while (resp !== 8'h00) begin
            send_byte(1'b0, 8'h00, resp);
            i = i + 1;
            if (i > 200000) begin
                $display("  FAIL: MCU_READ ready-poll timed out (%0d polls)", i);
                errors = errors + 1;
                $display("============================================================");
                $display(" tb_sdc_mcu_read RESULT: FAIL (timeout)");
                $display("============================================================");
                $fatal(1, "tb_sdc_mcu_read timed out");
            end
        end
        $display("  MCU_READ ready after %0d polls", i);

        // now read 512 bytes
        for (i = 0; i < 512; i = i + 1) begin
            send_byte(1'b0, 8'h00, resp);
            got[i] = resp;
        end

        for (i = 0; i < 512; i = i + 1) begin
            if (got[i] !== (i & 8'hff)) begin
                errors = errors + 1;
                $display("  FAIL byte %0d: got %02h want %02h", i, got[i], i & 8'hff);
            end
        end
        if (errors == 0)
            $display("  pass: all 512 bytes of sector 100 matched (byte[i] = i & 0xff)");

        $display("============================================================");
        $display(" tb_sdc_mcu_read RESULT: %s (%0d error%0s)",
                  (errors == 0) ? "PASS" : "FAIL", errors, (errors == 1) ? "" : "s");
        $display("============================================================");
        if (errors != 0) $fatal(1, "tb_sdc_mcu_read failed");
        $finish;
    end

endmodule
