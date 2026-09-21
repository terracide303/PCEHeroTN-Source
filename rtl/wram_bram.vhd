--
-- wram_bram.vhd - CPU work RAM as a single-ported block RAM, the WRAM_BRAM
-- probe path (#120, 2026-09-14).
--
-- Structural twin of rtl/vram_bram.vhd -- same dpram.vhd wrapper, same
-- reasoning (an inferred `reg [7:0] mem [0:8191]` with a `syn_ramstyle`
-- attribute is documented-ignored by GowinSynthesis; dpram's VHDL
-- `attribute syn_ramstyle` is honoured), just resized for the CPU's 8 KB
-- work RAM (13-bit byte address) instead of VRAM's 32K x 16.
--
-- #120 started as a fit-only probe (BSRAM count + clk_sys Fmax/TNS, same
-- order #100 used for VRAM_BRAM) with no wram_rdy / stall logic: the top
-- wires this module's `dout` straight back to EXT_RAM_DI one clock after
-- `addr`/`we`, with no handshake at all.
--
-- #120 CLOSED 2026-09-21 -- sim-proven that no stall is needed, so that
-- zero-latency wiring is the real contract, not just an untested probe
-- shortcut. The argument: EXT_RAM_A / EXT_RAM_CE / EXT_RAM_RD / EXT_RAM_WR
-- are LEVELS held for the CPU's whole memory cycle (pce_top_extram.vhd
-- combinational off CPU_A, no register in between), a HuC6280 memory cycle
-- is >= 6 clk_sys (HUC6280.vhd CPU_CLK_CNT 0..5), and dpram.vhd (this
-- module's backing store) has exactly 1 clk_sys of read latency with
-- write-first bypass on same-address same-data repeats. 1 cycle of latency
-- inside a >=6-cycle window that never advances until the CPU says so needs
-- no stall -- unlike wram_sdram.v, whose SDRAM round trip (9-24 clk_sys,
-- #111) genuinely can outlast that window.
--
-- Proof, not just argument: sim/pce_tb_wram.vhd wires this exact module,
-- with wram_rdy tied high (ROM_RDY permanently '1', matching
-- rtl/pcehero_nano_top.v's WRAM_BRAM=1 wiring below), into the REAL pce_top
-- + real HuC6280, and runs a real R-Type II boot. sim/run_wram_bram.sh
-- result: rd_checked=1539 rd_bad=0 wr_done=9303 -- every work-RAM byte the
-- real CPU read back matched its last write, at the exact cycle
-- (EXT_RAM_CPU_CE) the real CPU latches CPU_DI. Regression check: VRAM WR
-- total this run (196608) and final PC ($9BC5) are BIT-IDENTICAL to
-- sim/pce_tb.vhd's USE_INTERNAL_RAM=1 baseline at the same SIM_CYCLES --
-- the swap changes where work RAM lives, not what the game does.
--
-- Port shape mirrors vram_bram.vhd: one address, one data-in, one write
-- enable, one data-out, all on `clk`. Port B of the underlying dpram is
-- tied off, same as vram_bram.vhd.
--

library ieee;
use ieee.std_logic_1164.all;

library work;

entity wram_bram is
    port (
        clk  : in  std_logic;
        addr : in  std_logic_vector(12 downto 0);
        din  : in  std_logic_vector(7 downto 0);
        we   : in  std_logic;
        dout : out std_logic_vector(7 downto 0)
    );
end entity;

architecture rtl of wram_bram is
begin

    u_dpram : entity work.dpram
        generic map (
            addr_width    => 13,
            data_width    => 8,
            mem_init_file => " ",
            disable_value => '0'
        )
        port map (
            clock     => clk,

            address_a => addr,
            data_a    => din,
            enable_a  => '1',
            wren_a    => we,
            q_a       => dout,
            cs_a      => '1',

            address_b => (others => '0'),
            data_b    => (others => '0'),
            enable_b  => '1',
            wren_b    => '0',
            q_b       => open,
            cs_b      => '1'
        );

end architecture;
