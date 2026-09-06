// **The VDC on the chipset port, in simulation.** (#85, rung 3)
//
// Real `pce_sdram_ctrl` chipset port + real `source/nanomig/sdram.sv` + a
// DQM-enforcing SDRAM model, driven by a dot-cadenced VDC model that
// interleaves VDC read fetches and CPU-path VRAM writes -- the two clients of
// `o_vram0_*` on hardware -- against a ZERO-LATENCY shadow VRAM.
//
// The p2 (CPU/ROM) port is tied off: #85 is about the chipset port and the
// sync/access window only, and an idle p2 port is the worst case for the VDC
// (no CPU stealing slots -> the VDC's access must fit inside one dot on its
// own, or it is dropped).
//
// WHAT IT MEASURES
//   bad_rd     - VDC read returned != shadow           (must be 0 at 5.37/7.16)
//   bad_final  - a written word did not read back       (must be 0 at 5.37/7.16)
//   n_drop     - syncs where a VDC request was pending but the previous
//                access had not finished  => a dropped VDC slot
//   n_acc      - chipset accesses actually started
//   ratio      - n_acc / dots_with_request  (1.00 = every slot served,
//                ~0.50 = the documented "one access per two dots" at 10.74)
//
// DOT CLOCKS (clk_ram cycles per dot, per tb_romload.v:58-70):
//   5.37 MHz  -> DOT_CLKRAM 16   (slowest, most slack)
//   7.16 MHz  -> DOT_CLKRAM 12   (what R-Type II selects)
//   10.74 MHz -> DOT_CLKRAM  8   (does not fit the 9-clk cycle: degrades)
//
// SYNC_DELAY is forwarded into pce_sdram_ctrl (a parameter, default 3 since
// #86). The controller's sync source is video_ce; this bench drives it from
// the dot cadence, so controller edge == VDC edge (the #85 parity case).
//
// Build:  iverilog -g2012 -I rtl -o sim/vram.vvp \
//           -Ptb_vram.DOT_CLKRAM=12 -Ptb_vram.SYNC_DELAY=4 \
//           sim/tb_vram.v rtl/pce_sdram_ctrl.v source/nanomig/sdram.sv \
//           sim/sdram_model.v
`timescale 1ns/1ps

module tb_vram;

    // ---- overridable via -P ------------------------------------------------
    parameter integer DOT_CLKRAM = 12;   // 16 / 12 / 8
    parameter integer SYNC_DELAY = 4;
    parameter integer NDOTS      = 24000;// measured frame length, in dots
    parameter integer WR_EVERY   = 8;    // 1 CPU-path write every WR_EVERY dots
    parameter integer NWRITES    = 2000; // distinct VRAM words the frame writes
    parameter integer WARMUP     = 128;  // read-only dots before measuring --
                                         // stands in for the VRAM-clear pass
                                         // the top runs before releasing the VDC

    // ---- clocks: 43.2 / 86.4 MHz, 2:1 edge-aligned (as clocks.v) ----------
    reg clk_sys = 0, clk_ram = 0, rstn = 0;
    always #11.574 clk_sys = ~clk_sys;
    always #5.787  clk_ram = ~clk_ram;

    // ---- dot cadence generator (tb_romload.v style) ---------------------
    // A square wave at the dot clock; its rising edge (sampled on clk_sys as
    // `new_dot`) drives the VDC model. `dot_ce` is a 1-clk_ram pulse at each dot
    // boundary -- the controller's `video_ce`. On hardware VIDEO_CE is a clk_sys
    // pulse and clk_sys/clk_ram are PLL-edge-aligned, so the controller's 1-FF
    // sample of it is clean; this bench's two clocks are anti-aligned, so a
    // clk_sys-domain strobe here would fall between clk_ram edges. Presenting it
    // synchronous to clk_ram models the post-input-FF strobe faithfully.
    reg dl = 1; reg dot_ce = 0; integer dotc = 0;
    always @(posedge clk_ram) begin
        dotc   <= dotc + 1;
        dot_ce <= (dotc % DOT_CLKRAM == 0);
        if      (dotc % DOT_CLKRAM == 0)            dl <= 1;
        else if (dotc % DOT_CLKRAM == DOT_CLKRAM/2) dl <= 0;
    end

    // ---- unreset-register seed (see sim/README_VERILOG.md) ---------------
    initial begin
        dut.ram.ack    = 1'b0;
        dut.ram.p2_ack = 1'b0;
    end

    // ---- the VDC model: combinational for one dot, like huc6270 ----------
    // Updated once per dot in the clk_sys domain (the VDC runs on clk_sys and
    // the top registers o_vram0_* on clk_sys before the controller sees them).
    reg  [14:0] vdc_addr = 0;
    reg  [15:0] vdc_din  = 0;
    reg         vdc_we   = 0, vdc_rd = 0;

    reg  [15:0] shadow    [0:32767];  // zero-latency intent
    reg         written   [0:32767];  // a write was ISSUED for this word
    reg         committed [0:32767];  // that write has COMPLETED into SDRAM
                                      // (a read is only checkable once true --
                                      //  a read racing an in-flight write to the
                                      //  same word legitimately sees the old
                                      //  contents through the separate access)

    integer wr_ptr = 0;      // next write index into the walking set
    integer rd_ptr = 0;      // walks the already-written set for read-back
    integer dots_done = 0;
    reg     frame_active = 0, verify_active = 0;
    integer verify_ptr = 0;

    reg dl_d = 0;
    always @(posedge clk_sys) dl_d <= dl;
    wire new_dot = dl & ~dl_d;               // dot boundary, sampled on clk_sys

    integer i_init;
    initial for (i_init = 0; i_init < 32768; i_init = i_init + 1) begin
        written[i_init]   = 1'b0;
        committed[i_init] = 1'b0;
    end

    // walking addresses kept sparse so contention, not locality, is the test
    function [14:0] wr_addr_of;  input integer k; wr_addr_of = (k * 37) % 32768; endfunction
    function [15:0] wr_data_of;  input integer k; wr_data_of = (k * 37) ^ 16'hC3A5; endfunction

    always @(posedge clk_sys) begin
        if (!rstn) begin
            vdc_we <= 0; vdc_rd <= 0; vdc_addr <= 0; vdc_din <= 0;
        end else if (new_dot && frame_active) begin
            dots_done <= dots_done + 1;
            if ((dots_done >= WARMUP) && (dots_done % WR_EVERY == 3) && (wr_ptr < NWRITES)) begin
                // a CPU-path VRAM write
                vdc_we   <= 1'b1;
                vdc_rd   <= 1'b0;
                vdc_addr <= wr_addr_of(wr_ptr);
                vdc_din  <= wr_data_of(wr_ptr);
                shadow [wr_addr_of(wr_ptr)] <= wr_data_of(wr_ptr);  // zero-latency
                written[wr_addr_of(wr_ptr)] <= 1'b1;
                wr_ptr <= wr_ptr + 1;
            end else begin
                // a VDC read fetch -- of an address already written, so the
                // returned word is checkable
                vdc_we   <= 1'b0;
                vdc_rd   <= 1'b1;
                if (wr_ptr > 0) begin
                    vdc_addr <= wr_addr_of(rd_ptr % wr_ptr);
                    rd_ptr <= rd_ptr + 1;
                end else
                    vdc_addr <= 15'd0;
            end
        end else if (new_dot && verify_active) begin
            // read-back sweep of every written word, one per dot
            vdc_we <= 1'b0;
            vdc_rd <= 1'b1;
            vdc_addr <= verify_ptr[14:0];
        end
    end

    // ---- top's registered copies of the VDC outputs (pcehero_nano_top.v) -
    reg [14:0] vram_addr_r; reg [15:0] vram_din_r; reg vram_we_r, vram_rd_r;
    always @(posedge clk_sys) begin
        vram_addr_r <= vdc_addr;
        vram_din_r  <= vdc_din;
        vram_we_r   <= vdc_we;
        vram_rd_r   <= vdc_rd;
    end

    // ---- DUT ------------------------------------------------------------
    wire [15:0] vram_dout;
    wire        mem_ready;

    wire sdram_clk, sdram_cke, sdram_cs_n, sdram_cas_n, sdram_ras_n, sdram_wen_n;
    wire [10:0] sdram_addr; wire [1:0] sdram_ba; wire [3:0] sdram_dqm;
    wire [31:0] sdram_dq;

    pce_sdram_ctrl #(.SYNC_DELAY(SYNC_DELAY)) dut (
        .clk_27m (clk_sys), .clk_108m (clk_ram), .clk_sdram (clk_ram),
        .bus_reset_n (rstn),
        .ram_din16 (16'd0), .ram_wword (1'b0),
        // #24: sync source is now video_ce inside the controller. dot_ce is a
        // 1-clk_ram pulse per dot -- controller edge == VDC edge here (#85
        // parity). sync_tick_27m is left unconnected (top-only signal).
        .video_ce (dot_ce),

        // p2 / CPU port -- tied off
        .ram_din (8'd0), .ram_req (1'b0), .ram_write (1'b0), .ram_addr (23'd0),
        .ram_dout (), .ram_dout_w (), .ram_busy (),

        // chipset / VDC port
        .vram_din (vram_din_r), .vram_write (vram_we_r), .vram_rd (vram_rd_r),
        .vram_addr ({2'b00, vram_addr_r}), .vram_dout (vram_dout),

        .bus_rfsh_n (1'b1), .mem_ready (mem_ready),
        .cstate_out (), .dbg_sync (), .dbg_sdst (), .dbg_p2ack (),

        .O_sdram_clk (sdram_clk), .O_sdram_cke (sdram_cke),
        .O_sdram_cs_n (sdram_cs_n), .O_sdram_cas_n (sdram_cas_n),
        .O_sdram_ras_n (sdram_ras_n), .O_sdram_wen_n (sdram_wen_n),
        .O_sdram_addr (sdram_addr), .O_sdram_ba (sdram_ba),
        .O_sdram_dqm (sdram_dqm), .IO_sdram_dq (sdram_dq)
    );

`ifdef ETRON
    // Etron 64Mb model -- real tAC / tOH / CAS timing (docs/datasheets EM638325).
    // Cross-check only; the DQM-enforcing model above is the primary rig.
    sdr2mx32 mem (
        .Dq (sdram_dq), .Addr (sdram_addr), .Ba (sdram_ba), .Clk (clk_ram),
        .Cke (sdram_cke), .Cs_n (sdram_cs_n), .Ras_n (sdram_ras_n),
        .Cas_n (sdram_cas_n), .We_n (sdram_wen_n), .Dqm (sdram_dqm)
    );
`else
    sdram_model mem (
        .clk (clk_ram), .dq (sdram_dq), .addr (sdram_addr), .dqm (sdram_dqm),
        .ba (sdram_ba), .cs_n (sdram_cs_n), .ras_n (sdram_ras_n),
        .cas_n (sdram_cas_n), .we_n (sdram_wen_n)
    );
`endif

    // ---- snoop the chipset access (hierarchical, like tb_romload.v) ------
    // A new access is latched at a sync when ch_cs is low and a request stands.
    // If ch_cs is still high at a sync with a request standing, that dot's slot
    // is dropped.
    integer n_acc = 0, n_drop = 0, n_req_dots = 0;
    integer bad_rd = 0, bad_final = 0, checked_rd = 0;

    reg        rd_pending = 0, wr_pending = 0;
    reg [14:0] rd_pending_addr = 0, wr_pending_addr = 0;

    // request present on this sync (registered copies, one clk_sys behind vdc_*)
    wire req_now = (vram_rd_r | vram_we_r);

    // the snoop is FRAME-only: serve ratio / bad_rd are clean per-dot frame
    // metrics, and the verify sweep is scored solely by bad_final in the
    // sequence block below.
    wire measuring = (frame_active && dots_done >= WARMUP);

    always @(posedge clk_ram) begin
        if (rstn && dut.sync && measuring) begin
            if (req_now) begin
                n_req_dots <= n_req_dots + 1;
                if (dut.ch_cs && !dut.yield_next) begin
                    n_drop <= n_drop + 1;
                end else if (!dut.ch_cs) begin
                    n_acc <= n_acc + 1;
                    if (vram_we_r) begin
                        wr_pending      <= 1'b1;
                        wr_pending_addr <= vram_addr_r;
                    end else begin
                        rd_pending      <= 1'b1;
                        rd_pending_addr <= vram_addr_r;
                    end
                end
            end
        end
        // completion: vram_dout / ch_dout valid the cycle ch_done pulses
        if (rstn && dut.ch_done) begin
            if (wr_pending) begin
                wr_pending <= 1'b0;
                committed[wr_pending_addr] <= 1'b1;
            end
            if (rd_pending) begin
                rd_pending <= 1'b0;
                if (committed[rd_pending_addr]) begin
                    checked_rd <= checked_rd + 1;
                    if (dut.ch_dout !== shadow[rd_pending_addr]) begin
                        bad_rd <= bad_rd + 1;
                        if (bad_rd < 12)
                            $display("  BAD READ  vaddr %05h  got %04h  want %04h",
                                     rd_pending_addr, dut.ch_dout, shadow[rd_pending_addr]);
                    end
                end
            end
        end
    end

    // ---- sequence ------------------------------------------------------
    integer t;
    initial begin
        rstn = 0;
        repeat (40) @(posedge clk_ram);
        rstn = 1;

        // wait for sdram.sv init
        t = 0;
        while (!mem_ready && t < 200000) begin @(posedge clk_ram); t = t + 1; end
        if (!mem_ready) begin $display("FAIL  sdram never became ready"); $finish; end

        // a few dots of settle, then the measured frame
        repeat (4*DOT_CLKRAM) @(posedge clk_ram);
        frame_active = 1;
        @(negedge new_dot);
        while (dots_done < NDOTS) @(posedge clk_sys);
        frame_active = 0;

        // let the last access drain
        repeat (8*DOT_CLKRAM) @(posedge clk_ram);

        // ---- verify sweep: every written word, one read per dot ----------
        verify_active = 1;
        for (verify_ptr = 0; verify_ptr < 32768; verify_ptr = verify_ptr + 1) begin
            if (written[verify_ptr[14:0]]) begin
                @(posedge new_dot);
                // hold the read address for several dots, then sample -- the
                // chipset access completes well within one dot at every clock
                repeat (3*DOT_CLKRAM) @(posedge clk_ram);
                if (vram_dout !== shadow[verify_ptr[14:0]]) begin
                    bad_final = bad_final + 1;
                    if (bad_final < 12)
                        $display("  BAD FINAL vaddr %05h  got %04h  want %04h",
                                 verify_ptr[14:0], vram_dout, shadow[verify_ptr[14:0]]);
                end
            end
        end
        verify_active = 0;

        $display("============================================================");
        $display(" tb_vram  DOT_CLKRAM=%0d  SYNC_DELAY=%0d  NDOTS=%0d",
                 DOT_CLKRAM, SYNC_DELAY, NDOTS);
        $display("   writes issued   : %0d", wr_ptr);
        $display("   read checks     : %0d", checked_rd);
        $display("   chipset accesses: %0d", n_acc);
        $display("   request-dots    : %0d", n_req_dots);
        $display("   dropped slots   : %0d", n_drop);
        if (n_req_dots > 0)
            $display("   serve ratio     : %0d.%02d",
                     (100*n_acc)/n_req_dots / 100,
                     (100*n_acc)/n_req_dots % 100);
        $display("   bad_rd          : %0d", bad_rd);
        $display("   bad_final       : %0d", bad_final);
        $display("   RESULT          : %s",
                 (bad_rd == 0 && bad_final == 0) ? "PASS -- VRAM coherent"
                                                 : "FAIL -- VRAM incoherent");
        $display("============================================================");
        $finish;
    end

    // global watchdog
    initial begin
        #400_000_000;
        $display("FAIL  watchdog: sim did not finish (possible freeze)");
        $display("   dots_done=%0d n_acc=%0d n_drop=%0d", dots_done, n_acc, n_drop);
        $finish;
    end

endmodule
