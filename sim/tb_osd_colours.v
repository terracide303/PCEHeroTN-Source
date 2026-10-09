// #162 -- OSD Colours: the companion's "P" value picks Original (MiSTer
// palette) or Raw RGB for the picture.
//
// sysctrl (source/fpga_companion/sys_ctrl.v, unmodified) on clk_pixel gets
// what the MCU sends for the menu's Colours list (pcehero_menu.xml): CMD 4
// 'P' 0 (Raw RGB, default) or 1 (Original) -- #255 order. The mux below is copied verbatim from
// rtl/pcehero_nano_top.v (#162 block) -- keep them in step. sd_rgb is driven
// the way pce_scandoubler drives it off the kernel: {r,r,r[2:1]} per channel.
//
// Expected values come from sim/colour_pal_expect.hex, which run_osd_colours.sh
// parses from the MiSTer .mif with awk -- not from the generator under test.
// MiSTer (TurboGrafx16.sv 827d45f l.565): status[28] ? {r,r,r[2:1]},.. : pal[{g,r,b}].
// Checks, all 512 colours each: power-up = Raw RGB; P=1 -> Original;
// P=0 -> Raw RGB again; CRT-Lite on (P=1) -> sd_rgb passes through untouched.
`timescale 1ns/1ps
module tb_osd_colours;
    reg clk_pixel = 0, rst = 1;
    always #17.778 clk_pixel = ~clk_pixel;   // 28.125 MHz

    reg        strobe = 0, start = 0;
    reg  [7:0] din = 0;
    wire       companion_system_pal;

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
        .system_stereo(), .system_second_scc(),
        .system_volume(), .system_pal(companion_system_pal), .system_keyboard(),
        .system_db9_port(), .system_autofire(), .system_save()
    );

    reg  [2:0]  r = 0, g = 0, b = 0;
    reg         crt_en = 0;
    wire [23:0] sd_rgb = {r, r, r[2:1], g, g, g[2:1], b, b, b[2:1]};

`ifdef NEG_NOPAL
    wire [23:0] col_rgb = sd_rgb;                // dev before #162 -- must FAIL
`else
    // ---- copied from rtl/pcehero_nano_top.v (#162) ----
    wire [23:0] pal_rgb;
    pce_colour_pal colour_pal (
`ifdef NEG_RGB_ORDER
        .grb ({sd_rgb[23:21], sd_rgb[15:13], sd_rgb[7:5]}),   // {r,g,b} -- must FAIL
`else
        .grb ({sd_rgb[15:13], sd_rgb[23:21], sd_rgb[7:5]}),
`endif
        .q   (pal_rgb)
    );
    wire        colours_orig = companion_system_pal & ~crt_en;
    wire [23:0] col_rgb = colours_orig ? pal_rgb : sd_rgb;
    // ---------------------------------------------------
`endif

    reg [23:0] expect_pal [0:511];
    initial $readmemh("sim/colour_pal_expect.hex", expect_pal);

    task send_byte(input [7:0] bt, input s);
        begin
            @(posedge clk_pixel); din <= bt; start <= s; strobe <= 1;
            @(posedge clk_pixel); strobe <= 0; start <= 0;
            repeat (4) @(posedge clk_pixel);
        end
    endtask
    task set_val(input [7:0] id, input [7:0] v);
        begin send_byte(8'd4, 1); send_byte(id, 0); send_byte(v, 0); end
    endtask

    integer errors = 0, i, bad;
    reg [23:0] want;

    // mode 0 = Original, 1 = Raw RGB, 2 = passthrough (CRT-Lite)
    task sweep(input integer mode, input [8*32-1:0] what);
        begin
            bad = 0;
            for (i = 0; i < 512; i = i + 1) begin
                {g, r, b} = i[8:0];
                @(posedge clk_pixel); #1;
                want = (mode == 0) ? expect_pal[i] : sd_rgb;
                if (col_rgb !== want) begin
                    if (bad < 4) $display("FAIL %0s: {g,r,b}=%03h got %06h want %06h", what, i, col_rgb, want);
                    bad = bad + 1;
                end
            end
            errors = errors + bad;
            if (bad == 0) $display("ok   %0s: 512/512", what);
            else          $display("FAIL %0s: %0d/512 wrong", what, bad);
        end
    endtask

    initial begin
        repeat (10) @(posedge clk_pixel); rst = 0;
        repeat (20) @(posedge clk_pixel);
        if (expect_pal[9'h1ff] !== 24'hffffff || expect_pal[9'h001] !== 24'h00001b) begin
            errors = errors + 1; $display("FAIL expect file not loaded");
        end
        sweep(1, "power-up = Raw RGB");

        set_val("P", 8'd1);
        repeat (4) @(posedge clk_pixel);
        sweep(0, "P=1 Original");

        set_val("A", 8'd1); set_val("C", 8'd1); set_val("S", 8'd0);
        repeat (4) @(posedge clk_pixel);
        sweep(0, "A/C/S writes leave Original");

        crt_en = 1;
        sweep(2, "CRT-Lite on: passthrough");
        crt_en = 0;

        set_val("P", 8'd0);
        repeat (4) @(posedge clk_pixel);
        sweep(1, "P=0 Raw RGB again");

        if (errors == 0) $display("PASS tb_osd_colours");
        else             $display("FAIL tb_osd_colours: %0d errors", errors);
        $finish;
    end
endmodule
