-------------------------------------------------------------------------------------------------------------------
-- Pentagon 128 for Karabas Go Mini rev.G: the memory, all of it in the SRAM (IS61WV20488BLL-10, low byte lane)
-- From memory.vhd of the Pentagon 128 core of karabas-go-core-zx3d (made from Profi): no SDRAM, no video RAM copy in
-- block RAM.
--
-- SRAM map (byte addresses, 21 bits):
--   #000000  RAM pages 0..7, 16 KB each (128 KB)
--   #100000  ROM 0: the 128 editor (7FFD bit 4 = 0)
--   #104000  ROM 1: BASIC 48 (7FFD bit 4 = 1)
--   #140000  the DivMMC ROM (esxDOS), 8 KB
--   #180000  the DivMMC RAM, 64 pages of 8 KB (port #E3 bits 5..0)
-- The ROMs are written by the MCU loader at the start of the core (core.json).
--
-- Time slots: the CPU (3.5 MHz) reads and writes only in the clock of ENA_CPU (1 of 8 clk_bus clocks; the top
-- gives the enable of the T80 here, low while the timeshift engine holds the CPU). The video (pentagon_video on
-- clk_rgb, 7 MHz) changes its address and toggles VID_RD twice per 8 pixels (32 clk_bus): the clk_bus clock after
-- the change is the video slot, never an ENA_CPU clock (ENA_CPU comes only in an ENA_RGB clock, the slot is the
-- clock after one). The byte of the slot is registered in VID_DO and stays there until pentagon_video takes it 4
-- clk_bus later. The loader wins over both (the CPU is in reset then, the picture is not needed).
-- DMA (the snapshot copier of the timeshift engine: a byte of RAM pages 0..7, DMA_A = page & offset) takes any
-- other clock: not the video slot, not an ENA_CPU clock, no loader, not right after a DMA write; DMA_ACK says the byte is read (DMA_Q, valid
-- at the end of this clock) or written in this clock. It is used while the CPU is held at an instruction boundary,
-- so no CPU cycle is in flight.
-------------------------------------------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;

library UNISIM;
use UNISIM.VComponents.all;

entity memory is
port (
	CLK_BUS		: in std_logic;
	ENA_CPU 		: in std_logic;

	-- CPU
	A           : in std_logic_vector(15 downto 0);
	D 				: in std_logic_vector(7 downto 0);
	N_MREQ		: in std_logic;
	N_WR 			: in std_logic;
	N_RD 			: in std_logic;
	DO 			: out std_logic_vector(7 downto 0);
	N_OE 			: out std_logic;   -- the CPU reads the memory

	-- loader (the ROMs from the MCU)
	LOADER_ACT 	: in std_logic := '0';
	LOADER_A		: in std_logic_vector(31 downto 0);
	LOADER_DO	: in std_logic_vector(7 downto 0);
	LOADER_WR	: in std_logic := '0';

	-- SRAM pins
	MA 			: out 	std_logic_vector(20 downto 0);
	MD 			: inout 	std_logic_vector(15 downto 0);
	N_MRD 		: out std_logic_vector(1 downto 0);
	N_MWR 		: out std_logic_vector(1 downto 0);

	-- paging
	RAM_BANK		: in std_logic_vector(2 downto 0);  -- the page at #C000: 7FFD D2 D1 D0
	ROM48 		: in std_logic;                     -- 7FFD bit 4

	-- video
	VA				: in std_logic_vector(13 downto 0);
	VID_PAGE 	: in std_logic;                     -- 7FFD bit 3: page 7 instead of 5
	VID_RD 		: in std_logic;                     -- toggles at every new video address
	VID_DO 		: out std_logic_vector(7 downto 0);

	-- DivMMC
	DIVMMC_EN	: in std_logic;
	AUTOMAP		: in std_logic;
	REG_E3		: in std_logic_vector(7 downto 0);

	-- DMA (timeshift)
	DMA_REQ		: in std_logic := '0';
	DMA_WE		: in std_logic := '0';
	DMA_A			: in std_logic_vector(16 downto 0) := (others => '0');   -- page 2..0, offset 13..0
	DMA_D			: in std_logic_vector(7 downto 0) := (others => '0');
	DMA_Q			: out std_logic_vector(7 downto 0);
	DMA_ACK		: out std_logic
);
end memory;

architecture RTL of memory is

	signal is_rom, is_ram, is_rom_divmmc, is_ram_divmmc : std_logic;
	signal ram_page : std_logic_vector(2 downto 0);
	signal vid_rd_r : std_logic := '0';
	signal vid_slot : std_logic;
	signal sram_a : std_logic_vector(20 downto 0);
	signal sram_di : std_logic_vector(7 downto 0);
	signal sram_rd, sram_wr, sram_wr_n, md_oe : std_logic;
	signal dma_go : std_logic;
	signal dma_wr_r : std_logic := '0';
	signal ld_sram : std_logic;
	signal clk_bus_n : std_logic;

begin

	-- the video slot: the clock after VID_RD toggled
	process (CLK_BUS)
	begin
		if rising_edge(CLK_BUS) then
			vid_rd_r <= VID_RD;
			dma_wr_r <= dma_go and DMA_WE;
			if vid_slot = '1' then
				VID_DO <= MD(7 downto 0);
			end if;
		end if;
	end process;
	vid_slot <= VID_RD xor vid_rd_r;

	-- CPU decode
	is_rom_divmmc <= '1' when DIVMMC_EN = '1' and N_MREQ = '0' and (AUTOMAP = '1' or REG_E3(7) = '1') and A(15 downto 13) = "000" else '0';
	is_ram_divmmc <= '1' when DIVMMC_EN = '1' and N_MREQ = '0' and (AUTOMAP = '1' or REG_E3(7) = '1') and A(15 downto 13) = "001" else '0';
	is_rom <= '1' when N_MREQ = '0' and A(15 downto 14) = "00" else '0';
	is_ram <= '1' when N_MREQ = '0' and is_rom = '0' else '0';

	with A(15 downto 14) select ram_page <=
		"101" when "01",       -- #4000: page 5
		"010" when "10",       -- #8000: page 2
		RAM_BANK when others;  -- #C000 (and #0000, not used: ROM)

	-- no DMA access in the clock after a DMA write: /WE rises at the clock edge where the address and the data of
	-- the next access change (no hold time margin; the CPU never writes in two clocks in a row)
	-- the loader writes the SRAM only below #200000 (the GUI program of core.json is at #400000)
	ld_sram <= '1' when LOADER_A(31 downto 21) = "00000000000" else '0';

	dma_go <= DMA_REQ and not LOADER_ACT and not vid_slot and not ENA_CPU and not dma_wr_r;
	DMA_ACK <= dma_go;
	DMA_Q <= MD(7 downto 0);

	sram_a <= LOADER_A(20 downto 0) when LOADER_ACT = '1' else
				 "0000" & '1' & VID_PAGE & '1' & VA when vid_slot = '1' else                 -- page 5 / 7
				 "0000" & DMA_A when dma_go = '1' else                                       -- timeshift
				 "1010000" & A(13 downto 0) when is_rom_divmmc = '1' else                  -- #140000
				 "11" & REG_E3(5 downto 0) & A(12 downto 0) when is_ram_divmmc = '1' else  -- #180000
				 "100000" & ROM48 & A(13 downto 0) when is_rom = '1' else                  -- #100000
				 "0000" & ram_page & A(13 downto 0);                                       -- RAM

	sram_rd <= '0' when LOADER_ACT = '1' else
				  '1' when vid_slot = '1' else
				  '1' when dma_go = '1' and DMA_WE = '0' else
				  '1' when N_MREQ = '0' and N_RD = '0' and ENA_CPU = '1' else
				  '0';

	sram_wr <= LOADER_WR when LOADER_ACT = '1' and ld_sram = '1' else
				  '0' when LOADER_ACT = '1' else
				  DMA_WE when dma_go = '1' else
				  '1' when (is_ram = '1' or is_ram_divmmc = '1') and N_WR = '0' and ENA_CPU = '1' else
				  '0';

	sram_di <= LOADER_DO when LOADER_ACT = '1' else
				  DMA_D when dma_go = '1' else
				  D;

	-- /WE: low in the second half of the clock of a write (the address settles in the first half), as in Profi
	sram_wr_n <= not sram_wr;
	-- the inverted clock as a signal: ISim took the expression "not CLK_BUS" in the port map of C1 as a constant
	-- (warning HDLCompiler:946), so the ODDR2 never gave /WE in the simulation (the same netlist in XST)
	clk_bus_n <= not CLK_BUS;
	ODDR2_MWR: ODDR2
	port map(
		Q => N_MWR(0),
		C0 => CLK_BUS,
		C1 => clk_bus_n,
		CE => '1',
		D0 => '1',
		D1 => sram_wr_n,
		R => '0',
		S => '0'
	);
	N_MWR(1) <= '1';

	-- MD is driven in every write cycle of the CPU or the loader, except in a video slot (the SRAM drives it then)
	md_oe <= (LOADER_WR and ld_sram) when LOADER_ACT = '1' else
				'0' when vid_slot = '1' else
				DMA_WE when dma_go = '1' else
				not (N_MREQ or N_WR);
	MD(7 downto 0) <= sram_di when md_oe = '1' else (others => 'Z');
	MD(15 downto 8) <= (others => 'Z');
	N_MRD <= "10" when sram_rd = '1' else "11";
	MA <= sram_a;

	DO <= MD(7 downto 0);
	N_OE <= '0' when (is_ram = '1' or is_rom = '1') and N_RD = '0' else '1';

end RTL;
