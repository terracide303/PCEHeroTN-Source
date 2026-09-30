// #158 -- OSD Reset: the companion's "R" bit reaches core_reset.
//
// sysctrl (source/fpga_companion/sys_ctrl.v, unmodified) on clk_pixel gets
// what the MCU sends for the menu's Reset action (pcehero_menu.xml):
// CMD 4 'R' 1, 10 ms, CMD 4 'R' 0. The 2-FF sync + OR below are copied
// verbatim from rtl/pcehero_nano_top.v (#158 block) -- keep them in step.
// Checks: core_reset is low before, high within 3 clk_sys of R=1, stays
// high the whole 10 ms, low again within 3 clk_sys of R=0; R=3 (coldboot)
// also resets; R=0 never does.
`timescale 1ns/1ps
module tb_osd_reset;
    reg clk_pixel = 0, clk_sys = 0, rst = 1;
    always #18.6 clk_pixel = ~clk_pixel;   // ~26.9 MHz
    always #11.574 clk_sys = ~clk_sys;     // 43.2 MHz

    reg        strobe = 0, start = 0;
    reg  [7:0] din = 0;
    wire [1:0] companion_system_reset;

    sysctrl dut (
        .clk(clk_pixel), .reset(rst),
        .data_in_strobe(strobe), .data_in_start(start), .data_in(din),
        .data_out(), .int_out_n(), .int_in(8'h00), .int_ack(),
        .buttons(2'b00), .leds(), .color(),
        .port_status(32'h0), .port_out_available(8'd0), .port_out_strobe(),
        .port_out_data(8'h00), .port_in_available(8'd0), .port_in_strobe(),
        .port_in_data(),
        .system_reset(companion_system_reset), .system_turbo(),
        .system_turbo_boot(), .system_scanlines(), .system_wide_screen(),
        .system_stereo(), .system_second_scc(), .system_volume(),
        .system_pal(), .system_keyboard(), .system_db9_port(),
        .system_autofire(), .system_save()
    );

    // ---- copied from rtl/pcehero_nano_top.v (#158) ----
    (* async_reg = "true" *) reg [1:0] osd_reset_sync = 2'b00;
    always @(posedge clk_sys) osd_reset_sync <= {osd_reset_sync[0], companion_system_reset[0]};
    wire osd_reset = osd_reset_sync[1];
    // ---------------------------------------------------
    reg other_resets = 0;   // ~reset_n | sdc_soft_reset | no_cart_hold, all released
    `ifdef NEG_CONTROL
    wire core_reset = other_resets;              // pre-#158: R ignored -- must FAIL
`else
    wire core_reset = other_resets | osd_reset;
`endif

    task send_byte(input [7:0] b, input s);
        begin
            @(posedge clk_pixel); din <= b; start <= s; strobe <= 1;
            @(posedge clk_pixel); strobe <= 0; start <= 0;
            repeat (4) @(posedge clk_pixel);
        end
    endtask
    task set_R(input [7:0] v);
        begin send_byte(8'd4, 1); send_byte("R", 0); send_byte(v, 0); end
    endtask

    integer errors = 0, n;
    time t_set, t_rise, t_clr, t_fall;

    task expect_level(input lvl, input [8*24-1:0] what);
        if (core_reset !== lvl) begin
            errors = errors + 1; $display("FAIL %0s: core_reset=%b at %0t", what, core_reset, $time);
        end
    endtask

    // core_reset must not drop while R is held
    reg held = 0, dropped = 0;
    always @(posedge clk_sys) if (held && !dropped && !core_reset) begin
        dropped = 1; errors = errors + 1; $display("FAIL dropped while R held, at %0t", $time);
    end

    initial begin
        repeat (10) @(posedge clk_pixel); rst = 0;
        repeat (100) @(posedge clk_sys);
        expect_level(0, "idle after power-up");

        // --- R=1, 10 ms, R=0 (the XML reset action) ---
        set_R(8'd1); t_set = $time;
        n = 0; while (!core_reset && n < 20) begin @(posedge clk_sys); n = n + 1; end
        t_rise = $time;
        $display("R=1 -> core_reset high %0d clk_sys after set_R returned (set_R ends 5 clk_pixel after the value byte)", n);
        if (n > 3) begin errors = errors + 1; $display("FAIL rise too slow"); end
        held = 1;
        #10_000_000;
        expect_level(1, "held at 10 ms");
        held = 0;
        set_R(8'd0); t_clr = $time;
        n = 0; while (core_reset && n < 20) begin @(posedge clk_sys); n = n + 1; end
        t_fall = $time;
        $display("R=0 -> core_reset low %0d clk_sys after set_R returned; high for %0t ns total", n, (t_fall - t_rise)/1000);
        if (n > 3) begin errors = errors + 1; $display("FAIL fall too slow"); end
        repeat (100) @(posedge clk_sys);
        expect_level(0, "released after R=0");

        // --- R=3 coldboot also resets (bit 0) ---
        set_R(8'd3); repeat (5) @(posedge clk_sys);
        expect_level(1, "R=3 coldboot");
        set_R(8'd0); repeat (5) @(posedge clk_sys);
        expect_level(0, "after R=3 -> 0");

        // --- other config ids do not touch reset ---
        send_byte(8'd4, 1); send_byte("T", 0); send_byte(8'd1, 0);
        repeat (20) @(posedge clk_sys);
        expect_level(0, "T=1 does not reset");

        if (errors == 0) $display("PASS tb_osd_reset");
        else             $display("FAIL tb_osd_reset: %0d errors", errors);
        $finish;
    end
endmodule
