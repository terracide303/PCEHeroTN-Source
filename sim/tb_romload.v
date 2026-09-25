// **The ROM path, in simulation.** rom_loader + pce_sdram_ctrl + sdram.sv,
// against a real SPI flash model holding the real game image.
//
// The existing GHDL testbench (sim/pce_tb.vhd) is pure VHDL and stubs the ROM
// as a flat array with ready tied high. Its own README says the stub "cannot
// reproduce that bug class". Every fault in the 2026-08-31 session lived in
// exactly what it stubs. This covers that gap.
//
// The assertion is the whole point: EVERY BYTE WRITTEN MUST READ BACK.
`timescale 1ns/1ps

module tb_romload;
    // Overridable so a short run answers the same question in seconds. The
    // faults we are hunting -- dropped bytes, wrong lane, wrong address --
    // appear in the first few KB or not at all.
`ifdef SHORT
    localparam SIZE = 8192;
`endif
`ifndef CLKEN_DIV
    `define CLKEN_DIV 6
`endif
    localparam CLKEN_DIV = `CLKEN_DIV;
    // #75: word-write mode. Default 1 -- the restored path pcehero_nano_top uses.
    // -DWW=0 exercises the old byte-mask path (the pre-2026-09-04 loader).
`ifndef WW
    `define WW 1
`endif
`ifdef SHORT
`else
    localparam SIZE = 262144;
`endif

    // **X-PROPAGATION SEED -- REQUIRED. DO NOT DELETE.**
    //
    // sdram.sv declares `output reg ack` / `output reg p2_ack` with no reset.
    // In simulation they start as X, ~X is X, so they never become real, and
    // pce_sdram_ctrl's p2_done = (p2_ack != p2_ack_d) is X and never true.
    // Every access then hangs waiting for an acknowledge that cannot arrive,
    // while sdram.sv runs complete cycles throughout -- only the handshake is
    // dead. Symptom: loader parked in S_WRDONE (state 3), cstate C_WR, acks=1.
    //
    // Real flops power up defined, so hardware does not need this. Seeded in the
    // BENCH, never in sdram.sv, which the hardware build uses.
    //
    // This block was accidentally deleted once by an unrelated edit and cost two
    // six-minute runs that looked like a design bug. It lives at the top now.
    initial begin
        ctrl.ram.ack    = 1'b0;
        ctrl.ram.p2_ack = 1'b0;
    end

    reg clk_sys = 0, clk_ram = 0, rstn = 0;
    always #11.574 clk_sys = ~clk_sys;   // 43.2 MHz
    always #5.787  clk_ram = ~clk_ram;   // 86.4 MHz

    // the dot phases the controller recovers `sync` from
    //
    // **DOT PERIOD IS PART OF THE VARIABLE UNDER TEST (Workshop BENCH.md #1).**
    // clk_ram is 86.4 MHz, so clk_ram cycles per dot = 86.4 / dot_MHz:
    //     5.37 MHz -> 16   (the old hard-coded value: the SLOWEST, most forgiving)
    //     7.16 MHz -> 12   (what R-Type II actually selects after boot)
    //     10.74 MHz -> 8   (does not fit the controller's fixed 9-clk cycle)
    // pce_sdram_ctrl's chipset access is ~9 clk_ram; at 16 it finishes with 7
    // cycles of slack before the next sync and the CPU-yield window exists, at
    // 12 it spans most of the dot and `ch_cs` stays high across syncs -- the
    // exact mechanism the fairness comments describe. Default to 12.
`ifndef DOT_CLKRAM
    `define DOT_CLKRAM 12
`endif
    localparam integer DOT_CLKRAM = `DOT_CLKRAM;
    reg dh = 0, dl = 0; integer dot = 0;
    always @(posedge clk_ram) begin
        dot <= dot + 1;
        if (dot % DOT_CLKRAM == 0)              begin dl <= 1; dh <= 0; end
        else if (dot % DOT_CLKRAM == DOT_CLKRAM/2) begin dl <= 0; dh <= 1; end
    end

    wire        mspi_sclk, mspi_cs, mspi_mosi, mspi_miso;
    wire [22:0] ram_addr;  wire [7:0] ram_din;  wire [15:0] ram_din16;
    wire        ram_req, ram_write, ram_wword;
    wire [7:0]  ram_dout;  wire [31:0] ram_dout_w;  wire ram_busy;
    wire        loading, rom_ok, sdram_ok, verified_out, mem_ready;
    wire [7:0]  rom_do;    wire rom_rdy, rom_hit;

    reg  [21:0] rom_a = 0;  reg rom_rd = 0;

    // **rom_clken: THE BENCH TIED THIS HIGH AND HARDWARE DOES NOT.**
    //
    // On the board it comes from the core's ROM_CLKEN -- the HuC6280 runs near
    // 7 MHz off a 43.2 MHz clk_sys, so the enable is roughly one cycle in six,
    // not a constant 1. Every previous clean run here tested a machine that does
    // not exist. CLKEN_DIV=1 restores the old (wrong) behaviour for comparison.
    reg [3:0] cke_cnt = 0;
    wire rom_clken = (CLKEN_DIV == 1) ? 1'b1 : (cke_cnt == 0);
    always @(posedge clk_sys)
        cke_cnt <= (cke_cnt == CLKEN_DIV-1) ? 4'd0 : cke_cnt + 4'd1;

    // **THE CHIPSET PORT, WHICH THE FIRST VERSION OF THIS BENCH TIED OFF.**
    //
    // That omission is the difference between the bench and the board. On
    // hardware the VDC asserts vram_rd in nearly every slot and the chipset
    // port has priority; the CPU only gets the slots the VDC leaves. The ROM
    // path passed 262144/262144 here with the port idle, and LED 5 was still
    // dark on silicon -- so contention is the untested interaction.
    //
    // The VDC is held in reset while the ROM loads, so this stays quiet during
    // the copy and hammers during the read-back, which is exactly when
    // reset_vec_ok is evaluated on hardware.
    //
    // **VDC model (Workshop BENCH.md #1 -- drive the variable under test the way
    // hardware does).**  `huc6270.vhd` asserts `RAM_RD` as the DEFAULT of its
    // slot decoder and drives its address COMBINATIONALLY for one dot period;
    // `pce_sdram_ctrl` captures the request at the dot (`sync`) edge. So the
    // request is DOT-cadenced, not clk_sys-cadenced. Default here is dot-cadenced;
    // compile with -D VDC_OLD to get the previous clk_sys-cadenced model for a
    // side-by-side diff.
    reg         vdc_rd    = 0;
    reg  [16:0] vdc_addr  = 0;
    reg         vclr_done = 0;   // declared here: the VDC blocks below gate on it
    reg  [16:0] vclr_cnt  = 0;
    reg         vclr_we   = 0;
    reg  [16:0] vclr_addr = 0;
`ifdef VDC_OLD
    always @(posedge clk_sys) if (!loading && vclr_done) begin
        vdc_rd   <= 1'b1;
        vdc_addr <= vdc_addr + 17'd1;
    end
`else
    always @(posedge clk_sys) if (!loading && vclr_done) vdc_rd <= 1'b1;
    always @(posedge clk_ram) if (!loading && vclr_done && (dot % DOT_CLKRAM == 0))
        vdc_addr <= vdc_addr + 17'd1;
`endif

    // **THE VRAM-CLEAR PHASE THE TOP RUNS AND THIS BENCH NEVER MODELLED.**
    // pcehero_nano_top: after `loading` drops, `reset_n` stays LOW for ~32768
    // dot edges (`vclr_cnt[15]`) while `pce_sdram_ctrl.vram_write` is HELD HIGH
    // doing the clear -- the core AND the VDC come out of reset together at the
    // END of it. The bench used to jump straight from "copy done" to CPU
    // fetches, so 32768 back-to-back chipset writes with zero CPU activity, then
    // a simultaneous core+VDC release, never happened. Candidate (b) for the
    // hardware S_FETCH hang. Scaled down under -DSHORT.
`ifndef VCLR_DOTS
 `ifdef SHORT
  `define VCLR_DOTS 2048
 `else
  `define VCLR_DOTS 32768
 `endif
`endif
    always @(posedge clk_ram) if (!loading && !vclr_done) begin
        if (dot % DOT_CLKRAM == 0) begin
            vclr_we   <= 1'b1;
            vclr_addr <= vclr_cnt;
            vclr_cnt  <= vclr_cnt + 17'd1;
            if (vclr_cnt == `VCLR_DOTS-1) begin vclr_done <= 1'b1; vclr_we <= 1'b0; end
        end
    end
    // chipset port: clear writes during vclr, then the VDC read stream
    wire        cs_we   = vclr_done ? 1'b0     : vclr_we;
    wire        cs_rd   = vclr_done ? vdc_rd   : 1'b0;
    wire [16:0] cs_addr = vclr_done ? vdc_addr : vclr_addr;

    wire sdram_clk, sdram_cke, sdram_cs_n, sdram_cas_n, sdram_ras_n, sdram_wen_n;
    wire [10:0] sdram_addr; wire [1:0] sdram_ba; wire [3:0] sdram_dqm;
    wire [31:0] sdram_dq;

    wire [15:0] ldr_din16;
    wire        ldr_wword;

    rom_loader #(.ROM_BYTES(SIZE[23:0]), .WORD_WRITE(`WW)) dut (
        .clk(clk_sys), .rstn(rstn), .mem_ready(mem_ready),
        .mspi_sclk(mspi_sclk), .mspi_cs(mspi_cs),
        .mspi_mosi(mspi_mosi), .mspi_miso(mspi_miso),
        .ram_addr(ram_addr), .ram_din(ram_din), .ram_req(ram_req),
        .ram_din16(ldr_din16), .ram_wword(ldr_wword),
        .ram_write(ram_write), .ram_dout(ram_dout), .ram_dout_w(ram_dout_w),
        .ram_busy(ram_busy),
        // #31 round 21: rom_loader.v's own SD-write port, not this bench's
        // job -- tied inert (no SD in this testbench at all)
        .sdc_want_write(1'b0), .sdc_write_addr(23'd0), .sdc_write_din(8'd0), .sdc_write_ack(),
        .rom_a(rom_a), .rom_rd(rom_rd), .rom_clken(rom_clken), .cache_invalidate(1'b0),
        .rom_do(rom_do), .rom_rdy(rom_rdy), .rom_hit(rom_hit),
        .loading(loading), .rom_ok(rom_ok), .sdram_ok(sdram_ok)
    );

    pce_sdram_ctrl ctrl (
        .clk_27m(clk_sys), .clk_108m(clk_ram), .clk_sdram(clk_ram),
        .bus_reset_n(rstn),
        .ram_din16(ldr_din16), .ram_wword(ldr_wword),
        .video_dhclk(dh), .video_dlclk(dl),
        .ram_din(ram_din), .ram_req(ram_req), .ram_write(ram_write),
        .ram_addr(ram_addr), .ram_dout(ram_dout), .ram_dout_w(ram_dout_w),
        .ram_busy(ram_busy),
        .vram_din(16'd0), .vram_write(cs_we), .vram_rd(cs_rd),
        .vram_addr(cs_addr),
        .vram_dout(), .bus_rfsh_n(1'b1), .mem_ready(mem_ready), .cstate_out(),
        .O_sdram_clk(sdram_clk), .O_sdram_cke(sdram_cke),
        .O_sdram_cs_n(sdram_cs_n), .O_sdram_cas_n(sdram_cas_n),
        .O_sdram_ras_n(sdram_ras_n), .O_sdram_wen_n(sdram_wen_n),
        .O_sdram_addr(sdram_addr), .O_sdram_ba(sdram_ba),
        .O_sdram_dqm(sdram_dqm), .IO_sdram_dq(sdram_dq)
    );

    sdram_model mem (
        .clk(clk_ram), .dq(sdram_dq), .addr(sdram_addr), .dqm(sdram_dqm),
        .ba(sdram_ba), .cs_n(sdram_cs_n), .ras_n(sdram_ras_n),
        .cas_n(sdram_cas_n), .we_n(sdram_wen_n)
    );

    flash_model flash (
        .sclk(mspi_sclk), .cs_n(mspi_cs), .mosi(mspi_mosi), .miso(mspi_miso)
    );


    // **Is the bench at fault, or the design?** The loader parked in S_WRDONE,
    // which means ram_busy never fell, which means the controller sat in C_WR
    // waiting for an ack. sdram.sv only starts an access on `sync`, and `sync`
    // is recovered from dot phases THIS BENCH generates -- so the first thing
    // to rule out is my own stimulus.
    integer n_sync = 0, n_p2ack = 0, n_p2cs = 0;
    reg p2ack_d = 0;
    always @(posedge clk_ram) begin
        if (ctrl.sync) n_sync <= n_sync + 1;
        p2ack_d <= ctrl.p2_ack;
        if (ctrl.p2_ack !== p2ack_d) n_p2ack <= n_p2ack + 1;
        if (ctrl.p2_cs) n_p2cs <= n_p2cs + 1;
    end

    // (the @200us/@1ms probe block lived here; it found the X-propagation
    //  above and is removed so the real assertion can run to completion)

    // Periodic census: WHEN does it stop, and holding what?
    integer k;
    initial begin
        for (k = 1; k <= 40; k = k + 1) begin
            #500000;
            if (loading)
                $display("CENSUS t=%0dus ldr=%0d cstate=%0d acks=%0d p2_cs=%b busy=%b",
                         k*500, 4'd0, ctrl.cstate, n_p2ack, ctrl.p2_cs, ram_busy);
        end
    end

    reg [7:0] golden [0:SIZE-1];
    integer i, bad, shown;
    initial $readmemh("sim/game.hex", golden);

    initial begin
        // **NO WAVEFORM DUMP BY DEFAULT.** This run is ~8 million clocks for
        // the copy plus 262144 read-backs; dumping every signal produced a 2 GB
        // VCD in under two minutes and had to be killed. docs/SIM_NOTES.md
        // already warned about a log flood on the VHDL side and I walked into
        // the same trap here. Compile with -DDUMP only when a waveform is
        // actually the question. When it IS the question, the dump goes to
        // "pcehero_sim/" -- the project drive has ~4 GB
        // free and a full dump of this run is larger than that.
`ifdef DUMP
        $dumpfile("pcehero_sim/romload.vcd");
        $dumpvars(2, tb_romload);
`endif
        repeat (20) @(posedge clk_sys);
        rstn = 1;

        // wait for the copy, with a ceiling so a stall reports rather than hangs
        i = 0;
        while (loading && i < 40_000_000) begin @(posedge clk_sys); i = i + 1; end

        if (loading) begin
            $display("FAIL  loader never finished");
            $finish;
        end
        $display("PASS  copy finished after %0d cycles", i);

        // Hold the CPU port off through the VRAM-clear window, exactly as the
        // top holds `reset_n` low until `vclr_cnt[15]`. The core and the VDC
        // read stream both start on the cycle this releases.
        i = 0;
        while (!vclr_done && i < 40_000_000) begin @(posedge clk_sys); i = i + 1; end
        if (!vclr_done) begin $display("FAIL  vram clear never finished"); $finish; end
        $display("PASS  vram clear finished after %0d cycles", i);

        // read back through the CPU port.
        // Default: sequential -- 3 of every 4 fetches are line-cache HITS.
        // -D STRIDE4: read only every 4th byte, so EVERY fetch is a cache MISS
        //   -> a back-to-back stream of ram_req into pce_sdram_ctrl's arbiter,
        //   which is closer to the HuC6280 at reset (dummy cycle, then the
        //   vector at $001FFE, then $E127 -- all in different lines). The GAO
        //   capture shows the loader parked in S_FETCH on the first miss.
        bad = 0; shown = 0;
`ifdef STRIDE4
        for (i = 0; i < SIZE; i = i + 4) begin
`else
        for (i = 0; i < SIZE; i = i + 1) begin
`endif
            @(posedge clk_sys);
            rom_a  <= i[21:0];
            rom_rd <= 1'b1;
            @(posedge clk_sys);
            while (!rom_rdy) @(posedge clk_sys);
            if (rom_do !== golden[i]) begin
                bad = bad + 1;
                if (shown < 12) begin
                    $display("MISMATCH  addr %06h  got %02h  want %02h",
                             i, rom_do, golden[i]);
                    shown = shown + 1;
                end
            end
        end
        rom_rd <= 1'b0;

        $display("----------------------------------------------------------");
        $display("  bytes checked : %0d", SIZE);
        $display("  mismatches    : %0d", bad);
        $display("  sdram writes  : %0d   reads: %0d", mem.n_wr, mem.n_rd);
        $display("  %s", bad ? "FAIL" : "PASS -- every byte read back");
        $display("----------------------------------------------------------");
        $finish;
    end
endmodule
