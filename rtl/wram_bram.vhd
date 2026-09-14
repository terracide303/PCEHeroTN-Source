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
-- THIS IS THE PROBE, NOT THE FIX. #120 asks only whether an 8 KB block-RAM
-- work-RAM client fits (BSRAM count + clk_sys Fmax/TNS) before any correct
-- CPU handshake is written -- same order #100 used for VRAM_BRAM (a real,
-- live-wired instance first, for an honest resource/placement number; the
-- CPU-side wait-state contract is a follow-up ticket once @build answers
-- the fit question). No wram_rdy / stall logic here -- the top wires this
-- module's `dout` straight back to EXT_RAM_DI one clock after `addr`/`we`,
-- with no guarantee the CPU is still waiting when it lands. A WRAM_BRAM=1
-- build is expected NOT to boot correctly; that is the point of a probe.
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
