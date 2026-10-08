// #112 implementation-order step 3 -- the ROM path, on the NEW engine.
//
// Same question sim/tb_romload.v already answered for pce_sdram_ctrl.v +
// sdram.sv ("EVERY BYTE WRITTEN MUST READ BACK"), asked again against the
// real replacement: rom_loader.v (UNCHANGED) -> the new
// rtl/pce_sdram_bank2_client.v adapter -> rtl/pce_sdram_bank2.v -> the real
// sim/sdram_model.v, against a real SPI flash model holding the real game
// image. This is #112's own gate 2 "ROM copy 0/262144" check.
//
// Deliberately NOT re-including sim/tb_romload.v's VDC/chipset-port traffic:
// that existed to stress pce_sdram_ctrl.v's single arbitrated CPU/chipset
// port, which pce_sdram_bank2.v does not have -- VRAM has been in block RAM
// (VRAM_BRAM=1) since #103/#106, the real top's chipset SDRAM port is
// already inert (docs/SDRAM_PORT.md #107), and this ticket only touches the
// CPU-side ROM/WRAM clients. WRAM concurrency is #112's whole point but is
// NOT part of this specific gate's stated wording ("ROM copy 0/262144") --
// left for a follow-up bench, noted in the writeup rather than silently
// assumed clean.
`timescale 1ns/1ps
// #227: `define CL3 runs the engine + model at CAS latency 3 (and, in the
// clk_sys benches, clk_ram at 129.6 MHz / 3:1). Default = CL2, as shipped.
`ifdef CL3
  `define B2_CL 3
`else
  `define B2_CL 2
`endif

module tb_romload_bank2;
`ifdef SHORT
    localparam SIZE = 8192;
`else
    localparam SIZE = 262144;
`endif

    reg clk_sys = 0, clk_ram = 0, rstn = 0;
    always #11.574 clk_sys = ~clk_sys;   // 43.2 MHz, unchanged
    // #131 (2026-09-22): was #3.858025 / 129.6 MHz, a stale carry-over from
    // #14's clk_ram raise -- #130 reverted the actual board to 86.4 MHz/2:1
    // specifically because 129.6/3:1 caused real, confirmed DQ corruption on
    // hardware (6 named sd_data_q bits stuck at 1, 100% of the time). This
    // bench was never updated after that revert, so #131's whole prior sim
    // validation ran the read-ahead RTL against a clk_ram:clk_sys ratio the
    // project had already thrown out as unsafe -- not the config that was
    // actually flashed. clocks_slow.v's own header calls 2:1 "a structural
    // invariant of the controller, not a tunable."
`ifdef CL3
    always #3.858025 clk_ram = ~clk_ram;  // #227: 129.6 MHz, 3:1, CL3
    `define B2_HZ 129_600_000
`else
    always #5.787  clk_ram = ~clk_ram;    // 86.4 MHz, 2:1 -- the shipped build
    `define B2_HZ 86_400_000
`endif

`ifndef CLKEN_DIV
    `define CLKEN_DIV 6
`endif
    localparam CLKEN_DIV = `CLKEN_DIV;
    reg [3:0] cke_cnt = 0;
    wire rom_clken = (CLKEN_DIV == 1) ? 1'b1 : (cke_cnt == 0);
    always @(posedge clk_sys)
        cke_cnt <= (cke_cnt == CLKEN_DIV-1) ? 4'd0 : cke_cnt + 4'd1;

    wire        mspi_sclk, mspi_cs, mspi_mosi, mspi_miso;
    wire [22:0] ram_addr;  wire [7:0] ram_din;
    wire        ram_req, ram_write;
    wire [7:0]  ram_dout;  wire [31:0] ram_dout_w;  wire ram_busy;
    wire [31:0] ram_dout_w2;  // #wideline
    wire        loading, rom_ok, sdram_ok, mem_ready;
    wire [7:0]  rom_do;    wire rom_rdy, rom_hit;
    wire [15:0] ldr_din16; wire ldr_wword;

    reg  [21:0] rom_a = 0;  reg rom_rd = 0;

    // The real build ships WORD_WRITE(0) -- rtl/pcehero_nano_top.v's own
    // instantiation. Match it: this is the config gate 2 is actually about.
    rom_loader #(.ROM_BYTES(SIZE[23:0]), .WORD_WRITE(0)) dut (
        .clk(clk_sys), .rstn(rstn), .mem_ready(mem_ready),
        .mspi_sclk(mspi_sclk), .mspi_cs(mspi_cs),
        .mspi_mosi(mspi_mosi), .mspi_miso(mspi_miso),
        .ram_addr(ram_addr), .ram_din(ram_din), .ram_req(ram_req),
        .ram_din16(ldr_din16), .ram_wword(ldr_wword),
        .ram_write(ram_write), .ram_dout(ram_dout), .ram_dout_w(ram_dout_w),
        .ram_dout_w2(ram_dout_w2),  // #wideline
        .ram_busy(ram_busy),
        .rom_a(rom_a), .rom_rd(rom_rd), .rom_clken(rom_clken), .cache_invalidate(1'b0),
        .rom_do(rom_do), .rom_rdy(rom_rdy), .rom_hit(rom_hit),
        .loading(loading), .rom_ok(rom_ok), .sdram_ok(sdram_ok)
    );

    wire [18:0] b2_addr;
    wire [31:0] b2_din;
    wire [31:0] b2_dout;
    wire [31:0] b2_dout2;  // #wideline
    wire [3:0]  b2_dqm;
    wire        b2_req, b2_we, b2_ack;

    // #126: match the real top -- ROM cache OFF (rom_loader has its own).
    // #wideline: WIDE_LINE(1) -- matches pcehero_nano_top.v's rom_client.
    pce_sdram_bank2_client #(.ENABLE_CACHE(0), .WIDE_LINE(1)) adapter (
        .clk(clk_sys), .rstn(rstn),
        .ram_din16(ldr_din16), .ram_wword(ldr_wword),
        .ram_din(ram_din), .ram_req(ram_req), .ram_write(ram_write),
        .ram_addr(ram_addr), .ram_dout(ram_dout), .ram_dout_w(ram_dout_w),
        .ram_dout_w2(ram_dout_w2),  // #wideline
        .ram_busy(ram_busy),
        .b2_addr(b2_addr), .b2_din(b2_din), .b2_dout(b2_dout),
        .b2_dout2(b2_dout2),  // #wideline
        .b2_dqm(b2_dqm), .b2_req(b2_req), .b2_we(b2_we), .b2_ack(b2_ack)
    );

    // WRAM client port left idle (req held low) -- not exercised by this
    // gate, see header. mem_ready comes straight from the engine's own
    // `ready`, same as pcehero_nano_top.v will wire it.
    wire [18:0] wram_addr_idle = 19'd0;
    wire [31:0] wram_din_idle  = 32'd0;
    wire [3:0]  wram_dqm_idle  = 4'hF;

    wire sdram_clk_unused, sdram_cke, sdram_cs_n, sdram_cas_n, sdram_ras_n, sdram_wen_n;
    wire [10:0] sdram_addr; wire [1:0] sdram_ba; wire [3:0] sdram_dqm;
    wire [31:0] sdram_dq;

    // #105/RAM_CLOCK_SPEED (rtl/pce_sdram_bank2.v header, "found wiring this
    // into a real top"): pass the real clk_ram rate, same as
    // rtl/pcehero_sdtest2_top.v already does -- the 78 MHz default is a stale
    // reading and only matters for refresh cadence, but there is no reason to
    // run this bench on the wrong one now that the real value is known.
    pce_sdram_bank2 #(.RAM_CLOCK_SPEED(`B2_HZ), .CAS_LAT(`B2_CL)) engine (
        .clk(clk_ram), .reset_n(rstn), .ready(mem_ready),
        .rom_addr(b2_addr), .rom_din(b2_din), .rom_dout(b2_dout),
        .rom_dout2(b2_dout2),  // #wideline
        .rom_dqm(b2_dqm), .rom_req(b2_req), .rom_we(b2_we), .rom_ack(b2_ack),
        .wram_addr(wram_addr_idle), .wram_din(wram_din_idle), .wram_dout(),
        .wram_dqm(wram_dqm_idle), .wram_req(1'b0), .wram_we(1'b0), .wram_ack(),
        .sd_data(sdram_dq), .sd_addr(sdram_addr), .sd_dqm(sdram_dqm),
        .sd_ba(sdram_ba), .sd_cke(sdram_cke), .sd_cs(sdram_cs_n),
        .sd_we(sdram_wen_n), .sd_ras(sdram_ras_n), .sd_cas(sdram_cas_n)
    );

    sdram_model #(.BURST_LEN(2), .CAS_LAT(`B2_CL)) mem (  // #wideline: matches pce_sdram_bank2.v's BURST_LENGTH="001"
        .clk(clk_ram), .dq(sdram_dq), .addr(sdram_addr), .dqm(sdram_dqm),
        .ba(sdram_ba), .cs_n(sdram_cs_n), .ras_n(sdram_ras_n),
        .cas_n(sdram_cas_n), .we_n(sdram_wen_n)
    );

    flash_model flash (
        .sclk(mspi_sclk), .cs_n(mspi_cs), .mosi(mspi_mosi), .miso(mspi_miso)
    );

    integer k;
    initial begin
        for (k = 1; k <= 40; k = k + 1) begin
            #500000;
            if (loading)
                $display("CENSUS t=%0dus busy=%b b2_req=%b b2_ack=%b",
                         k*500, ram_busy, b2_req, b2_ack);
        end
    end

    reg [7:0] golden [0:SIZE-1];
    integer i, bad, shown, j, addr;
    initial $readmemh("sim/game.hex", golden);

    // Free-running clk_sys tick, sampled around the readback loop only --
    // gives a real "clk_sys per byte" number, the same shape #126's own
    // tb_wram_bank2.v measurement used, so a read-ahead change here is
    // provable against a real before/after number, not a feeling.
    integer clk_ticks = 0;
    always @(posedge clk_sys) clk_ticks <= clk_ticks + 1;
    integer t_start, t_end;
    integer stall = 0, stall_prev = 0, misses = 0, worst = 0;  // #227 CPU_PACED
`ifdef LAT_PROBE
    // #227: engine round trip in ns -- b2_req toggle (clk_sys) to b2_ack
    // toggle (clk_ram), and b2_req toggle to the client dropping ram_busy.
    realtime t_req; real lat_ack_sum = 0, lat_busy_sum = 0; integer lat_n = 0;
    reg b2_req_d = 0, b2_ack_d = 0, busy_d = 0, armed = 0;
    always @(b2_req) if (!loading) begin t_req = $realtime; armed = 1; end
    always @(b2_ack) if (armed) lat_ack_sum = lat_ack_sum + ($realtime - t_req);
    always @(negedge ram_busy) if (armed) begin
        lat_busy_sum = lat_busy_sum + ($realtime - t_req); lat_n = lat_n + 1; armed = 0;
    end
`endif

    initial begin
        repeat (20) @(posedge clk_sys);
        rstn = 1;

        i = 0;
        while (loading && i < 40_000_000) begin @(posedge clk_sys); i = i + 1; end
        if (loading) begin
            $display("FAIL  loader never finished");
            $finish;
        end
        $display("PASS  copy finished after %0d cycles", i);

        bad = 0; shown = 0;
        t_start = clk_ticks;
`ifdef JUMPY
        // Adversarial for the read-ahead promotion path specifically: mostly
        // sequential (so the prefetch buffer is usually primed and the
        // free-promotion path runs), but every 37th byte jumps to an
        // unrelated address instead of the next one -- a branch that lands
        // on neither line_data's line NOR the prefetch buffer's line, the
        // documented demand-miss-during-a-stale-prefetch case. 37/151 are
        // coprime with the 4-byte line size and with SIZE, so the jump
        // target's alignment relative to both cache lines varies run to
        // run instead of always landing on the same offset.
        addr = 0;
        for (j = 0; j < SIZE; j = j + 1) begin
            addr = (j % 37 == 36) ? ((addr + 151) % SIZE) : ((addr + 1) % SIZE);
            @(posedge clk_sys);
            rom_a  <= addr[21:0];
            rom_rd <= 1'b1;
`ifdef CPU_PACED
            // #227: the HuC6280 at 7.16 MHz -- CPU_CLK_CNT runs 0..5 and the
            // CE at count 5 waits for WAIT_N (= rom_rdy). Every clk_sys
            // beyond those 6 is a stall that real hardware does not have.
            repeat (5) @(posedge clk_sys);
            while (!rom_rdy) begin @(posedge clk_sys); stall = stall + 1; end
            if (stall != stall_prev) begin
                misses = misses + 1;
                if (stall - stall_prev > worst) worst = stall - stall_prev;
                stall_prev = stall;
            end
`else
            @(posedge clk_sys);
            while (!rom_rdy) @(posedge clk_sys);
`endif
            if (rom_do !== golden[addr]) begin
                bad = bad + 1;
                if (shown < 12) begin
                    $display("MISMATCH  addr %06h  got %02h  want %02h",
                             addr, rom_do, golden[addr]);
                    shown = shown + 1;
                end
            end
        end
`else
        for (i = 0; i < SIZE; i = i + 1) begin
            @(posedge clk_sys);
            rom_a  <= i[21:0];
            rom_rd <= 1'b1;
`ifdef CPU_PACED
            // #227: the HuC6280 at 7.16 MHz -- CPU_CLK_CNT runs 0..5 and the
            // CE at count 5 waits for WAIT_N (= rom_rdy). Every clk_sys
            // beyond those 6 is a stall that real hardware does not have.
            repeat (5) @(posedge clk_sys);
            while (!rom_rdy) begin @(posedge clk_sys); stall = stall + 1; end
            if (stall != stall_prev) begin
                misses = misses + 1;
                if (stall - stall_prev > worst) worst = stall - stall_prev;
                stall_prev = stall;
            end
`else
            @(posedge clk_sys);
            while (!rom_rdy) @(posedge clk_sys);
`endif
            if (rom_do !== golden[i]) begin
                bad = bad + 1;
                if (shown < 12) begin
                    $display("MISMATCH  addr %06h  got %02h  want %02h",
                             i, rom_do, golden[i]);
                    shown = shown + 1;
                end
            end
        end
`endif
        t_end = clk_ticks;
        rom_rd <= 1'b0;
        $display("RESULT readback_clk_sys_total=%0d  avg_clk_sys_per_byte=%0.2f",
                  t_end - t_start, (t_end - t_start) * 1.0 / SIZE);
`ifdef LAT_PROBE
        $display("RESULT lat_probe n=%0d req->ack=%0.1f ns  req->busy_low=%0.1f ns",
                 lat_n, lat_ack_sum / lat_n, lat_busy_sum / lat_n);
`endif
`ifdef CPU_PACED
        $display("RESULT cpu_paced CL=%0d stall_clk_sys=%0d stalled_reads=%0d avg_stall_per_stalled_read=%0.2f worst=%0d  slowdown_vs_hw=%0.3f%%",
                  `B2_CL, stall, misses, misses ? stall * 1.0 / misses : 0.0, worst,
                  stall * 100.0 / (6.0 * SIZE));
`endif

        // #112 (2026-09-16 follow-up): gate on sdram_model.v's own
        // ACTIVATE-while-open protocol checker (added in ee07276, the
        // auto-precharge bit-10 fix) -- this bench never read it before, so
        // a real client adapter re-breaking that same protocol would have
        // printed a PROTOCOL VIOLATION line and still reported PASS.
        $display("RESULT activate_while_open_violations=%0d (sdram_model.v protocol check)",
                  mem.activate_while_open_violations);
        $display("----------------------------------------------------------");
        $display("  bytes checked : %0d", SIZE);
        $display("  mismatches    : %0d", bad);
        $display("  %s", (bad || mem.activate_while_open_violations != 0) ? "FAIL" : "PASS -- every byte read back, no protocol violations");
        $display("----------------------------------------------------------");
        $finish;
    end
endmodule
