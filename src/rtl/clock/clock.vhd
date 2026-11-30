-------------------------------------------------------------------------------------------------------------------
-- Pentagon 128 for Karabas Go Mini rev.G: clocks (from clock.vhd of the Profi core, without the DS80 24 MHz
-- clock, the turbo modes and the General Sound / SDRAM clocks)
--
-- clk_bus  28.125 MHz: CPU, memory, video counters, OSD, MCU link, sound
-- clk_rgb  clk_bus gated by ena_rgb (BUFGCE): the 7 MHz pixel clock of pentagon_video
-- clk_8    8.036 MHz: the FT812 clock output of the board (FT812 unused)
--
-- ena_cnt counts on the falling edge, the enables are registered on the rising edge:
--   ENA_RGB  ena_cnt(1:0) = "11"        every 4th clock (7 MHz)
--   ENA_CPU  ena_cnt(2:0) = "111"       every 8th clock (3.5 MHz); it is always an ENA_RGB clock too
--   ENA_DIV8 the same as ENA_CPU (the AY clock enable)
-------------------------------------------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use IEEE.std_logic_unsigned.all;

library unisim;
use unisim.vcomponents.all;

entity clock is
port (
	CLK			: in std_logic;       -- 50 MHz
	CLK_BUS		: out std_logic;   -- 28
	CLK_8			: out std_logic;   -- 8
	CLK_RGB 		: out std_logic;   -- 7 (gated clk_bus)
	ENA_DIV8		: out std_logic;   -- 3.5
	ENA_CPU 		: out std_logic;   -- 3.5
	ENA_RGB 		: out std_logic;   -- 7
	ARESET 		: out std_logic
);
end clock;

architecture rtl of clock is

signal ena_cnt : std_logic_vector(2 downto 0) := "000";
signal locked : std_logic := '0';
signal pll_clk : std_logic_vector(5 downto 0);
signal clk_bus_i, ena_rgb_i : std_logic;

begin

-- VCO 50 / 2 * 27 = 675 MHz
U1: entity work.kg_pll
generic map (
	DIVCLK_DIVIDE			=> 2,
	CLKFBOUT_MULT 			=> 27,
	CLKOUT0_DIVIDE			=> 24, -- 28.125
	CLKOUT1_DIVIDE			=> 84, -- 8.036
	CLKOUT2_DIVIDE			=> 24,
	CLKOUT3_DIVIDE			=> 24,
	CLKOUT4_DIVIDE			=> 24,
	CLKOUT5_DIVIDE			=> 24,
	BUFG_MASK				=> "000011"
)
port map (
	clk_in					=> CLK,
	rst						=> '0',
	clk_out					=> pll_clk,
	locked					=> locked
);

-- both from pll_clk(0) in one assignment each (the same delta): with CLK_BUS <= clk_bus_i the users of CLK_BUS got
-- the clock one delta after the ENA_* registers here and saw the new ENA_CPU in the same edge (the T80 took DI a
-- clock early in the simulation: it read Z and ran away; the hardware has no deltas)
clk_bus_i <= pll_clk(0);
CLK_BUS <= pll_clk(0);
CLK_8 <= pll_clk(1);
ENA_RGB <= ena_rgb_i;

U2: BUFGCE port map(I => clk_bus_i, O => CLK_RGB, CE => ena_rgb_i);

ARESET <= not locked;

process (clk_bus_i)
begin
	if falling_edge(clk_bus_i) then
		ena_cnt <= ena_cnt + 1;
	end if;
end process;

process (clk_bus_i)
begin
	if rising_edge(clk_bus_i) then
		ena_rgb_i <= ena_cnt(1) and ena_cnt(0);
		ENA_CPU <= ena_cnt(2) and ena_cnt(1) and ena_cnt(0);
		ENA_DIV8 <= ena_cnt(2) and ena_cnt(1) and ena_cnt(0);
	end if;
end process;

end rtl;
