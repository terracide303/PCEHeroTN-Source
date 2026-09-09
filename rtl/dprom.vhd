--
-- dprom.vhd - a synchronous ROM, for the PSG volume table.
--
-- Added 2026-08-24 in response to the third build (docs/BUILD_NOTES.md):
--
--     ERROR (IF0008): The number(98304) of LUT4 used to infer "ram" exceeds
--     the resource limit(20736)
--
-- 98304 is 4096 x 24 -- the volume table, `VT` in psg.vhd. Gowin declined to
-- map it to block RAM and built it out of LUTs instead, at roughly 4.7x the
-- whole chip's LUT budget.
--
-- Why that instance and no other: **24 bits is wider than a Gowin BSRAM port
-- in true-dual-port mode**, which tops out at 18. Every other dpram in the
-- core is 16 bits or narrower (VRAM 16, work RAM 8, palette 9, SAT 16, sprite
-- line buffers 9) and fits. VT is the only one over.
--
-- And it does not need true dual port. Its port map wires `address_a` and
-- `q_a` and nothing else -- no writes on either port. It is a ROM that was
-- being built as a bidirectional dual-port RAM, complete with the write-first
-- bypass logic in dpram.vhd that it can never use.
--
-- So this is a plain single-port synchronous ROM. Single-port BSRAM supports
-- wider words than the dual-port modes, and a constant array with a registered
-- read is the template every tool recognises.
--
-- Init data comes from rtl/init_pkg.vhd, same as dpram, and for the same
-- reason -- see that file's header.
--
-- UNTESTED. No Gowin build has been run.
--

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library work;
use work.pce_init_pkg.all;

entity dprom is
    generic (
        addr_width    : integer := 12;
        data_width    : integer := 24;
        mem_init_file : string  := " ";
        -- #34 (2026-09-09): "block_rom" keeps this in BSRAM (the default, right
        -- for the 4096-deep voltab / palette ROMs). "logic" forces LUT ROM --
        -- used for the 128x24 PSG "scale" table so it stops occupying a whole
        -- BSRAM block on a die that is at 46/46, freeing the placer for the #94
        -- CPU-ALU -> {VDC REGS / PSG WF_DATA} cone.  GowinSynthesis honours
        -- syn_romstyle "logic"; if a build rejects the value, "registers" is the
        -- other accepted spelling.
        rom_style     : string  := "block_rom"
    );
    port (
        clock   : in  std_logic;
        address : in  std_logic_vector(addr_width-1 downto 0);
        enable  : in  std_logic := '1';
        q       : out std_logic_vector(data_width-1 downto 0)
    );
end entity;

architecture rtl of dprom is

    type rom_t is array (0 to 2**addr_width - 1)
        of std_logic_vector(data_width-1 downto 0);

    function init_rom return rom_t is
        variable r : rom_t := (others => (others => '0'));
    begin
        if mem_init_file = "HUC6280/voltab.mif" then
            for i in INIT_VOLTAB'range loop
                if i <= r'high then
                    r(i) := INIT_VOLTAB(i)(data_width-1 downto 0);
                end if;
            end loop;
        elsif mem_init_file = "HUC6280/scale" then
            -- #33: the PSG attenuation ("scale") table -- the g=16 row of the
            -- full 4096x24 product table (voltab[16][a], where 2*16-31 = 1).
            -- psg.vhd multiplies it by (2*sample-31). ~128 words, one block or
            -- a LUT ROM, versus ~8 blocks for the full product table.
            for i in 0 to r'high loop
                if (2048 + i) <= INIT_VOLTAB'high then
                    r(i) := INIT_VOLTAB(2048 + i)(data_width-1 downto 0);
                end if;
            end loop;
        elsif mem_init_file = "huc6260_palette_init.mif" then
            for i in INIT_PALETTE'range loop
                if i <= r'high then
                    r(i) := INIT_PALETTE(i)(data_width-1 downto 0);
                end if;
            end loop;
        end if;
        return r;
    end function;

    -- A constant, not a signal: nothing writes it, and this is the clearest
    -- statement to the tools that it is read-only.
    constant rom : rom_t := init_rom;

    -- Force block RAM, do not let this become LUT-based memory.
    --
    -- Build 4 (docs/BUILD_NOTES.md) came in 19% over on LOGIC while block RAM
    -- inference succeeded -- and the report showed 53 SSRAMs, which is Gowin's
    -- LUT-built memory. Small instances were being spent out of the resource
    -- that is short, while the one with room went unused.
    --
    -- This is the cheap direction: trade logic we do not have for block RAM we
    -- do. If a later build reports block RAM over budget instead, this is the
    -- first thing to reconsider.
    -- syn_romstyle, not syn_ramstyle: this is a constant, and the ROM
    -- attribute is the one that applies to it.
    -- #34: driven by the `rom_style` generic now (default "block_rom") so the
    -- small 128x24 PSG scale table can be pushed to "logic" without moving the
    -- 4096-deep ROMs off BSRAM.  A generic is a static expression -- legal in an
    -- attribute spec and honoured by GowinSynthesis (Synplify family).
    attribute syn_romstyle : string;
    attribute syn_romstyle of rom : constant is rom_style;


begin

    process (clock)
    begin
        if rising_edge(clock) then
            if enable = '1' then
                q <= rom(to_integer(unsigned(address)));
            end if;
        end if;
    end process;

end architecture;
