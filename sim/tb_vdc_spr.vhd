-- sim/tb_vdc_spr.vhd -- #207 rung 3: VDC + VCE bench that DRAWS SPRITES, so
-- the cross-port collision counter in sim/dpram_collide.vhd can see the ports
-- the full-core R-Type bench never reached (SAT port a = SATB DMA, line-buffer
-- port a = sprite render, VCE palette port a = CPU palette writes).
--
-- No CPU core: a bus process writes the VDC/VCE registers the way the HuC6280
-- does (CS_N/WR_N held across one CPU_CE), at CPU_CE = CLK/6.
--
--   VRAM   32K x 16, 1-CLK registered read (the dpram contract, = pce_tb91's
--          RETURN_MODEL=ref). Filled with LFSR data: BAT, tiles and sprite
--          patterns are all dense, so most sprite pixels are opaque.
--   SATB   at 0x7F00: 64 sprites, random X/Y over the visible area and the
--          edges, all CGX/CGY sizes, flips, priorities, SPR0 included.
--   DMA    DCR DSR=1 (SATB DMA every vblank) + a DVSSR rewrite per frame.
--   CPU    during active display: rewrites random SATB words in VRAM (moves
--          sprites, so the overlap pattern changes every frame) and writes
--          random VCE palette entries.
--   DOT    generic DOTCLOCK 0/1/2 = 5.37 / 7.16 / 10.7 MHz, H registers sized
--          for 256 / 352 / 512 px.
--
-- Pass/fail is the COLLIDE count printed by dpram_collide (0 = pass), read
-- together with its WRITES coverage lines: each of SAT a, SPR_LINE_BUF0/1 a
-- and palette a must show writes or the zero does not count.
--
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb_vdc_spr is
    generic (
        DOTCLOCK : integer := 0;
        FRAMES   : integer := 6;
        SEED     : integer := 1
    );
end entity;

architecture sim of tb_vdc_spr is
    constant TCLK : time := 23.28 ns;   -- 42.95 MHz master clock

    signal CLK     : std_logic := '0';
    signal RESET_N : std_logic := '0';
    signal CPU_CE  : std_logic := '0';
    signal done    : boolean := false;

    -- bus
    signal A      : std_logic_vector(2 downto 0) := (others => '0');
    signal DI     : std_logic_vector(7 downto 0) := (others => '0');
    signal WR_N   : std_logic := '1';
    signal RD_N   : std_logic := '1';
    signal VDC_CS : std_logic := '1';
    signal VCE_CS : std_logic := '1';

    signal VDC_DO, VCE_DO : std_logic_vector(7 downto 0);
    signal BUSY_N, IRQ_N  : std_logic;

    signal CLKEN, HSF, HSR, VSF, VSR, CLKEN_FS : std_logic;
    signal DCC      : std_logic_vector(1 downto 0);
    signal COLNO    : std_logic_vector(8 downto 0);
    signal BORDER   : std_logic;
    signal GRID     : std_logic_vector(1 downto 0);
    signal R, G, B  : std_logic_vector(2 downto 0);
    signal BW, VS_N, HS_N, HBL, VBL : std_logic;

    signal RAM_A    : std_logic_vector(15 downto 0);
    signal RAM_DI   : std_logic_vector(15 downto 0) := (others => '0');
    signal RAM_DO   : std_logic_vector(15 downto 0);
    signal RAM_RD, RAM_WE : std_logic;

    type vram_t is array (0 to 32767) of std_logic_vector(15 downto 0);
    shared variable vram : vram_t;

    -- 32-bit Galois LFSR, deterministic per SEED
    function lfsr(s : unsigned(31 downto 0)) return unsigned is
    begin
        if s(0) = '1' then
            return ('0' & s(31 downto 1)) xor x"80200003";
        else
            return '0' & s(31 downto 1);
        end if;
    end function;
begin
    CLK <= not CLK after TCLK/2 when not done;

    -- CPU_CE = CLK/6, one CLK wide
    process (CLK)
        variable n : integer := 0;
    begin
        if rising_edge(CLK) then
            CPU_CE <= '0';
            if n = 5 then n := 0; CPU_CE <= '1'; else n := n + 1; end if;
        end if;
    end process;

    -- VRAM: registered read (data one CLK after address), write on RAM_WE
    process (CLK)
    begin
        if rising_edge(CLK) then
            if RAM_WE = '1' and RAM_A(15) = '0' then
                vram(to_integer(unsigned(RAM_A(14 downto 0)))) := RAM_DO;
            end if;
            RAM_DI <= vram(to_integer(unsigned(RAM_A(14 downto 0))));
        end if;
    end process;

    VCE : entity work.huc6260
    port map (
        CLK => CLK, RESET_N => RESET_N,
        A => A, CE_N => VCE_CS, WR_N => WR_N, RD_N => RD_N, DI => DI, DO => VCE_DO,
        COLNO => COLNO, CLKEN => CLKEN,
        HSYNC_F => HSF, HSYNC_R => HSR, VSYNC_F => VSF, VSYNC_R => VSR,
        CLKEN_FS => CLKEN_FS, RVBL => '0', DCC => DCC,
        GRID_EN => "00", BORDER_EN => '0', BORDER => BORDER, GRID => GRID,
        R => R, G => G, B => B, BW => BW, VS_N => VS_N, HS_N => HS_N,
        HBL => HBL, VBL => VBL
    );

    VDC : entity work.HUC6270
    generic map (MAX_SPRITES => 64)
    port map (
        CLK => CLK, RST_N => RESET_N, CLR_MEM => '0',
        CPU_CE => CPU_CE, A => A(1 downto 0), DI => DI, DO => VDC_DO,
        CS_N => VDC_CS, WR_N => WR_N, RD_N => RD_N, BUSY_N => BUSY_N, IRQ_N => IRQ_N,
        DCK_CE => CLKEN, HSYNC_F => HSF, HSYNC_R => HSR, VSYNC_F => VSF, VSYNC_R => VSR,
        VD => COLNO, BORDER => BORDER, GRID => GRID, SP64 => '0',
        RAM_A => RAM_A, RAM_DI => RAM_DI, RAM_DO => RAM_DO, RAM_RD => RAM_RD, RAM_WE => RAM_WE,
        BG_EN => '1', SPR_EN => '1',
        IW_DBG => open, VM_DBG => open, CM_DBG => open, SCREEN_DBG => open,
        SOUR_DBG => open, DESR_DBG => open, LENR_DBG => open,
        SPR_X_DBG => open, SPR_Y_DBG => open, SPR_PC_DBG => open, SPR_CG_DBG => open,
        SPR_PAL_DBG => open, SPR_PRIO_DBG => open, SPR_CGX_DBG => open, SPR_CGY_DBG => open,
        SPR_HF_DBG => open, SPR_VF_DBG => open,
        HSW_END_POS_DBG => open, HDS_END_POS_DBG => open, HDISP_END_POS_DBG => open,
        HSW_DBG => open, HDS_DBG => open, HDE_DBG => open,
        VDS_END_POS_DBG => open, VDISP_END_POS_DBG => open, VDE_END_POS_DBG => open
    );

    stim : process
        variable s : unsigned(31 downto 0) := to_unsigned(SEED * 2654435 + 12345, 32);
        variable frames_seen : integer := 0;
        variable irqs : integer := 0;

        impure function rnd(bits : integer) return unsigned is
        begin
            s := lfsr(lfsr(lfsr(s)));
            return s(bits-1 downto 0);
        end function;

        -- one bus write, held for exactly one CPU_CE (as the HuC6280 does),
        -- then one idle CPU cycle
        procedure bus_wr(vce : boolean; addr : integer; d : std_logic_vector(7 downto 0)) is
        begin
            wait until rising_edge(CLK) and CPU_CE = '1';
            A  <= std_logic_vector(to_unsigned(addr, 3));
            DI <= d;
            WR_N <= '0';
            if vce then VCE_CS <= '0'; else VDC_CS <= '0'; end if;
            wait until rising_edge(CLK) and CPU_CE = '1';
            WR_N <= '1'; VCE_CS <= '1'; VDC_CS <= '1';
            wait until rising_edge(CLK) and CPU_CE = '1';
        end procedure;

        procedure vdc_reg(r : integer; v : integer) is
            variable u : unsigned(15 downto 0) := to_unsigned(v, 16);
        begin
            bus_wr(false, 0, std_logic_vector(to_unsigned(r, 8)));
            bus_wr(false, 2, std_logic_vector(u(7 downto 0)));
            bus_wr(false, 3, std_logic_vector(u(15 downto 8)));
        end procedure;

        procedure vram_wr(addr : integer; v : unsigned(15 downto 0)) is
        begin
            vdc_reg(0, addr);                       -- MAWR
            bus_wr(false, 0, x"02");                -- VWR
            bus_wr(false, 2, std_logic_vector(v(7 downto 0)));
            bus_wr(false, 3, std_logic_vector(v(15 downto 8)));
            while BUSY_N = '0' loop wait until rising_edge(CLK); end loop;
        end procedure;

        procedure pal_wr(idx : integer; v : unsigned(8 downto 0)) is
        begin
            bus_wr(true, 2, std_logic_vector(to_unsigned(idx mod 256, 8)));
            bus_wr(true, 3, "0000000" & std_logic(to_unsigned(idx / 256, 1)(0)));
            bus_wr(true, 4, std_logic_vector(v(7 downto 0)));
            bus_wr(true, 5, "0000000" & v(8));
        end procedure;

        -- one SATB entry: Y, X, pattern, attributes
        procedure satb_entry(i : integer; direct : boolean) is
            variable y, x, pat, attr : unsigned(15 downto 0);
        begin
            y    := resize(rnd(9) + 32, 16) and x"03FF";     -- 64 = top of display
            x    := resize(rnd(9) mod 400, 16);               -- 32 = left edge; off both edges too
            pat  := resize(rnd(10), 16);                      -- pattern code, word addr = pat*64
            attr := resize(rnd(16) and x"B98F", 16);          -- VF, CGY, HF, CGX, PRIO, PAL
            if direct then
                vram(16#7F00# + 4*i + 0) := std_logic_vector(y);
                vram(16#7F00# + 4*i + 1) := std_logic_vector(x);
                vram(16#7F00# + 4*i + 2) := std_logic_vector(pat);
                vram(16#7F00# + 4*i + 3) := std_logic_vector(attr);
            else
                vram_wr(16#7F00# + 4*i + 0, y);
                vram_wr(16#7F00# + 4*i + 1, x);
            end if;
        end procedure;

        variable hsr, hdr, cr : integer;
    begin
        -- VRAM: dense random content everywhere, then the SATB
        for i in 0 to 32767 loop
            vram(i) := std_logic_vector(rnd(16));
        end loop;
        for i in 0 to 63 loop
            satb_entry(i, true);
        end loop;
        -- cluster 16 sprites on a few lines so they overlap and fill the
        -- 16-per-line limit (overflow path)
        for i in 0 to 15 loop
            vram(16#7F00# + 4*i + 0) := std_logic_vector(to_unsigned(64 + 100, 16));
            vram(16#7F00# + 4*i + 1) := std_logic_vector(to_unsigned(32 + 12*i, 16));
        end loop;

        RESET_N <= '0';
        for i in 1 to 20 loop wait until rising_edge(CLK); end loop;
        RESET_N <= '1';
        for i in 1 to 20 loop wait until rising_edge(CLK); end loop;

        case DOTCLOCK is
            when 0 =>      hsr := 16#0202#; hdr := 16#041F#; cr := 0;   -- 256 px
            when 1 =>      hsr := 16#0303#; hdr := 16#062B#; cr := 1;   -- 352 px
            when others => hsr := 16#0504#; hdr := 16#0C3F#; cr := 2;   -- 512 px
        end case;
        bus_wr(true, 0, std_logic_vector(to_unsigned(cr, 8)));          -- VCE CR
        vdc_reg(16#0A#, hsr);
        vdc_reg(16#0B#, hdr);
        vdc_reg(16#0C#, 16#0F02#);    -- VPR
        vdc_reg(16#0D#, 16#00EF#);    -- VDR: 240 lines
        vdc_reg(16#0E#, 16#0003#);    -- VCR
        vdc_reg(16#09#, 16#0010#);    -- MWR: 64x32 BAT
        vdc_reg(16#0F#, 16#0010#);    -- DCR: DSR, SATB DMA every vblank
        vdc_reg(16#13#, 16#7F00#);    -- DVSSR
        vdc_reg(16#05#, 16#00C9#);    -- CR: BG + SPR on, IRQ on collision + vblank

        report "TB start DOTCLOCK=" & integer'image(DOTCLOCK) & " SEED=" & integer'image(SEED);

        while frames_seen < FRAMES loop
            -- during the frame: move sprites, write palette, until vsync
            for k in 0 to 40 loop
                exit when VSF = '1';
                satb_entry(to_integer(rnd(6)), false);
                pal_wr(to_integer(rnd(9)), rnd(9));
            end loop;
            wait until rising_edge(CLK) and VSF = '1';
            frames_seen := frames_seen + 1;
            vdc_reg(16#13#, 16#7F00#);    -- DVSSR rewrite: re-arm SATB DMA, as games do
            -- acknowledge IRQs by reading the status register
            if IRQ_N = '0' then irqs := irqs + 1; end if;
            wait until rising_edge(CLK) and CPU_CE = '1';
            A <= "000"; RD_N <= '0'; VDC_CS <= '0';
            wait until rising_edge(CLK) and CPU_CE = '1';
            RD_N <= '1'; VDC_CS <= '1';
            report "FRAME " & integer'image(frames_seen) & " irq_seen=" & integer'image(irqs);
        end loop;

        report "TB DONE DOTCLOCK=" & integer'image(DOTCLOCK) & " frames=" & integer'image(frames_seen);
        done <= true;
        wait;
    end process;
end architecture;
