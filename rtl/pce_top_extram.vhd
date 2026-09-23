--
-- pce_top_extram.vhd - PCEHeroTN's copy, from source/mist/pce_top_extram.vhd
--
-- The external-VRAM top level. Phase 0 proved the core fits and times with
-- VRAM in block RAM, but at 46/46 BSRAM with nothing else attached -- no
-- video, no OSD, no SD, no ROM loader, all of which need blocks. So VRAM goes
-- to SDRAM. See ../README.md and docs/INTEGRATION.md for the slot budget,
-- which came out with 5x headroom.
--
-- **This top is MiST's, but the CPU is MiSTer's.** They are compatible: every
-- port this file wires exists on MiSTer's HUC6280. Only two generics and one
-- port differ, handled below. That combination is deliberate -- MiSTer's CPU
-- and PSG are the ones already fixed and understood (docs/BUILD_NOTES.md),
-- while MiST's VDC is the one with RAM_RD and MiST's top the one built for
-- external memory.
--
-- Changes from the vendored file:
--
--   1. LITE defaults to 1 -- drops the cheat engine and SuperGrafx.
--   2. WITH_CD generic, default 0: the CD unit and Arcade Card were
--      instantiated unconditionally, so building without them was impossible,
--      and source/mist/cd/ uses Altera scfifo. Both now inside `generate`,
--      with tie-offs for the signals the address decode and CPU data mux read.
--   3. USE_INTERNAL_RAM defaults to 0 -- work RAM goes external too, another
--      4 blocks saved. This file already has the EXT_RAM_SEL logic for it.
--   4. MAX_SPRITES defaults to 64, the real hardware's limit. The vendored
--      default of 42 is a resource saving we do not need.
--   5. The CPU instantiation drops the PSG_O_WIDTH and VOLTAB_FILE generics,
--      which MiSTer's HUC6280 does not take, and ties its extra HSM port.
--
-- UNTESTED. No Gowin build has been run against this file.
--
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.STD_LOGIC_UNSIGNED.ALL;
use IEEE.NUMERIC_STD.ALL;
use IEEE.STD_LOGIC_TEXTIO.all;

entity pce_top is
	generic (
		-- Changed for PCEHeroTN; see the header.
		LITE : integer := 1;             -- no cheats, no SuperGrafx
		WITH_CD : integer := 0;          -- no CD unit, no Arcade Card
		PSG_O_WIDTH: integer := 16;
		MAX_SPRITES: integer := 64;      -- the real hardware's limit
		-- **MUST BE 1. Setting this to 0 broke the machine completely.**
		--
		-- With 0 the internal work RAM is removed and RAM_DO is tied to zero,
		-- on the assumption that the work RAM is provided externally through
		-- EXT_RAM_*. PCEHeroTN never implemented that and tied EXT_RAM_DI to
		-- zero, so every read of working RAM returned 0.
		--
		-- The HuC6280's zero page AND hardware stack both live at $2000-$21FF,
		-- inside working RAM. So every JSR/BSR pushed into nothing and every
		-- RTS pulled zeros and returned to a garbage address. The CPU executed
		-- nonsense from its first subroutine call onward -- fetching happily,
		-- writing a few VDC registers before that first call, and never
		-- reaching any real initialisation.
		--
		-- Four block RAMs. Not a saving worth making.
		USE_INTERNAL_RAM: integer := 1
	);
	port(
		RESET       : in  std_logic;
		COLD_RESET  : in  std_logic;
		CLK         : in  std_logic;

		ROM_RD      : out std_logic;
		ROM_RDY     : in  std_logic;
		ROM_A       : out std_logic_vector(21 downto 0);
		ROM_DO      : in  std_logic_vector(7 downto 0);
		ROM_SZ      : in  std_logic_vector(7 downto 0);
		ROM_POP     : in  std_logic;
		ROM_CLKEN   : out std_logic;

		BRM_A       : out std_logic_vector(10 downto 0);
		BRM_DI      : out std_logic_vector(7 downto 0);
		BRM_DO      : in  std_logic_vector(7 downto 0);
		BRM_WE      : out std_logic;

		VRAM0_A     : out std_logic_vector(15 downto 0);
		VRAM0_DO    : out std_logic_vector(15 downto 0);
		VRAM0_RD    : out std_logic;
		VRAM0_WE    : out std_logic;
		VRAM0_DI    : in  std_logic_vector(15 downto 0);

		VRAM1_A     : out std_logic_vector(15 downto 0);
		VRAM1_DO    : out std_logic_vector(15 downto 0);
		VRAM1_RD    : out std_logic;
		VRAM1_WE    : out std_logic;
		VRAM1_DI    : in  std_logic_vector(15 downto 0);

		GG_EN       : in  std_logic;
		GG_CODE     : in  std_logic_vector(128 downto 0);
		GG_RESET    : in  std_logic;
		GG_AVAIL    : out std_logic;

		SP64        : in  std_logic;
		SGX         : in  std_logic;

		JOY_OUT     : out std_logic_vector(1 downto 0);
		JOY_IN      : in  std_logic_vector(3 downto 0);

		CD_EN       : in  std_logic;
		EXT_RAM_A   : out std_logic_vector(21 downto 0);
		EXT_RAM_DO  : out std_logic_vector(7 downto 0);
		EXT_RAM_DI  : in  std_logic_vector(7 downto 0);
		EXT_RAM_CE  : out std_logic;
		EXT_RAM_RD  : out std_logic;
		EXT_RAM_WR  : out std_logic;
		-- #103: the raw HuC6280 CE pulse, out for the SDRAM work-RAM client
		-- (rtl/wram_sdram.v). The EXT_RAM_RD/WR strobes stay high across
		-- back-to-back work-RAM cycles (CPU_PRE_RD/WR = CPU_MCYCLE & ...), so
		-- the client cannot use them to tell one access from the next; CPU_CE
		-- fires exactly once per completed memory cycle. Wire off an existing
		-- internal signal -- no datapath effect. See docs/PORT_PLAN.md Stage 3.
		EXT_RAM_CPU_CE : out std_logic;
		AC_EN       : in  std_logic;

		-- ADPCM DRAM
		ADRAM_A     : out std_logic_vector(16 downto 0);
		ADRAM_DI    : out std_logic_vector(3 downto 0);
		ADRAM_DO    : in  std_logic_vector(3 downto 0);
		ADRAM_WE    : out std_logic;
		ADRAM_RD    : out std_logic;

		-- CD signals
		CD_STAT     : in  std_logic_vector(7 downto 0);
		CD_MSG      : in  std_logic_vector(7 downto 0);
		CD_STAT_GET : in  std_logic;

		CD_COMM     : out std_logic_vector(95 downto 0);
		CD_COMM_SEND: out std_logic;

		CD_DOUT_REQ : in  std_logic;
		CD_DOUT     : out std_logic_vector(79 downto 0);
		CD_DOUT_SEND: out std_logic;

		CD_REGION   : in  std_logic;
		CD_RESET    : out std_logic;

		CD_DATA     : in  std_logic_vector(7 downto 0);
		CD_WR       : in  std_logic;
		CD_DATA_END : out std_logic;
		CD_DM       : in  std_logic;
		CD_FIFO_HALFFULL : out std_logic;

		CDDA_SL     : out signed(PSG_O_WIDTH-1 downto 0);
		CDDA_SR     : out signed(PSG_O_WIDTH-1 downto 0);
		ADPCM_S     : out signed(15 downto 0);
		PSG_SL      : out signed(PSG_O_WIDTH-1 downto 0);
		PSG_SR      : out signed(PSG_O_WIDTH-1 downto 0);

		BG_EN       : in  std_logic;
		SPR_EN      : in  std_logic;
		GRID_EN     : in  std_logic_vector(1 downto 0);
		CPU_PAUSE_EN: in  std_logic;

		BORDER_EN   : in  std_logic;
		ReducedVBL  : in  std_logic;
		VIDEO_DCC   : out std_logic_vector(1 downto 0);
		VIDEO_R     : out std_logic_vector(2 downto 0);
		VIDEO_G     : out std_logic_vector(2 downto 0);
		VIDEO_B     : out std_logic_vector(2 downto 0);
		VIDEO_BW    : out std_logic;
		VIDEO_CE    : out std_logic;
		VIDEO_CE_FS : out std_logic;
		VIDEO_VS    : out std_logic;
		VIDEO_HS    : out std_logic;
		VIDEO_HBL   : out std_logic;
		VIDEO_VBL   : out std_logic;

		-- The VDC diagnostic ports (GUARD_HIT, VDISP_FELL, DCK_SEEN,
		-- ANY_REG_WR, CR_WRITTEN, IE_VC_SET, MAX_AR) were removed 2026-09-01
		-- with huc6270.vhd's rebuild from source/mist/. They sat on the VDC
		-- register-write path -- the family named in every timing failure of
		-- builds 28, 30, 36 and 37. The comments below them are what is left of
		-- earlier diagnostics whose ports were already gone.

		-- **The one diagnostic kept.** VDC0_IRQ_N is already an internal signal
		-- here, driven by an output huc6270 has regardless -- so this adds one
		-- wire at pce_top level and changes nothing inside the VDC, where the
		-- timing violation landed. Ports threaded through the hierarchy cost
		-- timing; a wire off an existing signal does not.

		-- PCEHeroTN diagnostic: the VDC's interrupt, brought out so the top can
		-- see it. A PC Engine game's boot sequence waits for vertical blank
		-- before it touches VRAM, so if this never asserts the game spins
		-- forever and never writes a byte of video memory -- which is exactly
		-- the state on the board: correct ROM, CPU executing continuously,
		-- VRAM0_WE never asserted.

		-- Has the CPU written the VCE, and the VDC? R-Type II writes the VCE
		-- very early checkpoint: if it never fires the CPU is failing within a
		-- handful of instructions despite fetching continuously.

		-- Splitting VRAM0_WE <= VRAM0_WRITE and not VRAM0_ADDR(15) into its two
		-- halves. The VDC takes the CPU's writes and never asserts WE, and only
		-- these two signals can explain it.

		-- From inside the VDC. See huc6270.vhd for why these three.
		-- Work RAM, newly enabled and never verified. The stack and zero page
		-- live here; if reads do not return what was written the CPU executes
		-- garbage, which is what the AR pattern and the boot-to-boot variation
		-- both look like.
		-- Does the CPU ever ADDRESS the work RAM page at all? That needs
		-- MPR1 = $F8, set by the game's TAM #$02. If it never does, the stack
		-- is pointing somewhere else entirely and the mapping is the fault --
		-- not the RAM.
		-- Sanity: does the CPU perform ANY write anywhere?

		-- **TEST HARNESS: force IRQ1.** The VDC never fires an interrupt, and
		-- the game waits on one forever. Rather than measure further, fire it
		-- ourselves from the VCE's vertical blank -- a signal that demonstrably
		-- works, since it draws the border correctly.
		--
		-- If the game springs to life, the diagnosis is confirmed AND
		-- everything downstream is proven good in one test. If not, there is a
		-- second fault and we learn that cheaply.
		--
		-- NOT A FIX. The VDC must eventually raise its own interrupt.


		-- The CPU's write data as the VDC sees it. AR is never 2 or 5 on
		-- hardware, yet VDC writes definitely happen -- and AR <= DI(4 downto 0)
		-- on a write to $00. If DI arrives as zero then every VDC register
		-- write stores zero, nothing is ever configured, and the machine hangs
		-- exactly where it does with everything else looking healthy.

		-- #87 round-18 GAO taps: the CPU-side VDC0 register-write bus, brought
		-- out registered. These are NOT the huc6270 decoded-state DBG family
		-- (SCREEN_DBG / HDISP_END_POS_DBG / ...) removed 2026-09-01 -- those sat
		-- on DISP_CNT / HDISP_END_POS combinational paths and were named in every
		-- timing failure of builds 28/30/36/37. These five are a read-only
		-- snapshot of signals already local to this architecture (CPU_CE,
		-- CPU_WR_N, CPU_DO, CPU_A, CPU_VDC0_SEL_N); no datapath effect.
		-- @build reports Fmax-with-GAO first -- #24 cleared the 43.2 floor by
		-- only 0.177 MHz, so taps on top may need headroom work before arming.
		DBG_VDC_AR       : out std_logic_vector(4 downto 0);
		DBG_VDC_WDATA    : out std_logic_vector(7 downto 0);
		DBG_VDC_WSTB     : out std_logic;
		DBG_VDC_ARMAX    : out std_logic_vector(4 downto 0);
		DBG_VDC_INITDONE : out std_logic;

		-- #31 round 6, 2026-09-23: real hardware ANY-write-cycle strobe.
		-- The top-level jcapture2 bus has been reading o_any_wr/o_ar/o_ram_we/
		-- o_ram_sel/o_vdc_irq_n/o_vdisp -- ALL of them declared wires in
		-- pcehero_nano_top.v with ZERO connection to this entity's own port
		-- list (confirmed by reading this entire port list end to end: no
		-- ANY_REG_WR-class port has existed here since the 2026-09-01 removal,
		-- and no VDC0_IRQ_N port was ever re-added either -- only the five
		-- DBG_VDC_* ports above are real). Every "any_wr_seen=0"/"vdc_irq_seen=1"
		-- reading rounds 3-5 reported was therefore reading an undriven wire,
		-- not real CPU write behaviour -- see RESUME_HERE.md's own correction.
		-- Same registered-snapshot technique as DBG_VDC_WSTB above (no
		-- datapath effect): CPU_CE and not CPU_WR_N is true on ANY completed
		-- CPU write cycle, to ANY address, hardware I/O or RAM or VDC alike --
		-- genuinely the "any_wr" signal this project has been trying to read
		-- since round 3.
		DBG_CPU_WR       : out std_logic
	);
end pce_top;

architecture rtl of pce_top is

signal RESET_N			: std_logic := '0';

-- CPU signals
signal CPU_CE			: std_logic;
signal CPU_CE2			: std_logic;
signal CPU_RD_N		: std_logic;
signal CPU_WR_N		: std_logic;
signal CPU_DI			: std_logic_vector(7 downto 0);
signal CPU_DO			: std_logic_vector(7 downto 0);
signal CPU_A			: std_logic_vector(20 downto 0);
signal CPU_CLKEN		: std_logic;
signal CPU_VCE_SEL_N	: std_logic;
signal CPU_VDC_SEL_N	: std_logic;
signal CPU_RAM_SEL_N	: std_logic;
signal CPU_BRM_SEL_N	: std_logic;
signal CPU_IO_DO		: std_logic_vector(7 downto 0);

signal CPU_VDC0_SEL_N: std_logic;
signal CPU_VDC1_SEL_N: std_logic;
signal CPU_VPC_SEL_N	: std_logic;

signal CPU_ROM_SEL_N	: std_logic;

-- RAM signals
signal RAM_DO			: std_logic_vector(7 downto 0);
signal RAM_A			: std_logic_vector(12 downto 0);

signal CPU_PRAM_SEL_N: std_logic;

signal EXT_RAM_SEL : std_logic;
signal INT_RAM_SEL : std_logic;

-- VCE signals
signal VCE_DO			: std_logic_vector(7 downto 0);

-- VDC signals
signal VDC0_DO			: std_logic_vector(7 downto 0);
signal VDC0_BUSY_N	: std_logic;
signal VDC0_IRQ_N		: std_logic;
signal VDC0_COLNO		: std_logic_vector(8 downto 0);

-- #87 round-18 GAO tap registers (CPU-side VDC0 register-write bus). Held in
-- internal signals so the process can read them back (an `out` port cannot be
-- read in VHDL-93); the ports are driven from these concurrently below.
signal dbg_vdc_ar_r		: std_logic_vector(4 downto 0) := (others => '0');
signal dbg_vdc_wdata_r	: std_logic_vector(7 downto 0) := (others => '0');
signal dbg_vdc_wstb_r	: std_logic := '0';
signal dbg_vdc_armax_r	: std_logic_vector(4 downto 0) := (others => '0');
signal dbg_vdc_initdone_r: std_logic := '0';
signal dbg_cpu_wr_r    : std_logic := '0';
signal VRAM0_READ   : std_logic;
signal VRAM0_WRITE  : std_logic;
signal VRAM0_ADDR   : std_logic_vector(15 downto 0);
signal VDC1_DO			: std_logic_vector(7 downto 0);
signal VDC1_BUSY_N	: std_logic;
signal VDC1_IRQ_N		: std_logic;
signal VDC1_COLNO		: std_logic_vector(8 downto 0);
signal VRAM1_READ   : std_logic;
signal VRAM1_WRITE  : std_logic;
signal VRAM1_ADDR   : std_logic_vector(15 downto 0);
signal VDC_CLKEN		: std_logic;
signal VPC_DO			: std_logic_vector(7 downto 0);
signal VDCNUM    		: std_logic;
signal VDC_COLNO		: std_logic_vector(8 downto 0);

-- CD signals
signal CD_SEL_N		: std_logic;
signal CD_DO			: std_logic_vector(7 downto 0);
signal CD_IRQ_N    	: std_logic;

-- NTSC/RGB Video Output
signal VS_N				: std_logic;
signal HS_N				: std_logic;

-- 24 bits, not PSG_O_WIDTH. MiSTer's HUC6280 -- the CPU this build uses, see
-- the header -- has fixed 24-bit AUD_LDATA/AUD_RDATA ports, matching its
-- 24-bit volume table. MiST's PSG is 16-bit and its top sized these off the
-- generic, which is the mismatch GowinSynthesis caught (EX4451).
--
-- PSG_O_WIDTH still governs the entity's *output* width; only the internal
-- signal follows the CPU.
signal PCE_SL			: std_logic_vector(23 downto 0);
signal PCE_SR			: std_logic_vector(23 downto 0);

signal rombank			: std_logic_vector(1 downto 0);

signal gamepad_out	: std_logic_vector(1 downto 0);
signal gamepad_port	: unsigned(2 downto 0);
signal gamepad_nibble: std_logic;

signal GENIE		: boolean;
signal GENIE_DO	: std_logic_vector(7 downto 0);
signal GENIE_DI   : std_logic_vector(7 downto 0);

component CODES is
	generic(
		ADDR_WIDTH  : in integer := 16;
		DATA_WIDTH  : in integer := 8
	);
	port(
		clk         : in  std_logic;
		reset       : in  std_logic;
		enable      : in  std_logic;
		addr_in     : in  std_logic_vector(20 downto 0);
		data_in     : in  std_logic_vector(7 downto 0);
		code        : in  std_logic_vector(128 downto 0);
		available   : out std_logic;
		genie_ovr   : out boolean;
		genie_data  : out std_logic_vector(7 downto 0)
	);
end component;

signal VCE_HSYNC_F, VCE_HSYNC_R, VCE_VSYNC_F, VCE_VSYNC_R: std_logic;
signal CLR_A	   : std_logic_vector(12 downto 0);
signal CLR_WE		: std_logic;

signal VDC0_BORDER: std_logic;
signal VDC0_GRID	: std_logic_vector(1 downto 0);
signal CPU_PRE_RD	: std_logic;
signal CPU_PRE_WR	: std_logic;
signal CD_RAM_CS_N: std_logic;
signal CD_BRAM_EN	: std_logic;

signal BORDER		: std_logic;
signal GRID			: std_logic_vector(1 downto 0);

signal AC_SEL_N   : std_logic;
signal AC_RAM_CS_N: std_logic;
signal AC_RAM_A   : std_logic_vector(20 downto 0);
signal AC_DO      : std_logic_vector(7 downto 0);

component ARCADE_CARD is
	port(
		CLK     : in  std_logic;
		RST_N   : in  std_logic;

		EN      : in  std_logic;
		WR_N    : in  std_logic;
		RD_N    : in  std_logic;
		A       : in  std_logic_vector(20 downto 0);
		DI      : in  std_logic_vector(7 downto 0);
		DO      : out std_logic_vector(7 downto 0);

		SEL_N   : out std_logic;

		RAM_CS_N: out std_logic;
		RAM_A   : out std_logic_vector(20 downto 0)
	);
end component;

begin

--------------------------------------------------------------------------------
--------------------------------------------------------------------------------
--------------------------------------------------------------------------------

generate_CHEAT: if (LITE = 0) generate begin

-- Game Genie
GAMEGENIE : component CODES
generic map(
	ADDR_WIDTH => 21,
	DATA_WIDTH => 8
)
port map(
	clk => CLK,
	reset => GG_RESET,
	enable => not GG_EN,
	addr_in => CPU_A,
	data_in => CPU_DI,
	code => GG_CODE,
	available => GG_AVAIL,
	genie_ovr => GENIE,
	genie_data => GENIE_DO
);

GENIE_DI <= GENIE_DO when GENIE else CPU_DI;

end generate;

generate_NOCHEAT: if (LITE /= 0) generate begin
	GENIE_DI <= CPU_DI;
	GG_AVAIL <= '0';
end generate;

-- MiSTer's HUC6280 takes no generics: its PSG carries its own volume table
-- (rtl/psg.vhd via rtl/dprom.vhd, both ported and verified). MiST's splits
-- that into a psg_mixer with a different 256-entry table, which is why the CPU
-- here is MiSTer's -- see this file's header. So the generic map is dropped,
-- and MiSTer's extra HSM port, which this top does not wire, is left open.
CPU : entity work.HUC6280
port map(
	HSM		=> open,
	CLK 		=> CLK,
	RST_N		=> RESET_N,
	WAIT_N	=> ROM_RDY and not CPU_PAUSE_EN,

	IRQ1_N	=> VDC0_IRQ_N and VDC1_IRQ_N,
	IRQ2_N	=> CD_IRQ_N,
	NMI_N		=> '1',

	DI			=> GENIE_DI,
	DO 		=> CPU_DO,

	A 			=> CPU_A,
	WR_N 		=> CPU_WR_N,
	RD_N		=> CPU_RD_N,

	RDY		=> VDC0_BUSY_N and VDC1_BUSY_N,

	CE			=> CPU_CE,
	CEK_N		=> CPU_VCE_SEL_N,
	CE7_N		=> CPU_VDC_SEL_N,
	CER_N		=> CPU_RAM_SEL_N,
	PRE_RD   => CPU_PRE_RD,
	PRE_WR   => CPU_PRE_WR,

	K			=> not CD_EN & "011" & JOY_IN,
	O			=> CPU_IO_DO,

	VDCNUM   => VDCNUM,

	AUD_LDATA=> PCE_SL,
	AUD_RDATA=> PCE_SR
);

JOY_OUT <= CPU_IO_DO(1 downto 0);

CPU_CLKEN <= CPU_CE when rising_edge( CLK );

-- #103: same-cycle CPU_CE out to the SDRAM work-RAM client. CPU_CLKEN above is
-- the 1-CLK-delayed copy; wram_sdram's W_REL release needs the undelayed pulse.
EXT_RAM_CPU_CE <= CPU_CE;

VIDEO_CE <= VDC_CLKEN;
VIDEO_VS <= not VS_N;
VIDEO_HS <= not HS_N;

VCE : entity work.huc6260
port map(
	CLK 		=> CLK,
	RESET_N	=> RESET_N,

	-- CPU Interface
	A			=> CPU_A(2 downto 0),
	CE_N		=> CPU_VCE_SEL_N,
	WR_N		=> CPU_WR_N,
	RD_N		=> CPU_RD_N,
	DI			=> CPU_DO,
	DO 		=> VCE_DO,

	-- VDC Interface
	COLNO		=> VDC_COLNO,
	CLKEN		=> VDC_CLKEN,
	HSYNC_F	=> VCE_HSYNC_F,
	HSYNC_R	=> VCE_HSYNC_R,
	VSYNC_F	=> VCE_VSYNC_F,
	VSYNC_R	=> VCE_VSYNC_R,
	CLKEN_FS => VIDEO_CE_FS,
	RVBL		=> ReducedVBL,
	DCC      => VIDEO_DCC,

	GRID_EN	=> GRID_EN,
	BORDER_EN=> BORDER_EN,
	BORDER	=> BORDER,
	GRID		=> GRID,
		
	-- NTSC/RGB Video Output
	R			=> VIDEO_R,
	G			=> VIDEO_G,
	B			=> VIDEO_B,
	BW			=> VIDEO_BW,
	VS_N		=> VS_N,
	HS_N		=> HS_N,
	HBL		=> VIDEO_HBL,
	VBL		=> VIDEO_VBL
);

VRAM0_RD <= VRAM0_READ and not VRAM0_ADDR(15);
VRAM0_WE <= VRAM0_WRITE and not VRAM0_ADDR(15);
VRAM0_A <= VRAM0_ADDR;

VDC0 : entity work.HUC6270
generic map(
	MAX_SPRITES => MAX_SPRITES
)
port map(
	CLK 		=> CLK,
	RST_N		=> RESET_N,
	CLR_MEM  => COLD_RESET,

	-- CPU Interface
	CPU_CE	=> CPU_CE,
	A			=> CPU_A(1 downto 0),
	CS_N		=> CPU_VDC0_SEL_N,
	WR_N		=> CPU_WR_N,
	RD_N		=> CPU_RD_N,
	DI			=> CPU_DO,
	DO 		=> VDC0_DO,
	BUSY_N	=> VDC0_BUSY_N,
	IRQ_N		=> VDC0_IRQ_N,


	-- VCE Interface
	DCK_CE	=> VDC_CLKEN,
	HSYNC_F	=> VCE_HSYNC_F,
	HSYNC_R	=> VCE_HSYNC_R,
	VSYNC_F	=> VCE_VSYNC_F,
	VSYNC_R	=> VCE_VSYNC_R,
	VD			=> VDC0_COLNO,
	
	BORDER	=> VDC0_BORDER,
	GRID		=> VDC0_GRID,
	SP64     => SP64,

	RAM_A		=> VRAM0_ADDR,
	RAM_DI	=> VRAM0_DI,
	RAM_DO	=> VRAM0_DO,
	RAM_RD	=> VRAM0_READ,
	RAM_WE	=> VRAM0_WRITE,
	
	BG_EN		=> BG_EN,
	SPR_EN	=> SPR_EN
);

CLR_A  <= CLR_A + 1  when rising_edge(CLK);
CLR_WE <= COLD_RESET when rising_edge(CLK);

-- ---------------------------------------------------------------------------
-- #87 round-18 GAO tap -- CPU-side VDC0 register-write bus.
--
-- Mirrors huc6270.vhd's own write decode (rtl/huc6270.vhd:1254):
--   CS_N = '0' and WR_N = '0' and CPU_CE = '1', then
--     A = "00" -> AR             <= DI(4 downto 0)
--     A = "10" -> data-low byte  -> REGS(AR)( 7 downto 0)
--     A = "11" -> data-high byte -> REGS(AR)(15 downto 8)
-- Here CS_N is CPU_VDC0_SEL_N. Registered snapshot only; every source signal
-- is already local to this architecture. Cleared by RESET, which is held high
-- through the ROM load and the VRAM clear on every boot, so each capture
-- starts from a clean slate.
--
--   dbg_vdc_wstb_r     1-clk pulse on ANY VDC0-port write (AR or data)
--   dbg_vdc_ar_r       current AR (last A="00" write)
--   dbg_vdc_wdata_r    last byte written to the A="10"/"11" data port
--   dbg_vdc_armax_r    sticky max AR that was followed by a data write
--   dbg_vdc_initdone_r sticky: a data write with AR = $0F (DCR) has occurred
-- ---------------------------------------------------------------------------
process( CLK )
	variable vdc_wr : std_logic;
begin
	if rising_edge( CLK ) then
		dbg_vdc_wstb_r <= '0';
		if RESET = '1' then
			dbg_vdc_ar_r       <= (others => '0');
			dbg_vdc_wdata_r    <= (others => '0');
			dbg_vdc_armax_r    <= (others => '0');
			dbg_vdc_initdone_r <= '0';
		else
			vdc_wr := CPU_CE and (not CPU_VDC0_SEL_N) and (not CPU_WR_N);
			if vdc_wr = '1' then
				dbg_vdc_wstb_r <= '1';
				case CPU_A(1 downto 0) is
					when "00" =>
						dbg_vdc_ar_r <= CPU_DO(4 downto 0);
					when "10" | "11" =>
						dbg_vdc_wdata_r <= CPU_DO;
						if dbg_vdc_ar_r > dbg_vdc_armax_r then
							dbg_vdc_armax_r <= dbg_vdc_ar_r;
						end if;
						if dbg_vdc_ar_r = "01111" then
							dbg_vdc_initdone_r <= '1';
						end if;
					when others =>
						null;
				end case;
			end if;
		end if;
	end if;
end process;

DBG_VDC_AR       <= dbg_vdc_ar_r;
DBG_VDC_WDATA    <= dbg_vdc_wdata_r;
DBG_VDC_WSTB     <= dbg_vdc_wstb_r;
DBG_VDC_ARMAX    <= dbg_vdc_armax_r;
DBG_VDC_INITDONE <= dbg_vdc_initdone_r;

-- #31 round 6: registered snapshot of ANY CPU write cycle, any address --
-- separate process, own signal, so this specific fix cannot be confused with
-- or accidentally merged into the VDC-only tap above. Same style: 1-clk
-- pulse, cleared by RESET, no datapath effect (dbg_cpu_wr_r feeds only this
-- one output port).
process( CLK )
begin
	if rising_edge( CLK ) then
		if RESET = '1' then
			dbg_cpu_wr_r <= '0';
		else
			dbg_cpu_wr_r <= CPU_CE and (not CPU_WR_N);
		end if;
	end if;
end process;

DBG_CPU_WR <= dbg_cpu_wr_r;

generate_SGX: if (LITE = 0) generate begin

	VRAM1_RD <= VRAM1_READ and not VRAM1_ADDR(15);
	VRAM1_WE <= VRAM1_WRITE and not VRAM1_ADDR(15);
	VRAM1_A <= VRAM1_ADDR;

	VDC1 : entity work.HUC6270
	generic map(
		MAX_SPRITES => MAX_SPRITES
	)
	port map(
		CLK 		=> CLK,
		CLR_MEM  => COLD_RESET,
		RST_N		=> RESET_N,

		-- CPU Interface
		CPU_CE	=> CPU_CE,
		A			=> CPU_A(1 downto 0),
		CS_N		=> CPU_VDC1_SEL_N,
		WR_N		=> CPU_WR_N,
		RD_N		=> CPU_RD_N,
		DI			=> CPU_DO,
		DO 		=> VDC1_DO,
		BUSY_N	=> VDC1_BUSY_N,
		IRQ_N		=> VDC1_IRQ_N,


		-- VCE Interface
		DCK_CE	=> VDC_CLKEN,
		HSYNC_F	=> VCE_HSYNC_F,
		HSYNC_R	=> VCE_HSYNC_R,
		VSYNC_F	=> VCE_VSYNC_F,
		VSYNC_R	=> VCE_VSYNC_R,
		VD			=> VDC1_COLNO,
		--GRID		=> VDC1_GRID,
		
		SP64     => SP64,
		
		RAM_A		=> VRAM1_ADDR,
		RAM_DI	=> VRAM1_DI,
		RAM_DO	=> VRAM1_DO,
		RAM_RD	=> VRAM1_READ,
		RAM_WE	=> VRAM1_WRITE,

		BG_EN		=> BG_EN,
		SPR_EN	=> SPR_EN
	);

	VPC : entity work.huc6202
	port map(
		CLK 		=> CLK,
		CLKEN		=> VDC_CLKEN,
		RESET_N	=> RESET_N,

		-- CPU Interface
		A			=> CPU_A(2 downto 0),
		WR_N		=> CPU_WR_N or CPU_VPC_SEL_N or not CPU_CE,
		DI			=> CPU_DO,
		DO 		=> VPC_DO,
		
		HS_F		=> VCE_HSYNC_F,
		VDC0_IN  => VDC0_COLNO,
		VDC1_IN  => VDC1_COLNO,
		VDC_OUT  => VDC_COLNO,

		SGX      => SGX,

		VDCNUM   => VDCNUM
	);

	CPU_VDC0_SEL_N <= CPU_VDC_SEL_N or     CPU_A(3) or     CPU_A(4) when SGX = '1' else CPU_VDC_SEL_N;
	CPU_VDC1_SEL_N <= CPU_VDC_SEL_N or     CPU_A(3) or not CPU_A(4) when SGX = '1' else '1';
	CPU_VPC_SEL_N  <= CPU_VDC_SEL_N or not CPU_A(3) or     CPU_A(4) when SGX = '1' else '1';
	
	process( CLK )
	begin
		if rising_edge( CLK ) then
			if VDC_CLKEN = '1' then
				BORDER <= VDC0_BORDER;
				GRID <= VDC0_GRID;
			end if;
		end if;
	end process;

end generate;

generate_NOSGX: if (LITE /= 0) generate begin

	CPU_VDC0_SEL_N <= CPU_VDC_SEL_N;
	CPU_VDC1_SEL_N <= '1';
	CPU_VPC_SEL_N  <= '1';
	VDC1_BUSY_N <= '1';
	VDC1_IRQ_N <= '1';

	VDCNUM <= '0';
	VDC1_DO <= (others => '1');
	VPC_DO <= (others => '1');
	VDC_COLNO <= VDC0_COLNO;
	
	BORDER <= VDC0_BORDER;
	GRID <= VDC0_GRID;

end generate;

--TODO: check address mirroring for HuCard games
CPU_BRM_SEL_N <= '0' when CPU_A(20 downto 11) = x"F7"&"00" and CD_BRAM_EN = '1' else '1'; -- BRM : Page $F7

CPU_ROM_SEL_N <= CPU_A(20);

-- CPU data bus
CPU_DI <=  CD_DO     when CD_SEL_N       = '0'
			else EXT_RAM_DI when EXT_RAM_SEL   = '1'
			else RAM_DO    when INT_RAM_SEL    = '1'
			else AC_DO     when AC_SEL_N       = '0'
			else BRM_DO    when CPU_BRM_SEL_N  = '0'
			else ROM_DO    when CPU_ROM_SEL_N  = '0'
			else VCE_DO    when CPU_VCE_SEL_N  = '0'
			else VDC0_DO   when CPU_VDC0_SEL_N = '0'
			else VDC1_DO   when CPU_VDC1_SEL_N = '0'
			else VPC_DO    when CPU_VPC_SEL_N  = '0'
			else X"FF";

-- Perform address mangling to mimic HuCard chip mapping.
-- 384K ROM, split in 3, mapped ABABCCCC
	                                     -- bits 19 downto 16
	-- 00000 -> 20000  => 00000 -> 20000		0000 -> 0000
	-- 20000 -> 40000  => 20000 -> 40000		0010 -> 0010
	-- 40000 -> 60000  => 00000 -> 20000		0100 -> 0000
	-- 60000 -> 80000  => 20000 -> 40000		0110 -> 0010
	-- 80000 -> A0000  => 40000 -> 60000		1000 -> 0100
	-- A0000 -> C0000  => 40000 -> 60000		1010 -> 0100
	-- C0000 -> E0000  => 40000 -> 60000		1100 -> 0100
	-- E0000 ->100000  => 40000 -> 60000		1110 -> 0100

-- 768K ROM, split in 6, mapped ABCDEFEF
				                            -- bits 19 downto 16
	-- 00000 -> 20000  => 00000 -> 20000		0000 -> 0000
	-- 20000 -> 40000  => 20000 -> 40000		0010 -> 0010
	-- 40000 -> 60000  => 40000 -> 60000		0100 -> 0100
	-- 60000 -> 80000  => 60000 -> 80000		0110 -> 0110
	-- 80000 -> A0000  => 80000 -> A0000		1000 -> 1000
	-- A0000 -> C0000  => A0000 -> C0000		1010 -> 1010
	-- C0000 -> E0000  => 80000 -> A0000		1100 -> 1000
	-- E0000 ->100000  => A0000 -> C0000		1110 -> 1010

--2560K ROM, ABCDEFGH, ABCDIJKL, ABCDMNOP, ABCDQRST = SF2
                                      -- bits 21 downto 19 (bank)
	-- 00000 -> 80000 XX => 00000 -> 80000		0 XX -> 000
	-- 80000 ->100000 00 => 80000 ->100000		1 00 -> 001
	-- 80000 ->100000 01 =>100000 ->180000		1 01 -> 010
	-- 80000 ->100000 10 =>180000 ->200000		1 10 -> 011
	-- 80000 ->100000 11 =>200000 ->280000		1 11 -> 100

-- 128K ROM, mapped AAAAAAAA -> simple repeat
-- 256K ROM, mapped ABABABAB -> simple repeat
-- 512K ROM, mapped ABCDABCD -> simple repeat
-- 1MB and others            -> Straight mapping

ROM_A <=   "00000"&CPU_A(16 downto 0)                                       when rom_sz = X"02" -- 128K
      else "0000"&CPU_A(17 downto 0)                                        when rom_sz = X"04" -- 256K
      else "000"&CPU_A(19)&(CPU_A(17) and not CPU_A(19))&CPU_A(16 downto 0) when rom_sz = X"06" -- 384K
      else "000"&CPU_A(18 downto 0)                                         when rom_sz = X"08" -- 512K
      else "00" &CPU_A(19)&(CPU_A(18) and not CPU_A(19))&CPU_A(17 downto 0) when rom_sz = X"0C" -- 768K
      else (CPU_A(19) and (rombank(0) and rombank(1)))
          &(CPU_A(19) and (rombank(0) xor rombank(1)))
          &(CPU_A(19) and not rombank(0))&CPU_A(18 downto 0)                when rom_sz = X"28" -- SF2
      else "00"&CPU_A(19 downto 0);                                                             -- 1MB and others

ROM_RD    <= CPU_PRE_RD and not CPU_ROM_SEL_N and CPU_PRAM_SEL_N and ((AC_RAM_CS_N and CD_RAM_CS_N) or not CD_EN);
ROM_CLKEN <= CPU_CLKEN;

process( CLK ) begin
	if rising_edge( CLK ) then
		if RESET = '1' then
			rombank <= "00";
		elsif CPU_CE = '1' then
			-- CPU_A(12 downto 2) = X"7FC" means CPU_A & 0x1FFC = 0x1FF0
			if CPU_A(20) = '0' and ('0' & CPU_A(12 downto 2)) = X"7FC" and CPU_WR_N = '0' then
				rombank <= CPU_A(1 downto 0);
			end if;
		end if;
		RESET_N <= not RESET;
	end if;
end process;

CPU_PRAM_SEL_N <= CPU_A(20) or not CPU_A(19) or not ROM_POP;

-- Guarded for PCEHeroTN. With USE_INTERNAL_RAM = 0 the work RAM lives in
-- external memory and INT_RAM_SEL is constant '0', so synthesis *should*
-- remove this. "Should" is not certain, and it is 4 block RAMs -- the whole
-- point of this build is to free those. So it is excluded explicitly.
generate_INTRAM: if (USE_INTERNAL_RAM /= 0) generate begin
RAM : entity work.dpram generic map (13,8)
port map (
	clock		=> CLK,
	address_a=> RAM_A,
	data_a	=> CPU_DO,
	wren_a	=> CPU_CE and INT_RAM_SEL and not CPU_WR_N,
	q_a		=> RAM_DO,

	address_b=> CLR_A,
	data_b	=> (others => '0'),
	wren_b	=> CLR_WE
);
end generate;
generate_NOINTRAM: if (USE_INTERNAL_RAM = 0) generate begin
	-- read only when INT_RAM_SEL is '1', which cannot happen here
	RAM_DO <= (others => '0');
end generate;

INT_RAM_SEL <= '1' when USE_INTERNAL_RAM /= 0 and CPU_RAM_SEL_N = '0' and (SGX = '0' or CPU_A(14 downto 13) = "00") else '0';
--
RAM_A(12 downto 0)  <= CPU_A(12 downto 0);

-- Backup RAM
BRM_A <= CPU_A(10 downto 0);
BRM_DI <= CPU_DO;
BRM_WE <= CPU_CE and not CPU_BRM_SEL_N and not CPU_WR_N;


generate_CD: if (WITH_CD /= 0) generate begin
CD : entity work.cd
generic map(
	CDDA_O_WIDTH => PSG_O_WIDTH
)
port map(
	CLK 			=> CLK,
	RST_N			=> RESET_N,
	EN				=> '1',

	EXT_A			=> CPU_A,
	EXT_DI		=> CPU_DO,
	EXT_DO		=> CD_DO,
	EXT_WR_N		=> CPU_WR_N,
	EXT_RD_N		=> CPU_RD_N,
	CPU_CE		=> CPU_CE,

	ADRAM_A	=> ADRAM_A,
	ADRAM_DI => ADRAM_DI,
	ADRAM_DO => ADRAM_DO,
	ADRAM_WE => ADRAM_WE,
	ADRAM_RD => ADRAM_RD,

	RAM_CS_N		=> CD_RAM_CS_N,
	BRAM_EN		=> CD_BRAM_EN,
	
	SEL_N			=> CD_SEL_N,
	IRQ_N			=> CD_IRQ_N,
	
	CD_STAT		=> CD_STAT,
	CD_MSG		=> CD_MSG,
	CD_STAT_GET	=> CD_STAT_GET,
	CD_COMM		=> CD_COMM,
	CD_COMM_SEND=> CD_COMM_SEND,
	CD_DOUT_REQ	=> CD_DOUT_REQ,
	CD_DOUT		=> CD_DOUT,
	CD_DOUT_SEND=> CD_DOUT_SEND,
	
	CD_DATA		=> CD_DATA,
	CD_WR			=> CD_WR,
	CD_DATA_END	=> CD_DATA_END,
	
	CD_REGION   => CD_REGION,
	CD_RESET		=> CD_RESET,
	CD_FIFO_HALFFULL => CD_FIFO_HALFFULL,
	
	DM				=> CD_DM,
	
	CD_SL			=> CDDA_SL,
	CD_SR			=> CDDA_SR,
	AD_S			=> ADPCM_S
);
end generate;

-- Tie-offs for WITH_CD = 0. Not merely unused outputs: CD_SEL_N, CD_RAM_CS_N,
-- CD_IRQ_N, CD_BRAM_EN and CD_DO feed the address decode and the CPU data mux,
-- so they need SAFE values rather than nothing.
generate_NOCD: if (WITH_CD = 0) generate begin
	CD_DO        <= (others => '0');
	CD_SEL_N     <= '1';
	CD_IRQ_N     <= '1';
	CD_RAM_CS_N  <= '1';
	CD_BRAM_EN   <= '0';
	CD_COMM      <= (others => '0');
	CD_COMM_SEND <= '0';
	CD_DOUT      <= (others => '0');
	CD_DOUT_SEND <= '0';
	CD_DATA_END  <= '0';
	CD_RESET     <= '0';
	CDDA_SL      <= (others => '0');
	CDDA_SR      <= (others => '0');
	ADPCM_S      <= (others => '0');
end generate;

--CD_RAM_CS_N <= '1';
--CD_SEL_N <= '1';

EXT_RAM_SEL <= not (((CD_RAM_CS_N and AC_RAM_CS_N) or not CD_EN) and CPU_RAM_SEL_N and CPU_PRAM_SEL_N) and not INT_RAM_SEL;
EXT_RAM_A  <= '0' & AC_RAM_A when AC_RAM_CS_N = '0' else
              "111000000" & CPU_A(12 downto 0) when CPU_RAM_SEL_N = '0' and SGX = '0' else
              "1110000" & CPU_A(14 downto 0) when CPU_RAM_SEL_N = '0' and SGX = '1' else
              "1100000" & CPU_A(14 downto 0) when CPU_PRAM_SEL_N = '0' else
              "1000" & CPU_A(17 downto 0);
EXT_RAM_DO <= CPU_DO;
EXT_RAM_CE <= EXT_RAM_SEL;
EXT_RAM_RD <= CPU_PRE_RD and EXT_RAM_SEL;
EXT_RAM_WR <= CPU_PRE_WR and EXT_RAM_SEL;

generate_AC: if (WITH_CD /= 0) generate begin
AC : ARCADE_CARD
port map(
	CLK     => CLK,
	RST_N   => RESET_N,

	EN      => CD_EN and AC_EN,
	WR_N    => CPU_WR_N,
	RD_N    => CPU_RD_N,
	A       => CPU_A,
	DI      => CPU_DO,
	DO      => AC_DO,
	SEL_N   => AC_SEL_N,

	RAM_CS_N=> AC_RAM_CS_N,
	RAM_A   => AC_RAM_A
);
end generate;

generate_NOAC: if (WITH_CD = 0) generate begin
	AC_DO       <= (others => '0');
	AC_SEL_N    <= '1';
	AC_RAM_CS_N <= '1';
	AC_RAM_A    <= (others => '0');
end generate;


-- AMR - output audio at full width
-- Take the TOP bits, exactly as MiSTer's own pce_top.vhd does:
--     PSG_SR <= signed(PCE_SR(23 downto 8));
-- MiST's took the low bits, which is right for its 16-bit PSG and wrong for
-- this one -- it would output the least significant bits of a 24-bit sample,
-- i.e. quiet noise instead of the signal.


PSG_SR <= signed(PCE_SR(23 downto 24-PSG_O_WIDTH));
PSG_SL <= signed(PCE_SL(23 downto 24-PSG_O_WIDTH));

end rtl;
