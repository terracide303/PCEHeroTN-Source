-- pce_tb.vhd -- GHDL testbench for the PCEHeroTN interrupt path.
--
-- See docs/SIM_PLAN.md for the full rationale. This instantiates work.pce_top
-- (rtl/pce_top_extram.vhd) directly with everything Verilog (SDRAM, ROM
-- loader, HDMI) replaced by simple VHDL stubs: a 256KB ROM array loaded from
-- a .pce file, and a 32K x 16 VRAM array. Both are proven working on
-- hardware already -- this exists to run the pure-VHDL interrupt path
-- (huc6270, huc6260, HUC6280, pce_top_extram) without a build-flash cycle,
-- without any diagnostic competing for FPGA placement, and with the one
-- experiment hardware cannot run: the same boot with VRAM zeroed vs garbage.
--
-- FIDELITY CEILING (#95, docs/SIM_NOTES.md 2026-09-07): a free-running boot on
-- this bench is trustworthy only to ~cyc 4M. After that the main line is stuck
-- in the $E233-$E239 ROM self-loop -- $E228 JMP ($3292) through work RAM the
-- boot left at $0000 (the #77 class, not an RTL fault) -- and only the vblank
-- ISR keeps drawing. The #88 golden (R-Type II "R" emblem) is everything this
-- bench assembles; the full title never comes up in pure VHDL.
--
-- Simulates logic, not implementation. No timing violations, no
-- metastability, no Fmax -- see docs/SIM_PLAN.md's ground rules.
--
-- Generics let one binary run every mode this plan needs:
--   ROM_PATH   path to the .pce to load. Defaults to roms/game.pce, this
--              repo's committed R-Type II; see sim/README.md.
--   VRAM_INIT  "zeros" or "garbage" -- the step 6 experiment.
--   SIM_CYCLES how many clk_sys cycles to run after reset releases.
--   ROM_LATENCY cycles of registered ROM latency (0 = instant, per the plan's
--               "infinitely fast ROM" starting point; re-run non-zero once
--               the boot question is answered, to rule out the stub itself).

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity pce_tb91 is
    generic (
        ROM_PATH    : string  := "roms/game.pce";
        VRAM_INIT   : string  := "zeros";
        SIM_CYCLES  : natural := 4_000_000;
        ROM_LATENCY : natural := 0;
        -- #81: r9_analysis.md's crash hypothesis needs a LIVE 6280 timer and a
        -- serviceable IRQ, neither of which this bench produces on its own
        -- (HUC6280.vhd resets TMR_EN<='0'; the boot's SEI is never followed by
        -- a CLI in-window -- see docs/SIM_NOTES.md 2026-09-04 / #77).
        --   TIQ_INJECT=1  force TMR_EN='1' (live timer only)
        --   TIQ_INJECT=2  also hold P(FLAG_I)='0' for TIQ_FLAGI_CYCLES so one
        --                 timer IRQ can actually be taken
        -- Injection arms once PC is past the reset-routine TAI at $E140. This
        -- is an INJECTED PREMISE, not a hardware observation: it asks "IF the
        -- timer is live and an IRQ can be taken, does the CPU then derail to
        -- r9_analysis.md's $E231 BRK loop?"
        TIQ_INJECT       : natural := 0;
        -- cap on the FLAG_I / TMR_IRQ force window (clk_sys cycles). Kept well
        -- under the ~570-cycle branch-free stretch between the TAI and $F3xx.
        TIQ_FLAGI_CYCLES : natural := 400;
        -- ===== #91 rung-3: the VRAM read-return path under test ==============
        --   RETURN_MODEL = "ref"    reference dpram contract: VDC drives the
        --                           address combinationally, data is registered
        --                           and returned exactly 1 CLK later. This is
        --                           rtl/dpram.vhd / the VRAM_BRAM=1 branch.
        --   RETURN_MODEL = "sdram"  the shipped VRAM_BRAM=0 path shape: the
        --                           address is registered 1 CLK (pcehero_nano_top
        --                           .v:638), then RET_LAT more CLK of windowed
        --                           access (pce_sdram_ctrl: 9 clk_ram + SYNC),
        --                           then the data is returned COMBINATIONALLY
        --                           with NO matching return register
        --                           (pcehero_nano_top.v:657).
        RETURN_MODEL : string  := "ref";
        RET_LAT      : natural := 9;   -- sdram model: extra CLK after the input reg
        SYNC_MOD     : natural := 0;   -- sdram model: 0=off, else access starts
                                      -- only on a CLK where (cyc mod SYNC_MOD)=0
        TRACE_LO     : natural := 0;   -- per-cycle slot trace window (cycle_ctr)
        TRACE_HI     : natural := 0;
        -- #88: a long boot-to-drawn-screen run. QUIET=1 silences the per-write /
        -- per-HSYNC report flood (the dominant GHDL cost) and leaves a sparse
        -- PROGRESS line every PROG_EVERY cycles carrying PC, VRAM write count and
        -- the BAT ($0000..$07FF) non-zero-word count -- the thing #88 is waiting
        -- to become non-zero. SNAP_EVERY>0 also writes sim/vram_snap_<cyc>.txt at
        -- each boundary so a killed long run still leaves a trail.
        QUIET      : natural := 0;
        PROG_EVERY : natural := 500_000;
        SNAP_EVERY : natural := 0
    );
end entity pce_tb91;

architecture sim of pce_tb91 is

    -- Real clk_sys period: 43.2 MHz, so cycle counts here map to hardware.
    constant CLK_PERIOD : time := 23.148 ns;

    -- COLD_RESET must outlast the internal work-RAM clear sweep. That sweep
    -- is driven by pce_top_extram's CLR_A, a free-running 13-bit counter
    -- (8192 entries -- the work RAM's real size), not the 32768 the plan
    -- cited: that number is VRAM's word count in pcehero_rom_top.v's
    -- VRAM_BRAM array comment, a different thing entirely, and VRAM is NOT
    -- swept by COLD_RESET in this design -- see the deviation note in
    -- sim/README.md. 8192 is the real minimum; held far past it for margin.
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

    -- VRAM0: the one whose power-up contents this whole exercise is about.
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
    -- Idle high, no buttons. NOT zeros -- zeros reads as every button held.
    signal JOY_IN  : std_logic_vector(3 downto 0) := "1111";

    signal CD_EN      : std_logic := '0';
    signal EXT_RAM_A  : std_logic_vector(21 downto 0);
    signal EXT_RAM_DO : std_logic_vector(7 downto 0);
    signal EXT_RAM_DI : std_logic_vector(7 downto 0) := (others => '0');
    signal EXT_RAM_CE : std_logic;
    signal EXT_RAM_RD : std_logic;
    signal EXT_RAM_WR : std_logic;
    signal AC_EN      : std_logic := '0';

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

    -- The six sticky VDC diagnostic PORTS (GUARD_HIT, VDISP_FELL, DCK_SEEN,
    -- ANY_REG_WR, CR_WRITTEN, IE_VC_SET) were removed from pce_top_extram.vhd
    -- on 2026-09-01. The same information is observed here through the `obs`
    -- block's external names into VDC0's internals instead -- no RTL port.

    -- ROM stub storage. 256KB, matches ROM_SZ=4's mirroring.
    type rom_array_t is array (0 to 262143) of std_logic_vector(7 downto 0);
    shared variable rom_mem : rom_array_t := (others => (others => '0'));
    signal rom_loaded_ok : boolean := false;
    signal rom_bytes     : natural := 0;

    -- VRAM0 stub storage. 32K x 16, the real hardware size.
    -- This is also the #91 ZERO-LATENCY SHADOW: written the instant the VDC
    -- asserts VRAM0_WE, so vram_mem(a) is always "what a correct 1-cycle RAM
    -- would return for address a right now".
    type vram_array_t is array (0 to 32767) of std_logic_vector(15 downto 0);
    shared variable vram_mem : vram_array_t;

    -- #91 read-return-path instrumentation, shared arch <-> obs block.
    signal m91_checks   : natural := 0;                       -- VDC fetch latches seen
    signal m91_mismatch : natural := 0;                       -- ... that got the wrong word
    signal m91_first_c  : natural := 0;
    signal m91_first_a  : std_logic_vector(14 downto 0) := (others => '0');
    signal m91_first_exp: std_logic_vector(15 downto 0) := (others => '0');
    signal m91_first_got: std_logic_vector(15 downto 0) := (others => '0');
    -- per dot-phase mismatch histogram (DOT_CNT 0..7), to show it is a timing
    -- relationship not a random one.
    type   phase_hist_t is array (0 to 7) of natural;
    signal m91_ph_chk   : phase_hist_t := (others => 0);
    signal m91_ph_mis   : phase_hist_t := (others => 0);
    type   natural_vector_t is array (natural range <>) of natural;

    -- #94 reconciliation: split the fetch-latch count by whether the fetch
    -- ADDRESS moved since the previous latch. tb_vram91.v (synthetic VDC) reads
    -- a distinct address every read slot and reports ~99.7 % stale; the real VDC
    -- in this bench's boot window scans only $0000/$0001, so a stale (previous-
    -- access) latch still returns the correct word except at the address
    -- transitions. If mismatch|addr-changed here is ~100 %, the two benches
    -- agree on the mechanism and 12.7 % vs 99.7 % is purely address diversity.
    signal m91_prev_a_v : std_logic := '0';
    signal m91_prev_a   : std_logic_vector(14 downto 0) := (others => '0');
    signal m91_chg      : natural := 0;   -- latches where addr /= previous latch addr
    signal m91_chg_mis  : natural := 0;   -- ... and the latched word was stale
    signal m91_same     : natural := 0;   -- latches where addr == previous latch addr
    signal m91_same_mis : natural := 0;   -- ... and the latched word was stale (expect ~0)

    -- Deterministic "garbage" fill: a simple xorshift LFSR seeded fixed, so
    -- zeros vs garbage runs are reproducible and comparable (step 6).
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
            MAX_SPRITES => 64, USE_INTERNAL_RAM => 1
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
            EXT_RAM_RD => EXT_RAM_RD, EXT_RAM_WR => EXT_RAM_WR, AC_EN => AC_EN,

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

    -- External names into the DUT's internals -- VHDL-2008, zero RTL change.
    -- Preferred over new debug ports: two of those have already broken
    -- timing on hardware (docs/BUILD_NOTES.md), and simulation has no
    -- placement to compete for in the first place.
    --
    -- GHDL requires the instance an external name reaches into to already
    -- be elaborated at the point the name's declarative region elaborates,
    -- so this whole observation block is a concurrent statement placed
    -- textually AFTER the "dut" instantiation above, not in the
    -- architecture's top-level declarative part (which elaborates before
    -- any instantiation and fails with "component instance dut is not yet
    -- elaborated").
    obs : block
        alias vdc_hds_end_pos  is << signal .pce_tb91.dut.VDC0.HDS_END_POS    : unsigned(6 downto 0) >>;
        alias vdc_hdisp_end_pos is << signal .pce_tb91.dut.VDC0.HDISP_END_POS : unsigned(6 downto 0) >>;
        alias vdc_hde_end_pos  is << signal .pce_tb91.dut.VDC0.HDE_END_POS    : unsigned(6 downto 0) >>;
        alias vdc_hsw          is << signal .pce_tb91.dut.VDC0.HSW : std_logic_vector(4 downto 0) >>;
        alias vdc_hds          is << signal .pce_tb91.dut.VDC0.HDS : std_logic_vector(6 downto 0) >>;
        alias vdc_hdw          is << signal .pce_tb91.dut.VDC0.HDW : std_logic_vector(6 downto 0) >>;
        alias vdc_hde          is << signal .pce_tb91.dut.VDC0.HDE : std_logic_vector(6 downto 0) >>;
        alias vdc_tile_cnt     is << signal .pce_tb91.dut.VDC0.TILE_CNT : unsigned(6 downto 0) >>;
        alias vdc_dot_cnt      is << signal .pce_tb91.dut.VDC0.DOT_CNT  : unsigned(2 downto 0) >>;
        -- #91: the VDC dot strobe (huc6260 CLKEN). huc6270 latches a fetched
        -- word into BG_CH0/BG_SR*/SPR_* on `rising_edge(CLK) and DCK_CE='1'`
        -- (huc6270.vhd:734, :959+), with DCK_CE = VDC_CLKEN
        -- (pce_top_extram.vhd:541). This is the instant the read-return path
        -- must have the right word on RAM_DI.
        alias vdc_clken        is << signal .pce_tb91.dut.VDC_CLKEN : std_logic >>;
        alias vdc_vdisp        is << signal .pce_tb91.dut.VDC0.VDISP    : std_logic >>;
        alias vdc_irq_vbl      is << signal .pce_tb91.dut.VDC0.IRQ_VBL  : std_logic >>;
        alias vdc_ar           is << signal .pce_tb91.dut.VDC0.AR : std_logic_vector(4 downto 0) >>;
        alias vdc0_irq_n       is << signal .pce_tb91.dut.VDC0_IRQ_N : std_logic >>;

        -- The CPU bus as pce_top_extram wires it to VDC0 -- the same signals
        -- the ANY_REG_WR/CR_WRITTEN/IE_VC_SET diagnostic watches, observed
        -- here instead of re-implemented, so the simulation's write log
        -- means exactly what the hardware LEDs mean.
        alias cpu_ce          is << signal .pce_tb91.dut.CPU_CE          : std_logic >>;
        alias cpu_wr_n        is << signal .pce_tb91.dut.CPU_WR_N        : std_logic >>;
        alias cpu_vdc0_sel_n  is << signal .pce_tb91.dut.CPU_VDC0_SEL_N  : std_logic >>;
        alias cpu_a           is << signal .pce_tb91.dut.CPU_A : std_logic_vector(20 downto 0) >>;
        alias cpu_do          is << signal .pce_tb91.dut.CPU_DO : std_logic_vector(7 downto 0) >>;

        -- The CPU's program counter, to check whether it reaches the wait loop.
        alias cpu_pc is << signal .pce_tb91.dut.CPU.CORE.PC : std_logic_vector(15 downto 0) >>;

        -- SIM_PLAN.md 2026-08-27(2) update: the unacknowledged-vblank-IRQ
        -- chase. Four things to trace, in order: does IRQ_N reach the CPU
        -- pin unmodified; is IRQ1 masked at $1402; does the CPU ever vector
        -- to $FFF8; does the ISR read the VDC status register (port $00).
        alias cpu_rd_n     is << signal .pce_tb91.dut.CPU_RD_N : std_logic >>;
        -- rtl/pce_top_extram.vhd:417 -- IRQ1_N => VDC0_IRQ_N and VDC1_IRQ_N.
        -- The CPU wrapper's own entity port: the raw signal as it actually
        -- reaches the CPU, downstream of that wiring.
        alias cpu_irq1_n_pin is << signal .pce_tb91.dut.CPU.IRQ1_N : std_logic >>;
        -- HUC6280.vhd:146 -- CPU_IRQ1_N <= IRQ1_N or INT_MASK(1). The
        -- masked version that actually reaches HUC6280_CPU's core -- if
        -- this never goes low while cpu_irq1_n_pin does, IRQ1 is masked.
        alias cpu_irq1_n_masked is << signal .pce_tb91.dut.CPU.CPU_IRQ1_N : std_logic >>;
        -- HUC6280.vhd:227 -- INT_MASK_PRE <= CPU_DO(2:0) on a write to
        -- $1402 (bit 1 = IRQ1 mask, 0 = enabled). Changes only on that
        -- write, so logging every change of this is logging every $1402
        -- write.
        alias int_mask_pre is << signal .pce_tb91.dut.CPU.INT_MASK_PRE : std_logic_vector(2 downto 0) >>;
        -- HUC6280_CPU.vhd:521-531 -- ADDR_BUS <= x"FFF8"/x"FFF9" during the
        -- IRQ1 vector fetch microcode step. This is the actual "vectoring"
        -- event the plan asks about, distinct from PC (which still holds
        -- the interrupted instruction's address at this point).
        alias cpu_addr_bus is << signal .pce_tb91.dut.CPU.CORE.ADDR_BUS : std_logic_vector(15 downto 0) >>;
        -- The CPU status register. FLAG_I (bit 2, HUC6280_PKG.vhd) is the
        -- CPU-internal interrupt-disable flag SEI/CLI control -- a third,
        -- independent gate on top of the $1402 hardware mask
        -- (HUC6280_CPU.vhd:488: GOT_INT requires "not P(FLAG_I)" too).
        alias cpu_p is << signal .pce_tb91.dut.CPU.CORE.P : std_logic_vector(7 downto 0) >>;

        -- #81: the 6280 timer internals, in HUC6280.vhd's architecture (one
        -- level up from CORE). TMR_EN gates the prescaler; TMR_IRQ is the raw
        -- timer-expiry flag that becomes CPU_IRQT_N. With TIQ_INJECT=1 the
        -- process below forces TMR_EN='1' for the whole post-setup run so the
        -- prescaler counts and TMR_IRQ actually fires (r9's premise), and the
        -- others are logged so the chain timer->IRQT->vector is visible.
        alias tmr_en    is << signal .pce_tb91.dut.CPU.TMR_EN    : std_logic >>;
        alias tmr_irq   is << signal .pce_tb91.dut.CPU.TMR_IRQ   : std_logic >>;
        alias tmr_value is << signal .pce_tb91.dut.CPU.TMR_VALUE : std_logic_vector(6 downto 0) >>;
        -- GOT_INT (HUC6280_CPU.vhd) goes '1' the cycle the core commits to an
        -- interrupt sequence -- the release trigger for the FLAG_I hold below.
        alias got_int   is << signal .pce_tb91.dut.CPU.CORE.GOT_INT : std_logic >>;

        -- Free-running clk_sys cycle count, for "cycle, value, and PC" logs
        -- (SIM_PLAN.md 2026-08-27 update, step 2) -- report's own @time is
        -- real simulated time, not a cycle number.
        signal cycle_ctr : natural := 0;

    begin

    cycle_count : process
    begin
        wait until rising_edge(CLK);
        cycle_ctr <= cycle_ctr + 1;
    end process;

    -- Unconditional health dump, every 1000 cycles regardless of value --
    -- unlike the other logs below, which only report on a specific edge or
    -- transition and so stay silent if the underlying signal is stuck at
    -- 'U'/'X' rather than toggling. This is what actually caught the
    -- 2026-08-26 X-corruption finding (docs/SIM_NOTES.md): the other logs'
    -- silence looked like "nothing happening" when the real story was
    -- "comparisons against corrupted data never trigger."
    health_dump : process
        variable n : natural := 0;
    begin
        wait until rising_edge(CLK);
        n := n + 1;
        if n mod (1000 * (1 + QUIET * 99)) = 0 then
            report "HEALTH   PC=" & to_hstring(cpu_pc) &
                   " CPU_A=" & to_hstring(cpu_a) &
                   " ROM_A=" & to_hstring(ROM_A) &
                   " ROM_RD=" & std_logic'image(ROM_RD) &
                   " CPU_CE=" & std_logic'image(cpu_ce) &
                   " @ " & time'image(now);
        end if;
    end process;

    -- ROM fetch verification (SIM_PLAN.md 2026-08-26 update, priority 1):
    -- assert on every single CPU ROM fetch against the known-good ROM
    -- image, not just the two addresses the hardware LED detector watches
    -- ($001FFE/$001FFF). NOTE: this stub's ROM (ROM_DO <= rom_mem(ROM_A),
    -- no line-hit/cache logic at all) is flat and cache-free, so it
    -- structurally CANNOT reproduce the rom_loader.v cache-miss race that
    -- was root-caused and fixed on hardware (commits 01ad78d/d4625e9) --
    -- that logic is Verilog and out of this pure-VHDL simulation's scope
    -- per SIM_PLAN.md itself. A clean result here answers a narrower
    -- question: does the VHDL side alone (CPU address generation, MPR
    -- mapping, HuC6280 core) ever request a byte inconsistent with what an
    -- infinitely-fast, cache-free ROM would return -- not whether the
    -- (already-fixed) Verilog bug class is absent from the design in
    -- general.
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

    -- Clock: one clock in, CEGen/huc6260 generate CPU_CE/VDC_CLKEN internally.
    clk_gen : process
    begin
        while not sim_done loop
            CLK <= '0'; wait for CLK_PERIOD / 2;
            CLK <= '1'; wait for CLK_PERIOD / 2;
        end loop;
        wait;
    end process;

    -- Reset: RESET and COLD_RESET are the same net on hardware (both driven
    -- by core_reset in pcehero_rom_top.v) -- see docs/SIM_PLAN.md deviation
    -- note in sim/README.md. Held well past the 8192-cycle work-RAM sweep.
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

    -- ROM load, once, before the clock does anything useful. Verified by
    -- content, not filename: R-Type II has 0x27 0xE1 at offset 0x1FFE, the
    -- low/high bytes of the reset vector ($E127). A 512-byte header (common
    -- on dumped HuCards) makes the file length n*1024 + 512 and is stripped.
    rom_load_proc : process
        type byte_file_t is file of character;
        file f : byte_file_t;
        variable fstatus : file_open_status;
        variable ch : character;
        variable idx : natural := 0;
        -- Generous headroom over 256K for a possible 512-byte header.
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
            -- Read the whole file. rom_array_t is sized 256K; anything past
            -- that is a header, read and discarded byte by byte so `total`
            -- stays correct without a second array.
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

            -- Content check: reset vector low/high at physical $001FFE/$1FFF.
            if rom_mem(16#1FFE#) = x"27" and rom_mem(16#1FFF#) = x"E1" then
                report "ROM content check PASSED: reset vector $E127 found at $1FFE (R-Type II)";
                rom_loaded_ok <= true;
            else
                report "ROM content check: reset vector at $1FFE is " &
                       to_hstring(rom_mem(16#1FFE#)) & " " & to_hstring(rom_mem(16#1FFF#)) &
                       ", not R-Type II's 27 E1. Proceeding anyway -- this may be a " &
                       "different game, which is fine, but the step-5 answers below " &
                       "are then about THAT game, not R-Type II." severity warning;
                rom_loaded_ok <= true;
            end if;
        end if;
        wait;
    end process;

    -- ROM stub: combinational, ROM_RDY tied high -- an infinitely fast ROM,
    -- the plan's deliberate starting simplification. ROM_LATENCY > 0 adds
    -- registered delay to confirm an answer isn't an artefact of the stub.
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
        variable seed : std_logic_vector(15 downto 0) := x"ACE1"; -- fixed, reproducible
    begin
        if VRAM_INIT = "garbage" then
            for i in 0 to vram_mem'length - 1 loop
                seed := lfsr_next(seed);
                vram_mem(i) := seed;
            end loop;
            report "VRAM0 initialised to deterministic garbage (seed x""ACE1"")";
        elsif VRAM_INIT = "pattern" then
            -- #91: a UNIQUE, non-zero word per address: word(a) = (a << 1) | 1.
            -- Zero is invisible to a mis-addressed read (BENCH.md: "zero is a
            -- plausible byte and hides a missing write"); this makes every
            -- read of the wrong address a guaranteed, identifiable mismatch,
            -- and the read value names the address actually delivered.
            for i in 0 to vram_mem'length - 1 loop
                vram_mem(i) := std_logic_vector(to_unsigned(i, 15)) & '1';
            end loop;
            report "VRAM0 initialised to unique pattern  word(a) = (a<<1)|1";
        else
            for i in 0 to vram_mem'length - 1 loop
                vram_mem(i) := (others => '0');
            end loop;
            report "VRAM0 initialised to zeros";
        end if;
        wait;
    end process;

    -- ===================================================================
    -- #91 / #92 : the VRAM read-return path, done right.
    --
    -- #92 FIX: pce_top_extram.vhd:553-554 maps huc6270 RAM_DO => VRAM0_DO
    -- (out, the VDC's WRITE data) and RAM_DI => VRAM0_DI (in, the READ data
    -- returning to the VDC). The old stub had these crossed: it stored
    -- `vram_mem(a) := VRAM0_DI` (an undriven input, stuck x0000) and drove
    -- `VRAM0_DO` (the dut's output). Net effect: the VDC read x0000 from
    -- VRAM on every run ever, and vram_mem only ever held zeros -- which is
    -- why #84's golden dump found "0 non-zero words". Fixed below: write
    -- from VRAM0_DO, drive VRAM0_DI.
    -- ===================================================================

    -- Zero-latency shadow write: vram_mem is ground truth from this instant.
    -- In "pattern" mode the game's boot VRAM-clear (a sweep of x0000 writes
    -- over $0000..$617D) is SUPPRESSED so the unique pattern survives the
    -- whole run -- the clear carries no information and the VDC's reads do
    -- not feed CPU control flow (boot is byte-identical under zeros vs
    -- garbage, #77/#84). Real non-zero draws still land.
    vram0_shadow_wr : process(CLK)
    begin
        if rising_edge(CLK) then
            if VRAM0_WE = '1' then
                if VRAM_INIT /= "pattern" or VRAM0_DO /= x"0000" then
                    vram_mem(to_integer(unsigned(VRAM0_A(14 downto 0)))) := VRAM0_DO;
                end if;
            end if;
        end if;
    end process;

    -- The return path under test. Drives VRAM0_DI (huc6270 RAM_DI).
    --
    --  RETURN_MODEL="ref"   : rtl/dpram.vhd contract. Address is used
    --      combinationally, data is registered and appears exactly 1 CLK
    --      later. Identical in shape to the VRAM_BRAM=1 branch
    --      (pcehero_nano_top.v:651-655, `vram_q <= vram_mem[o_vram0_a]`).
    --
    --  RETURN_MODEL="sdram" : the shipped VRAM_BRAM=0 path shape.
    --      stage 1  address registered on CLK           (nano_top:638 vram_addr_r)
    --      stage .. RET_LAT further CLK of windowed access
    --               (pce_sdram_ctrl: ~9 clk_ram = ~4.5 CLK, + SYNC wait)
    --      return   COMBINATIONAL to VRAM0_DI, held until the next completion
    --               -- there is NO return-alignment register (nano_top:657
    --               `assign vram_dout = vram_dout_sdram`).
    --      SYNC_MOD : if >0, an access can only START on a CLK where
    --               (cyc mod SYNC_MOD)=0 -- models the controller beginning
    --               its internal cycle at the next `sync` edge, not on demand.
    vram0_return_model : process(CLK)
        constant MAXLAT : natural := 40;
        variable a_in_r  : natural := 0;               -- stage-1 address register
        variable rd_in_r : std_logic := '0';
        variable p_addr  : natural_vector_t(0 to MAXLAT) := (others => 0);
        variable p_vld   : std_logic_vector(0 to MAXLAT) := (others => '0');
        variable cyc     : natural := 0;
        variable lat     : natural;
    begin
        if rising_edge(CLK) then
            cyc := cyc + 1;
            if RETURN_MODEL = "ref" then
                -- comb address in, 1-CLK registered data out
                VRAM0_DI <= vram_mem(to_integer(unsigned(VRAM0_A(14 downto 0))));
            else
                lat := RET_LAT;
                if lat > MAXLAT - 2 then lat := MAXLAT - 2; end if;
                -- stage 1: the clk_sys input register in nano_top
                a_in_r  := to_integer(unsigned(VRAM0_A(14 downto 0)));
                rd_in_r := VRAM0_RD;
                -- advance the completion pipe
                for i in MAXLAT downto 1 loop
                    p_addr(i) := p_addr(i-1);
                    p_vld(i)  := p_vld(i-1);
                end loop;
                p_vld(0) := '0';
                -- launch from the input register, gated by the sync window
                if rd_in_r = '1' then
                    if SYNC_MOD = 0 or (cyc mod SYNC_MOD) = 0 then
                        p_addr(0) := a_in_r;
                        p_vld(0)  := '1';
                    end if;
                end if;
                -- completion: data lands on VRAM0_DI and is HELD (registered,
                -- updates only when an access completes -- the stale-hold the
                -- real combinational return also exhibits between cycles).
                if p_vld(lat) = '1' then
                    VRAM0_DI <= vram_mem(p_addr(lat));
                end if;
            end if;
        end if;
    end process;

    -- ===== Observation: a text log, not a waveform. =====================

    -- 1: every VDC register write, AR and the data -- the boot sequence in
    -- readable form, which nobody has seen even once before this testbench.
    vdc_write_log : process(CLK)
    begin
        if rising_edge(CLK) then
            if cpu_ce = '1' and cpu_wr_n = '0' and cpu_vdc0_sel_n = '0' then
                if QUIET = 0 then
                report "VDC WRITE  A=" & to_hstring(cpu_a(1 downto 0)) &
                       " AR=" & to_hstring(vdc_ar) &
                       " DI=" & to_hstring(cpu_do) &
                       " cycle=" & integer'image(cycle_ctr) &
                       " PC=" & to_hstring(cpu_pc) &
                       " @ " & time'image(now);
                end if;
                -- SIM_PLAN.md 2026-08-27 update, step 2: $05 (CR) is the
                -- decisive register -- vblank IE (bit 3) and BG/SPR display
                -- enables all live there. Tagged separately so it's a single
                -- grep, distinct from the routine full write log above.
                -- A="10" (low byte) is the write huc6270.vhd itself keys its
                -- DBG_CR_WRITTEN/DBG_IE_VC_SET diagnostic off of -- matching
                -- that exactly, not "any write to AR=5", keeps this log
                -- consistent with the hardware-side diagnostic of the same name.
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

    -- 2: HDS_END_POS/HDISP_END_POS/HDE_END_POS and the raw HSW/HDS/HDW/HDE
    -- registers, whenever they change -- game-programmed, feed the guard.
    horiz_timing_log : process
        variable last_hds_end : unsigned(6 downto 0) := (others => '1');
        variable last_hdisp_end : unsigned(6 downto 0) := (others => '1');
        variable last_hde_end : unsigned(6 downto 0) := (others => '1');
    begin
        wait until rising_edge(CLK);
        if QUIET = 0 and (vdc_hds_end_pos /= last_hds_end or vdc_hdisp_end_pos /= last_hdisp_end
           or vdc_hde_end_pos /= last_hde_end) then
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

    -- 3: first occurrence of the vblank-interrupt guard, and TILE_CNT at
    -- every HSYNC edge would need another external name (HSYNC_F is a port,
    -- not exported); approximated here by sampling TILE_CNT whenever it
    -- decreases, which is what a reset-to-a-low-value looks like.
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
        if QUIET = 0 and vdc_tile_cnt < last_tile_cnt then
            report "TILE_CNT wrapped: " & integer'image(to_integer(last_tile_cnt)) &
                   " -> " & integer'image(to_integer(vdc_tile_cnt)) &
                   " @ " & time'image(now);
        end if;
        last_tile_cnt := vdc_tile_cnt;
    end process;

    -- 4: VDISP edges.
    vdisp_log : process
        variable last_vdisp : std_logic := '1';
    begin
        wait until rising_edge(CLK);
        if QUIET = 0 and vdc_vdisp /= last_vdisp then
            report "VDISP    " & std_logic'image(last_vdisp) & " -> " &
                   std_logic'image(vdc_vdisp) & " @ " & time'image(now);
        end if;
        last_vdisp := vdc_vdisp;
    end process;

    -- 5 & 6: IRQ_VBL and IRQ_N (VDC0's, which is what reaches the CPU when
    -- LITE=1 ties VDC1_IRQ_N high).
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

    -- SIM_PLAN.md 2026-08-27(2), step 1: does IRQ_N actually reach the CPU
    -- unmodified? Compare the VDC0 output this testbench already logs
    -- against the CPU wrapper's own IRQ1_N entity port -- rtl/pce_top_extram.vhd
    -- wires them with a single "IRQ1_N => VDC0_IRQ_N and VDC1_IRQ_N" line
    -- (VDC1_IRQ_N is hardwired '1' under LITE=1), so these should be
    -- bit-identical at every cycle. A mismatch would mean a break in that
    -- specific wiring -- checked here rather than assumed from reading the
    -- port map, per the plan's "quote values" instruction.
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

    -- Step 2: is IRQ1 masked at $1402, and what does masking actually do to
    -- the signal reaching HUC6280_CPU's core? Logs every $1402 write (every
    -- change of INT_MASK_PRE, which only changes on that write -- see the
    -- alias comment above) and every edge of the masked IRQ1 line, so a
    -- "wiring is fine but masked" case and a "wiring is broken" case look
    -- different in the log instead of both just showing "nothing happened".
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

    -- Step 3: does the CPU ever vector to the IRQ1 handler? ADDR_BUS, not
    -- PC, is what actually reads x"FFF8"/x"FFF9" during the interrupt-ack
    -- microcode step (HUC6280_CPU.vhd:521-531) -- PC itself still holds the
    -- interrupted instruction's address at this point.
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

    -- Not one of the plan's four numbered steps, but the natural next check
    -- once wiring/masking/vectoring/ack all came back clean and the only
    -- remaining gate on GOT_INT (HUC6280_CPU.vhd:488) is the CPU's own
    -- FLAG_I status bit, set/cleared by SEI/CLI (HUC6280_CPU.vhd:324,331).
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

    -- Step 4: does the ISR read the VDC status register? A="00" on a VDC0
    -- read is the status-register read that clears IRQ_VBL in
    -- huc6270.vhd's SR_LATCH(5) branch -- the only thing that can clear the
    -- ~84ms-unacknowledged IRQ_VBL this whole chase is about.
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

    -- 7: the CPU's program counter, periodically, and specifically whether
    -- it reaches the $0233-$0237 wait loop hardware spins in.
    pc_log : process
        variable in_loop_before : boolean := false;
        variable in_loop_now    : boolean;
        variable sample_count   : natural := 0;
    begin
        wait until rising_edge(CLK);
        sample_count := sample_count + 1;
        -- Sample every 256 cycles: dense enough to catch loop entry quickly,
        -- sparse enough that the log stays readable.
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

    -- ===== #81: forced-live-timer / FLAG_I-clear injection ================
    --
    -- r9_analysis.md's prime suspect: `$0137 STZ $0C01` executing as the
    -- mutated `STZ $0CCC` (because ROM byte $0138 reads $CC) leaves the 6280
    -- timer in whatever state it powered up in; a timer IRQ then dispatched
    -- through an uninitialised vector traps the CPU in the $E231 BRK loop.
    --
    -- #77 showed this bench cannot exercise that on its own: HUC6280.vhd
    -- resets TMR_EN<='0', so a skipped `STZ $0C01` changes nothing, and
    -- FLAG_I (set by the boot's SEI) never clears in-window so no IRQ of any
    -- kind is serviced. This process supplies the missing premises once the
    -- reset routine is PAST the `TAI $E231,$2000,$2000` block move at $E140
    -- (first PC >= $E148 and still in the reset routine, <= $E1FF -- arming
    -- mid-TAI wedges the transfer, and #77's control shows the CPU jumps into
    -- $F3xx VDC init only ~570 cycles after the TAI ends, so this window is
    -- straight-line code -- TMA/STA/INC/TAM -- with no conditional branch):
    --
    --   TIQ_INJECT = 1  -- TMR_EN <= force '1', held for the rest of the run.
    --                      Prescaler runs, TMR_IRQ fires on its own, CPU_IRQT_N
    --                      pulses low. FLAG_I is NOT touched, so (matching
    --                      hardware before any CLI) the pending IRQT is gated
    --                      off -- tests "live timer alone".
    --   TIQ_INJECT = 2  -- the full r9 premise. As 1, plus: TMR_IRQ forced '1'
    --                      immediately (don't wait ~6 k cycles for the
    --                      prescaler -- by then the CPU is deep in $F3xx), and
    --                      P held with FLAG_I='0' until the core commits to the
    --                      interrupt (GOT_INT='1') plus a few cycles to cover
    --                      the P push, then P released. One taken IRQ is
    --                      enough: it is pushed with I=0 and RTI restores I=0,
    --                      so FLAG_I=0 self-sustains for every later IRQ. The
    --                      P force spans only the branch-free window above, so
    --                      the frozen non-I flags change no control flow.
    --                      TMR_IRQ is released after TIQ_FLAGI_CYCLES so the
    --                      real (still-forced) TMR_EN prescaler then drives it.
    --
    -- TMR_LATCH/TMR_VALUE are left at their reset 0.
    --
    -- If PC then reaches the $E231 BRK loop  -> r9's chain is mechanically
    -- possible and #75 is its trigger. If PC still walks to $F3xx VDC init
    -- (like the #77 control) -> the injected premise is NOT sufficient to
    -- derail this CPU, and r9's prime suspect is refuted for the pure-VHDL path.
    tiq_inject_proc : process
        variable n : natural := 0;
    begin
        if TIQ_INJECT = 0 then
            wait;                       -- inert unless explicitly enabled
        end if;
        -- wait until the reset routine is demonstrably PAST the TAI at $E140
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

        -- live timer, held for the rest of the run
        tmr_en <= force '1';

        if TIQ_INJECT >= 2 then
            -- assert the timer IRQ now, and hold FLAG_I low until the core
            -- commits to the interrupt (GOT_INT), + 8 cycles for the P push,
            -- capped at TIQ_FLAGI_CYCLES.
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

        wait;                          -- keep TMR_EN forced
    end process;

    -- The timer -> IRQT -> vector -> PC chain, and the crash verdict.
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
            if tiq_fires <= 12 then
                report "TIQ FIRE   #" & integer'image(tiq_fires) &
                       " TMR_IRQ 0->1  PC=" & to_hstring(cpu_pc) &
                       " cycle=" & integer'image(cycle_ctr) &
                       " @ " & time'image(now);
            end if;
        end if;
        last_tmr_irq := tmr_irq;

        -- IRQT vector fetch is ADDR_BUS = $FFFA/$FFFB (HUC6280_CPU.vhd:529)
        if cpu_addr_bus = x"FFFA" then
            irqt_fetches := irqt_fetches + 1;
            if irqt_fetches <= 12 then
                report "IRQT VECTOR FETCH #" & integer'image(irqt_fetches) &
                       " (ADDR_BUS=FFFA) interrupted-PC=" & to_hstring(cpu_pc) &
                       " cycle=" & integer'image(cycle_ctr) &
                       " @ " & time'image(now);
            end if;
        end if;

        -- the r9 crash landing pad: logical $E228..$E23F (the indirect-jump
        -- table + the $E231/$E232 BRK pair + the $0233-style spin)
        in_region_now := (unsigned(cpu_pc) >= x"E228" and unsigned(cpu_pc) <= x"E23F");
        if in_region_now and not in_region_before then
            report "CRASH?   PC entered $E228-$E23F (r9 landing pad), PC=" &
                   to_hstring(cpu_pc) & " cycle=" & integer'image(cycle_ctr) &
                   " @ " & time'image(now);
        end if;
        in_region_before := in_region_now;

        if unsigned(cpu_pc) = x"E231" or unsigned(cpu_pc) = x"E232" then
            e231_hits := e231_hits + 1;
            if not verdict_said and e231_hits = 200 then
                report "VERDICT  CPU is stuck at $E231/$E232 (>=200 samples) -- " &
                       "r9's BRK loop REPRODUCED under TIQ_INJECT mode " &
                       integer'image(TIQ_INJECT) & ". " &
                       "cycle=" & integer'image(cycle_ctr) & " @ " & time'image(now);
                verdict_said := true;
            end if;
        end if;

        -- periodic progress line so a run that neither crashes nor reaches
        -- VDC init is still legible
        samp := samp + 1;
        if samp mod 20000 = 0 then
            report "TIQ TRACE  PC=" & to_hstring(cpu_pc) &
                   " TMR_EN=" & std_logic'image(tmr_en) &
                   " TMR_VALUE=" & to_hstring(tmr_value) &
                   " tiq_fires=" & integer'image(tiq_fires) &
                   " irqt_fetches=" & integer'image(irqt_fetches) &
                   " e231_hits=" & integer'image(e231_hits) &
                   " cycle=" & integer'image(cycle_ctr) &
                   " @ " & time'image(now);
        end if;

        if sim_done then
            report "TIQ SUMMARY  tiq_fires=" & integer'image(tiq_fires) &
                   " irqt_fetches=" & integer'image(irqt_fetches) &
                   " e231/e232_samples=" & integer'image(e231_hits) &
                   " final PC=" & to_hstring(cpu_pc);
        end if;
    end process;

    -- ===================================================================
    -- #91 CHECKER: at every huc6270 fetch-latch edge (DCK_CE='1' while a
    -- read slot is open -- VRAM0_RD='1'), is the word the VDC is about to
    -- take off RAM_DI the word a correct 1-cycle RAM would give for the
    -- address it presented? Compare RAM_DI (VRAM0_DI) against the
    -- zero-latency shadow vram_mem(VRAM0_A).
    --
    -- REF model  -> expect 0 mismatches (proves the checker + bench are
    --               honest; BENCH.md: run the control).
    -- SDRAM model-> the windowed, un-aligned return leaves stale/other-slot
    --               data on RAM_DI at the latch edge => mismatches, and they
    --               cluster by dot phase (a timing relationship, not noise).
    -- ===================================================================
    m91_checker : process(CLK)
        variable exp   : std_logic_vector(15 downto 0);
        variable got   : std_logic_vector(15 downto 0);
        variable ph    : integer range 0 to 7;
        variable nlog  : natural := 0;
        variable a_exp : integer;
        variable a_got : integer;
    begin
        if rising_edge(CLK) then
            if vdc_clken = '1' and VRAM0_RD = '1' and RESET = '0' then
                exp := vram_mem(to_integer(unsigned(VRAM0_A(14 downto 0))));
                got := VRAM0_DI;
                ph  := to_integer(vdc_dot_cnt);
                m91_checks       <= m91_checks + 1;
                m91_ph_chk(ph)   <= m91_ph_chk(ph) + 1;
                if got /= exp then
                    m91_mismatch     <= m91_mismatch + 1;
                    m91_ph_mis(ph)   <= m91_ph_mis(ph) + 1;
                    if m91_first_c = 0 then
                        m91_first_c   <= cycle_ctr;
                        m91_first_a   <= VRAM0_A(14 downto 0);
                        m91_first_exp <= exp;
                        m91_first_got <= got;
                    end if;
                    -- decode: with VRAM_INIT=pattern, word w == (a<<1)|1, so a
                    -- word actually delivered names the address it came from.
                    -- "delta" = how many words earlier that address was.
                    if nlog < 24 then
                        a_exp := to_integer(unsigned(VRAM0_A(14 downto 0)));
                        if got(0) = '1' then
                            a_got := to_integer(unsigned(got(15 downto 1)));
                            report "M91 MISS  cyc=" & integer'image(cycle_ctr) &
                                   " dot=" & integer'image(ph) &
                                   " want_addr=$" & to_hstring(VRAM0_A(14 downto 0)) &
                                   " got_addr=$" & to_hstring(got(15 downto 1)) &
                                   " delta=" & integer'image(a_exp - a_got);
                        else
                            report "M91 MISS  cyc=" & integer'image(cycle_ctr) &
                                   " dot=" & integer'image(ph) &
                                   " want_addr=$" & to_hstring(VRAM0_A(14 downto 0)) &
                                   " got=$" & to_hstring(got) & " (not a pattern word)";
                        end if;
                        nlog := nlog + 1;
                    end if;
                end if;

                -- #94: bucket this latch by whether the fetch address moved
                -- since the previous fetch-latch.
                if m91_prev_a_v = '1' then
                    if VRAM0_A(14 downto 0) /= m91_prev_a then
                        m91_chg <= m91_chg + 1;
                        if got /= exp then m91_chg_mis <= m91_chg_mis + 1; end if;
                    else
                        m91_same <= m91_same + 1;
                        if got /= exp then m91_same_mis <= m91_same_mis + 1; end if;
                    end if;
                end if;
                m91_prev_a   <= VRAM0_A(14 downto 0);
                m91_prev_a_v <= '1';
            end if;

            if sim_done then
                report "M91 RESULT  model=" & RETURN_MODEL &
                       " RET_LAT=" & integer'image(RET_LAT) &
                       " SYNC_MOD=" & integer'image(SYNC_MOD) &
                       "  fetch_latches=" & integer'image(m91_checks) &
                       "  mismatches=" & integer'image(m91_mismatch);
                for i in 0 to 7 loop
                    report "M91 PHASE  dot=" & integer'image(i) &
                           "  checks=" & integer'image(m91_ph_chk(i)) &
                           "  mismatch=" & integer'image(m91_ph_mis(i));
                end loop;
                if m91_first_c /= 0 then
                    report "M91 FIRST  cycle=" & integer'image(m91_first_c) &
                           " A=$" & to_hstring(m91_first_a) &
                           " expected=$" & to_hstring(m91_first_exp) &
                           " got=$" & to_hstring(m91_first_got);
                end if;
                report "M91 RECON  addr_changed=" & integer'image(m91_chg) &
                       " of_which_stale=" & integer'image(m91_chg_mis) &
                       "   addr_same=" & integer'image(m91_same) &
                       " of_which_stale=" & integer'image(m91_same_mis);
            end if;
        end if;
    end process;

    -- #91 slot-structure trace: every cycle in a small window, so the real
    -- relationship of RAM_A / RAM_RD / DCK_CE / the latch can be read off.
    -- Enable with -gTRACE_LO / -gTRACE_HI (cycle_ctr bounds); 0/0 = off.
    m91_trace : process(CLK)
    begin
        if rising_edge(CLK) then
            if TRACE_HI > 0 and cycle_ctr >= TRACE_LO and cycle_ctr <= TRACE_HI then
                report "M91 TRC  cyc=" & integer'image(cycle_ctr) &
                       " dot=" & integer'image(to_integer(vdc_dot_cnt)) &
                       " clken=" & std_logic'image(vdc_clken) &
                       " rd=" & std_logic'image(VRAM0_RD) &
                       " A=$" & to_hstring(VRAM0_A) &
                       " DI=$" & to_hstring(VRAM0_DI);
            end if;
        end if;
    end process;

    -- #88: sparse boot-progress line. Every PROG_EVERY cycles report where the
    -- CPU is, how much VRAM has been written, and -- the thing #88 waits for --
    -- how many words in the BAT region ($0000..$07FF) and the tile/CG region
    -- ($0800..$7FFF) are non-zero. SNAP_EVERY>0 also writes a non-zero-word
    -- dump to sim/vram_snap_<cyc>.txt at each boundary so a long run that is
    -- killed still leaves intermediate evidence.
    prog88 : process(CLK)
        variable wr_cnt : natural := 0;
        variable wr_lo  : integer := 32768;
        variable wr_hi  : integer := -1;
        variable a      : integer;
        variable bat_nz : natural;
        variable cg_nz  : natural;
        variable last_prog : natural := 0;
        variable last_snap : natural := 0;
        file     fh : text;
        variable ln : line;
        variable st : file_open_status;
        variable w  : std_logic_vector(15 downto 0);
    begin
        if rising_edge(CLK) then
            if VRAM0_WE = '1' then
                a := to_integer(unsigned(VRAM0_A(14 downto 0)));
                wr_cnt := wr_cnt + 1;
                if a < wr_lo then wr_lo := a; end if;
                if a > wr_hi then wr_hi := a; end if;
            end if;

            if PROG_EVERY > 0 and cycle_ctr - last_prog >= PROG_EVERY then
                last_prog := cycle_ctr;
                bat_nz := 0;
                for i in 0 to 2047 loop
                    if vram_mem(i) /= x"0000" then bat_nz := bat_nz + 1; end if;
                end loop;
                cg_nz := 0;
                for i in 2048 to 32767 loop
                    if vram_mem(i) /= x"0000" then cg_nz := cg_nz + 1; end if;
                end loop;
                report "PROGRESS cyc=" & integer'image(cycle_ctr) &
                       " PC=" & to_hstring(cpu_pc) &
                       " vram_writes=" & integer'image(wr_cnt) &
                       " wr_range=$" & to_hstring(to_unsigned(wr_lo mod 65536, 16)) &
                       "..$" & to_hstring(to_unsigned((wr_hi mod 65536 + 65536) mod 65536, 16)) &
                       " BAT_nz=" & integer'image(bat_nz) & "/2048" &
                       " CG_nz=" & integer'image(cg_nz) & "/30720";
            end if;

            if SNAP_EVERY > 0 and cycle_ctr - last_snap >= SNAP_EVERY then
                last_snap := cycle_ctr;
                file_open(st, fh, "sim/vram_snap_" & integer'image(cycle_ctr) & ".txt", WRITE_MODE);
                if st = OPEN_OK then
                    for i in 0 to 32767 loop
                        w := vram_mem(i);
                        if w /= x"0000" then
                            write(ln, string'("$") & to_hstring(to_unsigned(i, 16)) &
                                      string'(": ") & to_hstring(w));
                            writeline(fh, ln);
                        end if;
                    end loop;
                    file_close(fh);
                    report "SNAP     wrote sim/vram_snap_" & integer'image(cycle_ctr) & ".txt";
                end if;
            end if;
        end if;
    end process;

    end block obs;

    -- 8: VRAM0 writes -- a count, and the first ~20 addresses.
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

    -- 9: VRAM0 access map -- #84 (Stage 3 golden VRAM model). Coarse 2K-word
    -- buckets ($0000, $0800, $1000 ...) for writes and for the address the
    -- VDC/CPU-path presents every cycle, plus the min/max word address each
    -- ever touches. This is how the BAT region and the CG (tile-pattern)
    -- region show up without a waveform: a correct R-Type II boot writes a
    -- small BAT block low and a large CG block, and the VDC then fetches
    -- heavily from exactly those two ranges. A hardware GAO capture (#87) is
    -- diffed against the ranges + dump this run produces.
    vram_access_map : process
        type hist_t is array (0 to 15) of natural;
        variable wr_hist : hist_t := (others => 0);
        variable ad_hist : hist_t := (others => 0);   -- address presented, any cycle
        variable wr_lo   : integer := 32768;
        variable wr_hi   : integer := -1;
        variable a       : integer;
    begin
        wait until rising_edge(CLK);
        a := to_integer(unsigned(VRAM0_A(14 downto 0)));
        ad_hist(a / 2048) := ad_hist(a / 2048) + 1;
        if VRAM0_WE = '1' then
            wr_hist(a / 2048) := wr_hist(a / 2048) + 1;
            if a < wr_lo then wr_lo := a; end if;
            if a > wr_hi then wr_hi := a; end if;
        end if;
        if sim_done then
            for b in 0 to 15 loop
                report "VRAM MAP  $" & to_hstring(to_unsigned(b * 2048, 16)) &
                       "  writes=" & integer'image(wr_hist(b)) &
                       "  addr_presented=" & integer'image(ad_hist(b));
            end loop;
            if wr_hi >= 0 then
                report "VRAM MAP  write word-address range $" &
                       to_hstring(to_unsigned(wr_lo, 16)) & " .. $" &
                       to_hstring(to_unsigned(wr_hi, 16));
            else
                report "VRAM MAP  no VRAM writes this run";
            end if;
        end if;
    end process;

    -- 10: golden VRAM dump -- #84. At end of run, every non-zero word to a
    -- text file, "$addr: data" one per line. Small (a boot fills a few
    -- hundred words), gitignored like the run logs; the committed artefact is
    -- the summary in docs/captures/, not this raw file.
    vram_golden_dump : process
        file     fh : text;
        variable ln : line;
        variable st : file_open_status;
        variable w  : std_logic_vector(15 downto 0);
        variable nz : natural := 0;
    begin
        wait until sim_done;
        file_open(st, fh, "sim/vram_golden.txt", WRITE_MODE);
        if st = OPEN_OK then
            for i in 0 to 32767 loop
                w := vram_mem(i);
                if w /= x"0000" then
                    nz := nz + 1;
                    write(ln, string'("$") & to_hstring(to_unsigned(i, 16)) &
                              string'(": ") & to_hstring(w));
                    writeline(fh, ln);
                end if;
            end loop;
            file_close(fh);
            report "VRAM DUMP  " & integer'image(nz) &
                   " non-zero words written to sim/vram_golden.txt";
        else
            report "VRAM DUMP  could not open sim/vram_golden.txt" severity warning;
        end if;
        wait;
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
