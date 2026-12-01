-------------------------------------------------------------------------------
-- VIDEO Pentagon mode
-- M16 = 1 (#EFF7 D0): Pentagon 16 colours, as in karabas-go-core-p4096: 4 fetches a cell (chr_col_cnt 0, 2, 4,
-- 6; VID_ALT = 1: page 4 / 6 instead of 5 / 7), all at the pixel address: page 4 C000 -> points 0, 1, page 5
-- 4000 -> 2, 3, page 4 E000 -> 4, 5, page 5 6000 -> 6, 7. A byte = two points: the left one D6 D2 D1 D0, the
-- right one D7 D5 D4 D3 (I G R B). No FLASH in this mode.
-------------------------------------------------------------------------------

library IEEE; 
use IEEE.std_logic_1164.all; 
use IEEE.numeric_std.ALL;
use IEEE.std_logic_unsigned.all;

entity pentagon_video is
	generic (
		TEST : integer := 0
	);
	port (
		CLK 		: in std_logic; -- 7 MHz
		VMODE		: in std_logic_vector(3 downto 0);
		M16		: in std_logic := '0';	-- 16 colours (#EFF7 D0)
		
		BORDER	: in std_logic_vector(2 downto 0);	-- bordr color (port #xxFE)
		INTA		: in std_logic := '0'; -- int request for turbo mode
		INT		: out std_logic; -- int output
		pFF_CS	: out std_logic; -- port FF select
		ATTR_O	: out std_logic_vector(7 downto 0); -- attribute register output

		DI			: in std_logic_vector(7 downto 0);	-- video data from memory
		A			: out std_logic_vector(13 downto 0); -- video address
		VID_RD 	: out std_logic;
		VID_ALT	: out std_logic;	-- this fetch is from page 4 / 6 (16 colours)
		
		RGB		: out std_logic_vector(2 downto 0);	-- RGB
		I			: out std_logic; -- brightness
		HSYNC		: out std_logic;
		VSYNC		: out std_logic;
		BLANK 	: out std_logic;

		ACTIVE 	: out std_logic;
		LOCK 		: out std_logic;		

		COUNT_BLOCK : out std_logic;

		-- the counters (registers, as the RGB process sees them before its clock edge): the GUI window of the
		-- timeshift core is read from them (gui_soc)
		HC_O		: out std_logic_vector(9 downto 0);
		VC_O		: out std_logic_vector(8 downto 0)
	);
end entity;

architecture rtl of pentagon_video is

	signal mode60 : std_logic;
	signal screen_mode : std_logic_vector(1 downto 0);

	signal hcnt: std_logic_vector(9 downto 0);
	signal vcnt: std_logic_vector(8 downto 0);	

	signal invert   : unsigned(4 downto 0) := "00000";	-- Flash counter

	signal chr_col_cnt : unsigned(2 downto 0) := "000"; -- Character column counter
	signal chr_row_cnt : unsigned(2 downto 0) := "000"; -- Character row counter

	signal hor_cnt  : unsigned(5 downto 0) := "000000"; -- Horizontal char counter
	signal ver_cnt  : unsigned(5 downto 0) := "000000"; -- Vertical char counter

	signal vid_reg  : std_logic_vector(7 downto 0);	
	signal attr     : std_logic_vector(7 downto 0);
	signal bitmap   : std_logic_vector(7 downto 0);
	
	signal paper_r  : std_logic;
	signal blank_r  : std_logic;
	signal attr_r   : std_logic_vector(7 downto 0);

	signal shift_r  : std_logic_vector(7 downto 0);
	signal b16_0, b16_1, b16_2 : std_logic_vector(7 downto 0);	-- 16 colours: the bytes of the next cell
	signal sh16     : std_logic_vector(31 downto 0);			-- 16 colours: 8 points of 4 bits, point 0 on top
	signal m16_r    : std_logic := '0';
	signal shift_hr_r : std_logic_vector(15 downto 0);

	signal paper     : std_logic;
	
	signal VIDEO_R 	: std_logic;
	signal VIDEO_G 	: std_logic;
	signal VIDEO_B 	: std_logic;
	signal VIDEO_I 	: std_logic;	
		
	signal int_sig : std_logic;
	signal bl_int 			: std_logic;
		
begin

	mode60 <= vmode(0);
	screen_mode <= vmode(2 downto 1);

	-- sync, counters
	process( CLK, chr_col_cnt, hor_cnt, chr_row_cnt, ver_cnt)
	begin
		if rising_edge(CLK) then
			if chr_col_cnt = 7 then
			
				if hor_cnt = 55 then -- 447 (448 pixes in line)
					hor_cnt <= (others => '0');
				else
					hor_cnt <= hor_cnt + 1;
				end if;
				
				if hor_cnt = 39 then
					if chr_row_cnt = 7 then
						if (ver_cnt = 39 and MODE60 = '0' and SCREEN_MODE = "00") or -- pentagon 50 Hz -- 319 (320 lines)
							(ver_cnt = 32 and MODE60 = '1' and SCREEN_MODE = "00") or -- pentagon 60 Hz -- 263 (264 lines)
							(ver_cnt = 38 and MODE60 = '0' and SCREEN_MODE = "01") or -- classic 50 Hz  -- 311 (312 lines)
							(ver_cnt = 31 and MODE60 = '1' and SCREEN_MODE = "01")    -- classic 60 Hz  -- 255 (256 lines)
						then
							ver_cnt <= (others => '0');
							invert <= invert + 1;
						else
							ver_cnt <= ver_cnt + 1;
						end if;
					end if;
					chr_row_cnt <= chr_row_cnt + 1;
				end if;
			end if;

			-- h/v sync

			if chr_col_cnt = 7 then

				if (hor_cnt(5 downto 2) = "1010") then 
					HSYNC <= '0';
				else 
					HSYNC <= '1';
				end if;
				
				if (ver_cnt /= 31 and MODE60 = '0') or (ver_cnt /= 27 and MODE60 = '1') then
					VSYNC <= '1';
				elsif chr_row_cnt = 3 or chr_row_cnt = 4 or ( chr_row_cnt = 5 and ( hor_cnt >= 40 or hor_cnt < 12 ) ) then
					VSYNC<= '0';
				else 
					VSYNC <= '1';
				end if;
				
			end if;
		
			-- INT: 32 T of the 3.5 MHz CPU in every turbo mode, profi.vhd ends it at the acknowledge
			-- PENTAGON int
			if (SCREEN_MODE = "00") then 
				if chr_col_cnt = 6 and hor_cnt(2 downto 0) = "111" then
					if ver_cnt = 29 and chr_row_cnt = 7 and hor_cnt(5 downto 3) = "100" then
						int_sig <= '0';
					else
						int_sig <= '1';
					end if;
				end if;
			-- CLASSIC int
			elsif (SCREEN_MODE = "01") then 
				if chr_col_cnt = 0 then
					if ver_cnt = 31 and chr_row_cnt = 0 and hor_cnt(5 downto 3) = "000" then
						int_sig <= '0';
					else
						int_sig <= '1';
					end if;
				end if;
			end if;

			chr_col_cnt <= chr_col_cnt + 1;
		end if;
	end process;

	-- r/g/b/i
	process( CLK, paper_r, shift_r, attr_r, invert, blank_r, BORDER )
	begin
		if rising_edge(CLK) then
			ACTIVE <= '0';
			if paper_r = '0' then -- paper
				ACTIVE <= '1';
					-- standard RGB
					if TEST = 1 then
						VIDEO_R <= hcnt(5);
						VIDEO_G <= hcnt(6);
						VIDEO_B <= hcnt(7);
						VIDEO_I <= hcnt(4);
					else
						if m16_r = '1' then	-- 16 colours: I G R B
							VIDEO_B <= sh16(28);
							VIDEO_R <= sh16(29);
							VIDEO_G <= sh16(30);
							VIDEO_I <= sh16(31);
						elsif( shift_r(7) xor ( attr_r(7) and invert(4) ) ) = '1' then -- fg pixel
							VIDEO_B <= attr_r(0);
							VIDEO_R <= attr_r(1);
							VIDEO_G <= attr_r(2);
						else	-- bg pixel
							VIDEO_B <= attr_r(3);
							VIDEO_R <= attr_r(4);
							VIDEO_G <= attr_r(5);
						end if;
						if m16_r = '0' then
							VIDEO_I <= attr_r(6);
						end if;
					end if;
			else -- not paper
				if blank_r = '0' then
					-- blank
					VIDEO_B <= '0';
					VIDEO_R <= '0';
					VIDEO_G <= '0';
					VIDEO_I <= '0';
				else -- std border
					-- standard RGB
					VIDEO_B <= BORDER(0);
					VIDEO_R <= BORDER(1);
					VIDEO_G <= BORDER(2);
					VIDEO_I <= '0';
					ACTIVE <= '1';
				end if;
			end if;
		end if;
	end process;

	-- paper, blank
	process( CLK, chr_col_cnt, hor_cnt, ver_cnt, shift_hr_r, attr, bitmap, paper, shift_r )
	begin
		if rising_edge(CLK) then
			if chr_col_cnt = 7 then
				-- PENTAGON blank
				if SCREEN_MODE = "00" and (
					(hor_cnt(5 downto 0) > 38 and hor_cnt(5 downto 0) < 48) or 
					((ver_cnt(5 downto 1) = 15 and MODE60 = '0') or 
					 (ver_cnt(5 downto 1) = 14 and MODE60 = '1'))) then	-- 15 = for 320 lines, 13 = for 264 lines
					blank_r <= '0';
				-- CLASSIC blank
				elsif SCREEN_MODE = "01" and (
					hor_cnt(5 downto 2) = 10 or hor_cnt(5 downto 2) = 11 or 
					(ver_cnt = 31 and MODE60 = '0') or 
					(ver_cnt = 30 and MODE60 = '1')) then
					blank_r <= '0';
				else 
					blank_r <= '1';
				end if;							
				paper_r <= paper;
			end if;
		end if;
	end process;	
	
	-- bitmap shift registers
	process( CLK, chr_col_cnt, hor_cnt, ver_cnt, shift_hr_r, attr, bitmap, paper, shift_r )
	begin
		if rising_edge(CLK) then
			-- standard shift register 
			if chr_col_cnt = 7 then
				attr_r <= attr;
				shift_r <= bitmap;
				m16_r <= M16;
				-- 16 colours: the 4th byte comes as DI in this clock
				sh16 <= b16_0(6) & b16_0(2 downto 0) & b16_0(7) & b16_0(5 downto 3) &
				        b16_1(6) & b16_1(2 downto 0) & b16_1(7) & b16_1(5 downto 3) &
				        b16_2(6) & b16_2(2 downto 0) & b16_2(7) & b16_2(5 downto 3) &
				        DI(6) & DI(2 downto 0) & DI(7) & DI(5 downto 3);
			else
				shift_r(7 downto 1) <= shift_r(6 downto 0);
				shift_r(0) <= '0';
				sh16 <= sh16(27 downto 0) & "0000";
			end if;
		end if;
	end process;
	
	-- video mem read cycle
	process (CLK, chr_col_cnt)
	begin 
		if rising_edge(CLK) then 
			if M16 = '1' then
				-- 16 colours: fetches at 0 (page 4 C000), 2 (page 5 4000), 4 (page 4 E000), 6 (page 5 6000);
				-- the byte of a fetch is DI one clock later (the 4th one at 7, taken by sh16)
				case chr_col_cnt is
					when "000" => VID_RD <= '0'; VID_ALT <= '1'; A <= std_logic_vector( '0' & ver_cnt(4 downto 3) & chr_row_cnt & ver_cnt(2 downto 0) & hor_cnt(4 downto 0));
					when "001" => b16_0 <= DI;
					when "010" => VID_RD <= '1'; VID_ALT <= '0'; A <= std_logic_vector( '0' & ver_cnt(4 downto 3) & chr_row_cnt & ver_cnt(2 downto 0) & hor_cnt(4 downto 0));
					when "011" => b16_1 <= DI;
					when "100" => VID_RD <= '0'; VID_ALT <= '1'; A <= std_logic_vector( '1' & ver_cnt(4 downto 3) & chr_row_cnt & ver_cnt(2 downto 0) & hor_cnt(4 downto 0));
					when "101" => b16_2 <= DI;
					when "110" => VID_RD <= '1'; VID_ALT <= '0'; A <= std_logic_vector( '1' & ver_cnt(4 downto 3) & chr_row_cnt & ver_cnt(2 downto 0) & hor_cnt(4 downto 0));
					when others => null;
				end case;
			else
				case chr_col_cnt is 
					when "001" => VID_RD <= '0'; VID_ALT <= '0'; A <= std_logic_vector( '0' & ver_cnt(4 downto 3) & chr_row_cnt & ver_cnt(2 downto 0) & hor_cnt(4 downto 0));
					when "010" => bitmap <= DI;
					when "011" => VID_RD <= '1'; VID_ALT <= '0'; A <= std_logic_vector( '0' & "110" & ver_cnt(4 downto 0) & hor_cnt(4 downto 0));
					when "100" => attr <= DI;
					when others => null;
				end case;
			end if;
		end if;
	end process;
	
	paper <= '0' when hor_cnt(5) = '0' and ver_cnt(5) = '0' and ( ver_cnt(4) = '0' or ver_cnt(3) = '0' ) else '1';
	
	RGB <= VIDEO_R & VIDEO_G & VIDEO_B;
	I <= VIDEO_I;
	pFF_CS	<= not paper;
	ATTR_O	<= attr_r;

	INT <= int_sig;
	
	HCNT <= '0' & std_logic_vector(hor_cnt) & std_logic_vector(chr_col_cnt);
	VCNT <= std_logic_vector(ver_cnt) & std_logic_vector(chr_row_cnt);
	
	HC_O <= hcnt;
	VC_O <= vcnt;

	COUNT_BLOCK <= '1' when paper = '0' and (chr_col_cnt(2) = '0' or hor_cnt(0) = '0') else '0';

	-- end of hdmi frame strobe (h/v blank start)
	LOCK 		 <= '1' when HCNT = 383 and VCNT = 255 and MODE60 = '0' and SCREEN_MODE = "00" else -- pentagon 50Hz 448x320
					 '1' when HCNT = 383 and VCNT = 255 and MODE60 = '1' and SCREEN_MODE = "00" else -- pentagon 60Hz 448x264
					 '1' when HCNT = 383 and VCNT = 255 and MODE60 = '0' and SCREEN_MODE /= "00" else -- classic 50Hz  448x312
					 '1' when HCNT = 383 and VCNT = 255 and MODE60 = '1' and SCREEN_MODE /= "00" else -- classic 60Hz  448x256
					 '0';
	
	BLANK <= blank_r;

end architecture;