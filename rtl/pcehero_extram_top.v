//
// pcehero_extram_top.v - the external-VRAM build, tied off.
//
// Same purpose as pcehero_top.v: no video, no sound, no ROM, no controller.
// It answers one question -- does the external-VRAM tree compile for Gowin,
// and what does BSRAM drop to now that VRAM is out of block RAM?
//
// **VRAM is stubbed, not connected.** VRAM0_DI reads as zero. Wiring it to
// memory_ctrl is the next step and deserves its own build, so that a failure
// then is unambiguous. What this build proves is that the tree is sound and
// the block RAM is freed.
//
// Which tree: MiST's VDC and top (they have RAM_RD and external-RAM support)
// with MiSTer's CPU and PSG (already ported and fixed). See
// rtl/pce_top_extram.vhd's header for why that combination is safe.
//
// The anchor below exists for the same reason as in pcehero_top.v: outputs
// that go nowhere let synthesis delete the design, and a flattering
// utilisation number would be worthless. Every output is folded in.
//
// UNTESTED. No Gowin build has been run.
//

module pcehero_extram_top (
    input  wire       ex_clk_27m,
    output wire [5:0] led
);

wire clk_sys, clk_ram, pll_locked;

clocks clocks_inst (
    .clkin_27m (ex_clk_27m),
    .clk_sys   (clk_sys),
    .clk_ram   (clk_ram),
    .locked    (pll_locked)
);

// Held in reset until the PLL is up. COLD_RESET drives the sweep that clears
// VRAM and work RAM, so it must outlast 32K clocks.
reg [17:0] rst_cnt = 0;
always @(posedge clk_sys or negedge pll_locked) begin
    if (!pll_locked) rst_cnt <= 0;
    else if (!rst_cnt[17]) rst_cnt <= rst_cnt + 1'b1;
end
wire reset_n    = rst_cnt[17];
wire core_reset = ~reset_n;
wire cold_reset = ~reset_n;

// ---------------------------------------------------------------------------
wire o_rom_rd;
wire [21:0] o_rom_a;
wire o_rom_clken;
wire [10:0] o_brm_a;
wire [7:0] o_brm_di;
wire o_brm_we;
wire [15:0] o_vram0_a;
wire [15:0] o_vram0_do;
wire o_vram0_rd;
wire o_vram0_we;
wire [15:0] o_vram1_a;
wire [15:0] o_vram1_do;
wire o_vram1_rd;
wire o_vram1_we;
wire o_gg_avail;
wire [1:0] o_joy_out;
wire [21:0] o_ext_ram_a;
wire [7:0] o_ext_ram_do;
wire o_ext_ram_ce;
wire o_ext_ram_rd;
wire o_ext_ram_wr;
wire [16:0] o_adram_a;
wire [3:0] o_adram_di;
wire o_adram_we;
wire o_adram_rd;
wire [95:0] o_cd_comm;
wire o_cd_comm_send;
wire [79:0] o_cd_dout;
wire o_cd_dout_send;
wire o_cd_reset;
wire o_cd_data_end;
wire o_cd_fifo_halffull;
wire [15:0] o_cdda_sl;
wire [15:0] o_cdda_sr;
wire [15:0] o_adpcm_s;
wire [15:0] o_psg_sl;
wire [15:0] o_psg_sr;
wire [1:0] o_video_dcc;
wire [2:0] o_video_r;
wire [2:0] o_video_g;
wire [2:0] o_video_b;
wire o_video_bw;
wire o_video_ce;
wire o_video_ce_fs;
wire o_video_vs;
wire o_video_hs;
wire o_video_hbl;
wire o_video_vbl;

pce_top pce (
.RESET            (core_reset),
    .COLD_RESET       (cold_reset),
    .CLK              (clk_sys),
    .ROM_RD           (o_rom_rd),
    .ROM_RDY          (1'b1),
    .ROM_A            (o_rom_a),
    .ROM_DO           (8'd0),
    .ROM_SZ           (8'd0),
    .ROM_POP          (1'd0),
    .ROM_CLKEN        (o_rom_clken),
    .BRM_A            (o_brm_a),
    .BRM_DI           (o_brm_di),
    .BRM_DO           (8'd0),
    .BRM_WE           (o_brm_we),
    .VRAM0_A          (o_vram0_a),
    .VRAM0_DO         (o_vram0_do),
    .VRAM0_RD         (o_vram0_rd),
    .VRAM0_WE         (o_vram0_we),
    .VRAM0_DI         (16'd0),
    .VRAM1_A          (o_vram1_a),
    .VRAM1_DO         (o_vram1_do),
    .VRAM1_RD         (o_vram1_rd),
    .VRAM1_WE         (o_vram1_we),
    .VRAM1_DI         (16'd0),
    .GG_EN            (1'd0),
    .GG_CODE          (129'd0),
    .GG_RESET         (1'd0),
    .GG_AVAIL         (o_gg_avail),
    .SP64             (1'd0),
    .SGX              (1'd0),
    .JOY_OUT          (o_joy_out),
    .JOY_IN           (4'b1111),
    .CD_EN            (1'd0),
    .EXT_RAM_A        (o_ext_ram_a),
    .EXT_RAM_DO       (o_ext_ram_do),
    .EXT_RAM_DI       (8'd0),
    .EXT_RAM_CE       (o_ext_ram_ce),
    .EXT_RAM_RD       (o_ext_ram_rd),
    .EXT_RAM_WR       (o_ext_ram_wr),
    .AC_EN            (1'd0),
    .ADRAM_A          (o_adram_a),
    .ADRAM_DI         (o_adram_di),
    .ADRAM_DO         (4'd0),
    .ADRAM_WE         (o_adram_we),
    .ADRAM_RD         (o_adram_rd),
    .CD_STAT          (8'd0),
    .CD_MSG           (8'd0),
    .CD_STAT_GET      (1'd0),
    .CD_COMM          (o_cd_comm),
    .CD_COMM_SEND     (o_cd_comm_send),
    .CD_DOUT_REQ      (1'd0),
    .CD_DOUT          (o_cd_dout),
    .CD_DOUT_SEND     (o_cd_dout_send),
    .CD_REGION        (1'd0),
    .CD_RESET         (o_cd_reset),
    .CD_DATA          (8'd0),
    .CD_WR            (1'd0),
    .CD_DATA_END      (o_cd_data_end),
    .CD_DM            (1'd0),
    .CD_FIFO_HALFFULL (o_cd_fifo_halffull),
    .CDDA_SL          (o_cdda_sl),
    .CDDA_SR          (o_cdda_sr),
    .ADPCM_S          (o_adpcm_s),
    .PSG_SL           (o_psg_sl),
    .PSG_SR           (o_psg_sr),
    .BG_EN            (1'b1),
    .SPR_EN           (1'b1),
    .GRID_EN          (2'd0),
    .CPU_PAUSE_EN     (1'd0),
    .BORDER_EN        (1'd0),
    .ReducedVBL       (1'd0),
    .VIDEO_DCC        (o_video_dcc),
    .VIDEO_R          (o_video_r),
    .VIDEO_G          (o_video_g),
    .VIDEO_B          (o_video_b),
    .VIDEO_BW         (o_video_bw),
    .VIDEO_CE         (o_video_ce),
    .VIDEO_CE_FS      (o_video_ce_fs),
    .VIDEO_VS         (o_video_vs),
    .VIDEO_HS         (o_video_hs),
    .VIDEO_HBL        (o_video_hbl),
    .VIDEO_VBL        (o_video_vbl)
);

// ---------------------------------------------------------------------------
// Anchor -- see the header.
reg [7:0] anchor = 0;
always @(posedge clk_sys) begin
    anchor <= anchor
            ^ {7'd0, o_rom_rd}
            ^ o_rom_a[7:0]
            ^ o_rom_a[15:8]
            ^ {2'd0, o_rom_a[21:16]}
            ^ {7'd0, o_rom_clken}
            ^ o_brm_a[7:0]
            ^ {5'd0, o_brm_a[10:8]}
            ^ o_brm_di[7:0]
            ^ {7'd0, o_brm_we}
            ^ o_vram0_a[7:0]
            ^ o_vram0_a[15:8]
            ^ o_vram0_do[7:0]
            ^ o_vram0_do[15:8]
            ^ {7'd0, o_vram0_rd}
            ^ {7'd0, o_vram0_we}
            ^ o_vram1_a[7:0]
            ^ o_vram1_a[15:8]
            ^ o_vram1_do[7:0]
            ^ o_vram1_do[15:8]
            ^ {7'd0, o_vram1_rd}
            ^ {7'd0, o_vram1_we}
            ^ {7'd0, o_gg_avail}
            ^ {6'd0, o_joy_out[1:0]}
            ^ o_ext_ram_a[7:0]
            ^ o_ext_ram_a[15:8]
            ^ {2'd0, o_ext_ram_a[21:16]}
            ^ o_ext_ram_do[7:0]
            ^ {7'd0, o_ext_ram_ce}
            ^ {7'd0, o_ext_ram_rd}
            ^ {7'd0, o_ext_ram_wr}
            ^ o_adram_a[7:0]
            ^ o_adram_a[15:8]
            ^ {7'd0, o_adram_a[16:16]}
            ^ {4'd0, o_adram_di[3:0]}
            ^ {7'd0, o_adram_we}
            ^ {7'd0, o_adram_rd}
            ^ o_cd_comm[7:0]
            ^ o_cd_comm[15:8]
            ^ o_cd_comm[23:16]
            ^ o_cd_comm[31:24]
            ^ o_cd_comm[39:32]
            ^ o_cd_comm[47:40]
            ^ o_cd_comm[55:48]
            ^ o_cd_comm[63:56]
            ^ o_cd_comm[71:64]
            ^ o_cd_comm[79:72]
            ^ o_cd_comm[87:80]
            ^ o_cd_comm[95:88]
            ^ {7'd0, o_cd_comm_send}
            ^ o_cd_dout[7:0]
            ^ o_cd_dout[15:8]
            ^ o_cd_dout[23:16]
            ^ o_cd_dout[31:24]
            ^ o_cd_dout[39:32]
            ^ o_cd_dout[47:40]
            ^ o_cd_dout[55:48]
            ^ o_cd_dout[63:56]
            ^ o_cd_dout[71:64]
            ^ o_cd_dout[79:72]
            ^ {7'd0, o_cd_dout_send}
            ^ {7'd0, o_cd_reset}
            ^ {7'd0, o_cd_data_end}
            ^ {7'd0, o_cd_fifo_halffull}
            ^ o_cdda_sl[7:0]
            ^ o_cdda_sl[15:8]
            ^ o_cdda_sr[7:0]
            ^ o_cdda_sr[15:8]
            ^ o_adpcm_s[7:0]
            ^ o_adpcm_s[15:8]
            ^ o_psg_sl[7:0]
            ^ o_psg_sl[15:8]
            ^ o_psg_sr[7:0]
            ^ o_psg_sr[15:8]
            ^ {6'd0, o_video_dcc[1:0]}
            ^ {5'd0, o_video_r[2:0]}
            ^ {5'd0, o_video_g[2:0]}
            ^ {5'd0, o_video_b[2:0]}
            ^ {7'd0, o_video_bw}
            ^ {7'd0, o_video_ce}
            ^ {7'd0, o_video_ce_fs}
            ^ {7'd0, o_video_vs}
            ^ {7'd0, o_video_hs}
            ^ {7'd0, o_video_hbl}
            ^ {7'd0, o_video_vbl};
end

reg vs_d = 0, vs_seen = 0;
always @(posedge clk_sys) begin
    vs_d <= o_video_vs;
    if (o_video_vs && !vs_d) vs_seen <= 1'b1;
end

// active low.  0 PLL locked | 1 out of reset | 2 VDC running | 3-5 anchor
assign led[0] = ~pll_locked;
assign led[1] = ~reset_n;
assign led[2] = ~vs_seen;
assign led[3] = ~anchor[0];
assign led[4] = ~anchor[3];
assign led[5] = ~anchor[7];

endmodule
