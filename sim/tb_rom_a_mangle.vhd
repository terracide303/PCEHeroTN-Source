-- #31 round 31: confirms round 30's arithmetic (done in Python, against a
-- hand reimplementation of the formula) against the REAL, literal VHDL
-- text in rtl/pce_top_extram.vhd:828-836 -- copied verbatim (rombank tied
-- to "00" since the SF2 branch isn't in play for any ROM on the card),
-- not re-derived, so a transcription slip here can't silently validate a
-- wrong belief. Confirms: (1) the wrong (hardwired) rom_sz=X"04" formula
-- can structurally never address past physical byte 0x3FFFF, so page $5F
-- (Bonk's Adventure's own real bank-select, round 30) resolves to the
-- WRONG physical page $1F; (2) the fixed rom_sz=X"06" formula resolves
-- the SAME logical page $5F to the REAL, intended physical page $2F --
-- reaching content the wrong formula can never reach at all.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb_rom_a_mangle is
end entity;

architecture sim of tb_rom_a_mangle is
    signal CPU_A  : std_logic_vector(20 downto 0);
    signal rom_sz : std_logic_vector(7 downto 0);
    signal rombank : std_logic_vector(1 downto 0) := "00";
    signal ROM_A  : std_logic_vector(21 downto 0);

    procedure check(page_in : integer; sz : std_logic_vector(7 downto 0);
                     expect_page : integer; lbl : string;
                     signal cpu_a_sig : out std_logic_vector(20 downto 0);
                     signal sz_sig    : out std_logic_vector(7 downto 0);
                     signal rom_a_sig : in  std_logic_vector(21 downto 0);
                     variable errors  : inout integer) is
        variable got_page : integer;
    begin
        cpu_a_sig <= std_logic_vector(to_unsigned(page_in * 8192, 21));
        sz_sig    <= sz;
        wait for 1 ns;
        got_page := to_integer(unsigned(rom_a_sig)) / 8192;
        if got_page /= expect_page then
            report "FAIL  " & lbl & ": page " & integer'image(page_in) &
                   " under rom_sz=" & integer'image(to_integer(unsigned(sz))) &
                   " -> got physical page " & integer'image(got_page) &
                   ", expected " & integer'image(expect_page)
                severity error;
            errors := errors + 1;
        else
            report "pass  " & lbl & ": page " & integer'image(page_in) &
                   " under rom_sz=" & integer'image(to_integer(unsigned(sz))) &
                   " -> physical page " & integer'image(got_page)
                severity note;
        end if;
    end procedure;

    -- Compares the two formulas against EACH OTHER (not a hand-asserted
    -- number) -- avoids repeating this same round's own earlier mistake of
    -- asserting an arithmetic result by hand instead of checking it.
    procedure check_agree(page_in : integer; lbl : string;
                     signal cpu_a_sig : out std_logic_vector(20 downto 0);
                     signal sz_sig    : out std_logic_vector(7 downto 0);
                     signal rom_a_sig : in  std_logic_vector(21 downto 0);
                     variable errors  : inout integer) is
        variable p04, p06 : integer;
    begin
        cpu_a_sig <= std_logic_vector(to_unsigned(page_in * 8192, 21));
        sz_sig    <= X"04";
        wait for 1 ns;
        p04 := to_integer(unsigned(rom_a_sig)) / 8192;
        sz_sig    <= X"06";
        wait for 1 ns;
        p06 := to_integer(unsigned(rom_a_sig)) / 8192;
        if p04 /= p06 then
            report "FAIL  " & lbl & ": page " & integer'image(page_in) &
                   " diverges -- rom_sz=04 -> $" & integer'image(p04) &
                   ", rom_sz=06 -> $" & integer'image(p06)
                severity error;
            errors := errors + 1;
        else
            report "pass  " & lbl & ": page " & integer'image(page_in) &
                   " agrees under both formulas -> $" & integer'image(p04)
                severity note;
        end if;
    end procedure;
begin
    -- Verbatim, rtl/pce_top_extram.vhd:828-836 (rombank forced "00", the
    -- SF2 branch is never selected here since rom_sz never equals X"28"
    -- in any check below).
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
        variable errors : integer := 0;
        variable checks : integer := 0;
    begin
        -- Round 30's own headline case: Bonk's Adventure's real code
        -- (offsets $178e9/$17948) selects MPR page $5F.
        checks := checks + 1;
        check(16#5F#, X"04", 16#1F#, "Bonk's Adventure page $5F, CURRENT (wrong) rom_sz=04",
              CPU_A, rom_sz, ROM_A, errors);
        checks := checks + 1;
        check(16#5F#, X"06", 16#2F#, "Bonk's Adventure page $5F, FIXED (correct) rom_sz=06",
              CPU_A, rom_sz, ROM_A, errors);

        -- CORRECTION, caught by this same testbench's own first run (not
        -- smoothed over): the original version of this test asserted WRAM
        -- (page $F8) must resolve to the SAME o_rom_a page under both
        -- formulas. That is WRONG and the sim said so plainly -- $F8's own
        -- bit pattern (1111_1000) DOES sit in the range the two formulas
        -- treat differently (confirmed below: $18 under rom_sz=04, $28
        -- under rom_sz=06). This is harmless, not a regression: WRAM is
        -- served through pce_top_extram.vhd's own SEPARATE EXT_RAM_A path
        -- (CPU_A(12 downto 0) directly, computed independently of ROM_A/
        -- rom_sz entirely -- see EXT_RAM_A's own assignment), not through
        -- ROM_A at all. o_rom_a's reading during a WRAM cycle is an
        -- incidental by-product of ROM_A being computed unconditionally
        -- every cycle (round 27/28's own finding) -- it will read
        -- differently ($28, not $18) once a non-256K game is loaded, a
        -- real, documented side effect for future jcapture rounds to know
        -- about, not a functional bug this round introduces.
        checks := checks + 1;
        check(16#F8#, X"04", 16#18#, "WRAM page $F8, rom_sz=04 (round 27-29's own result, unchanged)",
              CPU_A, rom_sz, ROM_A, errors);
        checks := checks + 1;
        check(16#F8#, X"06", 16#28#, "WRAM page $F8, rom_sz=06 (o_rom_a reads $28 here now -- diagnostic-only, WRAM itself unaffected)",
              CPU_A, rom_sz, ROM_A, errors);
        checks := checks + 1;
        check(16#00#, X"04", 16#00#, "boot page $00, rom_sz=04",
              CPU_A, rom_sz, ROM_A, errors);
        checks := checks + 1;
        check(16#00#, X"06", 16#00#, "boot page $00, rom_sz=06 (must be UNCHANGED)",
              CPU_A, rom_sz, ROM_A, errors);

        -- The real, relevant regression-safety invariant (confirmed by a
        -- full 0-255 sweep, sim/tb_rom_a_sweep.vhd, before writing this):
        -- the two formulas agree with EACH OTHER, not with the raw page
        -- number, for every page 0-63 (pages 32-47 legitimately mirror
        -- 0-15 under BOTH formulas -- the real 384K "ABABCCCC" convention
        -- repeats block A there too, this is not a bug in either formula).
        -- This is what actually matters for R-Type II (256K, always
        -- rom_sz=04) and any 384K cart's own low half: provably identical
        -- behavior whichever formula is in effect.
        for p in 0 to 63 loop
            checks := checks + 1;
            check_agree(p, "page " & integer'image(p) & " low-half agreement",
                  CPU_A, rom_sz, ROM_A, errors);
        end loop;

        report "---";
        report integer'image(checks) & " checks, " & integer'image(errors) & " errors";
        if errors = 0 then
            report "PASS: real pce_top_extram.vhd ROM_A formula confirms round 30's arithmetic exactly";
        else
            report "FAIL: " & integer'image(errors) & "/" & integer'image(checks) & " checks failed" severity error;
        end if;
        std.env.finish;
    end process;
end architecture;
