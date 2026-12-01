-------------------------------------------------------------------------------------------------------------------
-- Pentagon 128 TimeMachine for Karabas Go: the board top (ports of karabas_go_top.vhd of the Profi core)
-- The machine (pentagon128.vhd; the SDRAM holds its snapshots), the scandoubler (hdmi_frame), the OSD of link v2
-- (no activity icons) (kg_l2_osd_overlay) to the VGA DAC (no HDMI on the Go), the I2S DAC (kg_pcm5102). Unused here:
-- CF card / extender port, floppy, FT812, ESP8266, UART, MIDI, the SPI flash: their outputs are held inactive.
-------------------------------------------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

library UNISIM;
use UNISIM.VComponents.all;
entity karabas_go is
port (
	CLK_50MHZ 			: in  STD_LOGIC;

	TAPE_IN 				: in  STD_LOGIC;
	TAPE_OUT 			: out  STD_LOGIC;
	BEEPER 				: out  STD_LOGIC;

	DAC_LRCK 			: out  STD_LOGIC;
	DAC_DAT 				: out  STD_LOGIC;
	DAC_BCK 				: out  STD_LOGIC;
	DAC_MUTE 			: out  STD_LOGIC;

	ESP_RESET_N 		: inout  STD_LOGIC;
	ESP_BOOT_N 			: inout  STD_LOGIC;
	UART_RX 				: inout  STD_LOGIC;
	UART_TX 				: inout  STD_LOGIC;
	UART_CTS 			: inout  STD_LOGIC;

	WA 					: out  STD_LOGIC_VECTOR (2 downto 0);
	WCS_N 				: out  STD_LOGIC_VECTOR(1 downto 0);
	WRD_N 				: out  STD_LOGIC;
	WWR_N 				: out  STD_LOGIC;
	WRESET_N 			: out  STD_LOGIC;
	WD 					: inout  STD_LOGIC_VECTOR (15 downto 0);

	MA 					: out  STD_LOGIC_VECTOR (20 downto 0);
	MD 					: inout  STD_LOGIC_VECTOR (15 downto 0);
	MWR_N 				: out  STD_LOGIC_VECTOR (1 downto 0);
	MRD_N 				: out  STD_LOGIC_VECTOR (1 downto 0);

	SDR_BA 				: out  STD_LOGIC_VECTOR (1 downto 0);
	SDR_A 				: out  STD_LOGIC_VECTOR (12 downto 0);
	SDR_CLK 				: out  STD_LOGIC;
	SDR_DQM 				: out  STD_LOGIC_VECTOR (1 downto 0);
	SDR_WE_N 			: out  STD_LOGIC;
	SDR_CAS_N 			: out  STD_LOGIC;
	SDR_RAS_N 			: out  STD_LOGIC;
	SDR_DQ 				: inout  STD_LOGIC_VECTOR (15 downto 0);

	SD_CS_N 				: out  STD_LOGIC := '1';
	SD_DI 				: out  STD_LOGIC := '1';
	SD_DO 				: in  STD_LOGIC;
	SD_CLK 				: out  STD_LOGIC := '1';
	SD_DET_N 			: in  STD_LOGIC;

	FDC_INDEX 			: in  STD_LOGIC;
	FDC_DRIVE 			: out  STD_LOGIC_VECTOR (1 downto 0);
	FDC_MOTOR 			: out  STD_LOGIC;
	FDC_DIR 				: out  STD_LOGIC;
	FDC_STEP 			: out  STD_LOGIC;
	FDC_WDATA 			: out  STD_LOGIC;
	FDC_WGATE 			: out  STD_LOGIC;
	FDC_TR00 			: in  STD_LOGIC;
	FDC_WPRT 			: in  STD_LOGIC;
	FDC_RDATA 			: in  STD_LOGIC;
	FDC_SIDE_N 			: out  STD_LOGIC;

	FT_SPI_CS_N 		: out  STD_LOGIC;
	FT_SPI_SCK 			: out  STD_LOGIC;
	FT_SPI_MISO 		: inout  STD_LOGIC;
	FT_SPI_MOSI 		: inout  STD_LOGIC;
	FT_INT_N 			: inout  STD_LOGIC;
	FT_CLK 				: inout  STD_LOGIC;
	FT_OE_N 				: out  STD_LOGIC;

	VGA_R 				: out  STD_LOGIC_VECTOR (7 downto 0);
	VGA_G 				: out  STD_LOGIC_VECTOR (7 downto 0);
	VGA_B 				: out  STD_LOGIC_VECTOR (7 downto 0);
	VGA_HS 				: out  STD_LOGIC;
	VGA_VS 				: out  STD_LOGIC;
	V_CLK 				: out  STD_LOGIC;

	MCU_CS_N 			: in  STD_LOGIC;
	MCU_SCK 				: in  STD_LOGIC;
	MCU_MOSI 			: in  STD_LOGIC;
	MCU_MISO 			: out  STD_LOGIC;
	MCU_IO 			: inout  std_logic_vector(3 downto 0); -- [0] INT of link v2 (N9), [1] unused (M11), [2] sd2 cs_n, [3] ft cs_n

	MIDI_TX 				: out std_logic;
	MIDI_CLK 			: out std_logic;
	MIDI_RESET_N 		: out std_logic;

	FLASH_CS_N 			: out std_logic;
	FLASH_DO 			: in std_logic;
	FLASH_DI 			: out std_logic;
	FLASH_SCK 			: out std_logic;
	FLASH_WP_N 			: out std_logic;
	FLASH_HOLD_N 		: out std_logic
);
end entity;

architecture rtl of karabas_go is

signal clk_bus, clk_rgb, clk_8, areset : std_logic;
signal vid_rgb : std_logic_vector(8 downto 0);
signal vid_hs, vid_vs, vid_frame, vid_pixel, vid_blank : std_logic;
signal vmode : std_logic_vector(3 downto 0);
signal audio_l, audio_r : std_logic_vector(15 downto 0);
signal hdmi_rgb, osd_rgb : std_logic_vector(23 downto 0);
signal hdmi_hsync, hdmi_vsync, hdmi_blank, hdmi_de : std_logic;
signal osd_hs, osd_vs, osd_de : std_logic;
signal dvi_only : std_logic;

-- link v2: INT on MCU_IO(0), the bitmap OSD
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

MCU_IO(0) <= mcu_int;   -- the INT of link v2 on N9 (IO1 of the firmware)
MCU_IO(3 downto 1) <= (others => 'Z');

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
	AUDIO_L 			=> audio_l,
	AUDIO_R 			=> audio_r,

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

-- no HDMI on the Go: the picture of the OSD overlay goes to the VGA DAC; its pixel clock inverted (the DAC takes
-- the pixel on the rising V_CLK, the middle of the pixel)
VCLK_buf: ODDR2 port map(Q => V_CLK, C0 => clk_bus, C1 => clk_bus_n, CE => '1', D0 => '0', D1 => '1', R => '0', S => '0');
VGA_R <= osd_rgb(23 downto 16) when osd_de = '1' else x"00";
VGA_G <= osd_rgb(15 downto 8) when osd_de = '1' else x"00";
VGA_B <= osd_rgb(7 downto 0) when osd_de = '1' else x"00";
VGA_HS <= osd_hs;
VGA_VS <= osd_vs;

-- DAC
u_dac : entity work.kg_pcm5102
generic map(
	DIV_BITS => 2
)
port map(
	clk => clk_bus,
	reset => areset,
	left => audio_l,
	right => audio_r,
	bck => DAC_BCK,
	lrck => DAC_LRCK,
	din => DAC_DAT
);
DAC_MUTE <= '1';
BEEPER <= '0';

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
-- the floppy connector is not used: all its outputs 0 (the board inverts them: high = active; with 1 here the
-- drive was selected, its motor on and its write gate open)
FDC_DRIVE <= (others => '0');
FDC_MOTOR <= '0';
FDC_DIR <= '0';
FDC_STEP <= '0';
FDC_WDATA <= '0';
FDC_WGATE <= '0';
FDC_SIDE_N <= '0';
FT_SPI_CS_N <= '1';
FT_SPI_SCK <= '0';
FT_SPI_MISO <= 'Z';
FT_SPI_MOSI <= 'Z';
FT_INT_N <= 'Z';
FT_CLK <= 'Z';
FT_OE_N <= '1';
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

end architecture;
