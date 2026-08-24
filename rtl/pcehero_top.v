//
// pcehero_top.v - phase 0 step 6: the build that answers "does it fit?"
//
// Deliberately featureless. No video, no sound, no ROM, no controller, no
// companion link. It exists to get real utilisation and timing numbers out of
// the Gowin toolchain, which is the one question that can still say this
// project is not worth doing.
//
// Everything the core needs is tied off per docs/INTEGRATION.md.
//
// THE TRAP THIS FILE IS BUILT AROUND
// ----------------------------------
// If a design's outputs go nowhere, synthesis deletes the design. A "it fits
// in 12% of the chip!" result would then be perfectly true and completely
// meaningless.
//
// So every output of pce_top is folded into `anchor` below, which drives an
// LED. That gives the optimiser a reason to keep the video path, the CPU, the
// PSG, the VDC and the memories. It costs a handful of LUTs and it is the
// difference between a real number and a fiction.
//
// **Check the reported utilisation against the estimate in ../README.md
// (~792,000 bits of block RAM, roughly half the logic). If it comes back far
// smaller, the anchor is not doing its job -- do not celebrate it.**
//
// ROM_DO is tied low, so the CPU fetches zeros and executes nonsense. That is
// fine: the logic is all still there, which is what is being measured.
//
// UNTESTED. No Gowin build has been run.
//

module pcehero_top (
    input  wire       ex_clk_27m,
    output wire [5:0] led
);

// ---------------------------------------------------------------------------
wire clk_sys, clk_ram, pll_locked;

clocks clocks_inst (
    .clkin_27m (ex_clk_27m),
    .clk_sys   (clk_sys),
    .clk_ram   (clk_ram),
    .locked    (pll_locked)
);

// Hold the core in reset until the PLL is up, then release. COLD_RESET drives
// the CLR_A/CLR_WE sweep that clears VRAM and work RAM, so it must be a pulse
// long enough for that sweep to run -- 32K clocks. 2^17 is comfortably past.
reg [17:0] rst_cnt = 0;
always @(posedge clk_sys or negedge pll_locked) begin
    if (!pll_locked) rst_cnt <= 0;
    else if (!rst_cnt[17]) rst_cnt <= rst_cnt + 1'b1;
end

wire reset_n    = rst_cnt[17];
wire core_reset = ~reset_n;
wire cold_reset = ~reset_n;

// ---------------------------------------------------------------------------
// core outputs
wire        rom_rd, rom_clken;
wire [21:0] rom_a;
wire [10:0] brm_a;
wire [7:0]  brm_di;
wire        brm_we, gg_avail;
wire [1:0]  joy_out;
wire [21:0] cd_ram_a;
wire [7:0]  cd_ram_do;
wire        cd_ram_rd, cd_ram_wr;
wire [95:0] cd_comm;
wire        cd_comm_send;
wire [79:0] cd_dout;
wire        cd_dout_send, cd_data_end, cd_reset;
wire [15:0] cdda_sl, cdda_sr, adpcm_s, psg_sl, psg_sr;
wire [2:0]  video_r, video_g, video_b;
wire        video_bw, video_ce, video_ce_fs;
wire        video_vs, video_hs, video_hbl, video_vbl;

pce_top pce (
    .RESET        (core_reset),
    .COLD_RESET   (cold_reset),
    .CLK          (clk_sys),

    // ROM. Tied low: the CPU fetches zeros and runs nonsense, which does not
    // matter -- the logic being measured is all still present.
    .ROM_RD       (rom_rd),
    .ROM_RDY      (1'b1),
    .ROM_A        (rom_a),
    .ROM_DO       (8'h00),
    .ROM_SZ       (12'd0),
    .ROM_POP      (1'b0),          // Populous RAM is removed, see pce_top.vhd
    .ROM_CLKEN    (rom_clken),

    // Backup RAM: phase 2. Reads as zero for now.
    .BRM_A        (brm_a),
    .BRM_DI       (brm_di),
    .BRM_DO       (8'h00),
    .BRM_WE       (brm_we),

    // cheats -- LITE=1 removes the engine anyway
    .GG_EN        (1'b0),
    .GG_CODE      (129'd0),
    .GG_RESET     (1'b0),
    .GG_AVAIL     (gg_avail),

    .SP64         (1'b0),
    .SGX          (1'b0),          // MUST stay low: RAM is 8 KB now

    .JOY_OUT      (joy_out),
    .JOY_IN       (4'b1111),       // nothing pressed (active low)

    // CD-ROM: phase 3, all off
    .CD_EN        (1'b0),
    .CD_RAM_A     (cd_ram_a),
    .CD_RAM_DO    (cd_ram_do),
    .CD_RAM_DI    (8'h00),
    .CD_RAM_RD    (cd_ram_rd),
    .CD_RAM_WR    (cd_ram_wr),
    .AC_EN        (1'b0),
    .CD_STAT      (8'h00),
    .CD_MSG       (8'h00),
    .CD_STAT_GET  (1'b0),
    .CD_COMM      (cd_comm),
    .CD_COMM_SEND (cd_comm_send),
    .CD_DOUT_REQ  (1'b0),
    .CD_DOUT      (cd_dout),
    .CD_DOUT_SEND (cd_dout_send),
    .CD_REGION    (1'b0),
    .CD_RESET     (cd_reset),
    .CD_DATA      (8'h00),
    .CD_DATA_WR   (1'b0),
    .CD_AUDIO_WR  (1'b0),
    .CD_SUBCD_WR  (1'b0),
    .CD_DATA_END  (cd_data_end),
    .CD_DM        (1'b0),

    .CDDA_SL      (cdda_sl),
    .CDDA_SR      (cdda_sr),
    .ADPCM_S      (adpcm_s),
    .PSG_SL       (psg_sl),
    .PSG_SR       (psg_sr),

    // Debug layer enables. HIGH -- tied low these blank the picture, which
    // looks exactly like a core that does not work.
    .BG_EN        (1'b1),
    .SPR_EN       (1'b1),
    .GRID_EN      (2'b00),
    .CPU_PAUSE_EN (1'b0),

    .BORDER_EN    (1'b0),
    .ReducedVBL   (1'b0),
    .VIDEO_R      (video_r),
    .VIDEO_G      (video_g),
    .VIDEO_B      (video_b),
    .VIDEO_BW     (video_bw),
    .VIDEO_CE     (video_ce),
    .VIDEO_CE_FS  (video_ce_fs),
    .VIDEO_VS     (video_vs),
    .VIDEO_HS     (video_hs),
    .VIDEO_HBL    (video_hbl),
    .VIDEO_VBL    (video_vbl)
);

// ---------------------------------------------------------------------------
// The anchor. See the header: without this the optimiser is entitled to
// delete the entire core, and the utilisation report would be a fiction.
reg [7:0] anchor = 0;
always @(posedge clk_sys) begin
    anchor <= anchor
            ^ {5'd0, video_r} ^ {5'd0, video_g} ^ {5'd0, video_b}
            ^ {7'd0, video_bw} ^ {7'd0, video_ce} ^ {7'd0, video_ce_fs}
            ^ {7'd0, video_vs} ^ {7'd0, video_hs}
            ^ {7'd0, video_hbl} ^ {7'd0, video_vbl}
            ^ psg_sl[7:0]  ^ psg_sl[15:8]
            ^ psg_sr[7:0]  ^ psg_sr[15:8]
            ^ cdda_sl[7:0] ^ cdda_sr[7:0] ^ adpcm_s[7:0]
            ^ rom_a[7:0]   ^ rom_a[15:8]  ^ {2'd0, rom_a[21:16]}
            ^ {7'd0, rom_rd} ^ {7'd0, rom_clken}
            ^ brm_a[7:0]   ^ {5'd0, brm_a[10:8]} ^ brm_di
            ^ {7'd0, brm_we} ^ {7'd0, gg_avail}
            ^ {6'd0, joy_out}
            ^ cd_ram_a[7:0] ^ cd_ram_do ^ cd_comm[7:0] ^ cd_dout[7:0]
            ^ {4'd0, cd_ram_rd, cd_ram_wr, cd_comm_send, cd_dout_send}
            ^ {6'd0, cd_data_end, cd_reset};
end

// LEDs are active low. **led[0] is the pin FURTHEST from the USB-C connector**
// and led[5] the nearest, so counting from the USB-C end the index runs
// backwards. Established on CoreSwitch.
//   0  PLL locked          -- if dark, nothing else means anything
//   1  out of reset
//   2  the VDC is producing vertical sync: the core is alive and running
//   3..5  anchor bits, so the outputs cannot be optimised away
reg vs_d = 0;
reg vs_seen = 0;
always @(posedge clk_sys) begin
    vs_d <= video_vs;
    if (video_vs && !vs_d) vs_seen <= 1'b1;
end

assign led[0] = ~pll_locked;
assign led[1] = ~reset_n;
assign led[2] = ~vs_seen;
assign led[3] = ~anchor[0];
assign led[4] = ~anchor[3];
assign led[5] = ~anchor[7];

endmodule
