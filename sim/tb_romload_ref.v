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
    // **memory_ctrl's ff_mem_seq is the one that matters HERE.** The comment
    // above describes sdram.sv's ack/p2_ack, which this bench does not use --
    // it runs memory_ctrl + sdram_model. The equivalent unreset flop is
    // memory_ctrl.v:286:
    //
    //     reg [1:0] ff_mem_seq;                        // no reset, no init
    //     always @(posedge clk_108m)
    //         ff_mem_seq <= { ff_mem_seq[0], (~ff_mem_seq[1]) };
    //
    // It starts 2'bxx and ~x is x, so it stays xx forever. FreeCounter and
    // RstSeq are both gated on `ff_mem_seq == 2'b00`, which is then X and never
    // true -- RstSeq never leaves 0, mem_ready never asserts, and the loader
    // sits in S_START for the entire run. MEASURED: the census showed RstSeq=0
    // at t=75ms where ~73ms should have reached 24.
    //
    // Seeded in the BENCH. memory_ctrl.v is .protected and is a hardware file;
    // on Gowin silicon this flop powers up defined and the ring runs normally.
    // MEASURED, in this order, each one hiding the next:
    //   ff_mem_seq = xx  -> RstSeq stuck at 0, mem_ready never asserts
    //   ff_sdr_seq = xxx -> chip select never goes low, cs_low=0 for the run
    //
    // ff_sdr_seq (memory_ctrl.v:259) has no reset and its case default is
    // `ff_sdr_seq <= ff_sdr_seq + 1`, so X matches default, stays X, and the
    // whole command generator never starts. SdrSta/SdrCmd/the DQM regs are
    // likewise undriven until it runs.
    //
    // Seeded to ZERO, not to a value chosen for convenience: a Gowin flop
    // powers up to 0, so this is what silicon actually starts from. SdrCmd = 0
    // is a mode-register-set with CS low, which is exactly what the real chip
    // sees at power-up and what the init sequence then overrides.
    initial begin
        ctrl.ff_mem_seq = 2'b00;
        ctrl.ff_sdr_seq = 3'b000;
        ctrl.SdrSta     = 3'b000;
        ctrl.SdrCmd     = 4'b0000;
        ctrl.SdrUdq     = 1'b0;
        ctrl.SdrLdq     = 1'b0;
        ctrl.SdrHUdq    = 1'b0;
        ctrl.SdrHLdq    = 1'b0;
    end

    reg clk_sys = 0, clk_ram = 0, rstn = 0;
    always #11.574 clk_sys = ~clk_sys;   // 43.2 MHz
    always #5.787  clk_ram = ~clk_ram;   // 86.4 MHz

    // the dot phases the controller recovers `sync` from
    // **THE REAL PHASE GENERATOR, not an approximation.**
    //
    // The previous bench invented dh/dl from a counter, which is why it reported
    // "loader never finished" where hardware disagrees: memory_ctrl keys on
    // specific phase corners and was being fed a shape that does not occur.
    //
    // pce_slots resets its 4-phase sequence on video_ce and advances every
    // PHASE_DIV=2 clocks otherwise, so a full cycle is 8 clk_sys ticks. At
    // 43.2 MHz that is 5.4 MHz -- the documented dot clock. Hence 1-in-8.
    // **CE_DIV: clk_sys cycles per VIDEO_CE. THE BENCH HAS ALWAYS FAKED THIS.**
    //
    // huc6260 divides clk_sys by 8, 6 or 4 for the 5.37, 7.16 and 10.74 MHz dot
    // clocks (VCE manual: CR divides 6fsc by 4 or 3). pce_slots RESTARTS its
    // four-phase counter on every VIDEO_CE, so with PHASE_DIV=2:
    //
    //     CE_DIV=8 -> all four phases occur
    //     CE_DIV=6 -> only phases 0,1,2  -- phase 3 never happens
    //     CE_DIV=4 -> only phases 0,1
    //
    // memory_ctrl needs phase 0 (0,1) to START an access and phase 2 (0,0) to
    // COMPLETE it. Both exist at 8 and 6, so the copy should still work at 6 --
    // but the SLOT RATE changes, and that is measurable here.
    //
    // Why it matters: hardware takes 2-5 SECONDS from borders to red fill, and
    // this bench copies the whole ROM in 182 ms. 10-25x, and it varies.
`ifndef CE_DIV
  `define CE_DIV 8
`endif
    localparam CE_DIV = `CE_DIV;
    reg [3:0] ce_cnt = 0;
    wire video_ce = (ce_cnt == 0);
    always @(posedge clk_sys)
        ce_cnt <= (ce_cnt == CE_DIV-1) ? 4'd0 : ce_cnt + 4'd1;

    // One pulse per scanline, modelling source/mist/huc6260.vhd's
    // LINE_CLOCKS = 2730 at clk_sys.
    reg [11:0] line_cnt = 0;
    wire line_start = (line_cnt == 0);
    always @(posedge clk_sys)
        line_cnt <= (line_cnt == 12'd2729) ? 12'd0 : line_cnt + 12'd1;

`ifndef RESYNC_LINE
  `define RESYNC_LINE 0
`endif
    wire dh, dl;
    pce_slots #(.RESYNC_PER_LINE(`RESYNC_LINE)) slots (
        .clk_sys(clk_sys), .reset(~rstn), .video_ce(video_ce),
        .line_start(line_start), .video_dhclk(dh), .video_dlclk(dl)
    );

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
    reg         vdc_rd   = 0;
    reg  [16:0] vdc_addr = 0;
    always @(posedge clk_sys) if (!loading) begin
        vdc_rd   <= 1'b1;
        vdc_addr <= vdc_addr + 17'd1;
    end

    wire sdram_clk, sdram_cke, sdram_cs_n, sdram_cas_n, sdram_ras_n, sdram_wen_n;
    wire [10:0] sdram_addr; wire [1:0] sdram_ba; wire [3:0] sdram_dqm;
    wire [31:0] sdram_dq;

    rom_loader #(.ROM_BYTES(SIZE[23:0])) dut (
        .clk(clk_sys), .rstn(rstn), .mem_ready(mem_ready),
        .mspi_sclk(mspi_sclk), .mspi_cs(mspi_cs),
        .mspi_mosi(mspi_mosi), .mspi_miso(mspi_miso),
        .ram_addr(ram_addr), .ram_din(ram_din), .ram_req(ram_req),
        .ram_write(ram_write), .ram_dout(ram_dout), .ram_dout_w(ram_dout_w),
        .ram_busy(ram_busy),
        // #31 round 21: rom_loader.v's own SD-write port, not this bench's
        // job -- tied inert (no SD in this testbench at all)
        .sdc_want_write(1'b0), .sdc_write_addr(23'd0), .sdc_write_din(8'd0), .sdc_write_ack(),
        .rom_a(rom_a), .rom_rd(rom_rd), .rom_clken(rom_clken), .cache_invalidate(1'b0),
        .rom_do(rom_do), .rom_rdy(rom_rdy), .rom_hit(rom_hit),
        .loading(loading), .rom_ok(rom_ok), .sdram_ok(sdram_ok)
    );

    // **THE VDP PORT, WHICH THIS BENCH HAS TIED OFF SINCE IT WAS WRITTEN.**
    //
    // docs/PHASE1.md component C. memory_ctrl serves the VDP port on
    // video_dlclk == 1 slots and the CPU port on dlclk == 0 (`SdrSta[1] <=
    // video_dlclk`), so the two never contend for the same slot -- but the VDP
    // READ LATCH is the one build 42 is arguing about and it has never been
    // simulated at all.
    //
    // Driven the way rtl/pcehero_rom_top.v drives it: registered address, data
    // and write enable, one word per four-phase memory cycle, stepped on the
    // falling edge of dlclk exactly as the top's VRAM clear does.
    reg  [15:0] vdp_din  = 0;
    reg  [14:0] vdp_addr = 0;
    reg         vdp_we   = 0;
    wire [15:0] vdp_dout;

    reg dl_d = 0;
    always @(posedge clk_sys) dl_d <= dl;
    wire dl_fell = dl_d && !dl;      // once per four-phase memory cycle

    // the refresh strobe memory_ctrl needs
    reg [7:0] rfsh_cnt = 0; reg rfsh_n = 1;
    always @(posedge clk_sys) begin
        rfsh_cnt <= rfsh_cnt + 1;
        rfsh_n   <= (rfsh_cnt[3:0] != 0);
    end

    // **memory_ctrl -- the controller the REFERENCE build actually uses.**
    //
    // Every simulation before this one ran pce_sdram_ctrl + sdram.sv, which is
    // the nano build. The configuration that runs on hardware, and the only one
    // that has ever put anything on screen, had never been simulated at all.
    //
    // bus_rfsh_n matters: memory_ctrl piggybacks SDRAM refresh on the Z80-style
    // refresh strobe, so a core that does not drive it never refreshes. Driven
    // here the way the reference top drives it.
    memory_ctrl ctrl (
        .clk_27m(clk_sys), .clk_108m(clk_ram), .bus_reset_n(rstn),
        .video_dhclk(dh), .video_dlclk(dl),
        .ram_din(ram_din), .ram_req(ram_req), .ram_write(ram_write),
        .ram_addr(ram_addr), .ram_dout(ram_dout), .ram_dout_w(ram_dout_w),
        .ram_busy(ram_busy),
        .vram_din(vdp_din), .vram_write(vdp_we), .vram_addr({2'b00, vdp_addr}),
        .vram_dout(vdp_dout), .bus_rfsh_n(rfsh_n), .mem_ready(mem_ready),
        .O_sdram_clk(sdram_clk), .O_sdram_cke(sdram_cke),
        .O_sdram_cs_n(sdram_cs_n), .O_sdram_cas_n(sdram_cas_n),
        .O_sdram_ras_n(sdram_ras_n), .O_sdram_wen_n(sdram_wen_n),
        .O_sdram_addr(sdram_addr), .O_sdram_ba(sdram_ba),
        .O_sdram_dqm(sdram_dqm), .IO_sdram_dq(sdram_dq)
    );



    // **ETRON'S OWN MODEL OF THE EXACT PART ON THE BOARD.**
    //
    // The Tang Nano 20K's SDRAM is an Etron EM638325GD (part named in
    // calint/tang-nano-20k--riscv--cache-sdram). sim/sdr2mx32.v is the
    // manufacturer's model, and docs/datasheets/EM638325_Rev-3.2.pdf is its
    // datasheet -- the rung-1 source this project did not have.
    //
    // **It matters because of tOH = 2500 ps.** The real part HOLDS data on the
    // bus for 2.5 ns after it is released. sim/sdram_model.v drops to high-Z
    // instantly at the clock edge, so a capture one cycle late reads `zz` there
    // and might read valid data on silicon. That difference is the entire
    // premise of build 41, so it gets checked against the manufacturer, not
    // against our own model.
`ifdef ETRON
    sdr2mx32 mem_e (
        .Dq(sdram_dq), .Addr(sdram_addr), .Ba(sdram_ba), .Clk(clk_ram),
        .Cke(sdram_cke), .Cs_n(sdram_cs_n), .Ras_n(sdram_ras_n),
        .Cas_n(sdram_cas_n), .We_n(sdram_wen_n), .Dqm(sdram_dqm)
    );
`else
    sdram_model mem (
        .clk(clk_ram), .dq(sdram_dq), .addr(sdram_addr), .dqm(sdram_dqm),
        .ba(sdram_ba), .cs_n(sdram_cs_n), .ras_n(sdram_ras_n),
        .cas_n(sdram_cas_n), .we_n(sdram_wen_n)
    );

`endif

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
    always @(posedge clk_ram) begin n_sync <= n_sync + 1;
    end

    // (the @200us/@1ms probe block lived here; it found the X-propagation
    //  above and is removed so the real assertion can run to completion)

    // Periodic census: WHEN does it stop, and holding what?

    // **A CENSUS, BECAUSE "loader never finished" IS A VERDICT, NOT A VALUE.**
    //
    // The previous failure said only that the copy did not complete. It did not
    // say whether the SDRAM ever came out of its init sequence, whether the
    // loader was waiting on flash or on memory, or how far the copy got -- so
    // the cause had to be guessed, and the guess (an invented dh/dl shape) was
    // wrong: wiring the real pce_slots changed nothing.
    //
    // memory_ctrl holds mem_ready low until RstSeq[4:3] == 2'b11, which is 24
    // steps of ~3.03 ms = ~73 ms after reset (memory_ctrl.v:80-92). Any report
    // that does not print RstSeq cannot tell "still initialising" from "stuck".
    // **COUNT WHAT REACHES THE CHIP.** The first seeded run copied the ROM and
    // the memory model logged ZERO writes and ZERO reads, which cannot both be
    // true. So count the commands at the pins, by type, rather than infer.
    integer n_act = 0, n_rd_cmd = 0, n_wr_cmd = 0, n_cs = 0;
    always @(posedge clk_ram) if (!sdram_cs_n) begin
        n_cs = n_cs + 1;
        case ({sdram_ras_n, sdram_cas_n, sdram_wen_n})
            3'b011: n_act    = n_act + 1;
            3'b101: n_rd_cmd = n_rd_cmd + 1;
            3'b100: n_wr_cmd = n_wr_cmd + 1;
        endcase
    end

    // **WHEN DOES DATA ARRIVE, AND WHEN DO WE GRAB IT?**
    //
    // With the read latches rewritten to the pad, the controller still captures
    // high-Z. So the capture is firing while the chip is not driving. Histogram
    // both events against ff_sdr_seq and the answer is a number, not a theory.
    integer drive_at [0:7];     // ff_sdr_seq when the model is driving data
    integer latch_at [0:7];     // ff_sdr_seq when the CPU read latch fires
    integer n_drive = 0, n_latch = 0, n_latch_live = 0, kk;
    initial for (kk = 0; kk < 8; kk = kk + 1) begin
        drive_at[kk] = 0; latch_at[kk] = 0;
    end
    always @(posedge clk_ram) begin
`ifndef ETRON
        if (mem.d1) begin
            drive_at[ctrl.ff_sdr_seq] = drive_at[ctrl.ff_sdr_seq] + 1;
            n_drive = n_drive + 1;
        end
`endif
        if ((ctrl.ff_sdr_seq_5 || ctrl.ff_sdr_seq_6) && ctrl.SdrSta_4) begin
            latch_at[ctrl.ff_sdr_seq] = latch_at[ctrl.ff_sdr_seq] + 1;
            n_latch = n_latch + 1;
            if (sdram_dq !== 32'bz) n_latch_live = n_latch_live + 1;
        end
    end

    // **DOES video_dlclk HOLD STILL ACROSS ONE TRANSACTION?**
    //
    // memory_ctrl samples video_dlclk at THREE different points of its own
    // sequence and assumes all three agree:
    //
    //   ff_sdr_seq 0 -> the ROW address   (cpu if dlclk==0, else vdp)
    //   ff_sdr_seq 1 -> SdrSta[1], the CPU/VDP DECISION
    //   ff_sdr_seq 2 -> the COLUMN address and the DQM byte lanes
    //
    // pce_slots restarts its phase counter on every VIDEO_CE. At CE_DIV=8 a
    // four-phase cycle fits exactly and dlclk is stable across that window. At
    // CE_DIV=6 the restart lands mid-sequence, so the three samples can
    // disagree -- and a transaction that decides "VDP" but latches a CPU row,
    // or vice versa, reads the wrong place.
    //
    // Counted, not asserted.
    integer n_txn = 0, n_split = 0;
    reg dl0, dl1, dl2;
    always @(posedge clk_ram) begin
        case (ctrl.ff_sdr_seq)
            3'd0: dl0 <= dl;
            3'd1: dl1 <= dl;
            3'd2: begin
                dl2 <= dl;
                n_txn = n_txn + 1;
                if (!(dl0 === dl1 && dl1 === dl)) n_split = n_split + 1;
            end
        endcase
    end

    // **HOW MANY TRANSACTIONS ARE VDP ONES AT ALL?**
    //
    // dlclk does NOT split across a transaction -- 0 of 837145 at CE_DIV=8 and
    // 0 of 555793 at CE_DIV=6 -- so the "three samples disagree" theory is dead.
    //
    // The next candidate is simpler: at CE_DIV=6 only phases 0,1,2 occur and
    // pce_slots emits dl = 1,0,0 for them, so dlclk is high in ONE phase of
    // three instead of two of four. If a VDP access is never issued, vram_dout
    // simply never updates and every read looks wrong.
    integer n_vdp = 0, n_cpu = 0, n_dl_hi = 0;
    always @(posedge clk_ram) begin
        if (ctrl.ff_sdr_seq == 3'd2) begin
            if (ctrl.SdrSta[1]) n_vdp = n_vdp + 1; else n_cpu = n_cpu + 1;
        end
        if (dl) n_dl_hi = n_dl_hi + 1;
    end

    // **WHERE DOES vram_addr CHANGE INSIDE A WRITE TRANSACTION?**
    // Row is latched at ff_sdr_seq 0, column at 2, SdrDat at 3. If vram_addr
    // differs between them, the data goes to the wrong row/column.
    integer n_vwr = 0, n_vskew = 0;
    reg [14:0] a_at0, a_at2;
    always @(posedge clk_ram) begin
        if (ctrl.ff_sdr_seq == 3'd0) a_at0 <= vdp_addr;
        if (ctrl.ff_sdr_seq == 3'd2) a_at2 <= vdp_addr;
        if (ctrl.ff_sdr_seq == 3'd3 && ctrl.SdrSta == 3'b111) begin
            n_vwr = n_vwr + 1;
            if (a_at0 !== a_at2 || a_at2 !== vdp_addr) n_vskew = n_vskew + 1;
        end
    end

    task report_split;
        begin
            $display("  dlclk across a transaction: %0d of %0d SPLIT  [CE_DIV=%0d]",
                     n_split, n_txn, CE_DIV);
            $display("  transactions: VDP=%0d  CPU=%0d   dlclk high for %0d clk_ram cycles",
                     n_vdp, n_cpu, n_dl_hi);
            $display("  VDP writes: %0d, of which vram_addr SKEWED across the transaction: %0d",
                     n_vwr, n_vskew);
        end
    endtask

    task report_phase;
        integer q;
        begin
            $display("  read latch fired %0d times, bus live on %0d of them",
                     n_latch, n_latch_live);
            for (q = 0; q < 8; q = q + 1)
                if (drive_at[q] || latch_at[q])
                    $display("    ff_sdr_seq=%0d   chip driving: %0d   we latch: %0d",
                             q, drive_at[q], latch_at[q]);
        end
    endtask

    // **FASTINIT: compress the 73 ms SDRAM init without skipping a command.**
    //
    // Etron's timing-checked model runs ~50x slower than sim/sdram_model.v, and
    // 73 ms of RstSeq init dominates every run. RstSeq steps when FreeCounter
    // wraps, so nudging FreeCounter forward shortens each step while leaving the
    // command SEQUENCE -- precharge, refresh, mode register set -- untouched and
    // in order.
    //
    // 255 ticks left per step, 4 clk_108m each, is ~11.8 us per step against
    // tRFC = 60 ns, so no interval is compressed below the part's spec.
    // Off by default: the faithful run is the default.
`ifdef FASTINIT
    always @(posedge clk_ram)
        if (ctrl.RstSeq < 5'd24 && ctrl.FreeCounter < 16'hFF00)
            ctrl.FreeCounter = 16'hFF00;
`endif

    integer ms;
    initial begin
        ms = 0;
        forever begin
            #1_000_000;   // 1 ms
            ms = ms + 1;
            if (ms <= 12 || ms % 25 == 0)
                $display("t=%0dms  mem_ready=%b RstSeq=%0d | loader st=%0d addr=%06h | ram_req=%b busy=%b sdram_seq=%0d | dh=%b dl=%b | flash_a=%06h",
                         ms, mem_ready, ctrl.RstSeq, dut.state, dut.hold_addr,
                         ram_req, ram_busy, ctrl.sdram_seq, dh, dl, flash.a);
            $fflush;   // piped output buffers 4 KB; without this the census is invisible until exit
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
        $display("PASS  copy finished after %0d cycles = %0d ms  [CE_DIV=%0d]",
                 i, i/43200, CE_DIV);

        // **DIRECT CHECK OF THE CHIP, BYPASSING THE CONTROLLER'S READ PATH.**
        //
        // memory_ctrl latches read data from its own output register SdrDat,
        // never from the IO_sdram_dq pad (memory_ctrl.v:124 is the only
        // reference to the pad, and it is a drive). Upstream MSXnano does the
        // identical thing (fpga/src/memory.v:52,424) and ships working Gowin
        // hardware, so silicon evidently resolves that read to the pad and
        // Icarus cannot. Every read-back through the controller is `zz` here
        // for that reason alone -- it says nothing about the write path.
        //
        // So look at what actually landed in the chip. The CPU mapping is
        // row = sdram_addr[12:2], bank = sdram_addr[22:21],
        // col = sdram_addr[20:13] (memory_ctrl.v:489-511), and the model keys
        // on {ba, row, col} -- so reproduce exactly that, and split the
        // mismatches BY BYTE LANE, because hardware says lane 3 is the
        // suspect: reset vector $1FFE is lane 2 (never wrong in 10 boots) and
        // $1FFF is lane 3 (wrong in 3 of 10).
`ifndef ETRON
        begin : DIRECT
            integer d_bad, d_shown, k; reg [31:0] w; reg [7:0] b;
            integer lane_bad [0:3];
            d_bad = 0; d_shown = 0;
            for (k = 0; k < 4; k = k + 1) lane_bad[k] = 0;
            for (i = 0; i < SIZE; i = i + 1) begin
                w = mem.mem[{i[22:21], i[12:2], i[20:13]}];
                case (i[1:0])
                    2'd0: b = w[ 7: 0];
                    2'd1: b = w[15: 8];
                    2'd2: b = w[23:16];
                    default: b = w[31:24];
                endcase
                if (b !== golden[i]) begin
                    d_bad = d_bad + 1;
                    lane_bad[i[1:0]] = lane_bad[i[1:0]] + 1;
                    if (d_shown < 8) begin
                        $display("IN-CHIP MISMATCH  addr %06h lane %0d  got %02h  want %02h",
                                 i, i[1:0], b, golden[i]);
                        d_shown = d_shown + 1;
                    end
                end
            end
            $display("==========================================================");
            $display("  IN-CHIP: %0d of %0d bytes wrong", d_bad, SIZE);
            $display("  by lane: L0=%0d  L1=%0d  L2=%0d  L3=%0d",
                     lane_bad[0], lane_bad[1], lane_bad[2], lane_bad[3]);
            $display("  reset vector: $1FFE (lane 2) and $1FFF (lane 3)");
            $display("==========================================================");
        end
`endif

        // read every byte back through the CPU port
        bad = 0; shown = 0;
        for (i = 0; i < SIZE; i = i + 1) begin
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

        // ---------------------------------------------------------------
        // **THE VDP PATH. Write a pattern through the VDP port, read it back.**
        //
        // This is what build 42 is asking about and no simulation has ever
        // covered it. Narrow latch vs wide latch, same test, same pattern.
        begin : VDP
            integer v, vbad; reg [15:0] want;
            vbad = 0;
            // **HOLD FOR A FIXED NUMBER OF CLOCKS, NOT FOR A dlclk EDGE.**
            //
            // The first version of this test stepped on the falling edge of
            // dlclk. That cadence CHANGES with CE_DIV -- which is the very
            // variable under test -- so a mis-timed test and a broken path
            // looked identical, and the CE_DIV=6 result had to be withdrawn.
            //
            // 64 clk_sys cycles is longer than any four-phase memory cycle at
            // any dot clock (8 cycles at PHASE_DIV=2), so the hold is
            // cadence-independent by construction.
            for (v = 0; v < 256; v = v + 1) begin
                @(posedge clk_sys);
                vdp_addr <= v[14:0];
                vdp_din  <= {v[7:0], ~v[7:0]};
                vdp_we   <= 1'b1;
                repeat (64) @(posedge clk_sys);
            end
            vdp_we <= 1'b0;
            repeat (64) @(posedge clk_sys);
            for (v = 0; v < 256; v = v + 1) begin
                @(posedge clk_sys);
                vdp_addr <= v[14:0];
                repeat (64) @(posedge clk_sys);
                want = {v[7:0], ~v[7:0]};
                if (vdp_dout !== want) begin
                    if (vbad < 6)
                        $display("VDP MISMATCH  addr %04h  got %04h  want %04h",
                                 v, vdp_dout, want);
                    vbad = vbad + 1;
                end
            end
            // **READ SIDE OR WRITE SIDE?** Look in the chip directly.
            // VDP mapping (memory_ctrl.v:493,512): row = vram_addr[10:0],
            // bank = 2'b11, col = {3'b111, vram_addr[15:11]}.
            begin : VDPCHIP
                integer q, cbad; reg [31:0] w2; reg [15:0] got;
                cbad = 0;
                for (q = 0; q < 256; q = q + 1) begin
                    w2  = mem.mem[{2'b11, q[10:0], 3'b111, 5'd0}];
                    got = w2[15:0];
                    if (got !== {q[7:0], ~q[7:0]}) begin
                        if (cbad < 4)
                            $display("VDP IN-CHIP  addr %04h  got %04h  want %04h",
                                     q, got, {q[7:0], ~q[7:0]});
                        cbad = cbad + 1;
                    end
                end
                $display("  VDP IN-CHIP: %0d of 256 words wrong", cbad);
            end
            $display("==========================================================");
            $display("  VDP PATH: %0d of 256 words wrong", vbad);
            $display("==========================================================");
        end

        $display("----------------------------------------------------------");
        $display("  bytes checked : %0d", SIZE);
        $display("  mismatches    : %0d", bad);
`ifndef ETRON
        $display("  sdram writes  : %0d   reads: %0d", mem.n_wr, mem.n_rd);
`endif
        $display("  at the pins   : cs_low=%0d activate=%0d read=%0d write=%0d",
                 n_cs, n_act, n_rd_cmd, n_wr_cmd);
        report_phase;
        report_split;
        $display("  %s", bad ? "FAIL" : "PASS -- every byte read back");
        $display("----------------------------------------------------------");
        $finish;
    end
endmodule
