// #161 -- OSD Border colour: the companion's "C" value reaches BORDER_EN.
//
// sysctrl (source/fpga_companion/sys_ctrl.v, unmodified) on clk_pixel gets
// what the MCU sends for the menu's Border list (pcehero_menu.xml): CMD 4
// 'C' 0 (Original) or 1 (Black). The 2-FF sync + invert below are copied
// verbatim from rtl/pcehero_nano_top.v (#161 block) -- keep them in step.
// MiSTer: BORDER_EN = ~status[15]; huc6260 blacks the border when 0.
// Checks: border_en = 1 (Original) after power-up; C=1 -> 0 within 3
// clk_sys and stays 0; C=0 -> back to 1; writes to A, F, R leave it alone.
`timescale 1ns/1ps
module tb_osd_border;
    reg clk_pixel = 0, clk_sys = 0, rst = 1;
    always #18.6 clk_pixel = ~clk_pixel;   // ~26.9 MHz
    always #11.574 clk_sys = ~clk_sys;     // 43.2 MHz

    reg        strobe = 0, start = 0;
    reg  [7:0] din = 0;
    wire       companion_system_second_scc;

    sysctrl dut (
        .clk(clk_pixel), .reset(rst),
        .data_in_strobe(strobe), .data_in_start(start), .data_in(din),
        .data_out(), .int_out_n(), .int_in(8'h00), .int_ack(),
        .buttons(2'b00), .leds(), .color(),
        .port_status(32'h0), .port_out_available(8'd0), .port_out_strobe(),
        .port_out_data(8'h00), .port_in_available(8'd0), .port_in_strobe(),
        .port_in_data(),
        .system_reset(), .system_turbo(),
        .system_turbo_boot(), .system_scanlines(), .system_wide_screen(),
        .system_stereo(), .system_second_scc(companion_system_second_scc),
        .system_volume(), .system_pal(), .system_keyboard(),
        .system_db9_port(), .system_autofire(), .system_save()
    );

`ifdef NEG_CONTROL
    wire border_en = 1'b0;                       // RC1: hardwired -- must FAIL
`else
    // ---- copied from rtl/pcehero_nano_top.v (#161) ----
    (* async_reg = "true" *) reg [1:0] border_black_sync = 2'b00;
    always @(posedge clk_sys) border_black_sync <= {border_black_sync[0], companion_system_second_scc};
    wire border_en = ~border_black_sync[1];
    // ---------------------------------------------------
`endif

    task send_byte(input [7:0] b, input s);
        begin
            @(posedge clk_pixel); din <= b; start <= s; strobe <= 1;
            @(posedge clk_pixel); strobe <= 0; start <= 0;
            repeat (4) @(posedge clk_pixel);
        end
    endtask
    task set_val(input [7:0] id, input [7:0] v);
        begin send_byte(8'd4, 1); send_byte(id, 0); send_byte(v, 0); end
    endtask

    integer errors = 0, n;

    task expect_en(input lvl, input [8*32-1:0] what);
        if (border_en !== lvl) begin
            errors = errors + 1; $display("FAIL %0s: border_en=%b at %0t", what, border_en, $time);
        end else $display("ok   %0s: border_en=%b", what, border_en);
    endtask

    task wait_en(input lvl, input [8*32-1:0] what);
        begin
            n = 0; while (border_en !== lvl && n < 20) begin @(posedge clk_sys); n = n + 1; end
            if (border_en !== lvl) begin
                errors = errors + 1; $display("FAIL %0s: border_en=%b after 20 clk_sys", what, border_en);
            end else $display("ok   %0s: border_en=%b after %0d clk_sys", what, border_en, n);
        end
    endtask

    initial begin
        repeat (10) @(posedge clk_pixel); rst = 0;
        repeat (100) @(posedge clk_sys);
        expect_en(1, "power-up = Original");

        set_val("C", 8'd1);           // Black
        wait_en(0, "C=1 Black");
        repeat (1000) @(posedge clk_sys);
        expect_en(0, "Black holds 1000 clk_sys");

        set_val("A", 8'd1); set_val("F", 8'd1); set_val("R", 8'd0);
        repeat (20) @(posedge clk_sys);
        expect_en(0, "A/F/R writes leave Black");

        set_val("C", 8'd0);           // Original
        wait_en(1, "C=0 Original");

        set_val("A", 8'd0); set_val("F", 8'd0);
        repeat (20) @(posedge clk_sys);
        expect_en(1, "A/F writes leave Original");

        if (errors == 0) $display("PASS tb_osd_border");
        else             $display("FAIL tb_osd_border: %0d errors", errors);
        $finish;
    end
endmodule
