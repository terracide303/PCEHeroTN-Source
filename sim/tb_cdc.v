// **The CPU-port handshake crosses clk_sys <-> clk_ram unsynchronised. This
//   bench confirms it bites.**  (ticket #71)
//
// tb_romload.v already instantiates rom_loader on clk_sys and pce_sdram_ctrl on
// clk_ram at the real 1:2 ratio, and passes 0/8192. It passes for two reasons
// that silicon does not give us:
//   * its two clocks start together at t=0 with ZERO phase offset, and
//   * Icarus has no setup/hold aperture -- a flop clocking a signal that is
//     changing at that instant still latches one clean, settled, old-or-new
//     value. Real flops go metastable and can resolve each bit either way.
//
// What this bench adds, and only this:
//   PHI  -- power-up phase offset (ps) on clk_ram's first edge. Unknown on
//           silicon; swept here across a full clk_ram period (11574 ps).
//   HAZ  -- the setup/hold APERTURE (ps) of the receiving flop. A crossing
//           signal that last changed within HAZ ps of the capture edge is
//           delivered with each bit resolved to old-or-new at random (seeded).
//           HAZ=0 -> a clean 1-FF resample (the control; must stay 0 mismatch).
//   +SYNC -- 2-FF synchroniser on `ram_busy` + a data-hold on `ram_dout_w`
//           (what ticket #72 adds in RTL). Shown to make the sweep go quiet.
//   margin instrumentation on the RAW nets: at every consumer clock edge, how
//           many ps since the signal it samples last changed. The minimum over
//           a run is the timing margin this unsynchronised capture actually has;
//           a synchroniser's job is to make it a whole clock period.
//
// One (PHI,HAZ,SEED) per invocation; sim/run_cdc.sh sweeps. Deliverable: a
// NAMED reproducible failure -- "PHI=p HAZ=h SEED=s -> <symptom>".
//
// Workshop/BENCH.md #1: the variable under test is the async crossing. It is
// driven the way hardware presents it -- relative clock phase unknown at
// power-up (swept over its whole range) and a receiver aperture (swept from 0).
// The metastable resolution is the standard behaviour of a flop that misses
// setup, not a convenience; HAZ=0 keeps the honest control in the same file.
`timescale 1ns/1ps

module tb_cdc;

`ifndef SIZE
    localparam SIZE = 8192;          // SHORT: the faults are in the first few KB
`endif
    localparam real T_RAM_HALF = 5.787;    // 86.4 MHz
    localparam real T_SYS_HALF = 11.574;   // 43.2 MHz

    // ---- swept parameters, one point per invocation --------------------------
    integer PHI_PS   = 0;            // clk_ram first-edge delay, picoseconds
    integer HAZ_PS   = 0;            // receiver setup/hold aperture, picoseconds
    integer SEED     = 1;            // metastable-resolution seed
    integer SETUP_PS = 500;          // "low margin" threshold for the report
    reg     USE_SYNC = 0;            // +SYNC : insert the missing synchroniser

    integer pa;
    initial begin
        pa = $value$plusargs("PHI=%d",   PHI_PS);
        pa = $value$plusargs("HAZ=%d",   HAZ_PS);
        pa = $value$plusargs("SEED=%d",  SEED);
        pa = $value$plusargs("SETUP=%d", SETUP_PS);
        if ($test$plusargs("SYNC")) USE_SYNC = 1;
        $display("CDC  PHI=%0dps  HAZ=%0dps  SEED=%0d  SYNC=%0d  SIZE=%0d",
                 PHI_PS, HAZ_PS, SEED, USE_SYNC, SIZE);
    end

    // ---- X-propagation seed (identical to tb_romload.v) ---------------------
    // sdram.sv: `ack` / `p2_ack` have no reset -> X forever -> p2_done never
    // true -> every access hangs. Real flops power up defined. Seeded here.
    initial begin
        ctrl.ram.ack    = 1'b0;
        ctrl.ram.p2_ack = 1'b0;
    end

    // ---- clocks: clk_sys from t=0, clk_ram delayed by PHI ------------------
    reg clk_sys = 0, clk_ram = 0, rstn = 0;
    initial forever #(T_SYS_HALF) clk_sys = ~clk_sys;
    initial begin
        #(PHI_PS/1000.0);                                   // power-up phase
        forever #(T_RAM_HALF) clk_ram = ~clk_ram;           // 1:2 ratio
    end

    // ---- dot phases -> sync (same intent as tb_romload.v) ------------------
`ifndef DOT_CLKRAM
    `define DOT_CLKRAM 12
`endif
    localparam integer DOT_CLKRAM = `DOT_CLKRAM;
    reg dh = 0, dl = 0; integer dot = 0;
    always @(posedge clk_ram) begin
        dot <= dot + 1;
        if (dot % DOT_CLKRAM == 0)                    begin dl <= 1; dh <= 0; end
        else if (dot % DOT_CLKRAM == DOT_CLKRAM/2)    begin dl <= 0; dh <= 1; end
    end

    // ---- nets -------------------------------------------------------------
    wire        mspi_sclk, mspi_cs, mspi_mosi, mspi_miso;
    wire        loading, rom_ok, sdram_ok, mem_ready;
    wire [7:0]  rom_do;    wire rom_rdy, rom_hit;
    reg  [21:0] rom_a = 0;  reg rom_rd = 0;

    // rom_clken : one cycle in six, as on hardware (tb_romload.v rationale)
`ifndef CLKEN_DIV
    `define CLKEN_DIV 6
`endif
    localparam CLKEN_DIV = `CLKEN_DIV;
    reg [3:0] cke_cnt = 0;
    wire rom_clken = (CLKEN_DIV == 1) ? 1'b1 : (cke_cnt == 0);
    always @(posedge clk_sys)
        cke_cnt <= (cke_cnt == CLKEN_DIV-1) ? 4'd0 : cke_cnt + 4'd1;

    // ---- VRAM-clear + VDC read stream on the chipset port -----------------
    reg         vdc_rd    = 0;
    reg  [16:0] vdc_addr  = 0;
    reg         vclr_done = 0;
    reg  [16:0] vclr_cnt  = 0;
    reg         vclr_we   = 0;
    reg  [16:0] vclr_addr = 0;
    always @(posedge clk_sys) if (!loading && vclr_done) vdc_rd <= 1'b1;
    always @(posedge clk_ram) if (!loading && vclr_done && (dot % DOT_CLKRAM == 0))
        vdc_addr <= vdc_addr + 17'd1;
`ifndef VCLR_DOTS
    `define VCLR_DOTS 2048
`endif
    always @(posedge clk_ram) if (!loading && !vclr_done) begin
        if (dot % DOT_CLKRAM == 0) begin
            vclr_we   <= 1'b1;
            vclr_addr <= vclr_cnt;
            vclr_cnt  <= vclr_cnt + 17'd1;
            if (vclr_cnt == `VCLR_DOTS-1) begin vclr_done <= 1'b1; vclr_we <= 1'b0; end
        end
    end
    wire        cs_we   = vclr_done ? 1'b0     : vclr_we;
    wire        cs_rd   = vclr_done ? vdc_rd   : 1'b0;
    wire [16:0] cs_addr = vclr_done ? vdc_addr : vclr_addr;

    // =====================================================================
    // THE CROSSING.  Seven wires, no synchroniser (pcehero_nano_top.v:601-605).
    //
    //   rom_loader (clk_sys) drives : ram_req  ram_addr[22:0] ram_din[7:0] ram_write
    //   pce_sdram_ctrl (clk_ram) drives : ram_busy  ram_dout_w[31:0] ram_dout[7:0]
    //
    // The RTL reads these raw async nets straight into flop D-inputs, with NO
    // storage in between (rom_loader.v `line_data <= ram_dout_w`, `if(!ram_busy)`;
    // pce_sdram_ctrl.v `if(ram_req...)`, `p2_addr <= ram_addr[...]`).
    //
    // Model: each delivered net EQUALS its raw source at all times -- adding a
    // resample flop would itself be a partial synchroniser and mask the bug --
    // EXCEPT for HAZ ps after any transition of the source, during which the net
    // is UNRESOLVED: each bit is delivered old-or-new at random (seeded). A
    // consumer clock edge that lands in that window captures the unresolved
    // value; one outside it captures the settled value. This is a flop's output
    // still slewing / metastable after a setup-violating launch -- the effect
    // Icarus's zero-delay `<=` omits -- with ZERO added latency.
    // =====================================================================
    wire [22:0] ram_addr_raw;  wire [7:0] ram_din_raw;
    wire        ram_req_raw,   ram_write_raw;
    wire        ram_busy_raw;  wire [31:0] ram_dout_w_raw;  wire [7:0] ram_dout_raw;

    real haz_ns; initial haz_ns = HAZ_PS / 1000.0;
    integer k;
    integer amb_c2s = 0, amb_s2c = 0;      // consumer edges inside a glitch window

    // last-transition timestamps + pre-transition shadows
    real t_busy = -1, t_dw = -1, t_do = -1;
    real t_req  = -1, t_addr = -1, t_din = -1, t_wr = -1;
    reg        g_busy=0, g_do=0, g_req=0, g_wr=0;
    reg [31:0] g_dw_active=0;               // per-bit glitch-active mask for dw
    reg [22:0] g_addr_active=0;
    reg [7:0]  g_din_active=0;
    reg        busy_pre=0, req_pre=0, wr_pre=0, busy_sh=0, req_sh=0, wr_sh=0;
    reg [7:0]  do_pre=0,  do_sh=0;
    reg [31:0] dw_pre=0,  dw_sh=0;
    reg [22:0] addr_pre=0, addr_sh=0;
    reg [7:0]  din_pre=0,  din_sh=0;
    reg [31:0] rnd_dw; reg [22:0] rnd_addr; reg [7:0] rnd_din, rnd_do; reg rnd_b, rnd_r, rnd_w;

    // clk_ram -> clk_sys sources
    always @(ram_busy_raw) begin
        busy_pre = busy_sh; busy_sh <= ram_busy_raw; t_busy = $realtime;
        rnd_b = $random(SEED); g_busy = 1'b1; #(haz_ns) g_busy = 1'b0;
    end
    always @(ram_dout_w_raw) begin
        dw_pre = dw_sh; dw_sh <= ram_dout_w_raw; t_dw = $realtime;
        rnd_dw = $random(SEED); g_dw_active = {32{1'b1}}; #(haz_ns) g_dw_active = 0;
    end
    always @(ram_dout_raw) begin
        do_pre = do_sh; do_sh <= ram_dout_raw; t_do = $realtime;
        rnd_do = $random(SEED); g_do = 1'b1; #(haz_ns) g_do = 1'b0;
    end
    // clk_sys -> clk_ram sources
    always @(ram_req_raw) begin
        req_pre = req_sh; req_sh <= ram_req_raw; t_req = $realtime;
        rnd_r = $random(SEED); g_req = 1'b1; #(haz_ns) g_req = 1'b0;
    end
    always @(ram_write_raw) begin
        wr_pre = wr_sh; wr_sh <= ram_write_raw; t_wr = $realtime;
        rnd_w = $random(SEED); g_wr = 1'b1; #(haz_ns) g_wr = 1'b0;
    end
    always @(ram_addr_raw) begin
        addr_pre = addr_sh; addr_sh <= ram_addr_raw; t_addr = $realtime;
        rnd_addr = $random(SEED); g_addr_active = {23{1'b1}}; #(haz_ns) g_addr_active = 0;
    end
    always @(ram_din_raw) begin
        din_pre = din_sh; din_sh <= ram_din_raw; t_din = $realtime;
        rnd_din = $random(SEED); g_din_active = {8{1'b1}}; #(haz_ns) g_din_active = 0;
    end

    // delivered nets: raw, or (during a glitch window) per-bit old-or-new
    wire        busy_g = (g_busy && HAZ_PS>0) ? (rnd_b ? ram_busy_raw : busy_pre) : ram_busy_raw;
    wire [7:0]  do_g;
    wire [31:0] dw_g;
    wire [22:0] addr_g;
    wire [7:0]  din_g;
    wire        req_g = (g_req && HAZ_PS>0) ? (rnd_r ? ram_req_raw : req_pre) : ram_req_raw;
    wire        wr_g  = (g_wr  && HAZ_PS>0) ? (rnd_w ? ram_write_raw : wr_pre) : ram_write_raw;
    genvar gi;
    generate
        for (gi = 0; gi < 32; gi = gi + 1)
            assign dw_g[gi] = (g_dw_active[gi] && HAZ_PS>0)
                            ? (rnd_dw[gi] ? ram_dout_w_raw[gi] : dw_pre[gi])
                            : ram_dout_w_raw[gi];
        for (gi = 0; gi < 23; gi = gi + 1)
            assign addr_g[gi] = (g_addr_active[gi] && HAZ_PS>0)
                            ? (rnd_addr[gi] ? ram_addr_raw[gi] : addr_pre[gi])
                            : ram_addr_raw[gi];
        for (gi = 0; gi < 8; gi = gi + 1) begin
            assign din_g[gi] = (g_din_active[gi] && HAZ_PS>0)
                            ? (rnd_din[gi] ? ram_din_raw[gi] : din_pre[gi])
                            : ram_din_raw[gi];
            assign do_g[gi]  = (g_do && HAZ_PS>0)
                            ? (rnd_do[gi] ? ram_dout_raw[gi] : do_pre[gi])
                            : ram_dout_raw[gi];
        end
    endgenerate

    always @(posedge clk_sys) if (g_busy || (|g_dw_active) || g_do) amb_c2s = amb_c2s + 1;
    always @(posedge clk_ram) if (g_req || g_wr || (|g_addr_active) || (|g_din_active)) amb_s2c = amb_s2c + 1;

    // ---- +SYNC : the fix ticket #72 will add ----------------------------
    // 2-FF synchroniser on busy into clk_sys (busy_m -> busy_ss). rom_loader
    // gates on busy_ss; ram_dout_w is captured into a hold register one stage
    // EARLIER, on busy_m falling -- so the word is settled for a full clk_sys
    // before rom_loader can act on !busy_ss. Reverse: 2-FF on req into clk_ram
    // (addr/din are held by rom_loader for the whole transaction).
    reg busy_m = 0, busy_m_d = 0, busy_ss = 0;
    reg [31:0] dw_hold = 32'hx;  reg [7:0] do_hold = 8'hx;
    always @(posedge clk_sys) begin
        busy_m    <= busy_g;
        busy_m_d  <= busy_m;
        busy_ss   <= busy_m_d;
        if (busy_m && !busy_m_d)         begin dw_hold <= 32'hx; do_hold <= 8'hx; end
        else if (!busy_m && busy_m_d)    begin dw_hold <= dw_g;  do_hold <= do_g;  end
    end
    reg req_m = 0, req_ss = 0;
    always @(posedge clk_ram) begin req_m <= req_g; req_ss <= req_m; end

    // ---- what each DUT actually sees ------------------------------------
    wire        rl_busy   = USE_SYNC ? busy_ss : busy_g;
    wire [31:0] rl_dw     = USE_SYNC ? dw_hold : dw_g;
    wire [7:0]  rl_do     = USE_SYNC ? do_hold : do_g;
    wire        ct_req    = USE_SYNC ? req_ss  : req_g;
    wire [22:0] ct_addr   = USE_SYNC ? ram_addr_raw : addr_g;
    wire [7:0]  ct_din    = USE_SYNC ? ram_din_raw  : din_g;
    wire        ct_wr     = USE_SYNC ? ram_write_raw : wr_g;

    // ---- DUTs -----------------------------------------------------------
    rom_loader #(.ROM_BYTES(SIZE[23:0])) dut (
        .clk(clk_sys), .rstn(rstn), .mem_ready(mem_ready),
        .mspi_sclk(mspi_sclk), .mspi_cs(mspi_cs),
        .mspi_mosi(mspi_mosi), .mspi_miso(mspi_miso),
        .ram_addr(ram_addr_raw), .ram_din(ram_din_raw), .ram_req(ram_req_raw),
        .ram_write(ram_write_raw),
        .ram_dout(rl_do), .ram_dout_w(rl_dw), .ram_busy(rl_busy),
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
        .ram_din16(16'd0), .ram_wword(1'b0),
        .video_dhclk(dh), .video_dlclk(dl),
        .ram_din(ct_din), .ram_req(ct_req), .ram_write(ct_wr),
        .ram_addr(ct_addr),
        .ram_dout(ram_dout_raw), .ram_dout_w(ram_dout_w_raw), .ram_busy(ram_busy_raw),
        .vram_din(16'd0), .vram_write(cs_we), .vram_rd(cs_rd),
        .vram_addr(cs_addr),
        .vram_dout(), .bus_rfsh_n(1'b1), .mem_ready(mem_ready), .cstate_out(),
        .O_sdram_clk(sdram_clk), .O_sdram_cke(sdram_cke),
        .O_sdram_cs_n(sdram_cs_n), .O_sdram_cas_n(sdram_cas_n),
        .O_sdram_ras_n(sdram_ras_n), .O_sdram_wen_n(sdram_wen_n),
        .O_sdram_addr(sdram_addr), .O_sdram_ba(sdram_ba),
        .O_sdram_dqm(sdram_dqm), .IO_sdram_dq(sdram_dq)
    );

    wire sdram_clk, sdram_cke, sdram_cs_n, sdram_cas_n, sdram_ras_n, sdram_wen_n;
    wire [10:0] sdram_addr; wire [1:0] sdram_ba; wire [3:0] sdram_dqm;
    wire [31:0] sdram_dq;

    sdram_model mem (
        .clk(clk_ram), .dq(sdram_dq), .addr(sdram_addr), .dqm(sdram_dqm),
        .ba(sdram_ba), .cs_n(sdram_cs_n), .ras_n(sdram_ras_n),
        .cas_n(sdram_cas_n), .we_n(sdram_wen_n)
    );
    flash_model flash (
        .sclk(mspi_sclk), .cs_n(mspi_cs), .mosi(mspi_mosi), .miso(mspi_miso)
    );

    // Bind the ctrl-driven wires to the raw aliases the RTL exposes on its
    // ports. pce_sdram_ctrl's ram_dout*/ram_busy are OUTPUTS; rom_loader's
    // ram_req/ram_addr/ram_din/ram_write are OUTPUTS. Icarus resolves the port
    // maps above onto ram_*_raw already; nothing else to drive here.

    // =====================================================================
    // MARGIN INSTRUMENTATION -- on the RAW nets. At every consumer clock edge,
    // ps since the sampled signal last changed. min over the run = the actual
    // timing margin of the unsynchronised capture.
    // =====================================================================
    real min_busy = 1e9, min_dw = 1e9, min_req = 1e9, min_addr = 1e9;
    real min_latch = 1e9;
    integer lo_busy = 0, lo_dw = 0, lo_req = 0, lo_addr = 0, n_latch = 0;
    localparam integer S_FETCH = 5, S_FETCHED = 6, S_WRITE = 2, S_WRDONE = 3;

    always @(posedge clk_sys) begin : MARG_SYS
        real g;
        if (t_busy >= 0) begin
            g = $realtime - t_busy;
            if (g < min_busy) min_busy = g;
            if (g*1000.0 < SETUP_PS) lo_busy = lo_busy + 1;
        end
        if (t_dw >= 0) begin
            g = $realtime - t_dw;
            if (g < min_dw) min_dw = g;
            if (g*1000.0 < SETUP_PS) lo_dw = lo_dw + 1;
        end
        if (dut.state == S_FETCHED && rl_busy === 1'b0 && t_dw >= 0) begin
            g = $realtime - t_dw;
            if (g < min_latch) min_latch = g;
            n_latch = n_latch + 1;
        end
    end
    always @(posedge clk_ram) begin : MARG_RAM
        real g;
        if (t_req >= 0) begin
            g = $realtime - t_req;
            if (g < min_req) min_req = g;
            if (g*1000.0 < SETUP_PS) lo_req = lo_req + 1;
        end
        if (t_addr >= 0) begin
            g = $realtime - t_addr;
            if (g < min_addr) min_addr = g;
            if (g*1000.0 < SETUP_PS) lo_addr = lo_addr + 1;
        end
    end

    // =====================================================================
    // STIMULUS + WATCHDOGS
    // =====================================================================
    reg [7:0] golden [0:SIZE-1];
    integer i, bad, shown, wd;
    initial $readmemh("sim/game.hex", golden);

    integer stuck;
    reg finished = 0;
    initial begin
        stuck = 0;
        forever begin
            @(posedge clk_sys);
            if (finished) stuck = 0;
            else if (dut.state == S_FETCH || dut.state == S_WRITE ||
                     dut.state == S_WRDONE) stuck = stuck + 1;
            else stuck = 0;
            if (stuck == 4000) begin
                $display("FAIL  FROZEN  PHI=%0d HAZ=%0d SEED=%0d : rom_loader state=%0d ctrl.cstate=%0d busy_raw=%b rl_busy=%b  t=%0.1fns",
                         PHI_PS, HAZ_PS, SEED, dut.state, ctrl.cstate,
                         ram_busy_raw, rl_busy, $realtime);
                report;
                $finish;
            end
        end
    end

    task report;
        begin
            $display("----------------------------------------------------------");
            $display("  PHI=%0dps HAZ=%0dps SEED=%0d SYNC=%0d", PHI_PS, HAZ_PS, SEED, USE_SYNC);
            $display("  aperture-hit deliveries : clk_ram->clk_sys %0d   clk_sys->clk_ram %0d", amb_c2s, amb_s2c);
            $display("  crossing margin (raw nets, min over run):");
            $display("    ram_busy   -> clk_sys : %7.3f ns   (<%0dps on %0d edges)", min_busy,  SETUP_PS, lo_busy);
            $display("    ram_dout_w -> clk_sys : %7.3f ns   (<%0dps on %0d edges)", min_dw,    SETUP_PS, lo_dw);
            $display("    ram_dout_w @ LATCH    : %7.3f ns   (%0d latch cycles)",    min_latch, n_latch);
            $display("    ram_req    -> clk_ram : %7.3f ns   (<%0dps on %0d edges)", min_req,   SETUP_PS, lo_req);
            $display("    ram_addr   -> clk_ram : %7.3f ns   (<%0dps on %0d edges)", min_addr,  SETUP_PS, lo_addr);
            $display("----------------------------------------------------------");
        end
    endtask

    initial begin
        repeat (20) @(posedge clk_sys);
        rstn = 1;

        i = 0;
        while (loading && i < 8_000_000) begin @(posedge clk_sys); i = i + 1; end
        if (loading) begin
            $display("FAIL  loader never finished  PHI=%0d HAZ=%0d SEED=%0d", PHI_PS, HAZ_PS, SEED);
            report; $finish;
        end
        $display("PASS  copy finished  (%0d clk_sys)  rom_ok=%b sdram_ok=%b", i, rom_ok, sdram_ok);

        i = 0;
        while (!vclr_done && i < 8_000_000) begin @(posedge clk_sys); i = i + 1; end
        if (!vclr_done) begin $display("FAIL  vram clear never finished"); report; $finish; end

        // read back through the CPU port, every 4th byte -> every fetch a cache
        // MISS -> a back-to-back stream of crossings, closest to the reset burst
        bad = 0; shown = 0;
        for (i = 0; i < SIZE; i = i + 4) begin
            @(posedge clk_sys);
            rom_a  <= i[21:0];
            rom_rd <= 1'b1;
            @(posedge clk_sys);
            wd = 0;
            while (!(rom_rdy && rom_hit)) begin
                @(posedge clk_sys); wd = wd + 1;
                if (wd > 6000) begin
                    $display("FAIL  FROZEN at read addr %06h  PHI=%0d HAZ=%0d SEED=%0d : state=%0d cstate=%0d",
                             i, PHI_PS, HAZ_PS, SEED, dut.state, ctrl.cstate);
                    report; $finish;
                end
            end
            if (rom_do !== golden[i]) begin
                bad = bad + 1;
                if (shown < 12) begin
                    $display("MISMATCH  addr %06h  got %02h  want %02h", i, rom_do, golden[i]);
                    shown = shown + 1;
                end
            end
        end
        rom_rd <= 1'b0;
        finished = 1;

        $display("==========================================================");
        $display("  RESULT  PHI=%0dps HAZ=%0dps SEED=%0d SYNC=%0d", PHI_PS, HAZ_PS, SEED, USE_SYNC);
        $display("  bytes checked : %0d   (stride 4, all misses)", SIZE/4);
        $display("  mismatches    : %0d", bad);
        $display("  %s", bad ? "FAIL -- corrupt ROM bytes delivered to the CPU"
                              : "PASS -- every byte read back");
        report;
        $finish;
    end
endmodule
