--
-- psg.vhd - PCEHeroTN's copy, modified from source/mister/HUC6280/psg.vhd
--
-- TWO changes, both forced by GowinSynthesis. See docs/BUILD_NOTES.md.
--
-- The second, added after the third build: the VT volume table now uses
-- rtl/dprom.vhd instead of dpram. It is read-only -- the instantiation wires
-- only address_a and q_a -- and at 24 bits it is wider than a Gowin BSRAM port
-- in true-dual-port mode, so it failed to infer and was built from 98304 LUT4s.
-- Every other dpram in the core is 16 bits or narrower and is unaffected.
--
-- The first:
--
--     ERROR (EX4718): Operator "xor" has arguments of unequal lengths
--     DATA := CH(1).WF_DATA(conv_integer(CH(1).WF_ADDR)) xor "1000";
--
-- WF_DATA elements are 5 bits (wavedata_t, line 33) and DATA is 5 bits, but
-- the literal is 4. That is illegal VHDL; Quartus evidently tolerates it,
-- Gowin does not.
--
-- The fix is not simply padding it, because WHICH bit the literal touches
-- changes the sound. Reasoning, since this is the LFO path and a wrong bit
-- here plays rather than fails:
--
--   * The waveform sample is 5-bit UNSIGNED, 0..31.
--   * Immediately below, DATA(4) is sign-extended -- into LFO_ADD(11 downto 8),
--     and again as the leading bits of each LFCTL case. So the code treats
--     DATA as a SIGNED 5-bit value.
--   * Converting unsigned-with-bias-16 to two's complement means flipping the
--     MSB: xor "10000". Then DATA = sample - 16, the waveform is centred on
--     zero, and DATA(4) genuinely is its sign. Everything downstream is
--     consistent.
--   * The alternative, zero-padding to "01000", flips bit 3 instead. That is
--     not a bias but a permutation (0->8, 8->0, 16->24), which nobody writes
--     on purpose, and it would leave DATA(4) as the raw sample's MSB while the
--     code sign-extends it anyway.
--
-- So "1000" reads as a missing zero, and this uses **"10000"**.
--
-- Note the risk honestly: if Quartus zero-extends, then the shipping MiSTer
-- core behaves as "01000", and this deviates from the reference. If the LFO
-- ever sounds wrong -- affected games are few, and it is subtle -- try the
-- other constant. It is isolated below for exactly that reason.
--
-- Worth reporting upstream: this looks like a real bug in MiSTer's PSG, not
-- just a portability issue.
--
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.STD_LOGIC_UNSIGNED.ALL;
use IEEE.NUMERIC_STD.ALL;

entity psg is
	port (
		CLK 	: in std_logic;
		CLKEN	: in std_logic;
		RESET_N	: in std_logic;

		-- CPU Interface
		DI		: in std_logic_vector(7 downto 0);
		A 		: in std_logic_vector(3 downto 0);
		WE		: in std_logic;

		-- DAC Interface
		DAC_LATCH	: in std_logic;
		LDATA		: out std_logic_vector(23 downto 0);
		RDATA		: out std_logic_vector(23 downto 0)
	);
end psg;

architecture rtl of psg is


-- Isolated so it is one edit to try the alternative if the LFO sounds wrong:
-- "01000" is what a tool that zero-extends the original would produce.
constant LFO_SIGN_CONVERT : std_logic_vector(4 downto 0) := "10000";

-- R0 - Channel Selection
signal CHSEL	: integer range 0 to 7;

-- #105: pipeline the WF_DATA(WF_ADDR) <= DI indexed write (below) the same
-- way rtl/huc6270.vhd's REGS write was split -- @build flagged this as the
-- #117 PSG-reset cone's binding constraint once the analogous VDC cone was
-- fixed (ALUCtrl_0_s19/DO[6] -> PSG/CH[2,4,5].WF_DATA[*]_*_s0/RESET, Setup
-- TNS -0.470 ns / 8 endpoints at 43.2 MHz, docs/BUILD_NOTES.md 2026-09-14).
-- Latch the request (cheap, no decode) the cycle it arrives; perform the
-- indexed write the cycle after, off the stable latch, not off DI's live
-- combinational value. WF_DATA's only consumer (WF_OUT <= WF_DATA(WF_ADDR))
-- is CLKEN-gated, many clk_sys cycles between samples, so this is inaudible.
signal WFWR_PEND	: std_logic;
signal WFWR_CHSEL	: integer range 0 to 7;
signal WFWR_ADDR	: std_logic_vector(4 downto 0);
signal WFWR_DATA	: std_logic_vector(4 downto 0);
-- R1 - Main Volume Adjustement
signal LMAL		: std_logic_vector(3 downto 0);
signal RMAL		: std_logic_vector(3 downto 0);

-- R2-R7 - Channel specific registers
type wavedata_t is array(0 to 31) of std_logic_vector(4 downto 0);
type chan_t is
	record
		-- Registers
		FREQ		: std_logic_vector(11 downto 0);
		DDA		: std_logic;
		CHON		: std_logic;
		AL			: std_logic_vector(4 downto 0);
		LAL		: std_logic_vector(3 downto 0);
		RAL		: std_logic_vector(3 downto 0);

		NG_FREQ	: std_logic_vector(4 downto 0);
		NE			: std_logic;

		-- Waveform generator
		WF_DATA	: wavedata_t;
		WF_ADDR	: std_logic_vector(4 downto 0);
		WF_CNT	: std_logic_vector(12 downto 0);

		WF_RES	: std_logic;
		WF_INC	: std_logic;

		-- Noise generator
		LFSR		: std_logic_vector(17 downto 0);
		NG_CNT	: std_logic_vector(11 downto 0);

		-- Outputs
		DA_OUT	: std_logic_vector(4 downto 0);
		WF_OUT	: std_logic_vector(4 downto 0);
		NG_OUT	: std_logic_vector(4 downto 0);
		-- Global output
		GL_OUT	: std_logic_vector(4 downto 0);

		-- LFO
		LFO_FREQ	: std_logic_vector(7 downto 0);
		LFCTL		: std_logic_vector(1 downto 0);
		LFTRG		: std_logic;
		LFO_CNT	: std_logic_vector(7 downto 0);
		LFO_ADD 	: std_logic_vector(11 downto 0);
	end record;
type chanarray_t is array(0 to 5) of chan_t;
signal CH		: chanarray_t;

-- Channels mixing
signal LACC		: std_logic_vector(23 downto 0);
signal RACC		: std_logic_vector(23 downto 0);

signal VT_ADDR	: std_logic_vector(11 downto 0);
signal VT_DATA	: std_logic_vector(23 downto 0);

-- #33: the 4096x24 product ROM is replaced by a 128-entry attenuation table
-- ("scale") and one signed multiply -- see the mixing section below.
signal SC_DATA	: std_logic_vector(23 downto 0);   -- scale[atten], dprom registered q
signal SC_SAMP_D	: std_logic_vector(4 downto 0);  -- channel sample, aligned to SC_DATA
signal SC_SOFF	: signed(6 downto 0);              -- 2*sample - 31   (range -31 .. +31)

type mix_t is ( MIX_WAIT, MIX_NEXT, MIX_LREAD, MIX_LNEXT, MIX_RREAD, MIX_RNEXT, MIX_END );
signal MIX		: mix_t;
signal MIX_CNT	: std_logic_vector(2 downto 0);

signal LDATA_FF	: std_logic_vector(23 downto 0);
signal RDATA_FF	: std_logic_vector(23 downto 0);

begin

-- CPU Interface
process( CLK )
begin
	if rising_edge( CLK ) then

		-- #105 pipeline stage 2: perform a WF_DATA write latched last cycle,
		-- from the now-stable latch. Reads WFWR_PEND/CHSEL/ADDR/DATA as they
		-- stood BEFORE this edge (VHDL signal semantics), i.e. one cycle
		-- behind whatever the WE branch below latches now. Unconditional
		-- (not RESET_N-gated), mirroring WF_RES/WF_INC's own default-clear
		-- below -- WF_DATA was never part of this process's reset set.
		WFWR_PEND <= '0';
		if WFWR_PEND = '1' then
			CH(WFWR_CHSEL).WF_DATA(conv_integer(WFWR_ADDR)) <= WFWR_DATA;
		end if;

		for i in 0 to 5 loop
			CH(i).WF_RES <= '0';
			CH(i).WF_INC <= '0';
		end loop;

		if RESET_N = '0' then

			CHSEL <= 0;
			LMAL <= (others => '0');
			RMAL <= (others => '0');

			for i in 0 to 5 loop
				CH(i).FREQ <= (others => '0');
				CH(i).DDA <= '0';
				CH(i).CHON <= '0';
				CH(i).LAL <= (others => '0');
				CH(i).RAL <= (others => '0');
				CH(i).NG_FREQ <= (others => '0');
				CH(i).NE <= '0';
				CH(i).DA_OUT <= (others => '0');
				CH(i).LFO_FREQ <= (others => '0');
				CH(i).LFCTL <= "00";
				CH(i).LFTRG <= '0';
			end loop;
		else
			if WE = '1' then
				case A is
				when "0000" =>
					CHSEL <= conv_integer(DI(2 downto 0));

				when "0001" =>
					LMAL <= DI(7 downto 4);
					RMAL <= DI(3 downto 0);

				when "0010" =>
					CH(CHSEL).FREQ(7 downto 0) <= DI;

				when "0011" =>
					CH(CHSEL).FREQ(11 downto 8) <= DI(3 downto 0);

				when "0100" =>
					CH(CHSEL).CHON <= DI(7);
					CH(CHSEL).DDA <= DI(6);
					CH(CHSEL).AL <= DI(4 downto 0);
					if CH(CHSEL).DDA = '1' and DI(6) = '0' then
						CH(CHSEL).WF_RES <= '1';
					end if;

				when "0101" =>
					CH(CHSEL).LAL <= DI(7 downto 4);
					CH(CHSEL).RAL <= DI(3 downto 0);

				when "0110" =>
					if CH(CHSEL).DDA = '0' then
						WFWR_PEND  <= '1';
						WFWR_CHSEL <= CHSEL;
						WFWR_ADDR  <= CH(CHSEL).WF_ADDR;
						WFWR_DATA  <= DI(4 downto 0);
					end if;
					if CH(CHSEL).CHON = '1' then
						CH(CHSEL).DA_OUT <= DI(4 downto 0);
					end if;
					if CH(CHSEL).DDA = '0' and CH(CHSEL).CHON = '0' then
						CH(CHSEL).WF_INC <= '1';
					end if;

				when "0111" =>
					if CHSEL = 4 or CHSEL =5 then
						CH(CHSEL).NE <= DI(7);
						CH(CHSEL).NG_FREQ <= DI(4 downto 0);
					end if;

				when "1000" =>
					CH(1).LFO_FREQ <= DI;

				when "1001" =>
					CH(1).LFCTL <= DI(1 downto 0);
					CH(1).LFTRG <= DI(7);

				when others => null;
				end case;
			end if;
		end if;
	end if;
end process;


process( CLK ) begin
	if rising_edge( CLK ) then
		for i in 0 to 5 loop
			if RESET_N = '0' then
				CH(i).GL_OUT <= (others => '0');
				CH(i).WF_CNT <= (others => '0');
				CH(i).LFSR <= (others => '0');
				CH(i).NG_CNT <= (others => '0');
				CH(i).LFO_CNT <= (others => '0');
			else
				if CH(i).WF_RES = '1' then
					CH(i).WF_ADDR <= (others => '0');
				end if;
				if CH(i).WF_INC = '1' then
					CH(i).WF_ADDR <= CH(i).WF_ADDR + 1;
				end if;

				if CH(i).LFCTL /= "00" then
					CH(i).WF_OUT <= CH(i).WF_DATA(conv_integer(CH(i).WF_ADDR));

					if CH(i).LFTRG = '1' then
						CH(i).WF_ADDR <= (others => '0');
						CH(i).WF_CNT <= (CH(i).FREQ - 1) & "1";
						CH(i).LFO_CNT <= CH(i).LFO_FREQ - 1;
					else
						if CLKEN = '1' then
							CH(i).LFO_CNT <= CH(i).LFO_CNT - 1;
							if CH(i).LFO_CNT = 0 then
								CH(i).LFO_CNT <= CH(i).LFO_FREQ - 1;
								CH(i).WF_CNT <= CH(i).WF_CNT - 1;
								if CH(i).WF_CNT = 0 then
									CH(i).WF_CNT <= (CH(i).FREQ - 1) & "1";
									CH(i).WF_ADDR <= CH(i).WF_ADDR + 1;
								end if;
							end if;
						end if;
					end if;
				elsif CH(i).CHON = '0' then
					CH(i).WF_CNT <= (CH(i).FREQ - 1 + CH(i).LFO_ADD) & "1";
				elsif CH(i).DDA = '0' then
					CH(i).WF_OUT <= CH(i).WF_DATA(conv_integer(CH(i).WF_ADDR));

					if CLKEN = '1' then
						CH(i).WF_CNT <= CH(i).WF_CNT - 1;
						if CH(i).WF_CNT = 0 then
							CH(i).WF_CNT <= (CH(i).FREQ - 1 + CH(i).LFO_ADD) & "1";
							CH(i).WF_ADDR <= CH(i).WF_ADDR + 1;
						end if;
					end if;
				end if;

				if CH(i).NE = '0' then
				if CH(i).NG_FREQ = "11111" then
						CH(i).NG_CNT <= "000000111111";
					else
						CH(i).NG_CNT <= ( not(CH(i).NG_FREQ) - 1) & "1111111";
					end if;
				else
					if CH(i).LFSR(0) = '0' then
						CH(i).NG_OUT <= "00000";
					else
						CH(i).NG_OUT <= "11111";
					end if;

					if CLKEN = '1' then
						CH(i).NG_CNT <= CH(i).NG_CNT - 1;
						if CH(i).NG_CNT = 0 then
							if CH(i).NG_FREQ = "11111" then
								CH(i).NG_CNT <= "000000111111";
							else
								CH(i).NG_CNT <= ( not(CH(i).NG_FREQ) - 1) & "1111111";
							end if;
							if CH(i).LFSR = 0 then
								CH(i).LFSR(0) <= '1';
							else
								CH(i).LFSR <= (CH(i).LFSR(0) xor CH(i).LFSR(1) xor CH(i).LFSR(11) xor CH(i).LFSR(12) xor CH(i).LFSR(17)) & CH(i).LFSR(17 downto 1);
							end if;
						end if;
					end if;
				end if;

				if CH(i).CHON = '0' then
					CH(i).GL_OUT <= "10000";		-- Not zero; this should be midpoint in the range to reduce 'pop' sound
				elsif CH(i).DDA = '1' then
					CH(i).GL_OUT <= CH(i).DA_OUT;
				elsif CH(i).NE = '1' then
					CH(i).GL_OUT <= CH(i).NG_OUT;
				else
					CH(i).GL_OUT <= CH(i).WF_OUT;
				end if;
			end if;
		end loop;
	end if;
end process;

process( CLK )
	variable DATA: std_logic_vector(4 downto 0);
begin
	if rising_edge( CLK ) then
		if RESET_N = '0' then
			for i in 0 to 5 loop
				CH(i).LFO_ADD <= (others => '0');
			end loop;
		else
			-- was: xor "1000" -- 4 bits against a 5-bit operand. See the file header.
			-- Flip the MSB, converting the unsigned 0..31 sample to a signed
			-- -16..+15 one, so DATA(4) is the sign bit the code below assumes.
			DATA := CH(1).WF_DATA(conv_integer(CH(1).WF_ADDR)) xor LFO_SIGN_CONVERT;
			CH(0).LFO_ADD(11 downto 8) <= DATA(4) & DATA(4) & DATA(4) & DATA(4);
			case CH(1).LFCTL is
			when "01" =>   CH(0).LFO_ADD(7 downto 0) <= DATA(4) & DATA(4) & DATA(4) & DATA;
			when "10" =>   CH(0).LFO_ADD(7 downto 0) <= DATA(4) & DATA & "00";
			when "11" =>   CH(0).LFO_ADD(7 downto 0) <= DATA(3 downto 0) & "0000";
			when others => CH(0).LFO_ADD <= (others => '0');
			end case;
		end if;
	end if;
end process;

-- Channels mixing
--
-- **#33: the 4096x24 product ROM (sample x attenuation, precomputed) is gone.**
-- It was ~8 of the GW2AR-18's 46 block RAMs and the design has none to spare
-- (VRAM-in-BRAM + work RAM take it to 46/46). The stub that replaced it in
-- 2026-08 fed VT_DATA a constant zero, so every channel mixed to silence.
--
-- The full table is separable: voltab[g][a] = (2g - 31) * scale[a], where
-- scale[a] is the g=16 row (2*16 - 31 = 1) -- the same split MiST's own
-- source/mist/HUC6280/psg_mixer.vhd uses. So:
--
--     scale[a] = INIT_VOLTAB(2048 + a)                         (rtl/dprom.vhd)
--     VT_DATA  = (2*sample - 31) * scale[atten]   in 24-bit two's complement
--
-- sim/tb_psg_voltab.vhd checks this over all 4096 (sample, atten): the
-- reconstruction is within 30 LSB of the original table (that 30 is the
-- original's own rounding of scale[a] in row 16 -- 2e-5 of full scale), and
-- forcing VT_ADDR through the real module reproduces (2*sample-31)*scale[atten]
-- bit-exact. Cost: one 128x24 ROM (rtl/dprom.vhd, "HUC6280/scale") + one
-- signed multiply, versus ~8 block RAMs for the full product table.
--
-- Latency matches the old dprom exactly, so the mixer FSM below is UNCHANGED:
-- SC_DATA (dprom q) and SC_SAMP_D are registered one cycle after VT_ADDR is
-- presented -- the single register the old table had -- and the multiply is
-- combinational, so VT_DATA is valid in MIX_LNEXT / MIX_RNEXT exactly where
-- the old q landed. If a build finds the multiply -> VT_DATA -> LACC-add path
-- too slow, the fallback is to register the product and add one MIX wait
-- state, not to shorten this.

VT : entity work.dprom
	generic map ( addr_width => 7, data_width => 24, mem_init_file => "HUC6280/scale" )
	port map ( clock => CLK, address => VT_ADDR(6 downto 0), q => SC_DATA );

process( CLK )
begin
	if rising_edge( CLK ) then
		SC_SAMP_D <= VT_ADDR(11 downto 7);                 -- align the sample with SC_DATA
	end if;
end process;

SC_SOFF <= signed('0' & SC_SAMP_D & '0') - 31;            -- 2*sample - 31
VT_DATA <= std_logic_vector(resize(SC_SOFF * signed('0' & SC_DATA), 24));

process( CLK )
begin
	if rising_edge( CLK ) then
		if RESET_N = '0' then
			LDATA_FF <= (others => '0');
			RDATA_FF <= (others => '0');
			MIX <= MIX_WAIT;
		else
			case MIX is
			when MIX_WAIT =>
				LACC <= (others => '0');
				RACC <= (others => '0');
				MIX_CNT <= (others => '0');
				VT_ADDR <= (others => '1');
				if DAC_LATCH = '1' then
					MIX <= MIX_NEXT;
				end if;

			when MIX_NEXT =>
				VT_ADDR <= CH(conv_integer(MIX_CNT)).GL_OUT
					& ( "1011101" - CH(conv_integer(MIX_CNT)).AL - (CH(conv_integer(MIX_CNT)).LAL & "1") - (LMAL & "1") );
				MIX <= MIX_LREAD;

			when MIX_LREAD =>
				MIX <= MIX_LNEXT;

			when MIX_LNEXT =>
				LACC <= LACC + VT_DATA;
				VT_ADDR <= CH(conv_integer(MIX_CNT)).GL_OUT
					& ( "1011101" - CH(conv_integer(MIX_CNT)).AL - (CH(conv_integer(MIX_CNT)).RAL & "1") - (RMAL & "1") );
				MIX <= MIX_RREAD;

			when MIX_RREAD =>
				MIX <= MIX_RNEXT;

			when MIX_RNEXT =>
				RACC <= RACC + VT_DATA;
				if MIX_CNT = "101" then
					MIX <= MIX_END;
				else
					MIX_CNT <= MIX_CNT + 1;
					MIX <= MIX_NEXT;
				end if;

			when MIX_END =>
				LDATA_FF <= LACC;
				RDATA_FF <= RACC;
				MIX <= MIX_WAIT;

			when others => null;
			end case;
		end if;
	end if;
end process;

LDATA <= LDATA_FF;
RDATA <= RDATA_FF;

end rtl;

