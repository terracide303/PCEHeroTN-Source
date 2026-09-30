// #177 -- S1 opens the OSD: the Tang Nano 20K's S1 pin, through the same
// sync + debounce as rtl/pcehero_nano_top.v (copied verbatim -- keep in
// step), into sysctrl (source/fpga_companion/sys_ctrl.v, unmodified)
// buttons[1]. Checks what the MCU sees (FPGA-Companion sysctrl.c:268-296):
// the change raises int_out_n and CMD 6 bit 2, CMD 3 then reads 0x02 while
// S1 is held and 0x00 released; bit 0 (the MCU's own reset button) never
// sets; bounces shorter than the debounce never reach sysctrl.
// S1 is ACTIVE-HIGH (pressed = pin 1), per NanoMig and our S2 measurement.
// -DNEG_CONTROL uses the old active-low reading (~s1_db) -- must FAIL.
`timescale 1ns/1ps
module tb_osd_button;
    reg clk_pixel = 0, clk_sys = 0, rst = 1;
    always #18.6   clk_pixel = ~clk_pixel;
    always #11.574 clk_sys   = ~clk_sys;

    reg s1 = 1'b0;   // released: board pull-down wins, pin reads 0

    // ---- copied from rtl/pcehero_nano_top.v (S1 block + #177) ----
    reg  [2:0] s1_sync = 3'b111;
    always @(posedge clk_sys) s1_sync <= {s1_sync[1:0], s1};
    reg         s1_db  = 1'b1;
    reg  [15:0] s1_cnt = 16'd0;
    always @(posedge clk_sys) begin
        if (s1_sync[2] == s1_db) s1_cnt <= 16'd0;
        else begin
            s1_cnt <= s1_cnt + 1'b1;
            if (&s1_cnt) s1_db <= s1_sync[2];
        end
    end
`ifdef NEG_CONTROL
    wire osd_button = ~s1_db;
`else
    wire osd_button = s1_db;
`endif
    // ---------------------------------------------------------------

    reg        strobe = 0, start = 0;
    reg  [7:0] din = 0;
    wire [7:0] dout;
    wire       int_n;
    reg  [7:0] ack = 0;

    sysctrl dut (
        .clk(clk_pixel), .reset(rst),
        .data_in_strobe(strobe), .data_in_start(start), .data_in(din),
        .data_out(dout), .int_out_n(int_n), .int_in(8'h00), .int_ack(),
        .buttons({osd_button, 1'b0}), .leds(), .color(),
        .port_status(32'h0), .port_out_available(8'd0), .port_out_strobe(),
        .port_out_data(8'h00), .port_in_available(8'd0), .port_in_strobe(),
        .port_in_data(),
        .system_reset(), .system_turbo(), .system_turbo_boot(),
        .system_scanlines(), .system_wide_screen(), .system_stereo(),
        .system_second_scc(), .system_volume(), .system_pal(),
        .system_keyboard(), .system_db9_port(), .system_autofire(),
        .system_save()
    );

    task send_byte(input [7:0] b, input s);
        begin
            @(posedge clk_pixel); din <= b; start <= s; strobe <= 1;
            @(posedge clk_pixel); strobe <= 0; start <= 0;
            repeat (4) @(posedge clk_pixel);
        end
    endtask
    // one CMD with one data byte; returns data_out after it
    reg [7:0] rd;
    task cmd(input [7:0] c);
        begin send_byte(c, 1); send_byte(8'h00, 0); rd = dout; end
    endtask
    // the MCU's irq handler: ack the sys irq (CMD 5 bit0), read source, read buttons
    reg [7:0] src, btn;
    task service;
        begin
            send_byte(8'd5, 1); send_byte(8'h01, 0);
            cmd(8'd6); src = rd;
            cmd(8'd3); btn = rd;
        end
    endtask

    integer errors = 0;
    task check(input [8*40-1:0] what, input [7:0] got, input [7:0] want);
        if (got !== want) begin
            errors = errors + 1; $display("FAIL %0s: got %02h want %02h", what, got, want);
        end else $display("pass %0s: %02h", what, got);
    endtask

    integer i;
    initial begin
        repeat (10) @(posedge clk_pixel); rst = 0;
        #3_000_000;                       // debounce settles (~1.5 ms) + margin
        service;                          // boot: coldboot irq + the power-up settle
        check("idle after power-up: buttons", btn, 8'h00);

        // bounce: 20 x 200 us high blips -- shorter than the ~1.5 ms debounce
        for (i = 0; i < 20; i = i + 1) begin s1 = 1; #200_000; s1 = 0; #200_000; end
        #2_000_000;
        check("bounces: int_out_n still high", {7'd0, int_n}, 8'h01);
        cmd(8'd3); check("bounces: buttons", rd, 8'h00);

        // press S1 and hold 50 ms
        s1 = 1; #3_000_000;
        check("pressed: int_out_n low", {7'd0, int_n}, 8'h00);
        service;
        check("pressed: irq source bit2", src & 8'h04, 8'h04);
        check("pressed: buttons = OSD only", btn, 8'h02);
        #47_000_000;

        // release
        s1 = 0; #3_000_000;
        check("released: int_out_n low", {7'd0, int_n}, 8'h00);
        service;
        check("released: buttons", btn, 8'h00);
        #1_000_000;
        check("after service: int_out_n high", {7'd0, int_n}, 8'h01);

        if (errors == 0) $display("PASS tb_osd_button");
        else             $display("FAIL tb_osd_button: %0d errors", errors);
        $finish;
    end
endmodule
