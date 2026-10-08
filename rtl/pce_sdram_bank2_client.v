//
// pce_sdram_bank2_client.v
//
// #112 implementation-order step 3 -- the adapter the bank_interleave_spec.md
// header (pce_sdram_bank2.v top) already named as owed: "every existing client
// (rom_loader, wram_sdram) was written against the 16-bit-word memory_ctrl/
// sdram.sv port and needs an adapter to sit on this engine -- exactly what
// pce_sdram_ctrl.v's p2 port already is for the old one." This IS that adapter.
//
// rom_loader.v and wram_sdram.v are UNTOUCHED by this ticket -- they still
// speak the exact byte-addressed ram_addr/ram_din/ram_req/ram_write/ram_busy/
// ram_dout[_w] contract pce_sdram_ctrl.v's CPU port already gave them
// (memory_ctrl.v's own contract, ported forward twice already: #72, #103).
// This module presents that SAME contract on one side and drives one of
// pce_sdram_bank2.v's two independent 32-bit client ports on the other --
// ONE instance per client (ROM gets its own, WRAM gets its own), so the two
// masters that used to be time-multiplexed onto pce_sdram_ctrl's single CPU
// port (pcehero_nano_top.v's old "muxed CPU/ROM port" comment -- the very
// queueing this ticket exists to remove) now each get an uncontended path to
// their own bank.
//
// SINGLE CLOCK DOMAIN, deliberately -- same trick pce_sdram_ctrl.v's own p2
// adapter already uses and documents ("#72: this FSM runs on clk_27m ...
// clk_27m <-> clk_108m, related 2:1 off one PLL, with p2_addr/din/ds/we held
// for the whole transaction and p2_ack 2-FF synchronised"). `clk` here is
// clk_sys, the same clock rom_loader/wram_sdram already run on; `b2_*` drives
// straight into pce_sdram_bank2.v's clk_ram-domain port combinationally, held
// stable for the whole transaction exactly as p2_addr/p2_din/p2_ds/p2_we
// already are today -- safe because clk_ram is phase-related to clk_sys off
// the one PLL, not a free-running independent clock. The ONE real crossing is
// `b2_ack`'s toggle coming back, which gets the same 3-FF synchroniser
// pce_sdram_ctrl.v uses for p2_ack (p2_ack_s1/s2/s3 -> p2_done_sys) plus the
// same P2_SETTLE-style settle wait before the returned data is trusted (that
// file's own C_RDS comment: "By this edge those clk_108m registers have been
// stable for the sync latency + SETTLE more").
//
// ADDRESS MAPPING -- no base arithmetic needed, just a bit slice. Every
// existing client's `ram_addr` is already bank-local in its low bits: ROM's
// SDRAM_BASE is 23'h000000 (rom_loader.v), and WRAM_BASE = 23'h200000 sets
// only bit 21 (wram_sdram.v) -- ABOVE the 19-bit window
// `pce_sdram_bank2.v`'s own per-bank sub-address actually needs. So
// `ram_addr[20:2]` is simultaneously: ROM's own word index from 0 (bit 21
// never set, ROM_BYTES = 256 KB fits in bits [17:2]), and WRAM's own word
// index from 0 (WRAM_BASE's bit 21 falls OUTSIDE bits [20:2], so it silently
// drops out and what is left is exactly `ext_a[12:2]` zero-extended) -- each
// client already owns a full, separate bank in pce_sdram_bank2.v, so neither
// needs the old shared linear address the base constants used to carve up.
//
// BYTE/WORD SHAPE -- DQM is active LOW here (0 = write this byte), the same
// polarity pce_sdram_ctrl.v's own p2_ds already uses and this module's own
// header states. Byte write: one-hot dqm from ram_addr[1:0], ram_din
// replicated to all 4 lanes (the unmasked lane picks it up). Word write
// (ram_wword, ROM's WORD_WRITE=1 path -- NOT exercised by the real build,
// which ships WORD_WRITE=0, but implemented for fidelity since rom_loader.v
// itself still supports it): two-lane dqm selected by ram_addr[1], ram_din16
// replicated to both halves. Read: dqm is don't-care (this module's own
// header: "ignored on reads"), always a full 32-bit-aligned word fetch --
// rom_loader already only ever reads 4-byte-aligned lines (S_FETCH), and
// wram_sdram's single-byte reads get the same full-word fetch with the byte
// picked out of it locally, exactly as pce_sdram_ctrl.v's p2 port already did
// for ROM's C_RDS byte select.
//
// #126: ONE-LINE READ CACHE, PARAMETERISED -- ON for WRAM, OFF for ROM.
//
// Every read already fetches a full 32-bit word and throws away 3 of the 4
// bytes -- the HuC6280 is 8-bit and mostly reads sequentially, so the next
// byte request is often still inside the word just fetched. Cache it (word
// address + data); a matching read serves straight from the cache, skipping
// b2_req and the whole SDRAM pipeline.
//
// **IT IS ONLY WORTH IT FOR WRAM, and that is measured, not assumed.**
// rom_loader.v ALREADY has exactly this cache of its own (`line_data`/
// `line_tag`/`line_valid`, and its S_RUN only issues a request at all when
// `!line_hit`) -- so by construction every request that reaches THIS module
// on the ROM port is already a line miss, i.e. a different word, i.e. a
// guaranteed miss here too. A control run proves it: with the cache removed
// and nothing else changed, sequential ROM fetch measures 8.00 clk_sys --
// IDENTICAL to 8.00 with it. That 8.00 was always rom_loader's own line
// cache, never this one. wram_sdram.v has no such cache (it reads single
// bytes straight through), which is why the same control shows the real
// WRAM win: 15.00 without, 8.25 with.
//
// So ENABLE_CACHE defaults to 0 and only the WRAM instance turns it on.
// For ROM this is not a tuning choice -- it is added logic and an added
// state path on the boot-critical ROM fetch for a measured zero benefit.
//
// Correctness when enabled: a write to the cached word invalidates it in
// A_IDLE, BEFORE the write's own round trip starts -- the client cannot
// issue its next request until ram_busy drops (this module's own protocol),
// so no read can ever slip in between a write and its invalidate. Writes
// themselves are completely unchanged -- always the full round trip, the
// cache never short-circuits a write.
//
// #127: WIDENED TO A SMALL DIRECT-MAPPED CACHE (1, 2 or 4 lines).
//
// Real game code doesn't only read sequentially -- it bounces between a
// handful of distinct addresses (a lookup table, a work buffer, back). #126's
// one-line cache loses everything on the first bounce back to the other
// address: line 2 evicts line 1, then the very next access is line 1 again,
// permanent 100% miss on an access pattern that a slightly bigger cache
// would mostly hit.
//
// CACHE_LINES selects the line count and MUST be 1, 2 or 4 (a power of two
// the fixed 2-bit index below can mask down to). CACHE_LINES=1 reproduces
// #126 bit for bit: the index is forced to 0 (IDX_MASK=0), so every access
// hits the same single line and the stored tag is the full word address --
// identical behaviour, identical logic shape, to the original one-line
// cache. This is the control this ticket's own bar requires: build
// CACHE_LINES=1 and CACHE_LINES=N from the SAME RTL with ONE parameter
// changed, so any measured difference is attributable to the line count and
// nothing else.
//
// Direct-mapped, not associative: index = word_addr[3:2] & (CACHE_LINES-1),
// tag = the full word address (ram_addr[20:2]), stored per line. Using the
// full address as the tag (rather than address-with-index-bits-stripped)
// costs a few extra flip-flops per line but means CACHE_LINES=1's tag
// compare is byte-for-byte what #126 already did -- no separate narrow-tag
// path to keep in sync with the wide one.
//
`default_nettype none

module pce_sdram_bank2_client #(
    // #126: 0 = no read cache (ROM -- rom_loader.v already has its own line
    // cache, measured zero benefit here; see header). 1 = cache on (WRAM --
    // measured 15.00 -> 8.25 clk_sys sequential read).
    parameter ENABLE_CACHE = 0,
    // #127: 1, 2 or 4 direct-mapped lines when ENABLE_CACHE=1. Default 1 =
    // #126's original one-line cache, unchanged.
    parameter CACHE_LINES  = 1,
    // #wideline: 0 (default) = this client's port shape is exactly what it
    // has always been. 1 = also read b2_dout2 (the engine's burst SECOND
    // word) at the same A_SETTLE point ram_dout_w already trusts b2_dout,
    // and present it on ram_dout_w2. ROM only -- WRAM's own instance leaves
    // this 0 and b2_dout2 tied off, see pcehero_nano_top.v.
    parameter WIDE_LINE = 0
) (
    input  wire        clk,          // clk_sys -- same as rom_loader/wram_sdram
    input  wire        rstn,

    // ---- byte-addressed CPU/ROM port, unchanged shape -------------------
    input  wire [15:0] ram_din16,    // ram_wword write: the assembled word
    input  wire        ram_wword,
    input  wire [7:0]  ram_din,
    input  wire        ram_req,
    input  wire        ram_write,
    input  wire [22:0] ram_addr,
    output reg  [7:0]  ram_dout,
    output reg  [31:0] ram_dout_w,
    // #wideline: the burst's second word, WIDE_LINE=1 only. Valid on the
    // same cycle ram_busy first drops after a fetch, exactly like
    // ram_dout_w -- both come from the same A_SETTLE point below.
    output reg  [31:0] ram_dout_w2,
    output reg         ram_busy,

    // ---- pce_sdram_bank2.v client port (rom_* or wram_*), toggle-style --
    output reg  [18:0] b2_addr,
    output reg  [31:0] b2_din,
    input  wire [31:0] b2_dout,
    input  wire [31:0] b2_dout2,   // #wideline: WIDE_LINE=1 only, tied off otherwise
    output reg  [3:0]  b2_dqm,
    output reg         b2_req,
    output reg         b2_we,
    input  wire        b2_ack
);

// #232: was 2 (== pce_sdram_ctrl.v's P2_SETTLE), now 0 -- 2 clk_sys off every
// ROM miss. clk_ram and clk_sys share one SDC clock group (pcehero.sdc:92,
// clk_sys = CLKDIV/2 of clk_ram), so b2_dout/b2_dout2 -> ram_dout_w/_w2 is an
// STA-timed synchronous path, not an async crossing. Data is valid by 2
// clk_ram edges after the ack toggles (b2_dout on the ack edge, b2_dout2 one
// edge later via latch3); with SETTLE 0 the capture edge is >= 7 clk_ram edges
// after it. Detail: docs/SDRAM_CL3.md "#232".
localparam [1:0] SETTLE = 2'd0;

localparam [1:0] A_IDLE   = 2'd0,
                 A_WAIT   = 2'd1,   // b2_req flipped, waiting for the matching ack
                 A_SETTLE = 2'd2,   // ack synchronised, let b2_dout settle
                 A_DONE   = 2'd3;   // data valid, ram_busy still high until ram_req drops

reg [1:0] state;
reg [1:0] byte_sel;
reg [1:0] settle_cnt;

// #127: N-line direct-mapped read cache -- see header. Arrays are always
// sized for 4 lines; CACHE_LINES<4 just means the upper entries are never
// indexed (IDX_MASK keeps `idx` inside 0..CACHE_LINES-1), so synthesis
// strips them for CACHE_LINES=1/2 same as it would any other dead register.
localparam [1:0] IDX_MASK = (CACHE_LINES == 4) ? 2'b11 :
                             (CACHE_LINES == 2) ? 2'b01 :
                                                   2'b00;  // CACHE_LINES==1

reg        cache_valid [0:3];
reg [18:0] cache_tag   [0:3];
reg [31:0] cache_data  [0:3];
reg [1:0]  fill_idx;    // idx latched at request time, used to fill/invalidate
integer    li;

// 3-FF synchroniser for b2_ack, same shape as pce_sdram_ctrl.v's
// p2_ack_s1/s2/s3 -> p2_done_sys.
reg ack_s1 = 1'b0, ack_s2 = 1'b0, ack_s3 = 1'b0;
always @(posedge clk or negedge rstn) begin
    if (!rstn) begin
        ack_s1 <= 1'b0; ack_s2 <= 1'b0; ack_s3 <= 1'b0;
    end else begin
        ack_s1 <= b2_ack;
        ack_s2 <= ack_s1;
        ack_s3 <= ack_s2;
    end
end
wire ack_done = (ack_s2 != ack_s3);

always @(posedge clk or negedge rstn) begin
    if (!rstn) begin
        state      <= A_IDLE;
        b2_addr    <= 19'd0;
        b2_din     <= 32'd0;
        b2_dqm     <= 4'hF;
        b2_req     <= 1'b0;
        b2_we      <= 1'b0;
        byte_sel   <= 2'd0;
        settle_cnt <= 2'd0;
        ram_busy   <= 1'b0;
        ram_dout   <= 8'd0;
        ram_dout_w <= 32'd0;
        ram_dout_w2 <= 32'd0;  // #wideline
        fill_idx   <= 2'd0;
        for (li = 0; li < 4; li = li + 1) cache_valid[li] <= 1'b0;
    end else begin
        case (state)

        A_IDLE:
            if (ram_req) begin
                ram_busy <= 1'b1;
                byte_sel <= ram_addr[1:0];
                if (ENABLE_CACHE && !ram_write &&
                    cache_valid[ram_addr[3:2] & IDX_MASK] &&
                    cache_tag[ram_addr[3:2] & IDX_MASK] == ram_addr[20:2]) begin
                    // #127: cache hit -- serve straight from the matching
                    // line's last-fetched word, no b2_req, no SDRAM round trip.
                    ram_dout_w <= cache_data[ram_addr[3:2] & IDX_MASK];
                    ram_dout   <= (ram_addr[1:0] == 2'd0) ? cache_data[ram_addr[3:2] & IDX_MASK][7:0]   :
                                  (ram_addr[1:0] == 2'd1) ? cache_data[ram_addr[3:2] & IDX_MASK][15:8]  :
                                  (ram_addr[1:0] == 2'd2) ? cache_data[ram_addr[3:2] & IDX_MASK][23:16] :
                                                             cache_data[ram_addr[3:2] & IDX_MASK][31:24];
                    state      <= A_DONE;
                end else begin
                    b2_addr  <= ram_addr[20:2];
                    b2_we    <= ram_write;
                    fill_idx <= ram_addr[3:2] & IDX_MASK;
                    if (ram_write) begin
                        // #127: a write to the cached word invalidates its
                        // line, BEFORE the write's own round trip starts --
                        // the client can't issue its next request until
                        // ram_busy drops, so no read can slip in ahead of
                        // this.
                        if (cache_valid[ram_addr[3:2] & IDX_MASK] &&
                            cache_tag[ram_addr[3:2] & IDX_MASK] == ram_addr[20:2])
                            cache_valid[ram_addr[3:2] & IDX_MASK] <= 1'b0;
                        if (ram_wword) begin
                            b2_dqm <= ram_addr[1] ? 4'b0011 : 4'b1100;
                            b2_din <= {ram_din16, ram_din16};
                        end else begin
                            b2_dqm <= (ram_addr[1:0] == 2'd0) ? 4'b1110 :
                                      (ram_addr[1:0] == 2'd1) ? 4'b1101 :
                                      (ram_addr[1:0] == 2'd2) ? 4'b1011 :
                                                                 4'b0111;
                            b2_din <= {4{ram_din}};
                        end
                    end else begin
                        b2_dqm <= 4'hF;      // don't-care on reads
                        b2_din <= 32'd0;
                    end
                    b2_req <= ~b2_req;
                    state  <= A_WAIT;
                end
            end

        A_WAIT:
            if (ack_done) begin
                settle_cnt <= 2'd0;
                state      <= A_SETTLE;
            end

        A_SETTLE:
            if (settle_cnt >= SETTLE) begin
                ram_dout_w <= b2_dout;
                // #wideline: same SETTLE point, same reasoning -- the engine's
                // burst second word is captured a fixed 1 clk_ram cycle after
                // the first (pce_sdram_bank2.v's own dqm_extend_r/latch3), well
                // inside this SETTLE margin (~10 clk_ram cycles). Only meaningful
                // when WIDE_LINE=1 (ROM); b2_dout2 is tied off for WRAM's instance.
                if (WIDE_LINE) ram_dout_w2 <= b2_dout2;
                ram_dout   <= (byte_sel == 2'd0) ? b2_dout[7:0]   :
                              (byte_sel == 2'd1) ? b2_dout[15:8]  :
                              (byte_sel == 2'd2) ? b2_dout[23:16] :
                                                    b2_dout[31:24];
                // #127: this was a real fetch (cache miss or a write) --
                // refill fill_idx's line on a read so the NEXT access that
                // maps to this same line (very likely, sequential CPU
                // access, or a return to the same address for CACHE_LINES>1)
                // hits.
                if (ENABLE_CACHE && !b2_we) begin
                    cache_valid[fill_idx] <= 1'b1;
                    cache_tag[fill_idx]   <= b2_addr;
                    cache_data[fill_idx]  <= b2_dout;
                end
                state      <= A_DONE;
            end else
                settle_cnt <= settle_cnt + 2'd1;

        A_DONE: begin
            ram_busy <= 1'b0;
            if (!ram_req) state <= A_IDLE;
        end

        default: state <= A_IDLE;

        endcase
    end
end

endmodule
