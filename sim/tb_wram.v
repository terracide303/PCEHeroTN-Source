// **The CPU work-RAM path, in simulation.**  (#103)
//
// Real rtl/wram_sdram.v + real rtl/pce_sdram_ctrl.v + real source/nanomig/sdram.sv
// + real rtl/rom_loader.v on the SAME (muxed) CPU port, against sim/sdram_model.v
// and sim/flash_model.v with the real game image.
//
// The bench answers three things:
//   1. EVERY BYTE THE CPU WRITES TO WORK RAM READS BACK  - the #103 self-check.
//   2. wram_rdy stalls correctly: HIGH at reset, LOW only while an access is
//      outstanding, HIGH again once data is valid.
//   3. ROM fetches through rom_loader still return the right bytes while
//      work-RAM traffic shares the port (the serial-sharing claim).
//
// Build / run:  sh sim/run_wram.sh   (iverilog/vvp on PATH, C:\iverilog\bin here)
`timescale 1ns/1ps

module tb_wram;
    // Small ROM so the flash copy finishes fast; the work-RAM path is the
    // subject, the copy just has to really happen so rom_loader reaches S_RUN.
    localparam [23:0] ROM_BYTES = 24'h000800;   // 2 KB
    localparam integer NOPS     = 400;          // work-RAM ops
    localparam [21:0]  EXT_BASE = 22'h1C0000;   // pce_top_extram EXT_RAM_A for $F8-$FB

    // ---- X-PROPAGATION SEED (sdram.sv ack/p2_ack have no reset) -----------
    // Real flops power up defined; the model does not. Seed in the BENCH only.
    initial begin
        ctrl.ram.ack    = 1'b0;
        ctrl.ram.p2_ack = 1'b0;
    end

    reg clk_sys = 0, clk_ram = 0, rstn = 0;
    always #11.574 clk_sys = ~clk_sys;   // 43.2 MHz
    always #5.787  clk_ram = ~clk_ram;   // 86.4 MHz

    // dot strobe -> pce_sdram_ctrl.video_ce -> `sync`.  ~7.16 MHz = 1 in 6.
    reg dot_ce = 0; integer dc = 0;
    always @(posedge clk_sys) begin
        dc <= dc + 1;
        dot_ce <= (dc % 6 == 0);
    end

    // ---- flash + reference image ---------------------------------------
    wire mspi_sclk, mspi_cs, mspi_mosi, mspi_miso;
    reg [7:0] img_ref [0:262143];
    initial $readmemh("sim/game.hex", img_ref);

    flash_model #(.SIZE(262144)) flash (
        .sclk(mspi_sclk), .cs_n(mspi_cs), .mosi(mspi_mosi), .miso(mspi_miso)
    );

    // ---- rom_loader (real ROM client, shares the p2 port) -------------
    wire [22:0] ldr_addr;  wire [7:0] ldr_din;  wire [15:0] ldr_din16;
    wire        ldr_req, ldr_write, ldr_wword;
    wire        loading, rom_ok, sdram_ok, mem_ready;
    wire [7:0]  rom_do;  wire rom_rdy_ldr, rom_hit;
    reg  [21:0] rom_a = 0;  reg rom_rd = 0;

    reg [3:0] cke = 0;
    wire rom_clken = (cke == 0);
    always @(posedge clk_sys) cke <= (cke == 5) ? 4'd0 : cke + 4'd1;

    // ---- shared p2 port nets -----------------------------------------
    wire [7:0]  ram_dout;  wire [31:0] ram_dout_w;  wire ram_busy;

    // ---- work-RAM client: THE DUT ----------------------------------
    wire        wc_active, wram_rdy;
    wire [22:0] wc_addr;   wire [7:0] wc_din;   wire [7:0] ext_di;
    wire        wc_req, wc_write;
    reg         ext_ce = 0, ext_rd = 0, ext_wr = 0;
    reg  [21:0] ext_a  = 0;
    reg  [7:0]  ext_do = 0;

    wram_sdram wdut (
        .clk(clk_sys), .rstn(rstn), .loading(loading), .mem_ready(mem_ready),
        .ext_ce(ext_ce), .ext_rd(ext_rd), .ext_wr(ext_wr),
        .ext_a(ext_a), .ext_do(ext_do), .ext_di(ext_di), .wram_rdy(wram_rdy),
        .ram_addr(wc_addr), .ram_din(wc_din), .ram_req(wc_req),
        .ram_write(wc_write), .ram_dout(ram_dout), .ram_busy(ram_busy),
        .active(wc_active)
    );

    // ---- the p2-port mux the top does (wram wins iff its FSM is live) --
    wire [22:0] ram_addr   = wc_active ? wc_addr  : ldr_addr;
    wire [7:0]  ram_din    = wc_active ? wc_din   : ldr_din;
    wire        ram_req    = wc_active ? wc_req   : ldr_req;
    wire        ram_write  = wc_active ? wc_write : ldr_write;
    wire [15:0] ram_din16  = ldr_din16;              // wram never word-writes
    wire        ram_wword  = wc_active ? 1'b0 : ldr_wword;

    rom_loader #(.ROM_BYTES(ROM_BYTES), .WORD_WRITE(1)) ldr (
        .clk(clk_sys), .rstn(rstn), .mem_ready(mem_ready),
        .mspi_sclk(mspi_sclk), .mspi_cs(mspi_cs),
        .mspi_mosi(mspi_mosi), .mspi_miso(mspi_miso),
        .ram_addr(ldr_addr), .ram_din(ldr_din), .ram_din16(ldr_din16),
        .ram_wword(ldr_wword), .ram_req(ldr_req), .ram_write(ldr_write),
        .ram_dout(ram_dout), .ram_dout_w(ram_dout_w), .ram_busy(ram_busy),
        .rom_a(rom_a), .rom_rd(rom_rd), .rom_clken(rom_clken),
        .rom_do(rom_do), .rom_rdy(rom_rdy_ldr), .rom_hit(rom_hit),
        .loading(loading), .rom_ok(rom_ok), .sdram_ok(sdram_ok)
    );

    // ---- the controller + SDRAM --------------------------------------
    wire sdram_clk, sdram_cke, sdram_cs_n, sdram_cas_n, sdram_ras_n, sdram_wen_n;
    wire [10:0] sdram_addr;  wire [1:0] sdram_ba;  wire [3:0] sdram_dqm;
    wire [31:0] sdram_dq;

    pce_sdram_ctrl ctrl (
        .clk_27m(clk_sys), .clk_108m(clk_ram), .clk_sdram(clk_ram),
        .bus_reset_n(rstn),
        .ram_din16(ram_din16), .ram_wword(ram_wword),
        .video_ce(dot_ce),
        .ram_din(ram_din), .ram_req(ram_req), .ram_write(ram_write),
        .ram_addr(ram_addr), .ram_dout(ram_dout), .ram_dout_w(ram_dout_w),
        .ram_busy(ram_busy),
        .vram_din(16'd0), .vram_write(1'b0), .vram_rd(1'b0),
        .vram_addr(17'd0), .vram_dout(),
        .bus_rfsh_n(1'b1), .mem_ready(mem_ready),
        .sync_tick_27m(), .cstate_out(), .dbg_sync(), .dbg_sdst(), .dbg_p2ack(),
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

    // ---- scoreboard ---------------------------------------------------
    reg [7:0] wram_exp [0:8191];
    reg       valid  [0:8191];
    integer   i;
    initial for (i = 0; i < 8192; i = i + 1) valid[i] = 1'b0;

    integer rd_checked = 0, rd_bad = 0;
    integer rom_checked = 0, rom_bad = 0;
    integer rdy_bad = 0;
    integer wd = 0;

    // ---- watchdog ---------------------------------------------------
    always @(posedge clk_sys) begin
        wd <= wd + 1;
        if (wd > 6_000_000) begin
            $display("FAIL  watchdog: bench did not finish");
            $display("RESULT rd_checked=%0d rd_bad=%0d rom_checked=%0d rom_bad=%0d rdy_bad=%0d",
                     rd_checked, rd_bad, rom_checked, rom_bad, rdy_bad);
            $finish;
        end
    end

    // ---- a HuC6280-style stalled byte access to work RAM -----------
    // Drives ext_* stable, waits out the wram_rdy stall exactly as the CPU
    // freezes on WAIT_N, then releases and lets W_REL fall back to W_IDLE.
    task automatic wram_access(input do_wr, input [12:0] off, input [7:0] wdata);
        integer g;
        begin
            @(posedge clk_sys);
            ext_a  <= EXT_BASE | {9'b0, off};
            ext_do <= wdata;
            ext_ce <= 1'b1;
            ext_rd <= ~do_wr;
            ext_wr <=  do_wr;
            // wait for the FSM to accept (wram_rdy drops)
            g = 0;
            while (wram_rdy && g < 200) begin @(posedge clk_sys); g = g + 1; end
            if (wram_rdy) begin
                $display("FAIL  wram_rdy never dropped for %s off=%0h",
                         do_wr ? "WR" : "RD", off);
                rdy_bad = rdy_bad + 1;
            end
            // wait for completion (wram_rdy back high)
            while (!wram_rdy) @(posedge clk_sys);
            @(negedge clk_sys);                 // sample away from the edge
            if (do_wr) begin
                wram_exp[off] <= wdata;
                valid[off]  <= 1'b1;
            end else if (valid[off]) begin
                rd_checked = rd_checked + 1;
                if (ext_di !== wram_exp[off]) begin
                    rd_bad = rd_bad + 1;
                    $display("FAIL  RD off=%0h got=%02h exp=%02h (t=%0t)",
                             off, ext_di, wram_exp[off], $time);
                end
            end
            // release; W_REL waits for ext_rd/ext_wr to fall
            ext_ce <= 1'b0;
            ext_rd <= 1'b0;
            ext_wr <= 1'b0;
            repeat (3) @(posedge clk_sys);
        end
    endtask

    // ---- a ROM fetch through rom_loader (shares the port) ----------
    task automatic rom_fetch(input [21:0] a);
        integer g;
        begin
            @(posedge clk_sys);
            rom_a <= a;
            rom_rd <= 1'b1;
            // let the address propagate and the loader react (drop rdy on a miss)
            @(posedge clk_sys); @(posedge clk_sys);
            g = 0;
            // wait until the loader says THIS address's byte is ready
            while (!(rom_rdy_ldr && rom_hit && rom_a == a) && g < 400) begin
                @(posedge clk_sys); g = g + 1;
            end
            @(negedge clk_sys);
            if (rom_rdy_ldr && rom_hit && rom_a == a) begin
                rom_checked = rom_checked + 1;
                if (rom_do !== img_ref[a]) begin
                    rom_bad = rom_bad + 1;
                    $display("FAIL  ROM a=%05h got=%02h exp=%02h",
                             a, rom_do, img_ref[a]);
                end
            end else begin
                $display("FAIL  ROM fetch a=%05h never ready  ldr.state=%0d rdy=%b hit=%b fetching=%b busy=%b wc_active=%b ldr_req=%b",
                         a, ldr.state, rom_rdy_ldr, rom_hit, ldr.fetching, ram_busy, wc_active, ldr_req);
                rom_bad = rom_bad + 1;
            end
            rom_rd <= 1'b0;
            repeat (2) @(posedge clk_sys);
        end
    endtask

    // ---- stimulus -------------------------------------------------
    integer k, t;
    reg [12:0] off;
    reg [7:0]  dat;
    initial begin
        rstn = 0;
        repeat (40) @(posedge clk_ram);
        rstn = 1;

        // SDRAM init
        t = 0;
        while (!mem_ready && t < 400000) begin @(posedge clk_ram); t = t + 1; end
        if (!mem_ready) begin $display("FAIL  sdram never became ready"); $finish; end

        // wram_rdy must be HIGH before any access (low-at-reset freezes the CPU)
        @(negedge clk_sys);
        if (!wram_rdy) begin
            $display("FAIL  wram_rdy low at idle after reset");
            rdy_bad = rdy_bad + 1;
        end

        // let the ROM copy finish
        t = 0;
        while (loading && t < 2000000) begin @(posedge clk_sys); t = t + 1; end
        if (loading) begin $display("FAIL  loader never left `loading`"); $finish; end
        $display("INFO  copy done: rom_ok=%b sdram_ok=%b", rom_ok, sdram_ok);

        // sanity: ROM fetches with NO work-RAM traffic yet (baseline the
        // shared-port claim against)
        repeat (20) @(posedge clk_sys);
        rom_fetch(22'h000010);
        rom_fetch(22'h000044);
        rom_fetch(22'h0006c0);
        $display("INFO  isolated ROM fetches: rom_checked=%0d rom_bad=%0d", rom_checked, rom_bad);

        // 1) write a known pattern across the 8 KB, read every one back
        for (k = 0; k < 512; k = k + 1) begin
            off = (k * 16) & 13'h1FFF;
            wram_access(1'b1, off, off[7:0] ^ 8'hA5);
        end
        for (k = 0; k < 512; k = k + 1) begin
            off = (k * 16) & 13'h1FFF;
            wram_access(1'b0, off, 8'h00);
        end

        // 2) randomised read/write/read-back interleaved with ROM fetches,
        //    hammering zero page + stack ($0000-$01FF -> off 0..1FF) the way
        //    a real boot does, so repeats and the port mux get exercised.
        for (k = 0; k < NOPS; k = k + 1) begin
            off = ($random % 2) ? ($random & 13'h01FF)        // zp/stack
                                : ($random & 13'h1FFF);       // anywhere in 8K
            dat = $random;
            wram_access(1'b1, off, dat);
            wram_access(1'b0, off, 8'h00);                    // immediate RAW
            if (k % 3 == 0) rom_fetch($random & (ROM_BYTES - 1));
            if (k % 7 == 0) wram_access(1'b0, ($random & 13'h1FFF), 8'h00);
        end

        // 3) a final sweep read of everything still valid
        for (k = 0; k < 512; k = k + 1) begin
            off = (k * 16) & 13'h1FFF;
            wram_access(1'b0, off, 8'h00);
        end

        $display("============================================================");
        $display("RESULT rd_checked=%0d rd_bad=%0d rom_checked=%0d rom_bad=%0d rdy_bad=%0d",
                 rd_checked, rd_bad, rom_checked, rom_bad, rdy_bad);
        if (rd_bad == 0 && rom_bad == 0 && rdy_bad == 0 && rd_checked > 0 && rom_checked > 0)
            $display("PASS  work-RAM read-after-write coherent; ROM fetch unaffected");
        else
            $display("FAIL  see lines above");
        $finish;
    end
endmodule
