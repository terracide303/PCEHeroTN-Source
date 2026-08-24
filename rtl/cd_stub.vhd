--
-- cd_stub.vhd - an empty `cd` entity, for the HuCard build only.
--
-- PCEHeroTN builds two separate cores (see docs/PLAN.md): one for HuCards and
-- one for CD-ROM. They cannot be combined -- CD needs 64 KB of ADPCM RAM and
-- the HuCard build already uses 93% of the Tang's block RAM.
--
-- rtl/pce_top.vhd puts the CD unit inside `generate ... if (WITH_CD /= 0)`, so
-- with WITH_CD = 0 it is never elaborated. But it is instantiated as
-- `entity work.cd`, a DIRECT instantiation, and tools generally require the
-- entity to have been analysed for that reference to bind -- even when the
-- generate is false. So the HuCard build needs *a* `cd` to exist.
--
-- The real one cannot be used: cd.vhd itself is portable VHDL, but its three
-- FIFOs (SCSI_FIFO, CDDA_FIFO, CDSUBC_FIFO) are Altera `scfifo` and do not
-- port. Hence this: the same interface, no behaviour.
--
-- **The CD build must include source/mister/cd/cd.vhd instead of this file,
-- never both** -- two entities of the same name in one library.
--
-- Ports copied verbatim from source/mister/cd/cd.vhd. If that ever changes,
-- this has to change with it.
--

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity cd is
	port(
		RST_N			: in  std_logic;
		CLK 			: in  std_logic;
		EN 			: in  std_logic;

		EXT_A 		: in  std_logic_vector(20 downto 0);
		EXT_DI 		: in  std_logic_vector(7 downto 0);
		EXT_DO 		: out std_logic_vector(7 downto 0);
		EXT_WR_N		: in  std_logic;
		EXT_RD_N		: in  std_logic;
		CPU_CE		: in  std_logic;
		
		SEL_N			: out std_logic;
		IRQ_N			: out std_logic;
		
		RAM_CS_N		: out std_logic;
		BRAM_EN		: out std_logic;
		
		CD_STAT		: in std_logic_vector(7 downto 0);
		CD_MSG		: in std_logic_vector(7 downto 0);
		CD_STAT_GET	: in std_logic;
		
		CD_COMM		: out std_logic_vector(95 downto 0);
		CD_COMM_SEND: out std_logic;
		
		CD_DOUT_REQ	: in std_logic;
		CD_DOUT		: out std_logic_vector(79 downto 0);
		CD_DOUT_SEND: out std_logic;
		
		CD_REGION   : in  std_logic;
		CD_RESET		: out std_logic;
		
		CD_DATA		: in std_logic_vector(7 downto 0);
		CD_DATA_WR	: in std_logic;
		CD_AUDIO_WR	: in std_logic;
		CD_SUBCD_WR	: in std_logic;
		CD_DATA_END	: out std_logic;
		
		DM				: in std_logic;
		
		CD_SL			: out signed(15 downto 0);
		CD_SR			: out signed(15 downto 0);
		AD_S			: out signed(15 downto 0)
	);
end cd;
architecture stub of cd is
begin
	-- Never elaborated in the HuCard build. Outputs given safe values anyway,
	-- so that if it ever IS elaborated by mistake the core does not see a CD
	-- asserting itself.
	EXT_DO       <= (others => '0');
	SEL_N        <= '1';
	IRQ_N        <= '1';
	RAM_CS_N     <= '1';
	BRAM_EN      <= '0';
	CD_COMM      <= (others => '0');
	CD_COMM_SEND <= '0';
	CD_DOUT      <= (others => '0');
	CD_DOUT_SEND <= '0';
	CD_RESET     <= '0';
	CD_DATA_END  <= '0';
	CD_SL        <= (others => '0');
	CD_SR        <= (others => '0');
	AD_S         <= (others => '0');
end architecture;
