//
// memory_ctrl.v - PCEHeroTN's copy, from source/msxherotn/memory_ctrl.v
//
// MSXHeroTN's SDRAM controller, **proven at 54 MHz on this exact board**, with
// its VRAM port widened from 8-bit writes to 16-bit ones. That is the only
// difference the PC Engine needs.
//
// Why this controller rather than a new one: its two port shapes are already
// what the PC Engine wants, which is not a coincidence so much as luck.
//
//   vram_*  has NO busy signal. Slots are guaranteed by construction -- it
//           alternates strictly between CPU and VDP on video_dlclk
//           (SdrSta[1] <= video_dlclk). That is exactly what an unstallable
//           VRAM0_DI requires, and it is why phase 1.3 is wiring rather than
//           research.
//   ram_*   has ram_busy. The HuCard ROM's ROM_RD/ROM_RDY is a handshake, so
//           latency there is free.
//
// And MSXHeroTN's V9958 already fetches its VRAM from SDRAM through this port
// on this board, so a video chip reading VRAM out of SDRAM at fixed latency is
// not a novel risk here.
//
// THE THREE CHANGES
// -----------------
// The MSX writes VRAM a byte at a time; the PC Engine writes 16-bit words.
// Everything else -- initialisation, refresh, timing, the address mapping,
// the read path -- is untouched.
//
//   1. vram_din widened from [7:0] to [15:0].
//
//   2. The write data was replicated across all four byte lanes,
//      { vram_din, vram_din, vram_din, vram_din }, with DQM selecting which
//      one landed. Now the 16-bit word is replicated across the two halves.
//
//   3. The VDP-slot DQM picked one byte using vram_addr[16]. Both bytes of
//      the low half are now enabled, so a full word is written. DQM is active
//      high -- 0 means "write this byte" -- which is easy to read backwards.
//
// vram_addr keeps its 17-bit width so the port matches, but bit 16 is now
// unused: the PC Engine's VRAM is 32K words and [15:0] addresses words
// directly. The existing mapping puts VRAM in bank 3, row vram_addr[10:0],
// column { 3'b111, vram_addr[15:11] }.
//
// UNTESTED. No Gowin build has been run.
//


module memory_ctrl (
    input wire clk_27m,
	input wire clk_108m,
	input wire bus_reset_n,
	input wire video_dhclk,
	input wire video_dlclk,

	input wire [7:0] ram_din,
    input wire ram_req,
    input wire ram_write,
	input wire [22:0] ram_addr,
	input wire [15:0] vram_din,   // PCEHeroTN: was [7:0]. See the header.
	input wire vram_write,
	input wire [16:0] vram_addr,
    input wire bus_rfsh_n,
	
	output reg [7:0] ram_dout,

    //-- PCEHeroTN: the WHOLE 32-bit word behind ram_dout.
    //--
    //-- Every SDRAM read already returns 32 bits and this controller threw
    //-- three of the four bytes away. Torlus's FPGAPCE controller returns 64
    //-- bits per ROM read for exactly this reason -- one access feeds many CPU
    //-- bytes, which is why his CPU does not starve on ROM.
    //--
    //-- Handing the full word up lets rom_loader cache it. A 6502-family CPU
    //-- fetches almost entirely sequentially, so most reads then need no SDRAM
    //-- access at all.
    output reg [31:0] ram_dout_w,
	output reg [15:0] vram_dout,
    output reg ram_busy,

    //-- PCEHeroTN: SDRAM INITIALISATION DONE.
    //--
    //-- No CPU or VDP access is issued until RstSeq[4:3] == 2'b11 (see the
    //-- SdrSta selection below). Nothing exposed that, so a master could
    //-- happily transact into the void: the CPU sequencer handshakes ram_busy
    //-- without ever consulting RstSeq, so every write "succeeds" and none of
    //-- them reach the chip.
    //--
    //-- RstSeq steps every 65536 FreeCounter ticks, and FreeCounter advances
    //-- once per 4 clk_108m, so at 86.4 MHz that is 3.03 ms per step and
    //-- ~73 ms to reach 24. Any master that starts before then is writing to
    //-- nothing.
    output wire mem_ready,

    // Magic ports for SDRAM to be inferred
    output wire O_sdram_clk,
    output wire O_sdram_cke,
    output wire O_sdram_cs_n, // chip select
    output wire O_sdram_cas_n, // columns address select
    output wire O_sdram_ras_n, // row address select
    output wire O_sdram_wen_n, // write enable
    inout wire [31:0] IO_sdram_dq, // 32 bit bidirectional data bus
    output wire [10:0] O_sdram_addr, // 11 bit multiplexed address bus
    output wire [1:0] O_sdram_ba, // two banks
    output wire [3:0] O_sdram_dqm // 32/4
);

	//`default_nettype none
	
    assign O_sdram_clk = clk_108m;
    assign O_sdram_cke = 1;
    assign O_sdram_cs_n = SdrCmd[3];
    assign O_sdram_ras_n = SdrCmd[2];
    assign O_sdram_cas_n = SdrCmd[1];
    assign O_sdram_wen_n = SdrCmd[0];

    assign O_sdram_dqm[3] = SdrHUdq;
    assign O_sdram_dqm[2] = SdrHLdq;
    assign O_sdram_dqm[1] = SdrUdq;
    assign O_sdram_dqm[0] = SdrLdq;
    assign O_sdram_ba[1] = SdrBa[1];
    assign O_sdram_ba[0] = SdrBa[0];

    assign O_sdram_addr = SdrAdr;
    assign IO_sdram_dq = SdrDat;


    reg [22:0] sdram_addr;
    wire sdram_read;
    reg sdram_write;
    wire sdram_dout;
    reg [2:0] sdram_seq;
    reg [1:0] wait3;
    reg enable_sdram;

    always @ (posedge clk_27m) begin
        if ( bus_reset_n == 0) begin
            sdram_seq <= 3'd0;
            enable_sdram <= 0;
            sdram_addr <= 0;
            sdram_write <= 0;
            ram_busy <= 0;
            wait3 <= 2'd0;
        end
        else begin
            enable_sdram <= 0;
            case ( sdram_seq )
                3'd0 : begin
                    sdram_write <= 0;
                    //-- PCEHeroTN: START AT (0,1), NOT (1,1).
                    //--
                    //-- The original waited for phase 3, (1,1). With
                    //-- PHASE_DIV=2 that phase does not begin until clk_sys
                    //-- cycle 6 of an 8-cycle group, and pce_slots restarts on
                    //-- every VIDEO_CE -- which arrives every 6 cycles at the
                    //-- 7.16 MHz dot clock and every 4 at 10.74 MHz. Phase 3
                    //-- was therefore never reached and the CPU could not
                    //-- fetch a single byte.
                    //--
                    //-- Free-running the counter instead was tried and was a
                    //-- net regression: it gave the CPU slots but destroyed the
                    //-- VDP's, because the VDC drives its address and write
                    //-- enable combinationally for one dot period and an
                    //-- 8-cycle memory cycle simply misses them. The alignment
                    //-- is load-bearing.
                    //--
                    //-- So keep the alignment and ask at a phase that occurs.
                    //-- Phase 0 is (0,1); completion still happens at (0,0),
                    //-- phase 2, two phases later. Both are reached at the 5.37
                    //-- and 7.16 MHz dot clocks.
                    //--
                    //-- KNOWN LIMIT: at 10.74 MHz only phases 0 and 1 occur, so
                    //-- completion at (0,0) is unreachable and the CPU stalls
                    //-- in that mode. Fixing that properly needs the VDP port
                    //-- to latch its requests instead of relying on a
                    //-- transient -- or a PC Engine-specific controller, see
                    //-- docs/BUILD_NOTES.md.
                    if  ( ram_req == 1 && ( video_dlclk == 1 && video_dhclk == 0 ) ) begin
                        sdram_seq <= 3'd1;
                        ram_busy <= 1;
                    end
                end
                3'd1 : begin
                    enable_sdram <= 1;
                    sdram_addr <= ram_addr[22:0] ;
                    sdram_write <= ram_write;
                    sdram_seq <= 3'd2;
                end
                3'd2 : begin
                    enable_sdram <= 1;
                    if ( video_dlclk == 0 && video_dhclk == 0 ) begin
                        sdram_write <= 0;
                        wait3 <= 2'd0;
                        sdram_seq <= 3'd3;
                    end
                end
                3'd3 : begin
                    //-- PCEHeroTN: WAIT FOR (1,1) BEFORE LATCHING RamDbi.
                    //--
                    //-- This state used to latch ram_dout immediately. That is
                    //-- correct only when the sequencer advances ONE STATE PER
                    //-- PHASE, which is what MSXHeroTN had: its clk_27m is
                    //-- 21.48 MHz and one phase is one clk_27m cycle, so seq3
                    //-- landed a full phase after (0,0) -- at the (1,1) corner.
                    //--
                    //-- Here clk_27m is clk_sys at 43.2 MHz and PHASE_DIV is 2,
                    //-- so the sequencer steps TWICE per phase and seq3 fired
                    //-- half a phase early, still inside (0,0). RamDbi is only
                    //-- written when ff_sdr_seq reaches 5 or 6, so ram_dout
                    //-- captured the PREVIOUS transaction's data.
                    //--
                    //-- Every read was stale: the ROM read-back never matched
                    //-- even with the ROM correctly stored, and the VDC got
                    //-- garbage VRAM. Writes were unaffected, which is why the
                    //-- copy always completed cleanly.
                    //--
                    //-- Waiting for (1,1) restores MSXHeroTN's cadence exactly,
                    //-- and does so independently of PHASE_DIV.
                    enable_sdram <= 1;
                    sdram_write <= 0;
                    //-- WAIT ONE PHASE, NOT FOR (1,1). **(1,1) DOES NOT EXIST
                    //-- AT THE 7.16 MHz DOT CLOCK.**
                    //--
                    //-- This waited for phase 3, (1,1), to reproduce
                    //-- MSXHeroTN's one-state-per-phase cadence. But pce_slots
                    //-- restarts on VIDEO_CE, and at 7.16 MHz that arrives
                    //-- every 6 clk_sys cycles -- only phases 0,1,2 occur.
                    //--
                    //-- R-Type II writes $05 to the VCE at $0400, and bits[1:0]
                    //-- = 01 selects exactly that dot clock. So the machine
                    //-- boots at 5.37 MHz where phase 3 exists, the CPU runs,
                    //-- writes the VCE, writes VDC registers -- and freezes the
                    //-- moment its own dot-clock change takes effect, because
                    //-- seq3 then waits forever for a phase that no longer
                    //-- happens and ram_busy never clears.
                    //--
                    //-- Counting cycles instead gives the same one-phase delay
                    //-- without depending on any phase being reachable. A phase
                    //-- is PHASE_DIV clk_sys cycles and PHASE_DIV is 2.
                    if ( wait3 >= 2'd2 ) begin
                        ram_dout <= RamDbi;
                        ram_dout_w <= RamDbiW;
                        sdram_seq <= 3'd4;
                        ram_busy <= 0;
                    end else
                        wait3 <= wait3 + 2'd1;
                end
                3'd4 : begin
                    if ( ram_req == 0 ) begin
                        sdram_seq <= 3'd0;
                    end
                end
                default: begin
                    sdram_seq <= 3'd0;
                end
            endcase
        end
    end

    //-- PCEHeroTN: LATCH THE VDP REQUEST ONCE PER TRANSACTION. **MEASURED.**
    //--
    //-- memory_ctrl kept no copy of the VDP request: it re-read the live
    //-- vram_addr / vram_din / vram_write at THREE points of its own sequence --
    //-- row at ff_sdr_seq 0, column at 2, SdrDat at 3 -- and assumed the master
    //-- held them still. The CPU port is immune because rom_loader holds
    //-- ram_addr until ram_busy clears. **The VDP port has no handshake at all.**
    //--
    //-- sim/tb_romload_ref.v, VDP port driven for the first time:
    //--
    //--     VDP writes: 525981, of which vram_addr SKEWED: 30
    //--     VDP IN-CHIP: 30 of 256 words wrong
    //--
    //-- 1:1. Every skew puts one word at the wrong address, and nothing else
    //-- does. Address 5's location ended up holding address 6's data.
    //--
    //-- **Hardware is far worse than 30 in half a million.** The bench holds each
    //-- address 64 clk_sys cycles; the real VDC drives VRAM0_A and VRAM0_WE
    //-- combinationally from its current slot and moves them every dot.
    //--
    //-- Latched at seq 0, the same edge the row address is taken on, so the row,
    //-- the column, the DQM lanes and the data all come from one request.
    reg [16:0] vram_addr_q;
    reg [15:0] vram_din_q;
    reg        vram_write_q;
    always @ ( posedge clk_108m ) begin
        if ( ff_sdr_seq == 3'b000 ) begin
            vram_addr_q  <= vram_addr;
            vram_din_q   <= vram_din;
            vram_write_q <= vram_write;
        end
    end

    reg [2:0] ff_sdr_seq;
    reg [4:0]  RstSeq = 0;
    assign mem_ready = ( RstSeq[4:3] == 2'b11 );
    // SDRAM control signals
    reg  [2:0] SdrSta;
    reg  [3:0] SdrCmd;
    reg  [1:0] SdrBa = 2'b00;
    reg  SdrUdq;
    reg  SdrLdq;
    reg  SdrHUdq;
    reg  SdrHLdq;
    reg  [10:0] SdrAdr = 0;
    reg  [31:0] SdrDat;
    reg  [1:0] SdrSize = 2'b11;

    localparam [3:0] SdrCmd_de = 4'b1111;            //-- deselect
    localparam [3:0] SdrCmd_pr = 4'b0010;            //-- precharge all
    localparam [3:0] SdrCmd_re = 4'b0001;            //-- refresh
    localparam [3:0] SdrCmd_ms = 4'b0000;            //-- mode register set

    localparam [3:0] SdrCmd_xx = 4'b0111;            //-- no operation
    localparam [3:0] SdrCmd_ac = 4'b0011;            //-- activate
    localparam [3:0] SdrCmd_rd = 4'b0101;            //-- read
    localparam [3:0] SdrCmd_wr = 4'b0100;            //-- write

    reg [7:0]  RamDbi;
    reg [31:0] RamDbiW;
    reg [1:0] ff_mem_seq;
    reg [15:0] FreeCounter = 0;

//    ----------------------------------------------------------------
//    -- SDRAM access
//    ----------------------------------------------------------------
//    --   SdrSta = "000" => idle
//    --   SdrSta = "001" => precharge all
//    --   SdrSta = "010" => refresh
//    --   SdrSta = "011" => mode register set
//    --   SdrSta = "100" => read cpu
//    --   SdrSta = "101" => write cpu
//    --   SdrSta = "110" => read vdp
//    --   SdrSta = "111" => write vdp
//    ----------------------------------------------------------------

    always @ ( posedge clk_108m ) begin
        //-- 00 > 01 > 11 > 10
        ff_mem_seq <= { ff_mem_seq[0], (~ ff_mem_seq[1]) } ;
    end

    always @ ( posedge clk_108m ) begin
        if ( bus_reset_n == 0 ) begin
            FreeCounter <= 0;
        end
        else if( ff_mem_seq == 2'b00 ) begin
            FreeCounter <= FreeCounter + 1;
        end
    end

    reg [19:0] FreeCounter2;
    always @ ( posedge clk_108m ) begin
        if ( RstSeq < 5'b01000 ) begin
            FreeCounter2 <= 0;
        end
        else if( ff_mem_seq == 2'b00 ) begin
            FreeCounter2 <= FreeCounter2 + 1;
        end
    end

    //-- RstSeq count
    always @ ( posedge clk_108m ) begin
        if ( bus_reset_n == 0 ) begin
            RstSeq <= 0;
        end
        if( ff_mem_seq == 2'b00 && FreeCounter[15:0] == 16'hFFFF && RstSeq != 5'b11111 ) begin
            RstSeq <= RstSeq + 1;                                                   //-- 3ms (= 65536 / 21.48MHz)
        end
    end

    always @ ( posedge clk_108m ) begin
        if( ff_sdr_seq == 3'b111 ) begin
            if( RstSeq[4:2] == 3'b000 ) begin
                SdrSta <= 3'b000;                                                //-- idle
            end
            else if( RstSeq[4:2] == 3'b001 ) begin
            //--  case RstSeq(1 downto 0) is
            //--      when "00"       => SdrSta <= "000";                         -- idle
            //--      when "01"       => SdrSta <= "001";                         -- precharge all
            //--      when "10"       => SdrSta <= "010";                         -- refresh (more than 8 cycles)
            //--      when others     => SdrSta <= "011";                         -- mode register set
            //--  end case;
                SdrSta <= { 1'b0, RstSeq[1:0] };
            end
//            else if( RstSeq[4:3] != 2'b11 ) begin
//                SdrSta <= 3'b101;                                                //-- Write (Initialize memory content)
//            end
            else if( bus_rfsh_n == 0 && video_dlclk == 1 && vram_write == 0 ) begin
                //-- refresh roba el slot VDP SOLO si el VDP va a LEER (display/
                //-- sprite, recuperable al siguiente frame). Si va a ESCRIBIR
                //-- (comando del blitter HMMV/HMMM o acceso CPU por puerto), NO:
                //-- el VDP da ACK incondicional y la escritura se perderia ->
                //-- agujeros permanentes en VRAM (glitch de MG2 al cambiar de
                //-- pantalla). Hay >100k ciclos RFSH del Z80 por frame; saltarse
                //-- los pocos que coinciden con vram_write no afecta el refresh.
                SdrSta <= 3'b010;                                                //-- refresh
            end
            else begin
                //--  Normal memory access mode
                SdrSta[2] <= 1;                                               //-- read/write cpu/vdp
            end
        end
        else if( ff_sdr_seq == 3'b001 && SdrSta[2] == 1 && RstSeq[4:3] == 2'b11 )begin
            SdrSta[1] <= video_dlclk;                                            //-- 0:cpu, 1:vdp
            if( video_dlclk == 0 ) begin
                SdrSta[0] <= sdram_write;         //-- for cpu
            end
            else begin
                SdrSta[0] <= vram_write_q;       //-- for vdp
            end
        end
    end

    always @ ( posedge clk_108m ) begin
        case (ff_sdr_seq)
            3'b000:
                if( SdrSta[2] == 1 ) begin               //-- cpu/vdp read/write
                    SdrCmd <= SdrCmd_ac;
                end
                else if( SdrSta[1:0] == 2'b00 ) begin  //-- idle
                    SdrCmd <= SdrCmd_xx;
                end
                else if( SdrSta[1:0] == 2'b01 ) begin  //-- precharge all
                    SdrCmd <= SdrCmd_pr;
                end
                else if( SdrSta[1:0] == 2'b10 ) begin  //-- refresh
                    SdrCmd <= SdrCmd_re;
                end
                else begin                                   //-- mode register set
                    SdrCmd <= SdrCmd_ms;
                end
            3'b001:
                SdrCmd <= SdrCmd_xx;
            3'b010:
                if( SdrSta[2] == 1 ) begin
                    if( SdrSta[0] == 0 ) begin
                        SdrCmd <= SdrCmd_rd;            //-- "100"(cpu read) / "110"(vdp read)
                    end
                    else begin
                        SdrCmd <= SdrCmd_wr;            //-- "101"(cpu write) / "111"(vdp write)
                    end
                end
            3'b011:
                SdrCmd <= SdrCmd_xx;
            default: ;
                //null;
        endcase
    end

    always @ ( posedge clk_108m ) begin
        case (ff_sdr_seq)
            3'b000: begin
                SdrUdq <= 1;
                SdrLdq <= 1;
                SdrHUdq <= 1;
                SdrHLdq <= 1;
            end
            3'b010: begin
                if( SdrSta[2] == 1 ) begin
                    if( SdrSta[0] == 0 ) begin
                        SdrUdq <= 0;
                        SdrLdq <= 0;
                        SdrHUdq <= 0;
                        SdrHLdq <= 0;
                    end
                    else begin
                        /*if( RstSeq[4:3] != 2'b11 ) begin
                            SdrUdq <= 0;
                            SdrLdq <= 0;
                            SdrHUdq <= 0;
                            SdrHLdq <= 0;
                        end
                        else*/ if( video_dlclk == 0 ) begin
                            if ( sdram_addr[1] == 0 ) begin
                                SdrUdq <= ~ sdram_addr[0];
                                SdrLdq <= sdram_addr[0];
                                SdrHUdq <= 1; //~ sdram_addr[0];
                                SdrHLdq <= 1; //sdram_addr[0];
                            end
                            else begin
                                SdrUdq <= 1;
                                SdrLdq <= 1;
                                SdrHUdq <= ~ sdram_addr[0];
                                SdrHLdq <= sdram_addr[0];
                            end
                        end
                        else begin
                            //-- PCEHeroTN: was ~vram_addr[16] / vram_addr[16],
                            //-- which wrote ONE byte. The PC Engine writes
                            //-- 16-bit words, so both bytes of the low half
                            //-- are enabled. DQM is ACTIVE HIGH: 0 writes.
                            SdrUdq <= 0;
                            SdrLdq <= 0;
                            SdrHUdq <= 1;
                            SdrHLdq <= 1;
                        end
                    end
                end
            end
            3'b011: begin
                SdrUdq <= 1;
                SdrLdq <= 1;
                SdrHUdq <= 1;
                SdrHLdq <= 1;
            end
            default: ; //null;
        endcase
    end

    always @ ( posedge clk_108m ) begin
        case (ff_sdr_seq)
            3'b000: begin
                if( SdrSta[2] == 0 ) begin                                       //-- set [command mode]
                    //--           WBL=single TM=off CL=2 WT=0(seq) BL=1
                    SdrAdr <= { 3'b010, 1'b0, 3'b010, 1'b0, 3'b000 };
                    SdrBa  <= 2'b00;                                             //-- bank A
                end
                else begin                                                           //-- set [row address]
                    /*if( RstSeq[4:3] != 2'b11 ) begin
                        SdrAdr <= FreeCounter2[10:0];                              //-- clear "AB" mark (ESE-SCC2 >> ESE-SCC1 >> ESE-RAM)
                        SdrBa  <= { 1'b1, 1'b0 };                              //-- bank C+D
                    end
                    else*/ if( video_dlclk == 0 ) begin
                        SdrAdr <= sdram_addr[12:2];   //-- cpu read/write
                        SdrBa  <= sdram_addr[22:21];                         //-- bank A+B+C+D
                    end
                    else begin
                        SdrAdr <= vram_addr[10:0];      //-- LIVE: this is seq 0, the same edge vram_addr_q captures on                   //-- vdp read/write
                        SdrBa  <= 2'b11;                                         //-- bank D
                    end
                end
            end
            3'b010: begin                                                                             //-- set [column address]
                SdrAdr[10:8] <= 3'b100;                                                            //-- A10=1 => enable auto precharge
                //-- when A10=1, SdrBa is ignored and all banks are selected
                //-- be careful not to assign SdrBa during auto precharge, otherwise it will cause instability
                /*if( RstSeq[4:3] != 2'b11 ) begin
                    SdrAdr[7:0] <= FreeCounter2[18:11] ; //{ RstSeq[0], 8'b00000000 };                                       //-- clear ESE-SCC2 >> ESE-SCC1
                end
                else if( RstSeq[4:1] == 4'b0111 ) begin
                    SdrAdr[7:0] <= 0;                                              //-- clear ESE-RAM
                end
                else*/ if( video_dlclk == 0 ) begin
                    SdrAdr[7:0] <= sdram_addr[20:13];                                         //-- cpu read/write
                end
                else begin
                    SdrAdr[7:0] <= { 3'b111, vram_addr_q[15:11] };
                end
            end
            default: ; //null;
        endcase
    end

    always @ ( posedge clk_108m ) begin
        if( ff_sdr_seq == 3'b010 ) begin
            if( SdrSta[2] == 1 ) begin
                if( SdrSta[0] == 0 ) begin
                    SdrDat <= 32'bzzzz_zzzz_zzzz_zzzz_zzzz_zzzz_zzzz_zzzz;
                end
                else begin
                    /*if( RstSeq[4:3] != 2'b11 ) begin
                        SdrDat <= 32'hffff_ffff;
                    end
                    else*/ if( video_dlclk == 0 ) begin
                        SdrDat <= { ram_din, ram_din, ram_din, ram_din };                //-- "101"(cpu write)
                    end
                    else begin
                        SdrDat <= { vram_din_q, vram_din_q };                              //-- "111"(vdp write)
                        //-- PCEHeroTN: a 16-bit word replicated across the two
                        //-- halves, not a byte across four lanes.
                    end
                end
            end
        end
        else begin
            SdrDat <= 32'bzzzz_zzzz_zzzz_zzzz_zzzz_zzzz_zzzz_zzzz;
        end
    end

    //-- Data read latch for CPU
    reg ff_sdr_seq_5;
    always @ ( posedge clk_108m ) begin
        ff_sdr_seq_5 <= 0;
        if( ff_sdr_seq == 3'b100 ) begin
            ff_sdr_seq_5 <= 1;
        end
    end
    reg ff_sdr_seq_6;
    always @ ( posedge clk_108m ) begin
        ff_sdr_seq_6 <= 0;
        if( ff_sdr_seq == 3'b101 ) begin
            ff_sdr_seq_6 <= 1;
        end
    end
    reg SdrSta_4;
    always @ ( posedge clk_108m ) begin
        SdrSta_4 <= 0;
        if( SdrSta[2:0] == 3'b100 ) begin
            SdrSta_4 <= 1;
        end
    end
//    reg SdrSta_6;
//    always @ ( posedge clk_108m ) begin
//        SdrSta_6 <= 0;
//        if( SdrSta[2:0] == 3'b100 ) begin
//            SdrSta_6 <= 1;
//        end
//    end

    //-- PCEHeroTN: LATCH ONLY WHILE THE CHIP IS DRIVING. **MEASURED.**
    //--
    //-- This was `ff_sdr_seq_5 == 1 || ff_sdr_seq_6 == 1` -- upstream's window,
    //-- byte-identical -- so the read result was captured on TWO consecutive
    //-- clk_108m cycles. The mode register sets CL=2 and BL=1 (see the mode
    //-- register write above, identical to upstream), so the SDRAM drives the
    //-- data bus for exactly ONE cycle.
    //--
    //-- Icarus, sim/tb_romload_ref.v with the read latches pointed at the pad:
    //--
    //--     read latch fired 32796 times, bus live on 16398 of them
    //--       ff_sdr_seq=5   chip driving: 40987   we latch: 16398
    //--       ff_sdr_seq=6   chip driving: 0       we latch: 16398
    //--
    //-- The second capture always lands after the chip has stopped driving, and
    //-- it OVERWRITES the good one. Half of every read is taken from an idle
    //-- bus.
    //--
    //-- Upstream survives this because a real SDRAM bus is not pulled anywhere
    //-- when it stops being driven -- it floats, holding its last value on the
    //-- line capacitance, so the second grab usually reads the same bits. That
    //-- is charge on a floating node: it depends on trace capacitance, which
    //-- differs per byte lane, and on leakage, which changes with temperature.
    //--
    //-- Which is this fault's exact shape. Twenty power-ups of build 40: the
    //-- reset vector high byte (lane 3) wrong 3 of 10 cold and 1 of 10 warm, the
    //-- low byte (lane 2) never wrong in twenty. Writes are unaffected and
    //-- measure perfect -- 262144/262144, all four lanes.
    //--
    //-- FALSIFIER: if this is the fault, LED 3 goes to 0 of 10 cold.
    always @ ( posedge clk_108m ) begin
        if( ff_sdr_seq_5 == 1 ) begin
            if( SdrSta_4 == 1 ) begin                        //-- read cpu
                RamDbiW <= SdrDat;                           //-- keep all four bytes
                if( sdram_addr[1:0] == 2'b00 )
                    RamDbi <= SdrDat[7:0];
                else if( sdram_addr[1:0] == 2'b01 )
                    RamDbi <= SdrDat[15:8];
                else if( sdram_addr[1:0] == 2'b10 )
                    RamDbi <= SdrDat[23:16];
                else
                    RamDbi <= SdrDat[31:24];
            end
        end
    end


    //-- Data read latch for VDP
    //--
    //-- **BUILD 43: NARROW AGAIN. THE BUILD 42 EXPERIMENT IS SETTLED, BY
    //-- SIMULATION, AND THE WIDE WINDOW LOSES.**
    //--
    //-- sim/tb_romload_ref.v now drives the VDP port -- 256 words written
    //-- through it and read back, which no simulation had ever done:
    //--
    //--     VDP latch WIDE   : 256 of 256 words WRONG, every one zzzz
    //--     VDP latch NARROW :   1 of 256 wrong (address 0, the bench reading
    //--                          before the first value lands -- a fault in the
    //--                          test, not the design)
    //--
    //-- Same defect as the CPU side: the chip drives for one cycle (CL=2, BL=1)
    //-- and the second capture lands on an idle bus and overwrites the good one.
    //--
    //-- **The hardware hint that prompted build 42 was not evidence about this.**
    //-- The red fill returned on build 42 (0/10 -> 2/10), but the fill is the
    //-- VCE's background colour and needs no VRAM read at all. That count was
    //-- also taken before anyone knew the fill appears 2-5 s after power-up.
    //--
    //-- Below is the note from build 42, kept because it records the experiment.
    //--
    //-- Build 41 narrowed BOTH latches in one change, deliberately, because the
    //-- two are separately observable: the CPU latch shows in LED 3, the VDP
    //-- latch shows in whether anything is drawn. On hardware they separated.
    //--
    //--     lamp 3, reset vector high byte wrong :  3/10 -> 0/10   FIXED
    //--     red fill on screen                   :  3/10 -> 0/10   GONE
    //--
    //-- So the CPU side wanted the narrow window and the display got worse at the
    //-- same moment. Two candidates, and this build separates them in one
    //-- reading:
    //--
    //--   red fill RETURNS -> the VDP path genuinely needs the wider window. Its
    //--                       timing differs from the CPU path, and the reason
    //--                       is worth finding: the VDP port is selected on
    //--                       video_dlclk and may sit a phase away from the CPU
    //--                       port's slot.
    //--   red fill STAYS 0  -> the VDP latch is exonerated. The red fill was a
    //--                       symptom of the corrupt ROM, and correct code takes
    //--                       the CPU somewhere else -- the shape already
    //--                       recorded from the back-pressure bisect.
    //--
    //-- Either answer is worth the build. Do not change both latches again in one
    //-- step until this is settled.
    always @ ( posedge clk_108m ) begin
            if( ff_sdr_seq_5 == 1 ) begin
                if( SdrSta == 3'b110 ) begin                        //-- read vdp
                    vram_dout <= { SdrDat[15:8], SdrDat[7:0] };
                end
            end
    end

    //SDRAM controller state
    always @ ( posedge clk_108m ) begin
        case (ff_sdr_seq)
            3'b000: begin
                if( video_dhclk == 1 ) begin //|| RstSeq[4:3] != 2'b11 ) begin
                    ff_sdr_seq <= 3'b001;
                end
            end
            3'b111: begin
                if( video_dhclk == 0 ) begin //|| RstSeq[4:3] != 2'b11 )begin
                    ff_sdr_seq <= 3'b000;
                end
            end
            default: begin
                ff_sdr_seq <= ff_sdr_seq + 1;
            end
        endcase
    end
	
endmodule