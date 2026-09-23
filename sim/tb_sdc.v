// #30 -- CLOSES(sim), rung 1: drives source/fpga_companion/sdc.v with the
// exact byte sequence FPGA-Companion's src/sdc.c puts on the wire for
// SPI_SDC_INSERTED (cmd 4) and SPI_SDC_DIRECT (cmd 6) -- fetched and read
// directly (sdc_image_inserted() / sdc_image_enable_direct()), not assumed.
// Framing (data_in_strobe/data_in_start/data_in) matches mcu_spi_new.v's
// existing convention, the same one hid.v and sysctrl.v already use in this
// project, proven on real hardware by #32's F12/OSD fix.
//
// Build / run: sh sim/run_sdc.sh
`timescale 1ns/1ps

module tb_sdc;

    reg clk = 0;
    reg reset = 1;
    reg data_in_strobe = 0;
    reg data_in_start = 0;
    reg [7:0] data_in = 8'h00;

    wire        inserted_strobe;
    wire [7:0]  inserted_drive;
    wire [31:0] inserted_size;
    wire        direct_strobe;
    wire [7:0]  direct_drive;
    wire [31:0] direct_start_sector;

    sdc dut (
        .clk(clk),
        .reset(reset),
        .data_in_strobe(data_in_strobe),
        .data_in_start(data_in_start),
        .data_in(data_in),
        .inserted_strobe(inserted_strobe),
        .inserted_drive(inserted_drive),
        .inserted_size(inserted_size),
        .direct_strobe(direct_strobe),
        .direct_drive(direct_drive),
        .direct_start_sector(direct_start_sector)
    );

    always #5 clk = ~clk;

    integer errors = 0;

    // one SPI byte per clk edge, matching mcu_spi_new.v: data_in_start high
    // only on the command byte
    task send_byte;
        input is_start;
        input [7:0] b;
        begin
            @(negedge clk);
            data_in = b;
            data_in_start = is_start;
            data_in_strobe = 1'b1;
            @(negedge clk);
            data_in_strobe = 1'b0;
            data_in_start = 1'b0;
        end
    endtask

    // cmd 6 SPI_SDC_DIRECT: cmd, drive, sector[31:24..7:0]
    task send_direct;
        input [7:0]  drive;
        input [31:0] sector;
        begin
            send_byte(1'b1, 8'd6);
            send_byte(1'b0, drive);
            send_byte(1'b0, sector[31:24]);
            send_byte(1'b0, sector[23:16]);
            send_byte(1'b0, sector[15:8]);
            send_byte(1'b0, sector[7:0]);
        end
    endtask

    // cmd 4 SPI_SDC_INSERTED: cmd, drive, size[31:24..7:0]
    task send_inserted;
        input [7:0]  drive;
        input [31:0] size;
        begin
            send_byte(1'b1, 8'd4);
            send_byte(1'b0, drive);
            send_byte(1'b0, size[31:24]);
            send_byte(1'b0, size[23:16]);
            send_byte(1'b0, size[15:8]);
            send_byte(1'b0, size[7:0]);
        end
    endtask

    task check_no_strobes;
        input [159:0] name;
        begin
            if (inserted_strobe !== 1'b0 || direct_strobe !== 1'b0) begin
                errors = errors + 1;
                $display("  FAIL %0s: unexpected strobe (inserted=%b direct=%b)",
                          name, inserted_strobe, direct_strobe);
            end
        end
    endtask

    initial begin
        @(negedge clk); reset = 0;

        // ---- DIRECT lands the start sector ----
        send_direct(8'd0, 32'h12345678);
        #1;
        if (direct_start_sector !== 32'h12345678 || direct_drive !== 8'd0)
            begin errors = errors + 1;
                  $display("  FAIL direct: sector=%08h drive=%0d", direct_start_sector, direct_drive); end
        else $display("  pass direct: sector=%08h drive=%0d", direct_start_sector, direct_drive);

        // ---- INSERTED lands the size, DIRECT's own registers untouched ----
        send_inserted(8'd0, 32'h00040000);   // 256 KB, rom_loader.v's own ROM_BYTES
        #1;
        if (inserted_size !== 32'h00040000 || inserted_drive !== 8'd0)
            begin errors = errors + 1;
                  $display("  FAIL inserted: size=%08h drive=%0d", inserted_size, inserted_drive); end
        else $display("  pass inserted: size=%08h drive=%0d", inserted_size, inserted_drive);
        if (direct_start_sector !== 32'h12345678) begin
            errors = errors + 1;
            $display("  FAIL inserted clobbered direct_start_sector: %08h", direct_start_sector);
        end

        // ---- a second DIRECT with a different sector overwrites cleanly ----
        send_direct(8'd0, 32'h00000800);
        #1;
        if (direct_start_sector !== 32'h00000800)
            begin errors = errors + 1;
                  $display("  FAIL 2nd direct: sector=%08h", direct_start_sector); end
        else $display("  pass 2nd direct: sector=%08h", direct_start_sector);

        // ---- an unrelated command (2 = SPI_SDC_CORE_RW, deliberately not
        // decoded here) must not pulse either strobe or touch the registers ----
        send_byte(1'b1, 8'd2);
        send_byte(1'b0, 8'd0);
        send_byte(1'b0, 8'hAA);
        send_byte(1'b0, 8'hAA);
        send_byte(1'b0, 8'hAA);
        send_byte(1'b0, 8'hAA);
        #1;
        check_no_strobes("cmd 2 (CORE_RW) ignored");
        if (direct_start_sector !== 32'h00000800) begin
            errors = errors + 1;
            $display("  FAIL cmd2 touched direct_start_sector: %08h", direct_start_sector);
        end else $display("  pass cmd 2 (CORE_RW) left registers untouched");

        // ---- reset mid-frame, then a clean DIRECT after it must still work ----
        send_byte(1'b1, 8'd6);
        send_byte(1'b0, 8'd0);
        @(negedge clk); reset = 1;
        @(negedge clk); reset = 0;
        send_direct(8'd1, 32'hDEADBEEF);
        #1;
        if (direct_start_sector !== 32'hDEADBEEF || direct_drive !== 8'd1)
            begin errors = errors + 1;
                  $display("  FAIL post-reset direct: sector=%08h drive=%0d", direct_start_sector, direct_drive); end
        else $display("  pass post-reset direct: sector=%08h drive=%0d", direct_start_sector, direct_drive);

        $display("============================================================");
        $display(" tb_sdc      RESULT: %s (%0d error%0s)",
                  (errors == 0) ? "PASS" : "FAIL", errors, (errors == 1) ? "" : "s");
        $display("============================================================");
        if (errors != 0) $fatal(1, "tb_sdc failed");
        $finish;
    end

endmodule
