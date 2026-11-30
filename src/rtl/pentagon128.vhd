-------------------------------------------------------------------------------------------------------------------
-- Pentagon 128 for Karabas Go Mini rev.G: the machine
--
-- Made from profi.vhd of the Profi core (karabas-go-core-profi, d085458): the same T80, keyboard, mouse, DivMMC,
-- MCU link v2 and video timing; the Profi parts (DS80, CP/M, TR-DOS, ROM banks) and all the other peripherals
-- are out. Memory: SRAM only (rtl/memory/memory.vhd), the video reads its screen from the SRAM in its own slots.
--
-- CPU T80 at 3.5 MHz, no contention (Pentagon), INT of the Pentagon frame (71680 T)
-- 512 KB of RAM (Pentagon 512): 32 pages of 16 KB
-- #7FFD  A15 = 0, A1 = 0: bits 2..0 RAM at #C000, bit 3 screen (page 5 / 7), bit 4 ROM, bit 5 lock,
--        bits 6, 7: page bits 3, 4
-- #EFF7  low byte #F7, A12 = 0, A13 = 1, write only: D0 = the 16 colour screen (Pentagon 16c, as in the
--        Pentagon-4096: pages 4 + 5, or 6 + 7 with #7FFD D3); the other bits are ignored
-- #xxFE  A0 = 0: write border, MIC, beeper; read keyboard, EAR
-- #FFFD / #BFFD  one AY / YM (ym2149): A15 = 1, A1 = 0, A14 = register select
-- #FADF / #FBDF / #FFDF  Kempston mouse (buttons + wheel, X, Y)
-- #xxFF  read: the attribute byte of the video (in the paper area), else #FF
-- DivMMC (OSD): #E3 control, #E7 SD card CS, #EB SPI data; automap, NMI (F11) with esxDOS 0.9.0
-- zx3d (src/module-zx3d), variants A and B (its model store in the SDRAM of the board, zx3d_sdram):
--   #7B data (the command stream / read-back), #5B control / status; its /WAIT holds the
--   CPU while its FIFO is full. FLIP waits for the INT of the video (flip_en); after a FLIP zx3d_blit copies the
--   new frame into the bitmap of the visible screen page in free SRAM clocks (no INIR needed); a 16 colour frame
--   (FORMAT 1) into pages 4 + 5 / 6 + 7 as the 16c screen.
--
-- Author of the source cores: Andy Karpov, Oleh Starychenko, Oleh Chastukhin, Alexander Sharihin, Doctor Max
-------------------------------------------------------------------------------------------------------------------

library IEEE;
use IEEE.std_logic_1164.all;
use IEEE.numeric_std.all;
use IEEE.std_logic_unsigned.all;

library unisim;
use unisim.vcomponents.all;

entity pentagon128 is
generic(
	SIM : integer := 0  -- 1: no MCU (simulation): no wait for the MCU init, no loader (the ROMs are in the SRAM model), DivMMC off
);
port (
	CLK_50MHZ : in  std_logic;
	CLK_BUS : out std_logic;
	CLK_8 : out std_logic;
	ARESET : out std_logic;

	-- SRAM
	MA : out  std_logic_vector(20 downto 0);
	MD : inout  std_logic_vector(15 downto 0);
	MWR_N : out  std_logic_vector(1 downto 0);
	MRD_N : out  std_logic_vector(1 downto 0);

	-- SDRAM: the model store of zx3d variant B (zx3d_sdram; the top makes the tristate and SDR_CLK)
	SDR_A : out std_logic_vector(12 downto 0);
	SDR_BA : out std_logic_vector(1 downto 0);
	SDR_DQ_I : in std_logic_vector(15 downto 0);
	SDR_DQ_O : out std_logic_vector(15 downto 0);
	SDR_DQ_OE : out std_logic;
	SDR_DQM : out std_logic_vector(1 downto 0);
	SDR_RAS_N : out std_logic;
	SDR_CAS_N : out std_logic;
	SDR_WE_N : out std_logic;

	-- SD card (DivMMC)
	SD_CS_N : out  std_logic;
	SD_DI : out  std_logic;
	SD_DO : in  std_logic;
	SD_CLK : out  std_logic;

	-- video (to hdmi_frame)
	RGB_CLK : out std_logic;
	RGB : out std_logic_vector(8 downto 0);   -- R2..0 G2..0 B2..0
	RGB_HS : out std_logic;
	RGB_VS : out std_logic;
	RGB_BLANK : out std_logic;
	RGB_FRAME : out std_logic;
	RGB_PIXEL : out std_logic;
	VMODE : out std_logic_vector(3 downto 0);
	DVI_ONLY : out std_logic;

	-- audio
	TAPE_IN : in  std_logic;
	TAPE_OUT : out  std_logic;
	AUDIO_L : out std_logic_vector(15 downto 0);
	AUDIO_R : out std_logic_vector(15 downto 0);

	-- MCU (link v2)
	MCU_CS_N : in  std_logic;
	MCU_SCK : in  std_logic;
	MCU_MOSI : in  std_logic;
	MCU_MISO : out  std_logic;
	MCU_INT : out std_logic;
	OSD_WR : out std_logic;
	OSD_WADDR : out std_logic_vector(11 downto 0);
	OSD_WDATA : out std_logic_vector(7 downto 0);
	OSD_EN : out std_logic;
	OSD_FG : out std_logic_vector(23 downto 0);
	OSD_BG : out std_logic_vector(23 downto 0);
	OSD_ALPHA : out std_logic_vector(1 downto 0);
	OSD_PX : out std_logic_vector(4 downto 0);
	OSD_PY : out std_logic_vector(3 downto 0);
	OSD_PW : out std_logic_vector(5 downto 0);
	OSD_PH : out std_logic_vector(4 downto 0);
	OSD_PLACE : out std_logic_vector(1 downto 0);
	OSD_ZOOM : out std_logic
);
end pentagon128;

architecture rtl of pentagon128 is

-- clocks
signal ena_cpu, ena_rgb, ena_div8 : std_logic;
signal reset : std_logic;
signal clk_bus_i, clk_rgb_i, areset_i : std_logic;

-- CPU
signal cpu_reset_n : std_logic := '0';
signal cpu_a_bus : std_logic_vector(15 downto 0);
signal cpu_do_bus, cpu_di_bus : std_logic_vector(7 downto 0);
signal cpu_mreq_n, cpu_iorq_n, cpu_wr_n, cpu_rd_n, cpu_m1_n, cpu_rfsh_n : std_logic;
signal cpu_int_n, cpu_nmi_n, cpu_wait_n, cpu_inta_n : std_logic;
signal hia, loa : std_logic_vector(7 downto 0);

-- ports
signal port_xxfe_reg : std_logic_vector(7 downto 0) := (others => '0');
signal port_7ffd_reg : std_logic_vector(7 downto 0) := (others => '0');
signal port_e3_reg : std_logic_vector(7 downto 0) := (others => '0');
signal port_eff7_reg : std_logic_vector(7 downto 0) := (others => '0');
signal ram_bank : std_logic_vector(4 downto 0);   -- the page at #C000: 7FFD D7 D6 D2 D1 D0
signal areset_n : std_logic;
signal cs_xxfe, cs_7ffd : std_logic;

-- memory
signal ram_do_bus : std_logic_vector(7 downto 0);
signal ram_oe_n : std_logic;

-- video
signal vid_a_bus : std_logic_vector(13 downto 0);
signal vid_rd, vid_alt : std_logic;
signal vid_do_bus : std_logic_vector(7 downto 0);
signal vid_int_n : std_logic;
signal vid_int_ack : std_logic := '0';
signal vid_pff_cs : std_logic;
signal vid_attr : std_logic_vector(7 downto 0);
signal vid_r, vid_g, vid_b : std_logic;
signal vid_rgb3 : std_logic_vector(2 downto 0);
signal vid_i : std_logic;
signal lvl : std_logic_vector(2 downto 0);

-- MCU
signal mcu_busy, mcu_hold : std_logic;
signal zero128 : std_logic_vector(127 downto 0) := (others => '0');
signal sw_regs : std_logic_vector(5*8-1 downto 0);
signal kbd : std_logic_vector(55 downto 0);
signal btns : std_logic_vector(5 downto 0);
signal ms_x8, ms_y8, ms_z8, ms_b8 : std_logic_vector(7 downto 0);
signal ms_wr : std_logic;
signal ms_upd : std_logic := '0';
signal ld_kind : std_logic_vector(1 downto 0);
signal ld_active, ld_wr : std_logic;
signal ld_addr : std_logic_vector(31 downto 0);
signal ld_data : std_logic_vector(7 downto 0);
signal loader_act, loader_wr : std_logic;

-- keyboard, mouse
signal kb_do_bus : std_logic_vector(5 downto 0);
signal ms_x, ms_y : std_logic_vector(7 downto 0);
signal ms_z : std_logic_vector(3 downto 0);
signal ms_b : std_logic_vector(2 downto 0);

-- OSD switches
signal kb_psg_type : std_logic;
signal kb_psg_mix : std_logic_vector(1 downto 0);
signal kb_divmmc_en, kb_pause, kb_nmi, kb_reset : std_logic;
signal prev_divmmc_en : std_logic := '0';
signal divmmc_reset : std_logic := '0';

-- AY
signal ay_bdir, ay_bc : std_logic;
signal ay_do : std_logic_vector(7 downto 0);
signal ay_a, ay_b, ay_c : std_logic_vector(7 downto 0);
signal psg_l, psg_r : std_logic_vector(11 downto 0);
signal mix_l, mix_r : std_logic_vector(15 downto 0);

-- DivMMC
signal divmmc_en, automap, mapcond : std_logic;
signal zc_spi_start, zc_wr_en, zc_rd_en, zc_busy, zc_sclk, zc_mosi : std_logic;
signal zc_cs_n : std_logic := '1';
signal zc_do_bus : std_logic_vector(7 downto 0);

-- zx3d
signal z3_do, z3_fb_data : std_logic_vector(7 downto 0);
signal z3_oe, z3_wait, z3_front, z3_busy, z3_flip_en : std_logic;
signal z3_fb_addr : std_logic_vector(12 downto 0);
signal z3_fb_lane : std_logic_vector(1 downto 0);
signal z3_c16, z3_fb_in : std_logic;
signal blit_req, blit_page7, blit_alt, blit_ack, blit_busy : std_logic;
signal blit_a : std_logic_vector(13 downto 0);
signal blit_d : std_logic_vector(7 downto 0);
signal bus_iorq, bus_rd, bus_wr : std_logic;
signal st_req, st_we, st_ack, sdr_ready : std_logic;
signal st_addr : std_logic_vector(23 downto 0);
signal st_wdata, st_rdata : std_logic_vector(15 downto 0);

begin

-- ------------------------------------------------------------------------------------------------- clocks
U1: entity work.clock
port map(
	CLK 				=> CLK_50MHZ,
	CLK_BUS 			=> clk_bus_i,
	CLK_8 			=> CLK_8,
	CLK_RGB  		=> clk_rgb_i,
	ENA_DIV8 		=> ena_div8,
	ENA_CPU 			=> ena_cpu,
	ENA_RGB 			=> ena_rgb,
	ARESET 			=> areset_i
);
CLK_BUS <= clk_bus_i;
RGB_CLK <= clk_rgb_i;
ARESET <= areset_i;

-- ------------------------------------------------------------------------------------------------- CPU
U2: entity work.T80s
port map (
	RESET_n			=> cpu_reset_n,
	CLK				=> clk_bus_i,
	CEN				=> ena_cpu,
	WAIT_n			=> cpu_wait_n,
	INT_n				=> cpu_int_n,
	NMI_n				=> cpu_nmi_n,
	BUSRQ_n			=> '1',
	M1_n				=> cpu_m1_n,
	MREQ_n			=> cpu_mreq_n,
	IORQ_n			=> cpu_iorq_n,
	RD_n				=> cpu_rd_n,
	WR_n				=> cpu_wr_n,
	RFSH_n			=> cpu_rfsh_n,
	HALT_n			=> open,
	BUSAK_n			=> open,
	OUT0				=> '1',
	A					=> cpu_a_bus,
	DI					=> cpu_di_bus,
	DO					=> cpu_do_bus
);

hia <= cpu_a_bus(15 downto 8);
loa <= cpu_a_bus(7 downto 0);

-- the MCU holds the machine in reset until it has loaded the ROMs and the OSD settings (BUSY)
mcu_hold <= (mcu_busy or btns(0)) when SIM = 0 else '0';
reset <= areset_i or kb_reset or mcu_hold or loader_act or divmmc_reset;

process (clk_bus_i)
begin
	if rising_edge(clk_bus_i) then
		cpu_reset_n <= not reset;
	end if;
end process;

-- INT: as long as pentagon_video makes it, ended by the acknowledge (as in Profi)
cpu_inta_n <= cpu_iorq_n or cpu_m1_n;
process (clk_bus_i)
begin
	if rising_edge(clk_bus_i) then
		if vid_int_n = '1' then
			vid_int_ack <= '0';
		elsif cpu_inta_n = '0' then
			vid_int_ack <= '1';
		end if;
	end if;
end process;
cpu_int_n <= vid_int_n or vid_int_ack;

-- NMI (F11 / the second board button): with DivMMC the esxDOS NMI handler (at mapcond), else a plain NMI
cpu_nmi_n <= mapcond when (kb_nmi = '1' or btns(1) = '1') and divmmc_en = '1' else
				 '0' when divmmc_en = '0' and (kb_nmi = '1' or btns(1) = '1') and cpu_m1_n = '0' and cpu_mreq_n = '0' and hia(7 downto 6) /= "00" else
				 '1';

cpu_wait_n <= '0' when zc_busy = '1' or kb_pause = '1' or z3_wait = '1' else '1';

-- ------------------------------------------------------------------------------------------------- memory
-- signals, not expressions, in the port maps: ISim took an expression there as a constant (HDLCompiler:946)
ram_bank <= port_7ffd_reg(7 downto 6) & port_7ffd_reg(2 downto 0);
areset_n <= not areset_i;

U3: entity work.memory
port map (
	CLK_BUS 			=> clk_bus_i,
	ENA_CPU 			=> ena_cpu,
	A 					=> cpu_a_bus,
	D 					=> cpu_do_bus,
	N_MREQ 			=> cpu_mreq_n,
	N_WR 				=> cpu_wr_n,
	N_RD 				=> cpu_rd_n,
	DO 				=> ram_do_bus,
	N_OE 				=> ram_oe_n,
	LOADER_ACT 		=> loader_act,
	LOADER_A 		=> ld_addr,
	LOADER_DO 		=> ld_data,
	LOADER_WR 		=> loader_wr,
	MA 				=> MA,
	MD 				=> MD,
	N_MRD 			=> MRD_N,
	N_MWR 			=> MWR_N,
	RAM_BANK 		=> ram_bank,
	ROM48 			=> port_7ffd_reg(4),
	VA 				=> vid_a_bus,
	VID_PAGE 		=> port_7ffd_reg(3),
	VID_RD 			=> vid_rd,
	VID_ALT 			=> vid_alt,
	VID_DO 			=> vid_do_bus,
	DIVMMC_EN		=> divmmc_en,
	AUTOMAP			=> automap,
	REG_E3			=> port_e3_reg,
	BLIT_REQ			=> blit_req,
	BLIT_PAGE7		=> blit_page7,
	BLIT_ALT			=> blit_alt,
	BLIT_A			=> blit_a,
	BLIT_D			=> blit_d,
	BLIT_ACK			=> blit_ack
);

-- ------------------------------------------------------------------------------------------------- video
U4: entity work.pentagon_video
port map (
	CLK 				=> clk_rgb_i,
	VMODE				=> "0000",   -- Pentagon, 50 Hz
	M16				=> port_eff7_reg(0),
	BORDER 			=> port_xxfe_reg(2 downto 0),
	INTA 				=> cpu_inta_n,
	INT 				=> vid_int_n,
	pFF_CS			=> vid_pff_cs,
	ATTR_O 			=> vid_attr,
	DI 				=> vid_do_bus,
	A 					=> vid_a_bus,
	VID_RD 			=> vid_rd,
	VID_ALT			=> vid_alt,
	RGB 				=> vid_rgb3,
	I 					=> vid_i,
	HSYNC 			=> RGB_HS,
	VSYNC 			=> RGB_VS,
	BLANK 			=> RGB_BLANK,
	ACTIVE			=> RGB_PIXEL,
	LOCK 				=> RGB_FRAME,
	COUNT_BLOCK 	=> open
);

-- the palette of Profi's video.vhd: a colour bit is level 4 of 7, 6 with BRIGHT
vid_r <= vid_rgb3(2);
vid_g <= vid_rgb3(1);
vid_b <= vid_rgb3(0);
lvl <= "110" when vid_i = '1' else "100";
RGB <= (lvl and (vid_r & vid_r & vid_r)) & (lvl and (vid_g & vid_g & vid_g)) & (lvl and (vid_b & vid_b & vid_b));
VMODE <= "0000";

-- ------------------------------------------------------------------------------------------------- MCU link v2
U5: entity work.kg_mcu2
generic map(
	CAPS => x"0000",
	SW_N => 5,
	CS_FILTER => 3,
	ENABLE_OSD => 1,
	ENABLE_IMG => 0,
	ENABLE_PORTS => "0000",
	ENABLE_RTC => 0,
	ENABLE_AUX => 0,
	ENABLE_FT => 0,
	ENABLE_SD2 => 0
)
port map(
	CLK => clk_bus_i,
	N_RESET => areset_n,
	MCU_SCK => MCU_SCK,
	MCU_MOSI => MCU_MOSI,
	MCU_MISO => MCU_MISO,
	MCU_SS => MCU_CS_N,
	MCU_INT => MCU_INT,
	MCU_SPI_FT_SS => '1',
	MCU_SPI_SD2_SS => '1',

	SW => sw_regs,
	SW_WR => open, SW_INDEX => open, SW_VALUE => open,
	HW_ID => open,
	DVI_ONLY => DVI_ONLY,
	CORE_BUILD => open, FW_BUILD => open,
	BUSY => mcu_busy,
	BTNS => btns,
	RELOAD_REQ => '0',
	RELOAD_CORE => x"00",

	KBD => kbd, KBD_WR => open,
	PS2_CODE => open, PS2_KIND => open, PS2_WR => open,
	MS_X => ms_x8, MS_Y => ms_y8, MS_Z => ms_z8, MS_B => ms_b8, MS_WR => ms_wr,
	JOY_L => open, JOY_R => open, JOY_WR => open,
	PS2_CMD => x"0000", PS2_CMD_WR => '0',

	LD_KIND => ld_kind, LD_SLOT => open, LD_SIZE => open, LD_START => open,
	LD_ACTIVE => ld_active, LD_END => open, LD_ADDR => ld_addr, LD_DATA => ld_data,
	LD_WR => ld_wr, LD_READY => '1',

	OSD_WR => OSD_WR, OSD_WADDR => OSD_WADDR, OSD_WDATA => OSD_WDATA, OSD_EN => OSD_EN,
	OSD_FG => OSD_FG, OSD_BG => OSD_BG, OSD_ALPHA => OSD_ALPHA, OSD_PX => OSD_PX,
	OSD_PY => OSD_PY, OSD_PW => OSD_PW, OSD_PH => OSD_PH, OSD_PLACE => OSD_PLACE,
	OSD_ZOOM => OSD_ZOOM,

	SDC_IMG_MOUNTED => open, SDC_IMG_SIZE => open,
	SDC_RD => x"00", SDC_WR => x"00", SDC_SECTOR => x"00000000",
	SDC_BUSY => open, SDC_DONE => open, SDC_ERROR => open, SDC_SLOT => open,
	SDC_BYTE_IN_STROBE => open, SDC_BYTE_ADDR => open,
	SDC_BYTE_IN_DATA => open, SDC_BYTE_OUT_DATA => x"00",
	IMG_WP => open, IMG_PHYS_WR => open, IMG_PHYS => open, IMG_FLUSH => open,
	FDD_CHNG_WR => open, FDD_CHNG => open, FDD_CHNG_REQ => '0', FDD_CHNG_DS => "00",
	IMG_ACTIVE => open,
	BK_MOUNT => '0', BK_FLUSHED => '0', BK_SLOT => "000", BK_SIZE => x"00000000",
	BK_KIND => x"00", BK_RESULT => x"00",

	PORT_OUT_DATA => open, PORT_OUT_WR => open, PORT_OUT_READY => "1111",
	PORT_IN_DATA => x"00000000", PORT_IN_WR => "0000",
	PORT_IN_FULL => open, PORT_CFG => zero128, PORT_STAT => open, PORT_STAT_WR => open,

	RTC_A => x"00",
	RTC_DI => x"00",
	RTC_CS => '0',
	RTC_WR_N => '1',
	MATRIX_CMD => x"000000",
	MATRIX_CMD_WR => '0',
	DEBUG_ADDR => x"0000",
	DEBUG_DATA => x"0000",
	RTC_DO => open,

	FT_SPI_ON => open, FT_VGA_ON => open, FT_RESET => open, FT_SCK => open, FT_MOSI => open,
	FT_MISO => '1', FT_CS_N => open,
	SD2_SCK => open, SD2_MOSI => open, SD2_MISO => '1', SD2_CS_N => open
);

-- the ROMs of the core file (loader kind 0); none in the simulation
loader_act <= ld_active when ld_kind = "00" and SIM = 0 else '0';
loader_wr <= ld_wr when ld_kind = "00" and SIM = 0 else '0';

-- the mouse: a toggle per report (kg_cursor)
process (clk_bus_i)
begin
	if rising_edge(clk_bus_i) then
		if ms_wr = '1' then
			ms_upd <= not ms_upd;
		end if;
	end if;
end process;

-- OSD items (core.json): 0 PSG Mix, 1 DivMMC, 2 Pause, 3 NMI, 4 Reset
kb_psg_type <= '1' when sw_regs(2 downto 0) >= "011" else '0';
with sw_regs(2 downto 0) select kb_psg_mix <=
	"00" when "000" | "011", -- ABC
	"01" when "001" | "100", -- ACB
	"10" when others;        -- mono
kb_divmmc_en <= sw_regs(1*8) when SIM = 0 else '0';   -- simulation: no SD card, no esxDOS
kb_pause <= sw_regs(2*8) when SIM = 0 else '0';
kb_nmi <= sw_regs(3*8) when SIM = 0 else '0';
kb_reset <= sw_regs(4*8) when SIM = 0 else '0';

-- a reset when DivMMC is switched in the OSD
process (clk_bus_i)
begin
	if rising_edge(clk_bus_i) then
		divmmc_reset <= '0';
		if prev_divmmc_en /= kb_divmmc_en then
			divmmc_reset <= '1';
			prev_divmmc_en <= kb_divmmc_en;
		end if;
	end if;
end process;
divmmc_en <= kb_divmmc_en;

-- ------------------------------------------------------------------------------------------------- keyboard, mouse
U6: entity work.hid_parser
generic map(
	NUM_KEYS 		=> 4,
	ALLOW_KEYCODE  => false
)
port map (
	CLK 				=> clk_bus_i,
	RESET 			=> areset_i,
	KB_STATUS 		=> kbd(7 downto 0),
	KB_DAT0 			=> kbd(15 downto 8),
	KB_DAT1 			=> kbd(23 downto 16),
	KB_DAT2 			=> kbd(31 downto 24),
	KB_DAT3 			=> kbd(39 downto 32),
	KB_DAT4 			=> kbd(47 downto 40),
	KB_DAT5 			=> kbd(55 downto 48),
	JOY_TYPE_L 		=> "000",
	JOY_TYPE_R 		=> "000",
	JOY_L 			=> (others => '0'),
	JOY_R 			=> (others => '0'),
	A 					=> hia,
	KB_TYPE 			=> '1',   -- Spectrum
	JOY_DO 			=> open,
	KB_DO 			=> kb_do_bus,
	KEYCODE 			=> open
);

U7: entity work.kg_cursor
generic map(
	Z_W 				=> 4,
	Z_NEG 			=> 0,
	Z_ACC 			=> 1
)
port map(
	clk 				=> clk_bus_i,
	ms_x 				=> ms_x8,
	ms_y 				=> ms_y8,
	ms_z 				=> ms_z8(3 downto 0),
	ms_b 				=> ms_b8(2 downto 0),
	ms_upd 			=> ms_upd,
	x 					=> ms_x,
	y 					=> ms_y,
	z 					=> ms_z,
	b 					=> ms_b
);

-- ------------------------------------------------------------------------------------------------- ports
cs_xxfe <= '1' when cpu_iorq_n = '0' and cpu_m1_n = '1' and loa(0) = '0' else '0';
cs_7ffd <= '1' when cpu_iorq_n = '0' and cpu_m1_n = '1' and hia(7) = '0' and loa(1) = '0' else '0';

-- #FE: taken at the end of the write strobe (strobe_reg, as in Profi)
U8: entity work.strobe_reg
generic map(
	W					=> 8
)
port map(
	CLK				=> clk_bus_i,
	STROBE_N			=> cpu_wr_n,
	EN					=> cs_xxfe,
	D					=> cpu_do_bus,
	Q					=> port_xxfe_reg
);

process (reset, clk_bus_i)
begin
	if reset = '1' then
		port_7ffd_reg <= (others => '0');
		port_e3_reg <= (others => '0');
		port_eff7_reg <= (others => '0');
	elsif rising_edge(clk_bus_i) then
		if cs_7ffd = '1' and cpu_wr_n = '0' and port_7ffd_reg(5) = '0' then
			port_7ffd_reg <= cpu_do_bus;
		end if;
		if cpu_iorq_n = '0' and cpu_m1_n = '1' and cpu_wr_n = '0' and loa = x"F7" and hia(5 downto 4) = "10" then
			port_eff7_reg <= cpu_do_bus;
		end if;
		if cpu_iorq_n = '0' and cpu_m1_n = '1' and cpu_wr_n = '0' and loa = x"E3" and divmmc_en = '1' then
			port_e3_reg <= cpu_do_bus(7) & (port_e3_reg(6) or cpu_do_bus(6)) & cpu_do_bus(5 downto 0);
		end if;
	end if;
end process;

TAPE_OUT <= port_xxfe_reg(3);

-- ------------------------------------------------------------------------------------------------- AY
ay_bdir <= '1' when cpu_m1_n = '1' and cpu_iorq_n = '0' and cpu_wr_n = '0' and hia(7) = '1' and loa(1) = '0' else '0';
ay_bc   <= '1' when cpu_m1_n = '1' and cpu_iorq_n = '0' and hia(7 downto 6) = "11" and loa(1) = '0' else '0';

U9: entity work.ym2149
port map (
	CLK				=> clk_bus_i,
	CE					=> ena_div8,   -- 3.5 MHz, SEL = 1: divided by 2 (1.75 MHz AY)
	RESET				=> reset,
	BDIR				=> ay_bdir,
	BC					=> ay_bc,
	DI					=> cpu_do_bus,
	DO					=> ay_do,
	CHANNEL_A		=> ay_a,
	CHANNEL_B		=> ay_b,
	CHANNEL_C		=> ay_c,
	SEL				=> '1',
	MODE				=> kb_psg_type,
	ACTIVE			=> open,
	IOA_in			=> x"FF",
	IOA_out			=> open,
	IOB_in			=> x"FF",
	IOB_out			=> open
);

-- the mix: ABC (L = A + B/2, R = C + B/2), ACB, mono (all three on both); the beeper (#FE bit 4)
process (clk_bus_i)
begin
	if rising_edge(clk_bus_i) then
		case kb_psg_mix is
		when "00" =>
			psg_l <= ("000" & ay_a & '0') + ("0000" & ay_b);
			psg_r <= ("000" & ay_c & '0') + ("0000" & ay_b);
		when "01" =>
			psg_l <= ("000" & ay_a & '0') + ("0000" & ay_c);
			psg_r <= ("000" & ay_b & '0') + ("0000" & ay_c);
		when others =>
			psg_l <= ("0000" & ay_a) + ("0000" & ay_b) + ("0000" & ay_c);
			psg_r <= ("0000" & ay_a) + ("0000" & ay_b) + ("0000" & ay_c);
		end case;
		if loader_act = '1' or kb_pause = '1' then
			mix_l <= (others => '0');
			mix_r <= (others => '0');
		else
			mix_l <= (psg_l & "0000") + ("00" & port_xxfe_reg(4) & "0000000000000");
			mix_r <= (psg_r & "0000") + ("00" & port_xxfe_reg(4) & "0000000000000");
		end if;
	end if;
end process;
AUDIO_L <= mix_l;
AUDIO_R <= mix_r;

-- ------------------------------------------------------------------------------------------------- DivMMC
zc_spi_start <= '1' when loa = x"EB" and divmmc_en = '1' and cpu_iorq_n = '0' and cpu_m1_n = '1' and loader_act = '0' else '0';
zc_wr_en <= '1' when zc_spi_start = '1' and cpu_wr_n = '0' else '0';
zc_rd_en <= '1' when zc_spi_start = '1' and cpu_rd_n = '0' else '0';

process (clk_bus_i)
begin
	if rising_edge(clk_bus_i) then
		if loader_act = '1' or reset = '1' then
			zc_cs_n <= '1';
		elsif loa = x"E7" and divmmc_en = '1' and cpu_iorq_n = '0' and cpu_m1_n = '1' and cpu_wr_n = '0' then
			zc_cs_n <= cpu_do_bus(0);
		end if;
	end if;
end process;

U10: entity work.zc_spi
port map(
	clk_sys       => clk_bus_i,
	ena           => '1',
	tx            => zc_wr_en,
	rx            => zc_rd_en,
	din           => cpu_do_bus,
	dout          => zc_do_bus,
	spi_clk       => zc_sclk,
	spi_di        => SD_DO,
	spi_do        => zc_mosi,
	spi_wait      => zc_busy
);

SD_CS_N <= zc_cs_n;
SD_CLK <= zc_sclk when zc_cs_n = '0' else '1';
SD_DI <= zc_mosi when zc_cs_n = '0' else '1';

U11: entity work.divmmc_map
port map(
	CLK				=> clk_bus_i,
	RESET				=> reset,
	DIVMMC_EN		=> divmmc_en,
	A					=> cpu_a_bus,
	M1_N				=> cpu_m1_n,
	MREQ_N			=> cpu_mreq_n,
	MAPCOND			=> mapcond,
	AUTOMAP			=> automap
);

-- ------------------------------------------------------------------------------------------------- zx3d
bus_iorq <= not cpu_iorq_n and cpu_m1_n;
bus_rd <= not cpu_rd_n;
bus_wr <= not cpu_wr_n;
z3_flip_en <= not vid_int_n;

U12: entity work.zx3d
generic map (
	STORE_EXT		=> 1,              -- the model store in the SDRAM
	C16				=> 1               -- the 16 colour frames (FORMAT 1)
)
port map (
	clk				=> clk_bus_i,
	rst				=> reset,
	bus_iorq			=> bus_iorq,
	bus_rd			=> bus_rd,
	bus_wr			=> bus_wr,
	bus_a				=> loa,
	bus_di			=> cpu_do_bus,
	bus_do			=> z3_do,
	bus_oe			=> z3_oe,
	bus_wait			=> z3_wait,
	fb_addr			=> z3_fb_addr,
	fb_lane			=> z3_fb_lane,
	fb_data			=> z3_fb_data,
	fb_front			=> z3_front,
	fb_c16			=> z3_c16,
	fb_in				=> z3_fb_in,
	flip_en			=> z3_flip_en,
	busy				=> z3_busy,
	st_req			=> st_req,
	st_we				=> st_we,
	st_addr			=> st_addr,
	st_wdata			=> st_wdata,
	st_ack			=> st_ack,
	st_rdata			=> st_rdata
);

-- the SDRAM of the board (32 MB) for the models of zx3d, in clk_bus
U14: entity work.zx3d_sdram
port map (
	clk				=> clk_bus_i,
	rst				=> areset_i,
	ready				=> sdr_ready,
	req				=> st_req,
	we					=> st_we,
	addr				=> st_addr,
	wdata				=> st_wdata,
	ack				=> st_ack,
	rdata				=> st_rdata,
	sdr_a				=> SDR_A,
	sdr_ba			=> SDR_BA,
	sdr_dq_i			=> SDR_DQ_I,
	sdr_dq_o			=> SDR_DQ_O,
	sdr_dq_oe		=> SDR_DQ_OE,
	sdr_dqm			=> SDR_DQM,
	sdr_ras_n		=> SDR_RAS_N,
	sdr_cas_n		=> SDR_CAS_N,
	sdr_we_n			=> SDR_WE_N
);

U13: entity work.zx3d_blit
port map (
	CLK				=> clk_bus_i,
	RESET				=> reset,
	FB_FRONT			=> z3_front,
	FB_C16			=> z3_c16,
	SCREEN7			=> port_7ffd_reg(3),
	FB_ADDR			=> z3_fb_addr,
	FB_LANE			=> z3_fb_lane,
	FB_DATA			=> z3_fb_data,
	FB_IN				=> z3_fb_in,
	BLIT_REQ			=> blit_req,
	BLIT_PAGE7		=> blit_page7,
	BLIT_ALT			=> blit_alt,
	BLIT_A			=> blit_a,
	BLIT_D			=> blit_d,
	BLIT_ACK			=> blit_ack,
	BUSY				=> blit_busy
);

-- ------------------------------------------------------------------------------------------------- CPU data bus
process (ram_oe_n, ram_do_bus, cs_xxfe, cpu_rd_n, cpu_iorq_n, cpu_m1_n, kb_do_bus, TAPE_IN, loa, hia, cpu_a_bus,
			divmmc_en, zc_do_bus, ay_do, ms_x, ms_y, ms_z, ms_b, vid_pff_cs, vid_attr, z3_oe, z3_do)
begin
	if ram_oe_n = '0' then
		cpu_di_bus <= ram_do_bus;
	elsif z3_oe = '1' then
		cpu_di_bus <= z3_do;
	elsif cs_xxfe = '1' and cpu_rd_n = '0' then
		cpu_di_bus <= '1' & not TAPE_IN & kb_do_bus;
	elsif cpu_iorq_n = '0' and cpu_rd_n = '0' and cpu_m1_n = '1' and loa = x"EB" and divmmc_en = '1' then
		cpu_di_bus <= zc_do_bus;
	elsif cpu_iorq_n = '0' and cpu_rd_n = '0' and cpu_m1_n = '1' and hia(7 downto 6) = "11" and loa(1) = '0' then
		cpu_di_bus <= ay_do;
	elsif cpu_iorq_n = '0' and cpu_rd_n = '0' and cpu_a_bus = x"FADF" then
		cpu_di_bus <= ms_z & '1' & not ms_b(2) & not ms_b(0) & not ms_b(1);
	elsif cpu_iorq_n = '0' and cpu_rd_n = '0' and cpu_a_bus = x"FBDF" then
		cpu_di_bus <= ms_x;
	elsif cpu_iorq_n = '0' and cpu_rd_n = '0' and cpu_a_bus = x"FFDF" then
		cpu_di_bus <= ms_y;
	elsif cpu_iorq_n = '0' and cpu_rd_n = '0' and cpu_m1_n = '1' and loa = x"FF" and vid_pff_cs = '1' then
		cpu_di_bus <= vid_attr;
	else
		cpu_di_bus <= (others => '1');
	end if;
end process;

end rtl;
