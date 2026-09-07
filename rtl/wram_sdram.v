//
// wram_sdram.v - the CPU 8 KB work RAM, served from SDRAM.  (#103)
//
// WHY THIS EXISTS
// --------------
// pce_top_extram.vhd's USE_INTERNAL_RAM = 0 removes the four-block on-chip work
// RAM and routes every $F8-$FB (zero page + stack) access to EXT_RAM_* instead,
// tying RAM_DO to zero. PCEHeroTN never implemented the far side, so those
// reads returned 0, the stack was dead, and the CPU executed nonsense from its
// first JSR (that file's own header). #100 measured the prize: with those four
// blocks freed, VRAM_BRAM = 1 closes on the Tang Nano 20K (clk_sys 44.352 MHz,
// TNS 0, BSRAM 46/46). This module is the far side that makes USE_INTERNAL_RAM
// = 0 actually boot.
//
// HOW IT WORKS - it is the read-only ROM client's write-capable sibling
// -------------------------------------------------------------------
// rom_loader serves the CPU's ROM fetches off pce_sdram_ctrl's CPU port (p2)
// and stalls the HuC6280 through ROM_RDY -> WAIT_N while a fetch is in flight
// (rom_loader.v "WHY ROM_RDY IS THE EASY PART"). Work RAM is the same shape
// plus writes:
//
//   * one SDRAM access per CPU work-RAM cycle - a byte read or a byte write
//     (pce_sdram_ctrl's C_WR path already byte-masks via ram_addr[0]).
//   * the same stall: wram_rdy is ANDed into ROM_RDY at the top, so a work-RAM
//     access holds WAIT_N low exactly as a ROM cache miss does. HUC6280.vhd
//     samples WAIT_N at the end of the cycle and simply freezes the address /
//     data / RD_N / WR_N until it goes high, so latency here is free.
//   * wram_rdy is HIGH when idle and HIGH at reset - a low-at-reset ready
//     freezes the CPU before it can ask for anything (rom_loader.v's "fetching"
//     comment, the same trap).
//
// THE CPU PORT IS SHARED WITH rom_loader, SERIALLY, NOT ARBITRATED
// --------------------------------------------------------------
// The HuC6280 issues one memory cycle at a time and the region decode is
// exclusive: a work-RAM cycle has ROM_RD low, so rom_loader sits idle in S_RUN;
// a ROM cache miss stalls the CPU (rom_rdy low -> WAIT_N low), so no work-RAM
// cycle can start while one is outstanding. During `loading` the core is held
// in reset and issues nothing. So `active` is a static selector for the top's
// p2-port mux, never a real arbiter - the two masters are provably never live
// on the same cycle.
//
// ADDRESS MAP
// ----------
// ROM is bank 0 (<= 0x03FFFF), VRAM is bank 3 (pce_sdram_ctrl VRAM_BASE =
// 0x300000). Work RAM goes to bank 1, byte base 0x200000, an 8 KB window -
// its own bank, clear of both, and hammered continuously by the stack so it
// self-refreshes the way VRAM does (unlike the write-once ROM that decayed).
//
// GATE (#103): manuals N/A (our memory map); rung 2 = rom_loader's ROM client,
// diffed above; rung 3 = sim/tb_wram.v (real pce_sdram_ctrl + real sdram.sv +
// this module + rom_loader interleave) proving every byte written reads back,
// and sim/pce_tb.vhd's #84 golden staying clean. Then @build for timing with
// VRAM_BRAM = 1 + USE_INTERNAL_RAM = 0.
//
// #103 REOPENED 2026-09-07 -- built (#104, clocks_slow, clk_sys 42.1875) and it
// did NOT boot: static border, black active area, no tiles. Root cause: W_REL
// released on !(ext_rd | ext_wr), but the real HuC6280 holds CPU_MCYCLE (hence
// EXT_RAM_RD/WR) continuously across back-to-back work-RAM cycles -- zero-page
// opcode+operand, stack bursts, and RMW (INC $zp) which writes the SAME address
// twice in the same direction. The strobes never fell, the FSM jammed in W_REL:
// wram_rdy stuck high (CPU un-stalled, reading the previous byte), `active`
// stuck high with ram_req low -> pce_sdram_ctrl's p2 mux locked away from
// rom_loader -> next ROM miss deadlocked the CPU. rom_loader itself never hits
// this: it re-arms in S_RUN on a cache-tag compare, not on rom_rd deasserting.
//
// FIX: W_REL now releases on the `cpu_ce` pulse (HuC6280 CPU_CE, brought out of
// pce_top_extram.vhd as EXT_RAM_CPU_CE) -- the edge on which the CPU has latched
// CPU_DI and stepped to its next memory cycle. It fires once per completed cycle
// regardless of whether the strobes or the address change, so RMW re-arms too.
// Same clock domain (clk_sys), no CDC.
//
// UNTESTED ON HARDWARE since the fix. Re-build (#103 step 5) + re-flash owed.
//

module wram_sdram #(
    // Bank 1, byte address. bits[22:21] = 01 select the bank in
    // pce_sdram_ctrl / sdram.sv (same convention as ROM at 0 / VRAM at
    // 0x300000). 8 KB window -> ext_a[12:0].
    parameter [22:0] WRAM_BASE = 23'h200000,
    // TEST-ONLY. 1 restores the #103 pre-fix W_REL exit (release on the
    // EXT_RAM strobes dropping) so sim/tb_wram.v can reproduce the jam as a
    // negative control. MUST be 0 in every build -- pcehero_nano_top.v leaves
    // it defaulted.
    parameter        WREL_LEGACY = 0
) (
    input  wire        clk,          // clk_sys (43.2 MHz) - same as rom_loader
    input  wire        rstn,
    input  wire        loading,      // hold idle through the ROM copy
    input  wire        mem_ready,    // SDRAM init done
    input  wire        cpu_ce,       // HuC6280 CPU_CE (EXT_RAM_CPU_CE): one clk
                                     // pulse per completed CPU memory cycle.
                                     // W_REL releases on it - see the header.

    // CPU EXT_RAM interface, from pce_top_extram.vhd (USE_INTERNAL_RAM = 0).
    // ext_ce / ext_rd / ext_wr are LEVELS held for the whole memory cycle -
    // CPU_MCYCLE only advances on CPU_CE, which is gated by WAIT_N, so they
    // stay put for the entire stall.
    input  wire        ext_ce,       // EXT_RAM_CE  (EXT_RAM_SEL)
    input  wire        ext_rd,       // EXT_RAM_RD  (CPU_PRE_RD & sel)
    input  wire        ext_wr,       // EXT_RAM_WR  (CPU_PRE_WR & sel)
    input  wire [21:0] ext_a,        // EXT_RAM_A   (byte address in EXT space)
    input  wire [7:0]  ext_do,       // EXT_RAM_DO  (CPU write data)
    output reg  [7:0]  ext_di,       // EXT_RAM_DI  (read data back to the CPU)
    output wire        wram_rdy,     // AND into ROM_RDY / WAIT_N. HIGH when idle.

    // pce_sdram_ctrl CPU/ROM port (p2), muxed with rom_loader at the top.
    output reg  [22:0] ram_addr,
    output reg  [7:0]  ram_din,
    output reg         ram_req,
    output reg         ram_write,
    input  wire [7:0]  ram_dout,
    input  wire        ram_busy,

    output wire        active        // this FSM owns the CPU port (mux select)
);

    localparam [2:0] W_IDLE = 3'd0,
                     W_REQ  = 3'd1,   // request asserted, wait for accept
                     W_WAIT = 3'd2,   // accepted, wait for completion
                     W_REL  = 3'd3;   // done - hold until the CPU cycle ends

    reg [2:0] st;

    // A fresh work-RAM cycle wants service. ext_rd / ext_wr are mutually
    // exclusive (CPU_PRE_RD = WE_N & MCYCLE, CPU_PRE_WR = ~WE_N & MCYCLE).
    wire new_access = ext_ce & (ext_rd | ext_wr) & ~loading & mem_ready;

    assign active   = (st != W_IDLE);
    // Ready whenever we are NOT mid-service. HIGH in W_IDLE (incl. at reset)
    // and in W_REL (data already latched, CPU free to finish its cycle).
    assign wram_rdy = (st == W_IDLE) | (st == W_REL);

    always @(posedge clk or negedge rstn) begin
        if (!rstn) begin
            st        <= W_IDLE;
            ram_addr  <= 23'd0;
            ram_din   <= 8'd0;
            ram_req   <= 1'b0;
            ram_write <= 1'b0;
            ext_di    <= 8'hFF;      // open-bus-ish; don't-care until first read
        end else begin
            case (st)

            W_IDLE:
                if (new_access) begin
                    ram_addr  <= WRAM_BASE | {10'd0, ext_a[12:0]};
                    ram_din   <= ext_do;
                    ram_write <= ext_wr;     // 1 = write, 0 = read
                    ram_req   <= 1'b1;
                    st        <= W_REQ;
                end

            // Contract (pce_sdram_ctrl "ram_busy MEANS EXACTLY WHAT IT MEANT"):
            // assert ram_req -> busy rises (accepted); drop ram_req -> busy
            // falls (done, ram_dout valid). Same handshake rom_loader's
            // S_FETCH / S_FETCHED use.
            W_REQ:
                if (ram_busy) begin
                    ram_req <= 1'b0;
                    st      <= W_WAIT;
                end

            W_WAIT:
                if (!ram_busy) begin
                    if (!ram_write)
                        ext_di <= ram_dout;  // pce_sdram_ctrl already lane-
                                             // selected on ram_addr[1:0]
                    st <= W_REL;
                end

            // wram_rdy is high again here, so WAIT_N releases; on the next CPU
            // end-of-cycle check the HuC6280 latches CPU_DI (= ext_di on a
            // read) and pulses CPU_CE. Release on that pulse, NOT on ext_rd /
            // ext_wr falling: back-to-back work-RAM cycles (zero page, stack,
            // RMW) hold the strobes high continuously and would jam the FSM
            // here (#103). cpu_ce fires once per completed cycle regardless of
            // strobe/address, so a same-address RMW second access re-arms too.
            W_REL:
                if (WREL_LEGACY ? !(ext_rd | ext_wr) : cpu_ce)
                    st <= W_IDLE;

            default: st <= W_IDLE;

            endcase
        end
    end

endmodule
