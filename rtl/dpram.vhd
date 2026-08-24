--
-- dpram.vhd - vendor-neutral replacement for MiSTer's Altera dpram
--
-- This is the whole vendor port. Every block RAM in the PC Engine core goes
-- through this one entity, and it was the only Altera-specific file outside
-- cd/ (see docs/PORTING.md). Everything else -- CPU, microcode, VDC, VCE, PSG
-- -- is plain VHDL and needs no changes.
--
-- The interface is copied exactly from source/mister/dpram.vhd, generics,
-- ports and defaults alike, so not one instantiation site has to change.
--
-- Behaviour reproduced from the altsyncram parameters it replaces:
--
--   operation_mode              BIDIR_DUAL_PORT  -- both ports read and write
--   clock0 = clock1 = clock                      -- one clock, not two
--   clocken0/1                  enable_a/enable_b
--   outdata_reg_*               UNREGISTERED     -- q valid one clock after address
--   read_during_write_mode_*    NEW_DATA_NO_NBE_READ
--
-- That last one is the trap flagged in docs/PORTING.md. It means **write
-- first**: reading an address on the same cycle it is written returns the NEW
-- data, not the old. Block RAM primitives differ on this and several default
-- to read-first, so it is not left to inference here -- there is an explicit
-- bypass below that forces the correct answer whatever the primitive does.
--
-- Getting it wrong would not fail loudly. It would look like occasional wrong
-- pixels or a sprite fetching stale data, which is exactly the kind of fault
-- that costs days.
--
-- SPDX-License-Identifier: see ../README.md -- licence of the upstream tree is
-- unsettled and this file is a derivative of its interface.
--

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity dpram is
    generic (
        addr_width    : integer := 8;
        data_width    : integer := 8;
        mem_init_file : string := " ";
        disable_value : std_logic := '1'
    );
    port (
        clock     : in  std_logic;

        address_a : in  std_logic_vector(addr_width-1 downto 0);
        data_a    : in  std_logic_vector(data_width-1 downto 0) := (others => '0');
        enable_a  : in  std_logic := '1';
        wren_a    : in  std_logic := '0';
        q_a       : out std_logic_vector(data_width-1 downto 0);
        cs_a      : in  std_logic := '1';

        address_b : in  std_logic_vector(addr_width-1 downto 0) := (others => '0');
        data_b    : in  std_logic_vector(data_width-1 downto 0) := (others => '0');
        enable_b  : in  std_logic := '1';
        wren_b    : in  std_logic := '0';
        q_b       : out std_logic_vector(data_width-1 downto 0);
        cs_b      : in  std_logic := '1'
    );
end entity;

architecture rtl of dpram is

    type ram_t is array (0 to 2**addr_width - 1)
        of std_logic_vector(data_width-1 downto 0);

    -- Initialisation from a hex file, one word of `data_width` bits per line,
    -- as produced by tools/mif2hex.py. Altera read a .mif here, which Gowin
    -- will not; converting is easier than teaching it to.
    --
    -- A missing or short file leaves the remainder zero rather than failing,
    -- because only two instances use this at all and the rest pass " ".
    -- **Check the converted data** -- a wrong volume table gives sound that
    -- plays but is subtly wrong, not an error.
    impure function init_from_file return ram_t is
        file     f    : text;
        variable l    : line;
        variable ok   : boolean;
        variable word : std_logic_vector(data_width-1 downto 0);
        variable ram  : ram_t := (others => (others => '0'));
        variable st   : file_open_status;
    begin
        if mem_init_file = " " or mem_init_file = "" then
            return ram;
        end if;
        file_open(st, f, mem_init_file, read_mode);
        if st /= open_ok then
            return ram;
        end if;
        for i in ram'range loop
            exit when endfile(f);
            readline(f, l);
            hread(l, word, ok);
            if ok then
                ram(i) := word;
            end if;
        end loop;
        file_close(f);
        return ram;
    end function;

    shared variable ram : ram_t := init_from_file;

    signal q0        : std_logic_vector(data_width-1 downto 0) := (others => '0');
    signal q1        : std_logic_vector(data_width-1 downto 0) := (others => '0');

    -- write-first bypass, see the header
    signal bypass_a  : std_logic := '0';
    signal bypass_b  : std_logic := '0';
    signal held_a    : std_logic_vector(data_width-1 downto 0) := (others => '0');
    signal held_b    : std_logic_vector(data_width-1 downto 0) := (others => '0');

    signal we_a      : std_logic;
    signal we_b      : std_logic;

begin

    -- cs gates writing, exactly as the original did with `wren_a and cs_a`
    we_a <= wren_a and cs_a;
    we_b <= wren_b and cs_b;

    -- Port A. Two separate processes on the same shared variable is the
    -- canonical true-dual-port description, and is what the tools recognise.
    process (clock)
    begin
        if rising_edge(clock) then
            if enable_a = '1' then
                if we_a = '1' then
                    ram(to_integer(unsigned(address_a))) := data_a;
                end if;
                q0 <= ram(to_integer(unsigned(address_a)));

                -- Forcing write-first rather than trusting the primitive:
                -- remember what was written and mux it over the read below.
                bypass_a <= we_a;
                held_a   <= data_a;
            end if;
        end if;
    end process;

    process (clock)
    begin
        if rising_edge(clock) then
            if enable_b = '1' then
                if we_b = '1' then
                    ram(to_integer(unsigned(address_b))) := data_b;
                end if;
                q1 <= ram(to_integer(unsigned(address_b)));

                bypass_b <= we_b;
                held_b   <= data_b;
            end if;
        end if;
    end process;

    -- Output muxing, copied from the original: when a port is not selected it
    -- reads as disable_value rather than as memory contents. VRAM0 passes
    -- disable_value => '0' and the VDC relies on it.
    q_a <= (others => disable_value) when cs_a = '0' else
           held_a                    when bypass_a = '1' else
           q0;

    q_b <= (others => disable_value) when cs_b = '0' else
           held_b                    when bypass_b = '1' else
           q1;

end architecture;
