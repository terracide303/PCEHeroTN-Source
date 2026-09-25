// **The CPU work-RAM path, in simulation — at real HuC6280 bus cadence.**  (#103)
//
// Real rtl/wram_sdram.v + real rtl/pce_sdram_ctrl.v + real rtl/sdram_ungated.sv
// + real rtl/rom_loader.v on the SAME (muxed) CPU port, against sim/sdram_model.v
// and sim/flash_model.v with the real game image.
//
// WHY THIS BENCH WAS REBUILT (#103 reopened, 2026-09-07)
// -----------------------------------------------------
// The first version drove a synthetic access: assert ext_*, wait, **drop the
// strobes**, assert the next. The real HuC6280 never gives that gap — CPU_MCYCLE
// (hence EXT_RAM_RD/WR) is held continuously across back-to-back work-RAM cycles
// (zero-page opcode+operand, stack bursts, RMW). wram_sdram's old W_REL released
// on `!(ext_rd | ext_wr)`, so on hardware it jammed in W_REL on the first
// back-to-back pair, locked the p2 mux away from rom_loader, and deadlocked the
// CPU — static border, black screen (#104). The old bench passed anyway.
//
// This bench now models the HuC6280 memory-cycle engine (HUC6280.vhd:91-108 +
// core-advance = internal CE & CPU_RDY): a 0..5 clk_sys counter that pulses
// `cpu_ce` and steps to the next cycle only when WAIT_N (= wram_rdy & the
// loader's rom_rdy) is high, holding ext_a / ext_do / ext_rd / ext_wr rock
// steady across consecutive work-RAM cycles with NO gap. `cpu_ce` is fed to the
// DUT, which is exactly the fix: W_REL releases on the CPU's advance, not on the
// strobes.
//
// NEGATIVE CONTROL: run with -Ptb_wram.WREL_LEGACY=1 and the DUT reverts to the
// pre-fix W_REL exit — the bench must then FAIL (W_REL stuck / mux locked),
// reproducing #104's non-boot below hardware. -Ptb_wram.WREL_LEGACY=0 (default)
// must PASS. sim/run_wram.sh runs both.
//
// The bench answers:
//   1. EVERY BYTE THE CPU WRITES TO WORK RAM READS BACK — including runs of
//      back-to-back accesses and same-address RMW (the #103 misses).
//   2. wram_rdy stalls correctly: HIGH at reset, LOW while an access is
//      outstanding, HIGH again once data is valid.
//   3. ROM fetches through rom_loader still return the right bytes while
//      work-RAM traffic shares the port.
//   4. wram_sdram never jams: W_REL is never held more than a few clk_sys.
//
// Build / run:  sh sim/run_wram.sh   (iverilog/vvp on PATH, C:\iverilog\bin here)
`timescale 1ns/1ps

module tb_wram;
    // 1 => DUT keeps the #103 pre-fix W_REL exit (release on the strobes
    // dropping). Sim negative control only; the shipped build never sets it.
    parameter WREL_LEGACY = 0;

    localparam [23:0] ROM_BYTES = 24'h000800;   // 2 KB, so the flash copy is quick
    localparam [21:0] EXT_BASE  = 22'h1C0000;   // pce_top_extram EXT_RAM_A for $F8-$FB

    // ---- X-PROPAGATION SEED (sdram.sv ack/p2_ack have no reset) -----------
    initial begin
        ctrl.ram.ack    = 1'b0;
        ctrl.ram.p2_ack = 1'b0;
    end

    reg clk_sys = 0, clk_ram = 0, rstn = 0;
    always #11.574 clk_sys = ~clk_sys;   // 43.2 MHz
    always #5.787  clk_ram = ~clk_ram;   // 86.4 MHz

    // dot strobe -> pce_sdram_ctrl.video_ce.  ~7.16 MHz = 1 in 6.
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
    reg         cpu_ce = 0;              // modelled HuC6280 CE pulse -> DUT

    wram_sdram #(.WREL_LEGACY(WREL_LEGACY)) wdut (
        .clk(clk_sys), .rstn(rstn), .loading(loading), .mem_ready(mem_ready),
        .ext_ce(ext_ce), .ext_rd(ext_rd), .ext_wr(ext_wr),
        .ext_a(ext_a), .ext_do(ext_do), .ext_di(ext_di),
        .cpu_ce(cpu_ce), .wram_rdy(wram_rdy),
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
        // #31 round 21: rom_loader.v's own SD-write port, not this bench's
        // job -- tied inert (no SD in this testbench at all)
        .sdc_want_write(1'b0), .sdc_write_addr(23'd0), .sdc_write_din(8'd0), .sdc_write_ack(),
        .rom_a(rom_a), .rom_rd(rom_rd), .rom_clken(rom_clken), .cache_invalidate(1'b0),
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
    reg       valid    [0:8191];
    integer   i;
    initial for (i = 0; i < 8192; i = i + 1) valid[i] = 1'b0;

    integer rd_checked = 0, rd_bad = 0;
    integer rom_checked = 0, rom_bad = 0;
    integer rdy_bad = 0;
    integer wr_done  = 0;
    integer wd = 0;

    // ---- #111 instrumentation: how many clk_sys does each CPU memory cycle
    //      actually take, by kind? The modelled HuC6280 cycle is CYC+1 = 6
    //      clk_sys with WAIT_N high the whole time (that is what an on-chip
    //      zero-page/stack access costs on real hardware). Anything above 6 is
    //      the SDRAM round trip the CPU is frozen for -- the penalty #111 asks
    //      about. ROM fetches here are cache hits (0 penalty) and are the
    //      control. Additive only; touches no PASS/FAIL logic.
    integer op_clks   = 0;
    integer wr_sum = 0, wr_n = 0, wr_max = 0;
    integer rd_sum = 0, rd_n = 0, rd_max = 0;
    integer rm_sum = 0, rm_n = 0, rm_max = 0;   // ROM-fetch control

    task dump111;
        begin
            $display("#111  cycle clk_sys by kind (ideal on-chip = 6):");
            if (wr_n) $display("#111    work-RAM WRITE : n=%0d  avg=%0d.%02d  max=%0d  penalty avg=%0d.%02d clk_sys/access",
                               wr_n, wr_sum/wr_n, (wr_sum*100/wr_n)%100, wr_max,
                               (wr_sum-6*wr_n)/wr_n, ((wr_sum-6*wr_n)*100/wr_n)%100);
            if (rd_n) $display("#111    work-RAM READ  : n=%0d  avg=%0d.%02d  max=%0d  penalty avg=%0d.%02d clk_sys/access",
                               rd_n, rd_sum/rd_n, (rd_sum*100/rd_n)%100, rd_max,
                               (rd_sum-6*rd_n)/rd_n, ((rd_sum-6*rd_n)*100/rd_n)%100);
            if (rm_n) $display("#111    ROM fetch (hit): n=%0d  avg=%0d.%02d  max=%0d  (control -- 0 penalty expected)",
                               rm_n, rm_sum/rm_n, (rm_sum*100/rm_n)%100, rm_max);
        end
    endtask

    // ---- W_REL / jam watchdogs (the #103 mechanism, named) -----------
    localparam [2:0] W_IDLE = 3'd0, W_REL = 3'd3;
    integer wrel_stuck = 0;      // consecutive clk_sys with DUT st == W_REL
    integer stall_len  = 0;      // consecutive clk_sys the CPU engine is frozen
    reg     failed = 0;

    always @(posedge clk_sys) begin
        if (wdut.st == W_REL) wrel_stuck <= wrel_stuck + 1; else wrel_stuck <= 0;
        if (wrel_stuck > 40 && !failed) begin
            failed <= 1;
            $display("FAIL  #103 JAM: wram_sdram stuck in W_REL for >40 clk_sys -- W_REL never saw the CPU advance. This is the #104 non-boot.");
        end
        if (stall_len > 20000 && !failed) begin
            failed <= 1;
            $display("FAIL  #103 JAM: CPU engine frozen >20000 clk_sys (WAIT_N low forever) -- p2 mux locked away from rom_loader.");
        end
    end

    // ---- global watchdog -------------------------------------------
    always @(posedge clk_sys) begin
        wd <= wd + 1;
        if (wd > 12_000_000 || failed) begin
            $display("============================================================");
            $display("RESULT WREL_LEGACY=%0d rd_checked=%0d rd_bad=%0d rom_checked=%0d rom_bad=%0d rdy_bad=%0d wr_done=%0d",
                     WREL_LEGACY, rd_checked, rd_bad, rom_checked, rom_bad, rdy_bad, wr_done);
            if (!failed && rd_bad == 0 && rom_bad == 0 && rdy_bad == 0
                && rd_checked > 0 && rom_checked > 0)
                $display("PASS  work-RAM read-after-write coherent at real CPU cadence; ROM fetch unaffected; no W_REL jam");
            else
                $display("FAIL  see lines above%s", failed ? " (jam watchdog)" : "");
            dump111;
            $finish;
        end
    end

    // ================================================================
    //  Scripted CPU cycle stream
    // ================================================================
    // kind: 0 = work-RAM write, 1 = work-RAM read, 2 = ROM fetch, 3 = gap
    //       (internal CPU cycle, no bus access -- strobes DO drop here).
    localparam K_WWR = 0, K_WRD = 1, K_ROM = 2, K_GAP = 3;
    localparam integer MAXOP = 8192;
    reg [1:0]  op_kind [0:MAXOP-1];
    reg [12:0] op_off  [0:MAXOP-1];   // work-RAM offset (bytes)
    reg [21:0] op_rom  [0:MAXOP-1];   // ROM address
    reg [7:0]  op_dat  [0:MAXOP-1];
    integer    n_ops = 0;

    task push_wwr(input [12:0] off, input [7:0] d);
        begin op_kind[n_ops]=K_WWR; op_off[n_ops]=off; op_dat[n_ops]=d; n_ops=n_ops+1; end
    endtask
    task push_wrd(input [12:0] off);
        begin op_kind[n_ops]=K_WRD; op_off[n_ops]=off; n_ops=n_ops+1; end
    endtask
    task push_rom(input [21:0] a);
        begin op_kind[n_ops]=K_ROM; op_rom[n_ops]=a; n_ops=n_ops+1; end
    endtask
    task push_gap; begin op_kind[n_ops]=K_GAP; n_ops=n_ops+1; end endtask

    integer k, j;
    reg [12:0] off;
    task build_stream;
        begin
            n_ops = 0;

            // (0) isolated ROM fetches -- baseline the shared-port claim
            push_rom(22'h000010); push_rom(22'h000044); push_rom(22'h0006c0);

            // (1) back-to-back work-RAM WRITES across the whole 8 KB, NO gaps
            //     -- the exact case the old bench never produced.
            for (k = 0; k < 512; k = k + 1)
                push_wwr((k*16) & 13'h1FFF, ((k*16) & 8'hFF) ^ 8'hA5);
            // read every one straight back, still back-to-back
            for (k = 0; k < 512; k = k + 1)
                push_wrd((k*16) & 13'h1FFF);

            // (2) tight write/read-after-write pairs, zero gap
            for (k = 0; k < 300; k = k + 1) begin
                off = (k*7) & 13'h1FFF;
                push_wwr(off, k[7:0] ^ 8'h3C);
                push_wrd(off);
            end

            // (3) RMW: two consecutive WRITES to the SAME address, same
            //     direction (6502 read-modify-write does a dummy write then
            //     the real write) -- address compare alone would not re-arm.
            for (k = 0; k < 120; k = k + 1) begin
                off = 13'h0000 + ((k*3) & 13'h01FF);   // zero page
                push_wwr(off, 8'hFF);                   // dummy write
                push_wwr(off, k[7:0] ^ 8'h5A);          // real write
                push_wrd(off);                          // must read the 2nd
            end

            // (4) zero-page / stack hammer: long runs of consecutive accesses
            //     in $0000-$01FF, ROM fetches folded in (the port mux under
            //     back-to-back pressure).
            for (k = 0; k < 900; k = k + 1) begin
                off = (($random) & 13'h01FF);
                push_wwr(off, $random);
                push_wrd(off);
                if (k % 4 == 0) push_rom($random & (ROM_BYTES-1));
                if (k % 9 == 0) push_gap;              // occasional internal cycle
            end

            // (5) randomised RW over the full 8 KB, interleaved ROM + gaps
            for (k = 0; k < 1200; k = k + 1) begin
                off = (($random) & 13'h1FFF);
                push_wwr(off, $random);
                push_wrd(off);
                if (k % 3 == 0) push_rom($random & (ROM_BYTES-1));
                if (k % 5 == 0) push_wrd(($random) & 13'h1FFF);
            end

            // (6) final sweep read of everything still valid
            for (k = 0; k < 512; k = k + 1)
                push_wrd((k*16) & 13'h1FFF);
        end
    endtask

    // ================================================================
    //  Modelled HuC6280 memory-cycle engine
    // ================================================================
    // HUC6280.vhd:91-108 -- CPU_CLK_CNT 0..5; at 5, if WAIT_N high the cycle
    // completes (CE pulse, counter -> 0), else it holds. Core advances on
    // CE & RDY; no VDC here so RDY = 1. ext_* are LEVELS held for the whole
    // cycle and, across consecutive bus cycles, never drop.
    localparam integer CYC = 5;
    wire wait_n = wram_rdy & rom_rdy_ldr;   // ROM_RDY -> WAIT_N, CPU_PAUSE_EN=0

    integer  op_ptr   = 0;
    reg [1:0] cur_kind = K_GAP;
    reg [12:0] cur_off = 0;
    reg [21:0] cur_rom = 0;
    reg [7:0]  cur_dat = 0;
    reg        cur_saw_rdy_low = 0;
    reg [4:0]  mc_cnt = 0;
    reg        run = 0;
    reg        done = 0;

    // drive the bus levels from the current cycle descriptor
    always @(*) begin
        ext_ce = run & ((cur_kind == K_WWR) | (cur_kind == K_WRD));
        ext_wr = run & (cur_kind == K_WWR);
        ext_rd = run & (cur_kind == K_WRD);
        ext_a  = EXT_BASE | {9'b0, cur_off};
        ext_do = cur_dat;
        rom_rd = run & (cur_kind == K_ROM);
        rom_a  = cur_rom;
    end

    task load_op(input integer p);
        begin
            cur_kind = op_kind[p];
            cur_off  = op_off[p];
            cur_rom  = op_rom[p];
            cur_dat  = op_dat[p];
            cur_saw_rdy_low = 0;
        end
    endtask

    // check the cycle that just completed, then update the scoreboard
    task check_completed;
        begin
            case (cur_kind)
            K_WWR: begin
                wram_exp[cur_off] <= cur_dat;
                valid[cur_off]    <= 1'b1;
                wr_done = wr_done + 1;
                if (!cur_saw_rdy_low) begin
                    rdy_bad = rdy_bad + 1;
                    $display("FAIL  WR off=%0h completed with no wram_rdy stall (t=%0t)", cur_off, $time);
                end
            end
            K_WRD: begin
                if (valid[cur_off]) begin
                    rd_checked = rd_checked + 1;
                    if (ext_di !== wram_exp[cur_off]) begin
                        rd_bad = rd_bad + 1;
                        $display("FAIL  RD off=%0h got=%02h exp=%02h (t=%0t)",
                                 cur_off, ext_di, wram_exp[cur_off], $time);
                    end
                end
                if (!cur_saw_rdy_low) begin
                    rdy_bad = rdy_bad + 1;
                    $display("FAIL  RD off=%0h completed with no wram_rdy stall (t=%0t)", cur_off, $time);
                end
            end
            K_ROM: begin
                if (rom_hit) begin
                    rom_checked = rom_checked + 1;
                    if (rom_do !== img_ref[cur_rom]) begin
                        rom_bad = rom_bad + 1;
                        $display("FAIL  ROM a=%05h got=%02h exp=%02h (t=%0t)",
                                 cur_rom, rom_do, img_ref[cur_rom], $time);
                    end
                end else begin
                    rom_bad = rom_bad + 1;
                    $display("FAIL  ROM a=%05h never hit (t=%0t)", cur_rom, $time);
                end
            end
            default: ; // K_GAP: nothing
            endcase
        end
    endtask

    always @(posedge clk_sys) begin
        cpu_ce <= 1'b0;
        if (!run) begin
            mc_cnt <= 0;
        end else if (!done) begin
            if (wram_rdy == 1'b0) cur_saw_rdy_low <= 1'b1;
            op_clks = op_clks + 1;                 // #111: clk_sys spent on this cycle
            if (mc_cnt == CYC) begin
                if (wait_n) begin
                    // this cycle completes: CPU latches data and advances
                    cpu_ce <= 1'b1;
                    mc_cnt <= 0;
                    stall_len <= 0;
                    // #111: bucket the just-finished cycle's duration
                    case (cur_kind)
                    K_WWR: begin wr_sum = wr_sum + op_clks; wr_n = wr_n + 1;
                                 if (op_clks > wr_max) wr_max = op_clks; end
                    K_WRD: begin rd_sum = rd_sum + op_clks; rd_n = rd_n + 1;
                                 if (op_clks > rd_max) rd_max = op_clks; end
                    K_ROM: begin rm_sum = rm_sum + op_clks; rm_n = rm_n + 1;
                                 if (op_clks > rm_max) rm_max = op_clks; end
                    default: ;
                    endcase
                    op_clks = 0;
                    check_completed;
                    if (op_ptr + 1 >= n_ops) begin
                        done <= 1'b1;
                    end else begin
                        op_ptr <= op_ptr + 1;
                        load_op(op_ptr + 1);
                    end
                end else begin
                    stall_len <= stall_len + 1;   // frozen on WAIT_N
                end
            end else begin
                mc_cnt <= mc_cnt + 1'b1;
            end
        end
    end

    // ---- run control --------------------------------------------------
    integer t;
    initial begin
        rstn = 0;
        build_stream;
        repeat (40) @(posedge clk_ram);
        rstn = 1;

        // SDRAM init
        t = 0;
        while (!mem_ready && t < 400000) begin @(posedge clk_ram); t = t + 1; end
        if (!mem_ready) begin $display("FAIL  sdram never became ready"); $finish; end

        // wram_rdy must be HIGH at idle after reset
        @(negedge clk_sys);
        if (!wram_rdy) begin
            $display("FAIL  wram_rdy low at idle after reset");
            rdy_bad = rdy_bad + 1;
        end

        // let the ROM copy finish
        t = 0;
        while (loading && t < 2000000) begin @(posedge clk_sys); t = t + 1; end
        if (loading) begin $display("FAIL  loader never left `loading`"); $finish; end
        $display("INFO  copy done: rom_ok=%b sdram_ok=%b  n_ops=%0d", rom_ok, sdram_ok, n_ops);

        // start the CPU engine on the first scripted cycle
        repeat (20) @(posedge clk_sys);
        @(negedge clk_sys);
        load_op(0);
        op_ptr = 0;
        run = 1;

        // wait for the engine to walk the whole stream
        t = 0;
        while (!done && t < 11_000_000) begin @(posedge clk_sys); t = t + 1; end

        repeat (50) @(posedge clk_sys);
        $display("============================================================");
        $display("RESULT WREL_LEGACY=%0d rd_checked=%0d rd_bad=%0d rom_checked=%0d rom_bad=%0d rdy_bad=%0d wr_done=%0d",
                 WREL_LEGACY, rd_checked, rd_bad, rom_checked, rom_bad, rdy_bad, wr_done);
        if (!failed && rd_bad == 0 && rom_bad == 0 && rdy_bad == 0
            && rd_checked > 0 && rom_checked > 0 && done)
            $display("PASS  work-RAM read-after-write coherent at real CPU cadence; ROM fetch unaffected; no W_REL jam");
        else
            $display("FAIL  see lines above%s", (!done) ? " (stream did not finish)" : "");
        dump111;
        $finish;
    end
endmodule
