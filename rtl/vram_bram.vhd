--
-- vram_bram.vhd - VRAM as a single-ported block RAM, the VRAM_BRAM = 1 path.
--
-- #96 (2026-09-07). A thin wrapper on rtl/dpram.vhd -- the vendor-neutral
-- block-RAM entity every other block RAM in the PC Engine core already goes
-- through, and the one that packs into BSRAM cleanly on every VRAM_BRAM = 0
-- build (20/46). VRAM's fixed geometry (32768 x 16) is baked in here so the
-- Verilog top instantiates it with a plain std_logic port list and no
-- generics crossing the language boundary.
--
-- Replaces the inferred `reg [15:0] vram_mem [0:32767]` that lived in
-- pcehero_nano_top.v's VRAM_BRAM branch. That array carried an
-- attribute-form `(* syn_ramstyle = "block_ram" *)` -- the form
-- gowinsynthesis is documented to ignore (Workshop/howto/gowin-toolchain.md)
-- -- and the 2026-09-07 measurement built it partly from fabric: ~6400 LUT4 /
-- ~2500 registers over the VRAM_BRAM = 0 baseline (docs/BUILD_NOTES.md,
-- @build). dpram forces block RAM through a VHDL `attribute syn_ramstyle`,
-- which the tool does honour.
--
-- The VDC drives one address (RAM_A) with RAM_RD / RAM_WE as mutually
-- exclusive slots, so a single port is enough. Port B of the dpram is tied
-- off. Read latency is one clock (q valid the cycle after the address),
-- which is the contract the real huc6270 fetch schedule expects
-- (source/mister/pce_top.vhd wires VRAM0 to this same entity). Writes are
-- write-first via dpram's internal bypass -- the reference
-- read-during-write mode; the old inferred array was read-first, a silent
-- divergence that only did not bite because RAM_RD and RAM_WE never coincide.
--

library ieee;
use ieee.std_logic_1164.all;

library work;

entity vram_bram is
    port (
        clk  : in  std_logic;
        addr : in  std_logic_vector(14 downto 0);
        din  : in  std_logic_vector(15 downto 0);
        we   : in  std_logic;
        dout : out std_logic_vector(15 downto 0)
    );
end entity;

architecture rtl of vram_bram is
begin

    u_dpram : entity work.dpram
        generic map (
            addr_width    => 15,
            data_width    => 16,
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
