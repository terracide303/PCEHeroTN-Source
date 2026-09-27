-- #31 round 31: full 0-255 MPR-page sweep of rtl/pce_top_extram.vhd's real
-- ROM_A cartridge-mangling formula (copied verbatim, see tb_rom_a_mangle.vhd
-- for the same copy with a full provenance note), comparing rom_sz=X"04"
-- (256K, the current hardwired value) against rom_sz=X"06" (384K, the
-- correct value for Bonk's Adventure/Dungeon Explorer's real size) and
-- printing every page where they disagree. Built to get REAL ground truth
-- after a hand-derived Python sweep (round 30) turned out to disagree with
-- this real VHDL on one specific case (WRAM page $F8) -- this file is what
-- actually settled it, not another round of hand arithmetic. Not a
-- pass/fail test (see tb_rom_a_mangle.vhd for that); a diagnostic table.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb_rom_a_sweep is
end entity;

architecture sim of tb_rom_a_sweep is
    signal CPU_A  : std_logic_vector(20 downto 0);
    signal rom_sz : std_logic_vector(7 downto 0);
    signal rombank : std_logic_vector(1 downto 0) := "00";
    signal ROM_A  : std_logic_vector(21 downto 0);
begin
    ROM_A <=   "00000"&CPU_A(16 downto 0)                                       when rom_sz = X"02"
          else "0000"&CPU_A(17 downto 0)                                        when rom_sz = X"04"
          else "000"&CPU_A(19)&(CPU_A(17) and not CPU_A(19))&CPU_A(16 downto 0) when rom_sz = X"06"
          else "000"&CPU_A(18 downto 0)                                         when rom_sz = X"08"
          else "00" &CPU_A(19)&(CPU_A(18) and not CPU_A(19))&CPU_A(17 downto 0) when rom_sz = X"0C"
          else (CPU_A(19) and (rombank(0) and rombank(1)))
              &(CPU_A(19) and (rombank(0) xor rombank(1)))
              &(CPU_A(19) and not rombank(0))&CPU_A(18 downto 0)                when rom_sz = X"28"
          else "00"&CPU_A(19 downto 0);

    process
        variable p04, p06 : integer;
    begin
        rom_sz <= X"04";
        for p in 0 to 255 loop
            CPU_A <= std_logic_vector(to_unsigned(p * 8192, 21));
            wait for 1 ns;
            p04 := to_integer(unsigned(ROM_A)) / 8192;
            rom_sz <= X"06";
            wait for 1 ns;
            p06 := to_integer(unsigned(ROM_A)) / 8192;
            if p04 /= p06 then
                report "page $" & integer'image(p) & " : rom_sz=04 -> $" & integer'image(p04) &
                       "   rom_sz=06 -> $" & integer'image(p06);
            end if;
            rom_sz <= X"04";
        end loop;
        report "sweep done";
        std.env.finish;
    end process;
end architecture;
