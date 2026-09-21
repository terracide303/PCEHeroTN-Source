-- pce_tb_wram.vhd -- GHDL testbench, #120: does rtl/wram_bram.vhd need a CPU-
-- port stall at all?
--
-- A copy of sim/pce_tb.vhd (see that file for the full rationale on the
-- stubbed ROM/VRAM and the diagnostic log block) with ONE real difference:
-- USE_INTERNAL_RAM => 0 and rtl/wram_bram.vhd wired to EXT_RAM_* exactly as
-- rtl/pcehero_nano_top.v wires the WRAM_BRAM=1 probe -- dout straight back to
-- EXT_RAM_DI, wram_rdy tied high, no stall. wram_bram.vhd's own header calls
-- that "no guarantee the CPU is still waiting when it lands"; this bench
-- answers whether it lands anyway.
--
-- THE ARGUMENT THE SIM IS CHECKING, not just running blind:
--   * EXT_RAM_A / EXT_RAM_CE / EXT_RAM_RD / EXT_RAM_WR are LEVELS, driven
--     combinationally off CPU_A and held for the CPU's WHOLE memory cycle
--     (pce_top_extram.vhd:932-939 -- no register in between). CPU_PRE_RD/WR
--     only change when the CPU steps to its next cycle.
--   * A HuC6280 memory cycle is >= 6 clk_sys (HUC6280.vhd's CPU_CLK_CNT
--     0..5 with CPU_PAUSE_EN=0 -- see sim/tb_wram.v's header, same model).
--   * dpram.vhd (wram_bram's backing store) is a synchronous BRAM with
--     EXACTLY 1 clk_sys of read latency ("q valid one clock after address",
--     dpram.vhd header) and write-first bypass, so a write asserted for
--     several consecutive edges (same address, same data -- the level held
--     across the cycle) just repeats the same write harmlessly.
--   * So: dout is valid by the 2nd clk_sys of a read cycle and stays valid
--     for the remaining 4+ -- days before EXT_RAM_CPU_CE fires and the real
--     CPU latches CPU_DI. 1-cycle latency inside a >=6-cycle window needs no
--     stall, PROVIDED every checked read agrees with the last write to that
--     offset. That is exactly what wram_check below counts.
--
-- Everything else (ROM stub, VRAM0 stub, reset/clock gen, the #81 IRQ
-- injection machinery, the VDC/IRQ diagnostic log block) is untouched from
-- pce_tb.vhd and left at its inert defaults (TIQ_INJECT=0) -- kept so a real
-- R-Type II boot still runs to the same VRAM-write golden markers #84 checks
-- with USE_INTERNAL_RAM=1, which is the regression half of this proof: the
-- swap to wram_bram must not change what the game draws.
--
-- Build / run: sh sim/run_wram_bram.sh (GHDL, mcode backend)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity pce_tb_wram is
    generic (
        ROM_PATH    : string  := "roms/game.pce";
        VRAM_INIT   : string  := "zeros";
        SIM_CYCLES  : natural := 4_000_000;
        ROM_LATENCY : natural := 0;
        TIQ_INJECT       : natural := 0;
        TIQ_FLAGI_CYCLES : natural := 400
    );
end entity pce_tb_wram;

architecture sim of pce_tb_wram is

    constant CLK_PERIOD : time := 23.148 ns;
    constant RESET_CYCLES : natural := 40_000;

    signal CLK        : std_logic := '0';
    signal RESET      : std_logic := '1';
    signal COLD_RESET : std_logic := '1';
    signal sim_done   : boolean   := false;

    -- ROM
    signal ROM_RD    : std_logic;
    signal ROM_RDY   : std_logic := '1';
    signal ROM_A     : std_logic_vector(21 downto 0);
    signal ROM_DO    : std_logic_vector(7 downto 0) := (others => '0');
    signal ROM_SZ    : std_logic_vector(7 downto 0) := x"04"; -- 256KB, mirrored
    signal ROM_POP   : std_logic := '1';
    signal ROM_CLKEN : std_logic;

    -- Backup RAM -- not exercised by the boot path under test.
    signal BRM_A  : std_logic_vector(10 downto 0);
    signal BRM_DI : std_logic_vector(7 downto 0);
    signal BRM_DO : std_logic_vector(7 downto 0) := (others => '0');
    signal BRM_WE : std_logic;

    -- VRAM0: the golden-boot marker this bench also watches (regression half).
    signal VRAM0_A  : std_logic_vector(15 downto 0);
    signal VRAM0_DO : std_logic_vector(15 downto 0);
    signal VRAM0_RD : std_logic;
    signal VRAM0_WE : std_logic;
    signal VRAM0_DI : std_logic_vector(15 downto 0) := (others => '0');

    -- VRAM1: LITE=1, no SuperGrafx, so this VDC does not exist. Tie off.
    signal VRAM1_A  : std_logic_vector(15 downto 0);
    signal VRAM1_DO : std_logic_vector(15 downto 0) := (others => '0');
    signal VRAM1_RD : std_logic;
    signal VRAM1_WE : std_logic;
    signal VRAM1_DI : std_logic_vector(15 downto 0) := (others => '0');

    signal GG_EN    : std_logic := '0';
    signal GG_CODE  : std_logic_vector(128 downto 0) := (others => '0');
    signal GG_RESET : std_logic := '0';
    signal GG_AVAIL : std_logic;

    signal SP64 : std_logic := '0';
    signal SGX  : std_logic := '0';

    signal JOY_OUT : std_logic_vector(1 downto 0);
    signal JOY_IN  : std_logic_vector(3 downto 0) := "1111";

    signal CD_EN      : std_logic := '0';
    signal EXT_RAM_A  : std_logic_vector(21 downto 0);
    signal EXT_RAM_DO : std_logic_vector(7 downto 0);
    signal EXT_RAM_DI : std_logic_vector(7 downto 0);
    signal EXT_RAM_CE : std_logic;
    signal EXT_RAM_RD : std_logic;
    signal EXT_RAM_WR : std_logic;
    -- #120: real CPU_CE out of pce_top (rtl/pce_top_extram.vhd's EXT_RAM_CPU_CE,
    -- added for #103) -- the exact edge on which the real CPU has latched
    -- CPU_DI, so wram_check below samples EXT_RAM_DI at the same instant the
    -- CPU itself does, not one guessed from outside.
    signal EXT_RAM_CPU_CE : std_logic;
    signal AC_EN      : std_logic := '0';

    -- #120: wram_bram's own output, driving EXT_RAM_DI with NO stall, exactly
    -- rtl/pcehero_nano_top.v's WRAM_BRAM=1 wiring (wram_bram_rdy tied '1').
    signal wram_dout : std_logic_vector(7 downto 0);

    signal ADRAM_A  : std_logic_vector(16 downto 0);
    signal ADRAM_DI : std_logic_vector(3 downto 0);
    signal ADRAM_DO : std_logic_vector(3 downto 0) := (others => '0');
    signal ADRAM_WE : std_logic;
    signal ADRAM_RD : std_logic;

    signal CD_STAT      : std_logic_vector(7 downto 0) := (others => '0');
    signal CD_MSG       : std_logic_vector(7 downto 0) := (others => '0');
    signal CD_STAT_GET  : std_logic := '0';
    signal CD_COMM      : std_logic_vector(95 downto 0);
    signal CD_COMM_SEND : std_logic;
    signal CD_DOUT_REQ  : std_logic := '0';
    signal CD_DOUT      : std_logic_vector(79 downto 0);
    signal CD_DOUT_SEND : std_logic;
    signal CD_REGION    : std_logic := '0';
    signal CD_RESET     : std_logic;
    signal CD_DATA      : std_logic_vector(7 downto 0) := (others => '0');
    signal CD_WR        : std_logic := '0';
    signal CD_DATA_END  : std_logic;
    signal CD_DM        : std_logic := '0';
    signal CD_FIFO_HALFFULL : std_logic;

    signal CDDA_SL : signed(15 downto 0);
    signal CDDA_SR : signed(15 downto 0);
    signal ADPCM_S : signed(15 downto 0);
    signal PSG_SL  : signed(15 downto 0);
    signal PSG_SR  : signed(15 downto 0);

    signal BG_EN        : std_logic := '1';
    signal SPR_EN       : std_logic := '1';
    signal GRID_EN      : std_logic_vector(1 downto 0) := "00";
    signal CPU_PAUSE_EN : std_logic := '0';

    signal BORDER_EN  : std_logic := '1';
    signal ReducedVBL : std_logic := '0';
    signal VIDEO_DCC  : std_logic_vector(1 downto 0);
    signal VIDEO_R    : std_logic_vector(2 downto 0);
    signal VIDEO_G    : std_logic_vector(2 downto 0);
    signal VIDEO_B    : std_logic_vector(2 downto 0);
    signal VIDEO_BW   : std_logic;
    signal VIDEO_CE   : std_logic;
    signal VIDEO_CE_FS: std_logic;
    signal VIDEO_VS   : std_logic;
    signal VIDEO_HS   : std_logic;
    signal VIDEO_HBL  : std_logic;
    signal VIDEO_VBL  : std_logic;

    -- ROM stub storage. 256KB, matches ROM_SZ=4's mirroring.
    type rom_array_t is array (0 to 262143) of std_logic_vector(7 downto 0);
    shared variable rom_mem : rom_array_t := (others => (others => '0'));
    signal rom_loaded_ok : boolean := false;
    signal rom_bytes     : natural := 0;

    -- VRAM0 stub storage. 32K x 16, the real hardware size.
    type vram_array_t is array (0 to 32767) of std_logic_vector(15 downto 0);
    shared variable vram_mem : vram_array_t;

    function lfsr_next(seed : std_logic_vector(15 downto 0))
        return std_logic_vector is
        variable fbit : std_logic;
    begin
        fbit := seed(15) xor seed(13) xor seed(12) xor seed(10);
        return seed(14 downto 0) & fbit;
    end function;

begin

    dut : entity work.pce_top
        generic map (
            LITE => 1, WITH_CD => 0, PSG_O_WIDTH => 16,
            MAX_SPRITES => 64, USE_INTERNAL_RAM => 0
        )
        port map (
            RESET => RESET, COLD_RESET => COLD_RESET, CLK => CLK,

            ROM_RD => ROM_RD, ROM_RDY => ROM_RDY, ROM_A => ROM_A,
            ROM_DO => ROM_DO, ROM_SZ => ROM_SZ, ROM_POP => ROM_POP,
            ROM_CLKEN => ROM_CLKEN,

            BRM_A => BRM_A, BRM_DI => BRM_DI, BRM_DO => BRM_DO, BRM_WE => BRM_WE,

            VRAM0_A => VRAM0_A, VRAM0_DO => VRAM0_DO, VRAM0_RD => VRAM0_RD,
            VRAM0_WE => VRAM0_WE, VRAM0_DI => VRAM0_DI,

            VRAM1_A => VRAM1_A, VRAM1_DO => VRAM1_DO, VRAM1_RD => VRAM1_RD,
            VRAM1_WE => VRAM1_WE, VRAM1_DI => VRAM1_DI,

            GG_EN => GG_EN, GG_CODE => GG_CODE, GG_RESET => GG_RESET,
            GG_AVAIL => GG_AVAIL,

            SP64 => SP64, SGX => SGX,

            JOY_OUT => JOY_OUT, JOY_IN => JOY_IN,

            CD_EN => CD_EN, EXT_RAM_A => EXT_RAM_A, EXT_RAM_DO => EXT_RAM_DO,
            EXT_RAM_DI => EXT_RAM_DI, EXT_RAM_CE => EXT_RAM_CE,
            EXT_RAM_RD => EXT_RAM_RD, EXT_RAM_WR => EXT_RAM_WR,
            EXT_RAM_CPU_CE => EXT_RAM_CPU_CE, AC_EN => AC_EN,

            ADRAM_A => ADRAM_A, ADRAM_DI => ADRAM_DI, ADRAM_DO => ADRAM_DO,
            ADRAM_WE => ADRAM_WE, ADRAM_RD => ADRAM_RD,

            CD_STAT => CD_STAT, CD_MSG => CD_MSG, CD_STAT_GET => CD_STAT_GET,
            CD_COMM => CD_COMM, CD_COMM_SEND => CD_COMM_SEND,
            CD_DOUT_REQ => CD_DOUT_REQ, CD_DOUT => CD_DOUT,
            CD_DOUT_SEND => CD_DOUT_SEND, CD_REGION => CD_REGION,
            CD_RESET => CD_RESET, CD_DATA => CD_DATA, CD_WR => CD_WR,
            CD_DATA_END => CD_DATA_END, CD_DM => CD_DM,
            CD_FIFO_HALFFULL => CD_FIFO_HALFFULL,

            CDDA_SL => CDDA_SL, CDDA_SR => CDDA_SR, ADPCM_S => ADPCM_S,
            PSG_SL => PSG_SL, PSG_SR => PSG_SR,

            BG_EN => BG_EN, SPR_EN => SPR_EN, GRID_EN => GRID_EN,
            CPU_PAUSE_EN => CPU_PAUSE_EN,

            BORDER_EN => BORDER_EN, ReducedVBL => ReducedVBL,
            VIDEO_DCC => VIDEO_DCC, VIDEO_R => VIDEO_R, VIDEO_G => VIDEO_G,
            VIDEO_B => VIDEO_B, VIDEO_BW => VIDEO_BW, VIDEO_CE => VIDEO_CE,
            VIDEO_CE_FS => VIDEO_CE_FS, VIDEO_VS => VIDEO_VS,
            VIDEO_HS => VIDEO_HS, VIDEO_HBL => VIDEO_HBL, VIDEO_VBL => VIDEO_VBL
        );

    -- #120: rtl/wram_bram.vhd, wired EXACTLY as rtl/pcehero_nano_top.v's
    -- WRAM_BRAM=1 probe wires it -- dout straight back to EXT_RAM_DI, no
    -- stall register, no wram_rdy gating (ROM_RDY above is permanently '1',
    -- the same "never stalls" state the top's wram_bram_rdy=1'b1 produces).
    wram : entity work.wram_bram
        port map (
            clk  => CLK,
            addr => EXT_RAM_A(12 downto 0),
            din  => EXT_RAM_DO,
            we   => EXT_RAM_CE and EXT_RAM_WR,
            dout => wram_dout
        );

    EXT_RAM_DI <= wram_dout;

    -- #120 SCOREBOARD: every work-RAM byte the real CPU writes must read back
    -- as itself, checked at the exact edge (EXT_RAM_CPU_CE) the real CPU
    -- latches CPU_DI -- not a guess, the same signal HUC6280.vhd advances on.
    -- This is the "sim-proven case that block-RAM latency needs none" the
    -- card asks for: if the zero-stall wiring above were unsafe, a read would
    -- land here before the write it depended on, or before dout settled, and
    -- rd_bad would be nonzero.
    wram_check : process
        type mem8_t is array (0 to 8191) of std_logic_vector(7 downto 0);
        variable expect    : mem8_t := (others => (others => '0'));
        variable valid     : std_logic_vector(0 to 8191) := (others => '0');
        variable off       : integer;
        variable rd_checked : natural := 0;
        variable rd_bad     : natural := 0;
        variable wr_done    : natural := 0;
        variable reported   : boolean := false;
    begin
        wait until rising_edge(CLK);
        off := to_integer(unsigned(EXT_RAM_A(12 downto 0)));

        if EXT_RAM_CE = '1' and EXT_RAM_WR = '1' then
            expect(off) := EXT_RAM_DO;
            valid(off)  := '1';
            if EXT_RAM_CPU_CE = '1' then
                wr_done := wr_done + 1;
            end if;
        end if;

        if EXT_RAM_CPU_CE = '1' and EXT_RAM_CE = '1' and EXT_RAM_RD = '1' then
            if valid(off) = '1' then
                rd_checked := rd_checked + 1;
                if EXT_RAM_DI /= expect(off) then
                    rd_bad := rd_bad + 1;
                    report "FAIL  WRAM RD off=$" & to_hstring(to_unsigned(off, 13)) &
                           " got=" & to_hstring(EXT_RAM_DI) &
                           " exp=" & to_hstring(expect(off)) &
                           " @ " & time'image(now) severity warning;
                end if;
            end if;
        end if;

        if sim_done and not reported then
            reported := true;
            report "RESULT WRAM rd_checked=" & integer'image(rd_checked) &
                   " rd_bad=" & integer'image(rd_bad) &
                   " wr_done=" & integer'image(wr_done);
            if rd_bad = 0 and rd_checked > 0 then
                report "PASS  wram_bram no-stall wiring coherent under a real HuC6280 boot -- every checked read matched its last write";
            else
                report "FAIL  see WRAM RD lines above" &
                       "" severity warning;
                if rd_checked = 0 then
                    report "FAIL  work RAM was never exercised (rd_checked=0) -- this run proves nothing" severity warning;
                end if;
            end if;
        end if;
    end process;

    -- External names into the DUT's internals -- VHDL-2008, zero RTL change.
    obs : block
        alias vdc_hds_end_pos  is << signal .pce_tb_wram.dut.VDC0.HDS_END_POS    : unsigned(6 downto 0) >>;
        alias vdc_hdisp_end_pos is << signal .pce_tb_wram.dut.VDC0.HDISP_END_POS : unsigned(6 downto 0) >>;
        alias vdc_hde_end_pos  is << signal .pce_tb_wram.dut.VDC0.HDE_END_POS    : unsigned(6 downto 0) >>;
        alias vdc_hsw          is << signal .pce_tb_wram.dut.VDC0.HSW : std_logic_vector(4 downto 0) >>;
        alias vdc_hds          is << signal .pce_tb_wram.dut.VDC0.HDS : std_logic_vector(6 downto 0) >>;
        alias vdc_hdw          is << signal .pce_tb_wram.dut.VDC0.HDW : std_logic_vector(6 downto 0) >>;
        alias vdc_hde          is << signal .pce_tb_wram.dut.VDC0.HDE : std_logic_vector(6 downto 0) >>;
        alias vdc_tile_cnt     is << signal .pce_tb_wram.dut.VDC0.TILE_CNT : unsigned(6 downto 0) >>;
        alias vdc_dot_cnt      is << signal .pce_tb_wram.dut.VDC0.DOT_CNT  : unsigned(2 downto 0) >>;
        alias vdc_vdisp        is << signal .pce_tb_wram.dut.VDC0.VDISP    : std_logic >>;
        alias vdc_irq_vbl      is << signal .pce_tb_wram.dut.VDC0.IRQ_VBL  : std_logic >>;
        alias vdc_ar           is << signal .pce_tb_wram.dut.VDC0.AR : std_logic_vector(4 downto 0) >>;
        alias vdc0_irq_n       is << signal .pce_tb_wram.dut.VDC0_IRQ_N : std_logic >>;

        alias cpu_ce          is << signal .pce_tb_wram.dut.CPU_CE          : std_logic >>;
        alias cpu_wr_n        is << signal .pce_tb_wram.dut.CPU_WR_N        : std_logic >>;
        alias cpu_vdc0_sel_n  is << signal .pce_tb_wram.dut.CPU_VDC0_SEL_N  : std_logic >>;
        alias cpu_a           is << signal .pce_tb_wram.dut.CPU_A : std_logic_vector(20 downto 0) >>;
        alias cpu_do          is << signal .pce_tb_wram.dut.CPU_DO : std_logic_vector(7 downto 0) >>;

        alias cpu_pc is << signal .pce_tb_wram.dut.CPU.CORE.PC : std_logic_vector(15 downto 0) >>;

        alias cpu_rd_n     is << signal .pce_tb_wram.dut.CPU_RD_N : std_logic >>;
        alias cpu_irq1_n_pin is << signal .pce_tb_wram.dut.CPU.IRQ1_N : std_logic >>;
        alias cpu_irq1_n_masked is << signal .pce_tb_wram.dut.CPU.CPU_IRQ1_N : std_logic >>;
        alias int_mask_pre is << signal .pce_tb_wram.dut.CPU.INT_MASK_PRE : std_logic_vector(2 downto 0) >>;
        alias cpu_addr_bus is << signal .pce_tb_wram.dut.CPU.CORE.ADDR_BUS : std_logic_vector(15 downto 0) >>;
        alias cpu_p is << signal .pce_tb_wram.dut.CPU.CORE.P : std_logic_vector(7 downto 0) >>;

        alias tmr_en    is << signal .pce_tb_wram.dut.CPU.TMR_EN    : std_logic >>;
        alias tmr_irq   is << signal .pce_tb_wram.dut.CPU.TMR_IRQ   : std_logic >>;
        alias tmr_value is << signal .pce_tb_wram.dut.CPU.TMR_VALUE : std_logic_vector(6 downto 0) >>;
        alias got_int   is << signal .pce_tb_wram.dut.CPU.CORE.GOT_INT : std_logic >>;

        signal cycle_ctr : natural := 0;

    begin

    cycle_count : process
    begin
        wait until rising_edge(CLK);
        cycle_ctr <= cycle_ctr + 1;
    end process;

    health_dump : process
        variable n : natural := 0;
    begin
        wait until rising_edge(CLK);
        n := n + 1;
        if n mod 1000 = 0 then
            report "HEALTH   PC=" & to_hstring(cpu_pc) &
                   " CPU_A=" & to_hstring(cpu_a) &
                   " ROM_A=" & to_hstring(ROM_A) &
                   " ROM_RD=" & std_logic'image(ROM_RD) &
                   " CPU_CE=" & std_logic'image(cpu_ce) &
                   " @ " & time'image(now);
        end if;
    end process;

    rom_fetch_check : process(CLK)
        variable expect : std_logic_vector(7 downto 0);
        variable mismatches : natural := 0;
    begin
        if rising_edge(CLK) then
            if ROM_RD = '1' and ROM_RDY = '1' and rom_loaded_ok then
                expect := rom_mem(to_integer(unsigned(ROM_A(17 downto 0))));
                if ROM_DO /= expect then
                    mismatches := mismatches + 1;
                    report "ROM MISMATCH #" & integer'image(mismatches) &
                           " A=" & to_hstring(ROM_A) &
                           " expected=" & to_hstring(expect) &
                           " got=" & to_hstring(ROM_DO) &
                           " @ " & time'image(now) severity warning;
                end if;
            end if;
        end if;
    end process;

    clk_gen : process
    begin
        while not sim_done loop
            CLK <= '0'; wait for CLK_PERIOD / 2;
            CLK <= '1'; wait for CLK_PERIOD / 2;
        end loop;
        wait;
    end process;

    reset_gen : process
    begin
        RESET <= '1';
        COLD_RESET <= '1';
        wait for CLK_PERIOD * RESET_CYCLES;
        wait until rising_edge(CLK);
        RESET <= '0';
        COLD_RESET <= '0';
        report "RESET released after " & integer'image(RESET_CYCLES) & " cycles";
        wait;
    end process;

    rom_load_proc : process
        type byte_file_t is file of character;
        file f : byte_file_t;
        variable fstatus : file_open_status;
        variable ch : character;
        variable idx : natural := 0;
        variable raw : rom_array_t;
        variable raw_extra : std_logic_vector(7 downto 0);
        variable total : natural := 0;
        variable header : natural := 0;
        variable l : line;
    begin
        file_open(fstatus, f, ROM_PATH, READ_MODE);
        if fstatus /= OPEN_OK then
            report "ROM not found at '" & ROM_PATH & "' -- cannot run a real boot. " &
                   "See sim/README.md for where to put a .pce." severity failure;
        else
            while not endfile(f) loop
                read(f, ch);
                if idx < raw'length then
                    raw(idx) := std_logic_vector(to_unsigned(character'pos(ch), 8));
                end if;
                idx := idx + 1;
            end loop;
            file_close(f);
            total := idx;

            if (total mod 1024) = 512 then
                header := 512;
                report "512-byte header detected (length " & integer'image(total) &
                       " = n*1024+512) -- stripped.";
            end if;

            for i in 0 to rom_mem'length - 1 loop
                if (i + header) < raw'length then
                    rom_mem(i) := raw(i + header);
                else
                    rom_mem(i) := (others => '0');
                end if;
            end loop;

            rom_bytes <= total - header;

            if rom_mem(16#1FFE#) = x"27" and rom_mem(16#1FFF#) = x"E1" then
                report "ROM content check PASSED: reset vector $E127 found at $1FFE (R-Type II)";
                rom_loaded_ok <= true;
            else
                report "ROM content check: reset vector at $1FFE is " &
                       to_hstring(rom_mem(16#1FFE#)) & " " & to_hstring(rom_mem(16#1FFF#)) &
                       ", not R-Type II's 27 E1. Proceeding anyway." severity warning;
                rom_loaded_ok <= true;
            end if;
        end if;
        wait;
    end process;

    rom_read_gen_instant : if ROM_LATENCY = 0 generate
        ROM_DO <= rom_mem(to_integer(unsigned(ROM_A(17 downto 0))));
    end generate;

    rom_read_gen_latency : if ROM_LATENCY > 0 generate
        type delay_array_t is array (0 to ROM_LATENCY - 1) of std_logic_vector(7 downto 0);
        signal pipe : delay_array_t := (others => (others => '0'));
    begin
        process(CLK)
        begin
            if rising_edge(CLK) then
                pipe(0) <= rom_mem(to_integer(unsigned(ROM_A(17 downto 0))));
                for i in 1 to ROM_LATENCY - 1 loop
                    pipe(i) <= pipe(i - 1);
                end loop;
            end if;
        end process;
        ROM_DO <= pipe(ROM_LATENCY - 1);
    end generate;

    vram0_init_proc : process
        variable seed : std_logic_vector(15 downto 0) := x"ACE1";
    begin
        if VRAM_INIT = "garbage" then
            for i in 0 to vram_mem'length - 1 loop
                seed := lfsr_next(seed);
                vram_mem(i) := seed;
            end loop;
            report "VRAM0 initialised to deterministic garbage (seed x""ACE1"")";
        else
            for i in 0 to vram_mem'length - 1 loop
                vram_mem(i) := (others => '0');
            end loop;
            report "VRAM0 initialised to zeros";
        end if;
        wait;
    end process;

    vram0_proc : process(CLK)
    begin
        if rising_edge(CLK) then
            if VRAM0_WE = '1' then
                vram_mem(to_integer(unsigned(VRAM0_A(14 downto 0)))) := VRAM0_DI;
            end if;
            VRAM0_DO <= vram_mem(to_integer(unsigned(VRAM0_A(14 downto 0))));
        end if;
    end process;

    vdc_write_log : process(CLK)
    begin
        if rising_edge(CLK) then
            if cpu_ce = '1' and cpu_wr_n = '0' and cpu_vdc0_sel_n = '0' then
                report "VDC WRITE  A=" & to_hstring(cpu_a(1 downto 0)) &
                       " AR=" & to_hstring(vdc_ar) &
                       " DI=" & to_hstring(cpu_do) &
                       " cycle=" & integer'image(cycle_ctr) &
                       " PC=" & to_hstring(cpu_pc) &
                       " @ " & time'image(now);
                if vdc_ar = "00101" and cpu_a(1 downto 0) = "10" then
                    report "CR WRITE   DI=" & to_hstring(cpu_do) &
                           " IE_VC=" & std_logic'image(cpu_do(3)) &
                           " cycle=" & integer'image(cycle_ctr) &
                           " PC=" & to_hstring(cpu_pc) &
                           " @ " & time'image(now);
                end if;
            end if;
        end if;
    end process;

    horiz_timing_log : process
        variable last_hds_end : unsigned(6 downto 0) := (others => '1');
        variable last_hdisp_end : unsigned(6 downto 0) := (others => '1');
        variable last_hde_end : unsigned(6 downto 0) := (others => '1');
    begin
        wait until rising_edge(CLK);
        if vdc_hds_end_pos /= last_hds_end or vdc_hdisp_end_pos /= last_hdisp_end
           or vdc_hde_end_pos /= last_hde_end then
            report "HTIMING  HDS_END_POS=" & integer'image(to_integer(vdc_hds_end_pos)) &
                   " HDISP_END_POS=" & integer'image(to_integer(vdc_hdisp_end_pos)) &
                   " HDE_END_POS=" & integer'image(to_integer(vdc_hde_end_pos)) &
                   " HSW=" & to_hstring(vdc_hsw) &
                   " HDS=" & to_hstring(vdc_hds) &
                   " HDW=" & to_hstring(vdc_hdw) &
                   " HDE=" & to_hstring(vdc_hde) &
                   " @ " & time'image(now);
            last_hds_end := vdc_hds_end_pos;
            last_hdisp_end := vdc_hdisp_end_pos;
            last_hde_end := vdc_hde_end_pos;
        end if;
    end process;

    guard_log : process
        variable seen : boolean := false;
        variable last_tile_cnt : unsigned(6 downto 0) := (others => '0');
    begin
        wait until rising_edge(CLK);
        if not seen and vdc_tile_cnt = vdc_hds_end_pos - 2 and vdc_dot_cnt = "111" then
            report "GUARD    first hit: TILE_CNT=" & integer'image(to_integer(vdc_tile_cnt)) &
                   " = HDS_END_POS-2 at DOT_CNT=7, @ " & time'image(now);
            seen := true;
        end if;
        if vdc_tile_cnt < last_tile_cnt then
            report "TILE_CNT wrapped: " & integer'image(to_integer(last_tile_cnt)) &
                   " -> " & integer'image(to_integer(vdc_tile_cnt)) &
                   " @ " & time'image(now);
        end if;
        last_tile_cnt := vdc_tile_cnt;
    end process;

    vdisp_log : process
        variable last_vdisp : std_logic := '1';
    begin
        wait until rising_edge(CLK);
        if vdc_vdisp /= last_vdisp then
            report "VDISP    " & std_logic'image(last_vdisp) & " -> " &
                   std_logic'image(vdc_vdisp) & " @ " & time'image(now);
            last_vdisp := vdc_vdisp;
        end if;
    end process;

    irq_log : process
        variable last_vbl : std_logic := '0';
        variable last_irqn : std_logic := '1';
    begin
        wait until rising_edge(CLK);
        if vdc_irq_vbl /= last_vbl then
            report "IRQ_VBL  " & std_logic'image(last_vbl) & " -> " &
                   std_logic'image(vdc_irq_vbl) & " @ " & time'image(now);
            last_vbl := vdc_irq_vbl;
        end if;
        if vdc0_irq_n /= last_irqn then
            report "IRQ_N    " & std_logic'image(last_irqn) & " -> " &
                   std_logic'image(vdc0_irq_n) & " @ " & time'image(now);
            last_irqn := vdc0_irq_n;
        end if;
    end process;

    irq_wiring_log : process
        variable mismatches : natural := 0;
    begin
        wait until rising_edge(CLK);
        if cpu_irq1_n_pin /= vdc0_irq_n then
            mismatches := mismatches + 1;
            report "IRQ WIRING MISMATCH #" & integer'image(mismatches) &
                   " VDC0_IRQ_N=" & std_logic'image(vdc0_irq_n) &
                   " CPU.IRQ1_N=" & std_logic'image(cpu_irq1_n_pin) &
                   " cycle=" & integer'image(cycle_ctr) &
                   " @ " & time'image(now) severity warning;
        end if;
    end process;

    int_mask_log : process
        variable last_mask : std_logic_vector(2 downto 0) := "000";
        variable last_masked_irq1 : std_logic := '1';
        variable irq1_state : string(1 to 7);
    begin
        wait until rising_edge(CLK);
        if int_mask_pre /= last_mask then
            if int_mask_pre(1) = '1' then
                irq1_state := "MASKED ";
            else
                irq1_state := "enabled";
            end if;
            report "$1402 WRITE  INT_MASK=" & to_hstring(int_mask_pre) &
                   " (bit1=IRQ1 " & irq1_state & ")" &
                   " cycle=" & integer'image(cycle_ctr) &
                   " PC=" & to_hstring(cpu_pc) &
                   " @ " & time'image(now);
            last_mask := int_mask_pre;
        end if;
        if cpu_irq1_n_masked /= last_masked_irq1 then
            report "CPU_IRQ1_N (masked)  " & std_logic'image(last_masked_irq1) & " -> " &
                   std_logic'image(cpu_irq1_n_masked) &
                   " cycle=" & integer'image(cycle_ctr) &
                   " @ " & time'image(now);
            last_masked_irq1 := cpu_irq1_n_masked;
        end if;
    end process;

    irq1_vector_log : process
        variable hits : natural := 0;
    begin
        wait until rising_edge(CLK);
        if cpu_addr_bus = x"FFF8" then
            hits := hits + 1;
            report "IRQ1 VECTOR FETCH #" & integer'image(hits) &
                   " (ADDR_BUS=FFF8) interrupted-PC=" & to_hstring(cpu_pc) &
                   " cycle=" & integer'image(cycle_ctr) &
                   " @ " & time'image(now);
        end if;
    end process;

    flag_i_log : process
        variable last_i : std_logic := '0';
    begin
        wait until rising_edge(CLK);
        if cpu_p(2) /= last_i then
            report "FLAG_I   " & std_logic'image(last_i) & " -> " &
                   std_logic'image(cpu_p(2)) &
                   " cycle=" & integer'image(cycle_ctr) &
                   " PC=" & to_hstring(cpu_pc) &
                   " @ " & time'image(now);
            last_i := cpu_p(2);
        end if;
    end process;

    vdc_status_read_log : process
        variable reads : natural := 0;
    begin
        wait until rising_edge(CLK);
        if cpu_ce = '1' and cpu_rd_n = '0' and cpu_vdc0_sel_n = '0' and cpu_a(1 downto 0) = "00" then
            reads := reads + 1;
            report "VDC STATUS READ #" & integer'image(reads) &
                   " PC=" & to_hstring(cpu_pc) &
                   " cycle=" & integer'image(cycle_ctr) &
                   " @ " & time'image(now);
        end if;
    end process;

    pc_log : process
        variable in_loop_before : boolean := false;
        variable in_loop_now    : boolean;
        variable sample_count   : natural := 0;
    begin
        wait until rising_edge(CLK);
        sample_count := sample_count + 1;
        if sample_count mod 256 = 0 then
            in_loop_now := (unsigned(cpu_pc) >= x"0233" and unsigned(cpu_pc) <= x"0237");
            if in_loop_now and not in_loop_before then
                report "PC       entered $0233-$0237 wait loop, PC=" &
                       to_hstring(cpu_pc) & " @ " & time'image(now);
            elsif in_loop_before and not in_loop_now then
                report "PC       LEFT the $0233-$0237 wait loop, PC=" &
                       to_hstring(cpu_pc) & " @ " & time'image(now);
            end if;
            in_loop_before := in_loop_now;
        end if;
    end process;

    tiq_inject_proc : process
        variable n : natural := 0;
    begin
        if TIQ_INJECT = 0 then
            wait;
        end if;
        loop
            wait until rising_edge(CLK);
            if RESET = '0'
               and unsigned(cpu_pc) >= x"E148" and unsigned(cpu_pc) <= x"E1FF" then
                exit;
            end if;
        end loop;
        report "TIQ INJECT  mode=" & integer'image(TIQ_INJECT) &
               " arming at PC=" & to_hstring(cpu_pc) &
               " P=" & to_hstring(cpu_p) &
               " cycle=" & integer'image(cycle_ctr) & " @ " & time'image(now);

        tmr_en <= force '1';

        if TIQ_INJECT >= 2 then
            tmr_irq <= force '1';
            n := 0;
            while n < TIQ_FLAGI_CYCLES loop
                cpu_p <= force (cpu_p(7 downto 3) & '0' & cpu_p(1 downto 0));
                wait until rising_edge(CLK);
                n := n + 1;
                if got_int = '1' then
                    for k in 0 to 7 loop
                        cpu_p <= force (cpu_p(7 downto 3) & '0' & cpu_p(1 downto 0));
                        wait until rising_edge(CLK);
                    end loop;
                    exit;
                end if;
            end loop;
            cpu_p   <= release;
            tmr_irq <= release;
            report "TIQ INJECT  FLAG_I released (got_int seen=" &
                   std_logic'image(got_int) & ") after " & integer'image(n) &
                   " cycles, P=" & to_hstring(cpu_p) &
                   " PC=" & to_hstring(cpu_pc) &
                   " cycle=" & integer'image(cycle_ctr) & " @ " & time'image(now);
        end if;

        wait;
    end process;

    tiq_chain_log : process
        variable last_tmr_irq : std_logic := '0';
        variable tiq_fires    : natural := 0;
        variable irqt_fetches : natural := 0;
        variable e231_hits    : natural := 0;
        variable in_region_before : boolean := false;
        variable in_region_now    : boolean;
        variable verdict_said : boolean := false;
        variable samp : natural := 0;
    begin
        wait until rising_edge(CLK);

        if tmr_irq = '1' and last_tmr_irq = '0' then
            tiq_fires := tiq_fires + 1;
        end if;
        last_tmr_irq := tmr_irq;

        if cpu_addr_bus = x"FFFA" then
            irqt_fetches := irqt_fetches + 1;
        end if;

        in_region_now := (unsigned(cpu_pc) >= x"E228" and unsigned(cpu_pc) <= x"E23F");
        in_region_before := in_region_now;

        if unsigned(cpu_pc) = x"E231" or unsigned(cpu_pc) = x"E232" then
            e231_hits := e231_hits + 1;
        end if;

        samp := samp + 1;

        if sim_done then
            report "TIQ SUMMARY  tiq_fires=" & integer'image(tiq_fires) &
                   " irqt_fetches=" & integer'image(irqt_fetches) &
                   " e231/e232_samples=" & integer'image(e231_hits) &
                   " final PC=" & to_hstring(cpu_pc);
        end if;
    end process;

    end block obs;

    vram_write_log : process
        variable count : natural := 0;
    begin
        wait until rising_edge(CLK);
        if VRAM0_WE = '1' then
            count := count + 1;
            if count <= 20 then
                report "VRAM WR  #" & integer'image(count) & " A=" &
                       to_hstring(VRAM0_A) & " D=" & to_hstring(VRAM0_DI) &
                       " @ " & time'image(now);
            elsif count = 21 then
                report "VRAM WR  ... further writes not logged individually, " &
                       "final count reported at end of run.";
            end if;
        end if;
        if sim_done and count > 0 then
            report "VRAM WR  total this run: " & integer'image(count);
        end if;
    end process;

    -- Run for SIM_CYCLES after reset releases, then stop.
    run_ctrl : process
    begin
        wait until RESET = '0';
        wait for CLK_PERIOD * SIM_CYCLES;
        report "SIM_DONE after " & integer'image(SIM_CYCLES) & " cycles post-reset.";
        sim_done <= true;
        wait for CLK_PERIOD * 4;
        std.env.stop;
        wait;
    end process;

end architecture sim;
