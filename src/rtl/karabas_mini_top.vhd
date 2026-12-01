-------------------------------------------------------------------------------------------------------------------
-- Pentagon 128 TimeMachine for Karabas Mini (rev.A..F): the board top (ports of karabas_mini_top.vhd of the Profi core)
-- The machine (pentagon128.vhd; the SDRAM holds its snapshots), the HDMI scandoubler (hdmi_frame), the OSD of
-- link v2 (no activity icons) (kg_l2_osd_overlay), HDMI (zhdmi_top), the sigma-delta sound outputs. Unused here: CF
-- card / extender port, FT812, ESP8266, ADC, UART, MIDI, the SPI flash: their outputs are held inactive.
-------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library UNISIM;
use UNISIM.VComponents.all;
entity karabas_mini is
port (
	CLK_50MHZ 		: in  STD_LOGIC;

	UART_RX 			: inout  STD_LOGIC;
	UART_TX 			: inout  STD_LOGIC;
	UART_CTS 		: inout  STD_LOGIC;
	ESP_RESET_N 	: inout  STD_LOGIC;
	ESP_BOOT_N 		: inout  STD_LOGIC;

	MA 				: out  STD_LOGIC_VECTOR (20 downto 0);
	MD 				: inout  STD_LOGIC_VECTOR (15 downto 0);
	MWR_N 			: out  STD_LOGIC_VECTOR (1 downto 0);
	MRD_N 			: out  STD_LOGIC_VECTOR (1 downto 0);

	SDR_BA 			: out  STD_LOGIC_VECTOR (1 downto 0);
	SDR_A 			: out  STD_LOGIC_VECTOR (12 downto 0);
	SDR_CLK 			: out  STD_LOGIC;
	SDR_DQM 			: out  STD_LOGIC_VECTOR (1 downto 0);
	SDR_WE_N 		: out  STD_LOGIC;
	SDR_CAS_N 		: out  STD_LOGIC;
	SDR_RAS_N 		: out  STD_LOGIC;
	SDR_DQ 			: inout  STD_LOGIC_VECTOR (15 downto 0);

	SD_CS_N 			: out  STD_LOGIC := '1';
	SD_DI 			: out  STD_LOGIC := '1';
	SD_DO 			: in  STD_LOGIC;
	SD_CLK 			: out  STD_LOGIC := '1';
	SD_DET_N 		: in  STD_LOGIC;

	VGA_R 			: in  STD_LOGIC_VECTOR (7 downto 0);
	VGA_G 			: in  STD_LOGIC_VECTOR (7 downto 0);
	VGA_B 			: in  STD_LOGIC_VECTOR (7 downto 0);
	VGA_HS 			: in  STD_LOGIC;
	VGA_VS 			: in  STD_LOGIC;

	TMDS_P 			: out STD_LOGIC_VECTOR(3 downto 0);
	TMDS_N 			: out STD_LOGIC_VECTOR(3 downto 0);

	FT_SPI_CS_N 	: out  STD_LOGIC;
	FT_SPI_SCK 		: out  STD_LOGIC;
	FT_SPI_MISO 	: inout  STD_LOGIC;
	FT_SPI_MOSI 	: inout  STD_LOGIC;
	FT_INT_N 		: inout  STD_LOGIC;
	FT_CLK 			: inout  STD_LOGIC;
	FT_AUDIO 		: in STD_LOGIC;
	FT_DE 			: in STD_LOGIC;
	FT_DISP 			: in STD_LOGIC;
	FT_RESET 		: out STD_LOGIC;
	FT_CLK_OUT 		: out STD_LOGIC;

	WA 				: out  STD_LOGIC_VECTOR (2 downto 0);
	WCS_N 			: out  STD_LOGIC_VECTOR(1 downto 0);
	WRD_N 			: out  STD_LOGIC;
	WWR_N 			: out  STD_LOGIC;
	WRESET_N 		: out  STD_LOGIC;
	WD 				: inout  STD_LOGIC_VECTOR (15 downto 0);

	TAPE_IN 			: in  STD_LOGIC;
	TAPE_OUT 		: out  STD_LOGIC;
	AUDIO_L 			: out STD_LOGIC;
	AUDIO_R 			: out STD_LOGIC;

	ADC_CLK 			: out STD_LOGIC;
	ADC_BCK 			: out STD_LOGIC;
	ADC_LRCK 		: out STD_LOGIC;
	ADC_DOUT 		: in STD_LOGIC;

	MCU_CS_N 		: in  STD_LOGIC;
	MCU_SCK 			: in  STD_LOGIC;
	MCU_MOSI 		: in  STD_LOGIC;
	MCU_MISO 		: out  STD_LOGIC;
	MCU_IO 			: inout  std_logic_vector(3 downto 0); -- [1] INT of link v2, [2] sd2 cs_n, [3] ft cs_n

	MIDI_TX 			: out std_logic;
	MIDI_CLK 		: out std_logic;
	MIDI_RESET_N 	: out std_logic;

	FLASH_CS_N 		: out std_logic;
	FLASH_DO 		: in std_logic;
	FLASH_DI 		: out std_logic;
	FLASH_SCK 		: out std_logic;
	FLASH_WP_N 		: out std_logic;
	FLASH_HOLD_N 	: out std_logic
);
end entity;

architecture rtl of karabas_mini is

signal clk_bus, clk_rgb, clk_8, areset : std_logic;
signal vid_rgb : std_logic_vector(8 downto 0);
signal vid_hs, vid_vs, vid_frame, vid_pixel, vid_blank : std_logic;
signal vmode : std_logic_vector(3 downto 0);
signal mix_l, mix_r : std_logic_vector(15 downto 0);
signal hdmi_rgb, osd_rgb : std_logic_vector(23 downto 0);
signal hdmi_hsync, hdmi_vsync, hdmi_blank, hdmi_de : std_logic;
signal osd_hs, osd_vs, osd_de : std_logic;
signal dvi_only : std_logic;

-- link v2: INT on IO1, the bitmap OSD
signal mcu_int : std_logic;
signal osd_wr, osd_en, osd_zoom : std_logic;
signal osd_waddr : std_logic_vector(11 downto 0);
signal osd_wdata : std_logic_vector(7 downto 0);
signal osd_fg, osd_bg : std_logic_vector(23 downto 0);
signal osd_alpha, osd_place : std_logic_vector(1 downto 0);
signal osd_px, osd_ph : std_logic_vector(4 downto 0);
signal osd_py : std_logic_vector(3 downto 0);
signal osd_pw : std_logic_vector(5 downto 0);
signal sdr_dq_o : std_logic_vector(15 downto 0);
signal sdr_dq_oe : std_logic;
signal clk_bus_n : std_logic;

begin

MCU_IO(1) <= mcu_int;
MCU_IO(0) <= 'Z';
MCU_IO(3 downto 2) <= (others => 'Z');

U1: entity work.pentagon128
port map(
	CLK_50MHZ 		=> CLK_50MHZ,
	CLK_BUS			=> clk_bus,
	CLK_8				=> clk_8,
	ARESET 			=> areset,

	MA 				=> MA,
	MD					=> MD,
	MWR_N				=> MWR_N,
	MRD_N				=> MRD_N,

	SDR_A				=> SDR_A,
	SDR_BA			=> SDR_BA,
	SDR_DQ_I			=> SDR_DQ,
	SDR_DQ_O			=> sdr_dq_o,
	SDR_DQ_OE		=> sdr_dq_oe,
	SDR_DQM			=> SDR_DQM,
	SDR_RAS_N		=> SDR_RAS_N,
	SDR_CAS_N		=> SDR_CAS_N,
	SDR_WE_N			=> SDR_WE_N,

	SD_CS_N 			=> SD_CS_N,
	SD_DI 			=> SD_DI,
	SD_DO 			=> SD_DO,
	SD_CLK 			=> SD_CLK,

	RGB_CLK 			=> clk_rgb,
	RGB 				=> vid_rgb,
	RGB_HS 			=> vid_hs,
	RGB_VS 			=> vid_vs,
	RGB_BLANK		=> vid_blank,
	RGB_FRAME		=> vid_frame,
	RGB_PIXEL 		=> vid_pixel,
	VMODE				=> vmode,
	DVI_ONLY			=> dvi_only,

	TAPE_IN 			=> TAPE_IN,
	TAPE_OUT 		=> TAPE_OUT,
	AUDIO_L 			=> mix_l,
	AUDIO_R 			=> mix_r,

	MCU_CS_N 		=> MCU_CS_N,
	MCU_SCK 			=> MCU_SCK,
	MCU_MOSI 		=> MCU_MOSI,
	MCU_MISO 		=> MCU_MISO,
	MCU_INT			=> mcu_int,
	OSD_WR			=> osd_wr,
	OSD_WADDR		=> osd_waddr,
	OSD_WDATA		=> osd_wdata,
	OSD_EN			=> osd_en,
	OSD_FG			=> osd_fg,
	OSD_BG			=> osd_bg,
	OSD_ALPHA		=> osd_alpha,
	OSD_PX			=> osd_px,
	OSD_PY			=> osd_py,
	OSD_PW			=> osd_pw,
	OSD_PH			=> osd_ph,
	OSD_PLACE		=> osd_place,
	OSD_ZOOM			=> osd_zoom,
	TS_DBG			=> open,
	TS_REG			=> open
);

-- HDMI scandoubler
U2: entity work.hdmi_frame
port map(
	clk_rgb 			=> clk_rgb,
	clk_vga 			=> clk_bus,
	reset 			=> areset,
	vmode 			=> vmode,
	rgb 				=> vid_rgb,
	rgb_active 		=> vid_pixel,
	frame_lock 		=> vid_frame,
	hdmi_rgb 		=> hdmi_rgb,
	hdmi_hs 			=> hdmi_hsync,
	hdmi_vs 			=> hdmi_vsync,
	hdmi_blank 		=> hdmi_blank,
	hdmi_frame_reset => open
);

-- the bitmap OSD of link v2 over the picture of the scandoubler (no activity icons: ICONS_N = 0 saves logic)
hdmi_de <= not hdmi_blank;
U_OSD: entity work.kg_l2_osd_overlay
generic map(
	ICONS_N 			=> 0
)
port map(
	wclk				=> clk_bus,
	osd_wr			=> osd_wr,
	osd_waddr		=> osd_waddr,
	osd_wdata		=> osd_wdata,
	osd_en			=> osd_en,
	osd_fg			=> osd_fg,
	osd_bg			=> osd_bg,
	osd_alpha		=> osd_alpha,
	osd_px			=> osd_px,
	osd_py			=> osd_py,
	osd_pw			=> osd_pw,
	osd_ph			=> osd_ph,
	osd_place		=> osd_place,
	osd_zoom			=> osd_zoom,
	icon_on			=> x"00",
	icon_act			=> x"00",
	clk				=> clk_bus,
	rgb_i				=> hdmi_rgb,
	hs_i				=> hdmi_hsync,
	vs_i				=> hdmi_vsync,
	de_i				=> hdmi_de,
	rgb_o				=> osd_rgb,
	hs_o				=> osd_hs,
	vs_o				=> osd_vs,
	de_o				=> osd_de
);

-- HDMI
U_HDMI: entity work.zhdmi_top
generic map(
	SAMPLERATE 		=> 192000
)
port map(
	clk				=> clk_bus,
	ds80 				=> '0',
	reset 			=> areset,
	vga_rgb 			=> osd_rgb,
	vga_hs 			=> osd_hs,
	vga_vs 			=> osd_vs,
	vga_de 			=> osd_de,
	audio_en 		=> not dvi_only,
	audio_l 			=> mix_l,
	audio_r 			=> mix_r,
	tmds_p 			=> TMDS_P,
	tmds_n 			=> TMDS_N
);

-- the sound: sigma-delta outputs (the mix of pentagon128 is unsigned, as the DAC wants it)
U_DAC_L: entity work.kg_sigma_delta_dac
port map(
	clk 				=> clk_bus,
	reset 			=> areset,
	din 				=> mix_l,
	dout 				=> AUDIO_L
);
U_DAC_R: entity work.kg_sigma_delta_dac
port map(
	clk 				=> clk_bus,
	reset 			=> areset,
	din 				=> mix_r,
	dout 				=> AUDIO_R
);

-- unused
UART_RX <= 'Z';
UART_TX <= 'Z';
UART_CTS <= 'Z';
ESP_RESET_N <= 'Z';
ESP_BOOT_N <= 'Z';
WA <= (others => '0');
WCS_N <= (others => '1');
WRD_N <= '1';
WWR_N <= '1';
WRESET_N <= '0';
WD <= (others => 'Z');
FT_SPI_CS_N <= '1';
FT_SPI_SCK <= '0';
FT_SPI_MISO <= 'Z';
FT_SPI_MOSI <= 'Z';
FT_INT_N <= 'Z';
FT_CLK <= 'Z';
FT_RESET <= '1';
ADC_CLK <= '0';
ADC_BCK <= '0';
ADC_LRCK <= '0';
MIDI_TX <= '1';
MIDI_CLK <= '0';
MIDI_RESET_N <= '0';
FLASH_CS_N <= '1';
FLASH_DI <= '1';
FLASH_SCK <= '1';
FLASH_WP_N <= '1';
FLASH_HOLD_N <= '1';

-- the SDRAM: DQ driven by ts_sdram while it writes; SDR_CLK = clk_bus inverted (the SDRAM takes what
-- ts_sdram puts out on the rising edge half a period later)
SDR_DQ <= sdr_dq_o when sdr_dq_oe = '1' else (others => 'Z');
u_sdr_clk: ODDR2
generic map(DDR_ALIGNMENT => "NONE", INIT => '0', SRTYPE => "SYNC")
port map(Q => SDR_CLK, C0 => clk_bus, C1 => clk_bus_n, CE => '1', D0 => '0', D1 => '1', R => '0', S => '0');
clk_bus_n <= not clk_bus;

-- the FT812 clock output, as in Profi (the chip is not used, its clock keeps it quiet)
u_ft_clk: ODDR2 port map(Q => FT_CLK_OUT, C0 => clk_8, C1 => not(clk_8), CE => '1', D0 => '1', D1 => '0', R => '0', S => '0');

end architecture;
