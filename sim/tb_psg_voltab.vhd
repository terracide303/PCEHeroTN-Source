--
-- tb_psg_voltab.vhd  --  #33: the PSG volume path is no longer a constant zero,
-- and the scale-table + multiply replacement reproduces the original 4096x24
-- product ROM.
--
--   sh sim/run_psg_voltab.sh
--
--  A. DATAPATH FIDELITY (rtl/dprom.vhd only).  Two ROM instances --
--     "HUC6280/voltab.mif" (the full 4096x24 product table, golden) and
--     "HUC6280/scale" (the new 128x24 attenuation table) -- swept over every
--     (sample g, attenuation a).  Asserts  (2g-31) * scale[a]  equals
--     voltab[g][a]  within a stated bound, and that the scale ROM is really
--     initialised (a zero-filled ROM is how a silently-wrong file-init shows
--     up in synthesis).
--
--  B. THE REAL psg.vhd DATAPATH.  The shipping rtl/psg.vhd is instantiated and
--     its internal VT_ADDR is FORCED across a sweep of (sample, attenuation);
--     the resulting VT_DATA is checked against (2*sample-31)*scale[atten].
--     This exercises the actual new logic end to end -- dprom "HUC6280/scale"
--     -> SC_SAMP_D register -> SC_SOFF -> signed multiply -> VT_DATA -- inside
--     the real module.  (VT_ADDR is forced rather than driven through the
--     register file + mix FSM because GHDL mis-simulates psg.vhd's CH
--     record-array register writes -- a pre-existing quirk, unrelated to #33;
--     the same forcing on the pre-#33 code returns voltab[g][a] directly.)
--
-- Pure functional check: no timing, no metastability.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb_psg_voltab is
end entity;

architecture sim of tb_psg_voltab is

    constant CLK_P : time := 10 ns;

    signal clk     : std_logic := '0';
    signal running : boolean := true;

    -- check A: two ROM instances
    signal a_full  : std_logic_vector(11 downto 0) := (others => '0');
    signal a_scale : std_logic_vector(6 downto 0)  := (others => '0');
    signal q_full  : std_logic_vector(23 downto 0);
    signal q_scale : std_logic_vector(23 downto 0);

    -- check B: the real psg
    signal rst_n     : std_logic := '0';
    signal clken     : std_logic := '1';
    signal di        : std_logic_vector(7 downto 0) := (others => '0');
    signal reg_a     : std_logic_vector(3 downto 0) := (others => '0');
    signal we        : std_logic := '0';
    signal dac_latch : std_logic := '0';
    signal ldata     : std_logic_vector(23 downto 0);
    signal rdata     : std_logic_vector(23 downto 0);

begin

    clk <= (not clk) after CLK_P/2 when running else '0';

    full_rom : entity work.dprom
        generic map ( addr_width => 12, data_width => 24,
                      mem_init_file => "HUC6280/voltab.mif" )
        port map ( clock => clk, address => a_full, q => q_full );

    scale_rom : entity work.dprom
        generic map ( addr_width => 7, data_width => 24,
                      mem_init_file => "HUC6280/scale" )
        port map ( clock => clk, address => a_scale, q => q_scale );

    psg_dut : entity work.psg
        port map (
            CLK => clk, CLKEN => clken, RESET_N => rst_n,
            DI => di, A => reg_a, WE => we,
            DAC_LATCH => dac_latch, LDATA => ldata, RDATA => rdata );

    process
        procedure step(n : natural := 1) is
        begin
            for i in 1 to n loop wait until rising_edge(clk); end loop;
        end procedure;

        -- check A
        variable worst      : integer := 0;
        variable worst_g    : integer := 0;
        variable worst_a    : integer := 0;
        variable n_bad      : integer := 0;
        variable n_gold_nz  : integer := 0;
        variable scale_nz   : integer := 0;
        variable recon, gold, e : integer;
        constant BOUND      : integer := 32;      -- 30 measured + margin

        -- check B
        variable vd, want   : integer;
        variable n_b_bad    : integer := 0;
        variable n_b_nz     : integer := 0;
        variable b_worst    : integer := 0;
    begin
        -- ============ A. datapath fidelity ============
        for a in 0 to 127 loop
            a_scale <= std_logic_vector(to_unsigned(a, 7));
            step(2);
            if q_scale /= x"000000" then scale_nz := scale_nz + 1; end if;
        end loop;

        for g in 0 to 31 loop
            for a in 0 to 127 loop
                a_full  <= std_logic_vector(to_unsigned(g*128 + a, 12));
                a_scale <= std_logic_vector(to_unsigned(a, 7));
                step(2);
                recon := (2*g - 31) * to_integer(unsigned(q_scale));
                gold  := to_integer(signed(q_full));
                e := abs(recon - gold);
                if q_full /= x"000000" then n_gold_nz := n_gold_nz + 1; end if;
                if e > worst then worst := e; worst_g := g; worst_a := a; end if;
                if e > BOUND then n_bad := n_bad + 1; end if;
            end loop;
        end loop;

        report "A: scale ROM non-zero entries  = " & integer'image(scale_nz) & " / 128";
        report "A: golden ROM non-zero entries = " & integer'image(n_gold_nz) & " / 4096";
        report "A: worst |recon - voltab|      = " & integer'image(worst) &
               "  at (g=" & integer'image(worst_g) & ", a=" & integer'image(worst_a) & ")";
        report "A: entries over bound (" & integer'image(BOUND) & ")   = " & integer'image(n_bad);

        assert scale_nz >= 60
            report "A FAIL: scale ROM looks un-initialised (zero-filled)" severity failure;
        assert n_gold_nz > 0
            report "A FAIL: golden voltab ROM is empty -- harness broken" severity failure;
        assert n_bad = 0
            report "A FAIL: reconstruction exceeds the bound somewhere" severity failure;

        -- ============ B. the real psg.vhd datapath ============
        rst_n <= '0'; step(8);
        rst_n <= '1'; step(4);

        for g in 0 to 31 loop
            for a in 0 to 127 loop
                a_scale <= std_logic_vector(to_unsigned(a, 7));   -- external scale[a]
                << signal .tb_psg_voltab.psg_dut.VT_ADDR : std_logic_vector(11 downto 0) >>
                    <= force std_logic_vector(to_unsigned(g*128 + a, 12));
                step(4);   -- external ROM (1) + psg dprom (1) + SC_SAMP_D reg (1) + margin

                vd   := to_integer(signed(
                          << signal .tb_psg_voltab.psg_dut.VT_DATA : std_logic_vector(23 downto 0) >> ));
                want := (2*g - 31) * to_integer(unsigned(q_scale));

                if vd /= 0 then n_b_nz := n_b_nz + 1; end if;
                if abs(vd - want) > b_worst then b_worst := abs(vd - want); end if;
                if abs(vd - want) > 0 then n_b_bad := n_b_bad + 1; end if;
            end loop;
        end loop;

        << signal .tb_psg_voltab.psg_dut.VT_ADDR : std_logic_vector(11 downto 0) >> <= release;

        report "B: VT_DATA non-zero over the sweep = " & integer'image(n_b_nz) & " / 4096";
        report "B: VT_DATA vs (2g-31)*scale[a] mismatches = " & integer'image(n_b_bad) &
               "  (worst " & integer'image(b_worst) & ")";

        assert n_b_nz > 2000
            report "B FAIL: psg.vhd VT_DATA is still (near) constant zero" severity failure;
        assert n_b_bad = 0
            report "B FAIL: psg.vhd VT_DATA != (2*sample-31)*scale[atten]" severity failure;

        report "tb_psg_voltab: PASS";
        running <= false;
        wait;
    end process;

end architecture;
