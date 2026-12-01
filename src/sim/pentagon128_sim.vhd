-------------------------------------------------------------------------------------------------------------------
-- pentagon128_sim: pentagon128 (SIM = 1) for the ISim test benches (tb_sys.v, tb_ts.v), with the SRAM and SDRAM
-- data buses split. ISim does not pass values through an inout port between Verilog and VHDL: the byte that the
-- Verilog SRAM model drove onto MD never reached the VHDL side (the CPU read X, ran through the ROM as NOPs and
-- never wrote). Here the bus MD is resolved inside VHDL: the model's byte comes in as MD_I and is driven onto MD
-- while the SRAM reads (/OE low, /WE high), MD_O is what the bus carries (the byte of a write).
-------------------------------------------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;

entity pentagon128_sim is
generic (
	TS_SIM_PERIOD : integer := 0   -- snapshot period in frames
);
port (
	CLK_50MHZ : in  std_logic;
	CLK_BUS : out std_logic;
	ARESET : out std_logic;
	MA : out  std_logic_vector(20 downto 0);
	MD_I : in  std_logic_vector(7 downto 0);    -- from the SRAM model
	MD_O : out std_logic_vector(7 downto 0);    -- the bus (the byte of a write)
	MWR_N : out  std_logic_vector(1 downto 0);
	MRD_N : out  std_logic_vector(1 downto 0);
	SDR_A : out std_logic_vector(12 downto 0);
	SDR_BA : out std_logic_vector(1 downto 0);
	SDR_DQ_I : in std_logic_vector(15 downto 0);
	SDR_DQ_O : out std_logic_vector(15 downto 0);
	SDR_RAS_N : out std_logic;
	SDR_CAS_N : out std_logic;
	SDR_WE_N : out std_logic;
	SDR_DQM : out std_logic_vector(1 downto 0);
	RGB_CLK : out std_logic;
	RGB : out std_logic_vector(8 downto 0);
	RGB_FRAME : out std_logic;
	SIM_TS : in std_logic := '0';
	SIM_BACK : in std_logic := '0';
	SIM_FWD : in std_logic := '0';
	SIM_KBD : in std_logic_vector(55 downto 0) := (others => '0');
	SIM_RWP : in std_logic := '0';
	TS_DBG : out std_logic_vector(63 downto 0);
	TS_REG : out std_logic_vector(228 downto 0)
);
end pentagon128_sim;

architecture sim of pentagon128_sim is
	signal md : std_logic_vector(15 downto 0);
	signal mwr_n_i, mrd_n_i : std_logic_vector(1 downto 0);
begin
	U: entity work.pentagon128
	generic map (SIM => 1, TS_SIM_PERIOD => TS_SIM_PERIOD)
	port map (
		CLK_50MHZ => CLK_50MHZ, CLK_BUS => CLK_BUS, CLK_8 => open, ARESET => ARESET,
		MA => MA, MD => md, MWR_N => mwr_n_i, MRD_N => mrd_n_i,
		SDR_A => SDR_A, SDR_BA => SDR_BA, SDR_DQ_I => SDR_DQ_I, SDR_DQ_O => SDR_DQ_O, SDR_DQ_OE => open,
		SDR_DQM => SDR_DQM, SDR_RAS_N => SDR_RAS_N, SDR_CAS_N => SDR_CAS_N, SDR_WE_N => SDR_WE_N,
		SD_CS_N => open, SD_DI => open, SD_DO => '1', SD_CLK => open,
		RGB_CLK => RGB_CLK, RGB => RGB, RGB_HS => open, RGB_VS => open, RGB_BLANK => open, RGB_FRAME => RGB_FRAME,
		RGB_PIXEL => open, VMODE => open, DVI_ONLY => open,
		TAPE_IN => '0', TAPE_OUT => open, AUDIO_L => open, AUDIO_R => open,
		MCU_CS_N => '1', MCU_SCK => '0', MCU_MOSI => '0', MCU_MISO => open, MCU_INT => open,
		OSD_WR => open, OSD_WADDR => open, OSD_WDATA => open, OSD_EN => open, OSD_FG => open, OSD_BG => open,
		OSD_ALPHA => open, OSD_PX => open, OSD_PY => open, OSD_PW => open, OSD_PH => open, OSD_PLACE => open,
		OSD_ZOOM => open,
		SIM_TS => SIM_TS, SIM_BACK => SIM_BACK, SIM_FWD => SIM_FWD, SIM_KBD => SIM_KBD, SIM_RWP => SIM_RWP, TS_DBG => TS_DBG, TS_REG => TS_REG
	);

	md(7 downto 0) <= MD_I when mrd_n_i(0) = '0' and mwr_n_i(0) = '1' else (others => 'Z');
	md(15 downto 8) <= (others => 'Z');
	MD_O <= md(7 downto 0);
	MWR_N <= mwr_n_i;
	MRD_N <= mrd_n_i;
end sim;
