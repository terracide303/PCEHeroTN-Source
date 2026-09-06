// #94 -- the VDC READ-LATCH contract on the real chipset controller. (Icarus)
//
// tb_vram.v (#85) put the real `pce_sdram_ctrl` + real `sdram.sv` under a
// dot-cadenced VDC model and reported PASS -- but it scores the read at
// `ch_done` ("did the SDRAM return the right word for the address asked").
// The real huc6270 does NOT wait for `ch_done`: it latches whatever is on
// `RAM_DI` at a FIXED `DCK_CE` edge one dot after it presented the address
// (rtl/huc6270.vhd:733-744). If the access has not completed by then it
// latches the PREVIOUS access's word -- #91's `delta = 1`, which tb_vram.v
// cannot see and pce_tb91.vhd (real VDC, MODELLED controller) measured at
// 12.7 %.
//
// This bench closes that gap: real controller + real sdram.sv (as tb_vram.v),
// but the checker samples `vram_dout` at the huc6270 latch instant -- exactly
// one dot after the address was presented -- and compares THAT to the
// zero-latency shadow. It also drives the p2 / CPU-ROM port (tb_vram.v ties
// it off) so the `yield_next` arbitration that hands ~1-in-4 sync slots to
// the CPU during boot is in play.
//
// KNOBS (-P overridable) for cause attribution:
//   P2_BUSY   1 = CPU-ROM port issues read requests (yield_next active)
//             0 = p2 idle  (tb_vram.v parity)
//   REFR_OFF  1 = pin sdram.sv's refresh counter so refresh never steals a
//                 sync slot
//
// Build:
//   iverilog -g2012 -I rtl -o sim/vram91.vvp \
//     -Ptb_vram91.DOT_CLKRAM=12 -Ptb_vram91.SYNC_DELAY=3 -Ptb_vram91.P2_BUSY=1 \
//     sim/tb_vram91.v rtl/pce_sdram_ctrl.v source/nanomig/sdram.sv \
//     sim/sdram_model.v
`timescale 1ns/1ps

module tb_vram91;

    parameter integer DOT_CLKRAM = 12;   // 16 / 12 / 8  (7.16 MHz = 12)
    parameter integer SYNC_DELAY = 3;
    parameter integer NDOTS      = 24000;
    parameter integer WR_EVERY   = 8;
    parameter integer NWRITES    = 3000;
    parameter integer WARMUP     = 256;
    parameter integer P2_BUSY    = 1;
    parameter integer REFR_OFF   = 0;
    // #94 reconciliation knob: hold each read address for RD_HOLD consecutive
    // read slots before advancing. 1 = a distinct address every slot (default,
    // ~99.7 % stale). 8 mimics pce_tb91's boot window, where the real VDC's
    // fetch address advances only ~1-in-8 latches -> the rate should fall to
    // ~1/RD_HOLD, since only an address CHANGE turns a stale latch into a
    // wrong word.
    parameter integer RD_HOLD    = 1;

    // ---- clocks: 43.2 / 86.4 MHz, 2:1 (clocks.v) ------------------------
    reg clk_sys = 0, clk_ram = 0, rstn = 0;
    always #11.574 clk_sys = ~clk_sys;
    always #5.787  clk_ram = ~clk_ram;

    // ---- dot cadence (tb_vram.v style) --------------------------------
    reg dl = 1; reg dot_ce = 0; integer dotc = 0;
    always @(posedge clk_ram) begin
        dotc   <= dotc + 1;
        dot_ce <= (dotc % DOT_CLKRAM == 0);
        if      (dotc % DOT_CLKRAM == 0)            dl <= 1;
        else if (dotc % DOT_CLKRAM == DOT_CLKRAM/2) dl <= 0;
    end

    reg dl_d = 0;
    always @(posedge clk_sys) dl_d <= dl;
    wire new_dot = dl & ~dl_d;          // dot boundary, clk_sys domain

    integer dot_ix = 0;                 // 0..7 within a tile, for the histogram
    always @(posedge clk_sys) if (new_dot) dot_ix <= (dot_ix + 1) % 8;

    // ---- unreset-register seed --------------------------------------
    initial begin
        dut.ram.ack    = 1'b0;
        dut.ram.p2_ack = 1'b0;
    end

    // ---- zero-latency shadow ------------------------------------------
    reg  [15:0] shadow    [0:32767];
    reg         written   [0:32767];
    reg         committed [0:32767];
    integer i_init;
    initial for (i_init = 0; i_init < 32768; i_init = i_init + 1) begin
        written[i_init] = 1'b0; committed[i_init] = 1'b0; shadow[i_init] = 16'h0;
    end

    function [14:0] wr_addr_of; input integer k; wr_addr_of = (k * 37) % 32768; endfunction
    function [15:0] wr_data_of; input integer k; wr_data_of = ((k * 37) ^ 16'hC3A5); endfunction

    // ---- the VDC model ------------------------------------------------
    // Per dot: a CPU-path write, or a read of an already-written word. The
    // read address is presented for exactly this dot; the huc6270 latches
    // RAM_DI at the NEXT dot edge, so one dot later we sample vram_dout and
    // check it against the shadow for the address presented last dot.
    reg  [14:0] vdc_addr = 0;
    reg  [15:0] vdc_din  = 0;
    reg         vdc_we = 0, vdc_rd = 0;

    integer wr_ptr = 0, rd_ptr = 0, dots_done = 0;
    reg     frame_active = 0;

    // what was presented on the PREVIOUS dot (to be latched/checked now)
    reg        prev_rd_vld = 0;
    reg [14:0] prev_rd_addr = 0;
    reg [7:0]  prev_dot_ix  = 0;
    // and the one before that, for the delta=1 test
    reg        prev2_rd_vld = 0;
    reg [14:0] prev2_rd_addr = 0;

    integer n_latch = 0, n_mis = 0, n_delta1 = 0;
    // #94 reconciliation: split by whether the read address moved vs the
    // previous read-latch (same bucketing as pce_tb91's M91 RECON line).
    integer n_chg = 0, n_chg_mis = 0, n_same = 0, n_same_mis = 0;
    integer ph_chk [0:7];
    integer ph_mis [0:7];
    integer dh_init;
    initial for (dh_init = 0; dh_init < 8; dh_init = dh_init + 1) begin
        ph_chk[dh_init] = 0; ph_mis[dh_init] = 0;
    end
    integer first_mis_c = -1;
    reg [14:0] first_mis_want = 0;
    reg [15:0] first_mis_got = 0;

    always @(posedge clk_sys) begin
        if (!rstn) begin
            vdc_we <= 0; vdc_rd <= 0; vdc_addr <= 0; vdc_din <= 0;
            prev_rd_vld <= 0; prev2_rd_vld <= 0;
        end else if (new_dot) begin
            // ---- 1. huc6270 latch edge: check the read presented last dot
            if (prev_rd_vld && committed[prev_rd_addr]) begin
                n_latch = n_latch + 1;
                ph_chk[prev_dot_ix] = ph_chk[prev_dot_ix] + 1;
                if (prev2_rd_vld) begin
                    if (prev2_rd_addr !== prev_rd_addr) begin
                        n_chg = n_chg + 1;
                        if (vram_dout !== shadow[prev_rd_addr]) n_chg_mis = n_chg_mis + 1;
                    end else begin
                        n_same = n_same + 1;
                        if (vram_dout !== shadow[prev_rd_addr]) n_same_mis = n_same_mis + 1;
                    end
                end
                if (vram_dout !== shadow[prev_rd_addr]) begin
                    n_mis = n_mis + 1;
                    ph_mis[prev_dot_ix] = ph_mis[prev_dot_ix] + 1;
                    if (prev2_rd_vld && vram_dout === shadow[prev2_rd_addr]
                        && prev2_rd_addr !== prev_rd_addr)
                        n_delta1 = n_delta1 + 1;
                    if (first_mis_c < 0) begin
                        first_mis_c    = dots_done;
                        first_mis_want = prev_rd_addr;
                        first_mis_got  = vram_dout;
                    end
                end
            end

            // shift the presented-read history
            prev2_rd_vld  <= prev_rd_vld;
            prev2_rd_addr <= prev_rd_addr;

            // ---- 2. decide + present this dot's op.
            // huc6270 BG fetch schedule: BAT at dot 1, CG0 at dot 5, CG1 at
            // dot 7 of each 8-dot tile (rtl/huc6270.vhd:563-572). The other
            // dots are CPU/NOP -- no chipset read. A CPU-path VRAM write is
            // dropped onto an idle dot (dot 3) every WR_EVERY tiles.
            if (frame_active) begin
                dots_done <= dots_done + 1;
                if ((dots_done >= WARMUP) && (dot_ix == 3)
                     && ((dots_done/8) % WR_EVERY == 0) && (wr_ptr < NWRITES)) begin
                    vdc_we   <= 1'b1;  vdc_rd <= 1'b0;
                    vdc_addr <= wr_addr_of(wr_ptr);
                    vdc_din  <= wr_data_of(wr_ptr);
                    shadow [wr_addr_of(wr_ptr)] <= wr_data_of(wr_ptr);
                    written[wr_addr_of(wr_ptr)] <= 1'b1;
                    wr_ptr <= wr_ptr + 1;
                    prev_rd_vld <= 1'b0;
                end else if ((dot_ix == 1 || dot_ix == 5 || dot_ix == 7) && wr_ptr > 0) begin
                    vdc_we   <= 1'b0;  vdc_rd <= 1'b1;
                    vdc_addr <= wr_addr_of((rd_ptr / RD_HOLD) % wr_ptr);
                    rd_ptr <= rd_ptr + 1;
                    prev_rd_vld  <= 1'b1;
                    prev_rd_addr <= wr_addr_of((rd_ptr / RD_HOLD) % wr_ptr);
                    prev_dot_ix  <= dot_ix[2:0];
                end else begin
                    vdc_we <= 1'b0; vdc_rd <= 1'b0;
                    prev_rd_vld <= 1'b0;
                end
            end else begin
                prev_rd_vld <= 1'b0;
            end
        end
    end

    // ---- top's registered copies (pcehero_nano_top.v:637-642) -----------
    reg [14:0] vram_addr_r; reg [15:0] vram_din_r; reg vram_we_r, vram_rd_r;
    always @(posedge clk_sys) begin
        vram_addr_r <= vdc_addr;
        vram_din_r  <= vdc_din;
        vram_we_r   <= vdc_we;
        vram_rd_r   <= vdc_rd;
    end

    // ---- p2 / CPU-ROM port: periodic read requests ----------------------
    wire        p2_busy;
    reg  [22:0] p2_addr = 23'h001000;
    reg         p2_req  = 0;
    integer     p2_gap  = 0;
    always @(posedge clk_sys) begin
        if (!rstn) begin
            p2_req <= 0; p2_addr <= 23'h001000; p2_gap <= 0;
        end else if (P2_BUSY) begin
            if (!p2_req && !p2_busy) begin
                p2_gap <= p2_gap + 1;
                if (p2_gap >= 3) begin       // ~1 request per 4 clk_sys ->
                    p2_req  <= 1'b1;          // the boot "1 cache miss in 4"
                    p2_gap  <= 0;
                    p2_addr <= (p2_addr > 23'h07F000) ? 23'h001000 : p2_addr + 23'd4;
                end
            end else if (p2_req && p2_busy) begin
                p2_req <= 1'b0;               // handshake taken
            end
        end
    end

    // ---- DUT ----------------------------------------------------------
    wire [15:0] vram_dout;
    wire        mem_ready;
    wire sdram_clk, sdram_cke, sdram_cs_n, sdram_cas_n, sdram_ras_n, sdram_wen_n;
    wire [10:0] sdram_addr; wire [1:0] sdram_ba; wire [3:0] sdram_dqm;
    wire [31:0] sdram_dq;

    pce_sdram_ctrl #(.SYNC_DELAY(SYNC_DELAY)) dut (
        .clk_27m (clk_sys), .clk_108m (clk_ram), .clk_sdram (clk_ram),
        .bus_reset_n (rstn),
        .ram_din16 (16'd0), .ram_wword (1'b0),
        .video_ce (dot_ce),

        .ram_din (8'd0), .ram_req (p2_req), .ram_write (1'b0), .ram_addr (p2_addr),
        .ram_dout (), .ram_dout_w (), .ram_busy (p2_busy),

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

    always @(posedge clk_ram)
        if (REFR_OFF) dut.ram.refreshcnt <= 8'hFF;

    sdram_model mem (
        .clk (clk_ram), .dq (sdram_dq), .addr (sdram_addr), .dqm (sdram_dqm),
        .ba (sdram_ba), .cs_n (sdram_cs_n), .ras_n (sdram_ras_n),
        .cas_n (sdram_cas_n), .we_n (sdram_wen_n)
    );

    // ---- write completion into SDRAM (so a read is checkable) ----------
    reg        wr_pending = 0; reg [14:0] wr_pending_addr = 0;
    always @(posedge clk_ram) begin
        if (rstn && dut.sync && frame_active && dots_done >= WARMUP
            && !dut.ch_cs && vram_we_r) begin
            wr_pending <= 1'b1; wr_pending_addr <= vram_addr_r;
        end
        if (rstn && dut.ch_done && wr_pending) begin
            wr_pending <= 1'b0;
            committed[wr_pending_addr] <= 1'b1;
        end
    end

    // ---- sequence ---------------------------------------------------
    integer t;
    initial begin
        rstn = 0;
        repeat (40) @(posedge clk_ram);
        rstn = 1;
        t = 0;
        while (!mem_ready && t < 200000) begin @(posedge clk_ram); t = t + 1; end
        if (!mem_ready) begin $display("FAIL  sdram never became ready"); $finish; end
        repeat (4*DOT_CLKRAM) @(posedge clk_ram);
        frame_active = 1;
        @(negedge new_dot);
        while (dots_done < NDOTS) @(posedge clk_sys);
        frame_active = 0;
        repeat (8*DOT_CLKRAM) @(posedge clk_ram);

        $display("============================================================");
        $display(" tb_vram91  DOT_CLKRAM=%0d SYNC_DELAY=%0d P2_BUSY=%0d REFR_OFF=%0d",
                 DOT_CLKRAM, SYNC_DELAY, P2_BUSY, REFR_OFF);
        $display("   writes issued     : %0d", wr_ptr);
        $display("   read-latches      : %0d", n_latch);
        $display("   mismatches        : %0d", n_mis);
        $display("   ... == prev read  : %0d   (delta=1, the #91 signature)", n_delta1);
        if (n_chg + n_same > 0)
            $display("   RECON  addr_changed=%0d of_which_stale=%0d   addr_same=%0d of_which_stale=%0d  (RD_HOLD=%0d)",
                     n_chg, n_chg_mis, n_same, n_same_mis, RD_HOLD);
        else
            $display("   RECON  n/a -- sparse BG schedule, no adjacent-dot read pair; use the RD_HOLD sweep (rate = 1/RD_HOLD).  (RD_HOLD=%0d)", RD_HOLD);
        if (n_latch > 0)
            $display("   mismatch rate     : %0d.%02d %%",
                     (10000*n_mis)/n_latch / 100, (10000*n_mis)/n_latch % 100);
        $display("   first mismatch    : dot %0d  want $%04h  got $%04h",
                 first_mis_c, first_mis_want, first_mis_got);
        for (t = 0; t < 8; t = t + 1)
            $display("   phase %0d  checks %0d  mismatch %0d", t, ph_chk[t], ph_mis[t]);
        $display("   RESULT            : %s",
                 (n_mis == 0) ? "PASS -- every latch got its own word"
                              : "FAIL -- VDC latched a stale word");
        $display("============================================================");
        $finish;
    end

    initial begin
        #400_000_000;
        $display("FAIL  watchdog: sim did not finish  dots_done=%0d", dots_done);
        $finish;
    end

endmodule
