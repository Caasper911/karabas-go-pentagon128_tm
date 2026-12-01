-------------------------------------------------------------------------------------------------------------------
-- Pentagon 128 with timeshift for Karabas Go Mini rev.G: the machine
--
-- Made from pentagon128.vhd of karabas-go-core-zx3d (itself from profi.vhd of the Profi core): the same T80,
-- keyboard, mouse, DivMMC, MCU link v2 and video timing; zx3d, the 16 colour screen and the 512 KB are out.
-- Memory: SRAM only (rtl/memory/memory.vhd), the video reads its screen from the SRAM in its own slots.
-- Timeshift (rtl/timeshift): snapshots of the machine in the SDRAM, taken every period (OSD), F9 / F10 step back /
-- forward through them (ts_engine.v). The GUI (rtl/gui): its own computer (VexRiscv, its own block RAM, the
-- program src/fw from core.json) with a window over the picture (the timeline in the top border).
--
-- CPU T80 at 3.5 MHz, no contention (Pentagon), INT of the Pentagon frame (71680 T)
-- 128 KB of RAM: 8 pages of 16 KB
-- #7FFD  A15 = 0, A1 = 0: bits 2..0 RAM at #C000, bit 3 screen (page 5 / 7), bit 4 ROM, bit 5 lock
-- #xxFE  A0 = 0: write border, MIC, beeper; read keyboard, EAR
-- #FFFD / #BFFD  one AY / YM (ym2149): A15 = 1, A1 = 0, A14 = register select
-- #FADF / #FBDF / #FFDF  Kempston mouse (buttons + wheel, X, Y)
-- #xxFF  read: the attribute byte of the video (in the paper area), else #FF
-- DivMMC (OSD): #E3 control, #E7 SD card CS, #EB SPI data; automap, NMI (F11) with esxDOS 0.9.0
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
	SIM : integer := 0;  -- 1: no MCU (simulation): no wait for the MCU init, no loader (the ROMs are in the SRAM model), DivMMC off
	TS_WINDOW : integer := 8192;  -- automatic snapshots: frozen before this frame position (T states from the INT)
	TS_SIM_PERIOD : integer := 0  -- simulation: the snapshot period in frames (0: the OSD item)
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

	-- SDRAM: the snapshots of the timeshift (ts_sdram; the top makes the tristate and SDR_CLK)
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
	OSD_ZOOM : out std_logic;

	-- simulation: Timeshift On, the keys F9 / F10 (the OSD items), the state of the timeshift and of the CPU
	SIM_TS : in std_logic := '0';
	SIM_BACK : in std_logic := '0';
	SIM_FWD : in std_logic := '0';
	SIM_KBD : in std_logic_vector(55 downto 0) := (others => '0');
	SIM_RWP : in std_logic := '0';
	TS_DBG : out std_logic_vector(63 downto 0);
	TS_REG : out std_logic_vector(228 downto 0)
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
signal ram_bank : std_logic_vector(2 downto 0);   -- the page at #C000: 7FFD D2 D1 D0
signal areset_n : std_logic;
signal cs_xxfe, cs_7ffd : std_logic;

-- memory
signal ram_do_bus : std_logic_vector(7 downto 0);
signal ram_oe_n : std_logic;

-- video
signal vid_a_bus : std_logic_vector(13 downto 0);
signal vid_rd : std_logic;
signal vid_hc : std_logic_vector(9 downto 0);
signal vid_vc : std_logic_vector(8 downto 0);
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
signal sw_regs : std_logic_vector(11*8-1 downto 0);
signal gui_osd : std_logic_vector(7 downto 0);
signal kbd, kbd_f, kbd_mcu : std_logic_vector(55 downto 0);
signal kbd_win : std_logic;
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
signal kb_pause, kb_nmi, kb_reset : std_logic;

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

-- timeshift
signal cpu_cen, cpu_bound : std_logic;
signal cpu_reg, ts_dir : std_logic_vector(228 downto 0);
signal ts_freeze, ts_cpu_rst, ts_dirset : std_logic;
signal ts_on, ts_back, ts_fwd, ts_rw_pause, ts_hold : std_logic;
signal ts_idle_stop, ts_activity, ts_idle, ts_frozen : std_logic;
signal kbd_r : std_logic_vector(55 downto 0) := (others => '0');
signal ts_period : std_logic_vector(2 downto 0);
signal ts_ld_ports, ts_ld_sd_cs_n : std_logic;
signal ts_ld_7ffd, ts_ld_fe, ts_ld_e3 : std_logic_vector(7 downto 0);
signal ts_ay_own, ts_ay_bdir, ts_ay_bc : std_logic;
signal ts_ay_di : std_logic_vector(7 downto 0);
signal ay_regs : std_logic_vector(127 downto 0);
signal ay_addr : std_logic_vector(7 downto 0);
signal div_mapped, divmmc_rst : std_logic;
signal dma_req, dma_we, dma_ack : std_logic;
signal dma_a : std_logic_vector(16 downto 0);
signal dma_d, dma_q : std_logic_vector(7 downto 0);
signal sd_ready, sd_idle, sd_req, sd_we, sd_start, sd_wr_next, sd_rd_valid : std_logic;
signal sd_addr : std_logic_vector(23 downto 0);
signal sd_bwr, sd_bsel, ts_dbg_t0 : std_logic;
signal sd_bdata : std_logic_vector(7 downto 0);
signal ts_dbg_log : std_logic_vector(12 downto 0);
signal sd_wdata, sd_rdata : std_logic_vector(15 downto 0);
signal ay_bdir_m, ay_bc_m : std_logic;
signal ay_di_m : std_logic_vector(7 downto 0);
signal ts_busy, ts_test_show, sd_cal_ok : std_logic;
-- GUI
signal gui_rst, gui_ld_wr, gui_hit, gui_goto, gui_resume, gui_hold, gui_kcap : std_logic;
signal gui_ix : std_logic_vector(3 downto 0);
signal gui_slot, gui_rtc_a, gui_rtc_do : std_logic_vector(7 downto 0);
signal st_oldest, st_newest, snap_cnt, snap_slot, ts_key_cnt : std_logic_vector(7 downto 0);
signal st_empty, st_live : std_logic;
signal sd_cal_pass : std_logic_vector(7 downto 0);
signal ts_test_res : std_logic_vector(1 downto 0);
signal border : std_logic_vector(2 downto 0);
signal ts_dbg_st : std_logic_vector(3 downto 0);
signal ts_dbg_pos, ts_dbg_count : std_logic_vector(7 downto 0);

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
-- CEN: held low while the timeshift engine has the CPU (frozen at an instruction boundary, or being restored)
cpu_cen <= ena_cpu and not ts_freeze;

U2: entity work.T80s
port map (
	RESET_n			=> cpu_reset_n,
	CLK				=> clk_bus_i,
	CEN				=> cpu_cen,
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
	DO					=> cpu_do_bus,
	REG				=> cpu_reg,
	DIRSet			=> ts_dirset,
	DIR				=> ts_dir,
	BOUND				=> cpu_bound
);

hia <= cpu_a_bus(15 downto 8);
loa <= cpu_a_bus(7 downto 0);

-- the MCU holds the machine in reset until it has loaded the ROMs and the OSD settings (BUSY)
mcu_hold <= (mcu_busy or btns(0)) when SIM = 0 else '0';
reset <= areset_i or kb_reset or mcu_hold or loader_act;

process (clk_bus_i)
begin
	if rising_edge(clk_bus_i) then
		cpu_reset_n <= not (reset or ts_cpu_rst);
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

-- the pause: the timeshift engine freezes the CPU at an instruction boundary (snapshots can be taken and restored
-- in the pause)
cpu_wait_n <= '0' when zc_busy = '1' else '1';

-- ------------------------------------------------------------------------------------------------- memory
-- signals, not expressions, in the port maps: ISim took an expression there as a constant (HDLCompiler:946)
ram_bank <= port_7ffd_reg(2 downto 0);
areset_n <= not areset_i;

U3: entity work.memory
port map (
	CLK_BUS 			=> clk_bus_i,
	ENA_CPU 			=> cpu_cen,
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
	VID_DO 			=> vid_do_bus,
	DIVMMC_EN		=> divmmc_en,
	AUTOMAP			=> automap,
	REG_E3			=> port_e3_reg,
	DMA_REQ			=> dma_req,
	DMA_WE			=> dma_we,
	DMA_A				=> dma_a,
	DMA_D				=> dma_d,
	DMA_Q				=> dma_q,
	DMA_ACK			=> dma_ack
);

-- ------------------------------------------------------------------------------------------------- video
U4: entity work.pentagon_video
port map (
	CLK 				=> clk_rgb_i,
	VMODE				=> "0000",   -- Pentagon, 50 Hz
	M16				=> '0',
	BORDER 			=> border,
	INTA 				=> cpu_inta_n,
	INT 				=> vid_int_n,
	pFF_CS			=> vid_pff_cs,
	ATTR_O 			=> vid_attr,
	DI 				=> vid_do_bus,
	A 					=> vid_a_bus,
	VID_RD 			=> vid_rd,
	VID_ALT			=> open,
	HC_O				=> vid_hc,
	VC_O				=> vid_vc,
	RGB 				=> vid_rgb3,
	I 					=> vid_i,
	HSYNC 			=> RGB_HS,
	VSYNC 			=> RGB_VS,
	BLANK 			=> RGB_BLANK,
	ACTIVE			=> RGB_PIXEL,
	LOCK 				=> RGB_FRAME,
	COUNT_BLOCK 	=> open
);

-- the border shows the result of the timeshift self-test (F10 in a live machine) for ~2 s: green = the SDRAM gave
-- back what was written, red = the RAM differs, magenta = the header (CPU, ports) differs, yellow = both; white =
-- no read capture phase of the SDRAM calibration read the pattern right (ts_sdram)
border <= port_xxfe_reg(2 downto 0) when ts_test_show = '0' else
			 "111" when sd_cal_ok = '0' else
			 "100" when ts_test_res = "00" else
			 "010" when ts_test_res = "01" else
			 "011" when ts_test_res = "10" else
			 "110";

-- the palette of Profi's video.vhd: a colour bit is level 4 of 7, 6 with BRIGHT; the GUI window over it (a point
-- of the window: colour index bit 0 B, 1 R, 2 G, 3 bright)
vid_r <= gui_ix(1) when gui_hit = '1' else vid_rgb3(2);
vid_g <= gui_ix(2) when gui_hit = '1' else vid_rgb3(1);
vid_b <= gui_ix(0) when gui_hit = '1' else vid_rgb3(0);
lvl <= "110" when (gui_hit = '1' and gui_ix(3) = '1') or (gui_hit = '0' and vid_i = '1') else "100";
RGB <= (lvl and (vid_r & vid_r & vid_r)) & (lvl and (vid_g & vid_g & vid_g)) & (lvl and (vid_b & vid_b & vid_b));
VMODE <= "0000";

-- ------------------------------------------------------------------------------------------------- MCU link v2
U5: entity work.kg_mcu2
generic map(
	CAPS => x"0000",
	SW_N => 11,
	CS_FILTER => 3,
	ENABLE_OSD => 1,
	ENABLE_IMG => 0,
	ENABLE_PORTS => "0000",
	ENABLE_RTC => 1,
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

	KBD => kbd_mcu, KBD_WR => open,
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

	RTC_A => gui_rtc_a,
	RTC_DI => x"00",
	RTC_CS => '0',
	RTC_WR_N => '1',
	MATRIX_CMD => x"000000",
	MATRIX_CMD_WR => '0',
	DEBUG_ADDR => x"0000",
	DEBUG_DATA => x"0000",
	RTC_DO => gui_rtc_do,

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

-- OSD switches (core.json, the items on pages): 0 PSG Mix, 1 (not used: DivMMC was), 2 Pause, 3 NMI, 4 Reset,
-- 5 Rewind (the automatic snapshots), 6 Period, 7 Back (Win + Left), 8 Forward (Win + Right), 9 Idle stop (was
-- Pause on rewind: always on now), 10 Timeline always
kb_psg_type <= '1' when sw_regs(2 downto 0) >= "011" else '0';
with sw_regs(2 downto 0) select kb_psg_mix <=
	"00" when "000" | "011", -- ABC
	"01" when "001" | "100", -- ACB
	"10" when others;        -- mono
kb_pause <= sw_regs(2*8) when SIM = 0 else '0';
kb_nmi <= sw_regs(3*8) when SIM = 0 else '0';
kb_reset <= sw_regs(4*8) when SIM = 0 else '0';
ts_on <= sw_regs(5*8) when SIM = 0 else SIM_TS;
ts_period <= sw_regs(6*8+2 downto 6*8) when SIM = 0 else "000";
ts_back <= sw_regs(7*8) when SIM = 0 else SIM_BACK;
ts_fwd <= sw_regs(8*8) when SIM = 0 else SIM_FWD;
ts_rw_pause <= '1' when SIM = 0 else SIM_RWP;   -- "Pause on rewind" is always on (no OSD item any more)
ts_idle_stop <= sw_regs(9*8) when SIM = 0 else '0';

-- activity for "Idle stop": a change of the keyboard report, a mouse report, Back / Forward (the MCU may keep
-- the keys of its hotkeys from the report)
process (clk_bus_i)
begin
	if rising_edge(clk_bus_i) then
		kbd_r <= kbd;
		ts_activity <= '0';
		if kbd_r /= kbd or ms_wr = '1' or ts_back = '1' or ts_fwd = '1' then   -- Win + Left / Right too
			ts_activity <= '1';
		end if;
	end if;
end process;
gui_osd <= "0000000" & sw_regs(10*8) when SIM = 0 else x"00";

-- DivMMC is always on (simulation: off, no SD card, no esxDOS); OSD switch 1 is not used any more
divmmc_en <= '1' when SIM = 0 else '0';

-- ------------------------------------------------------------------------------------------------- keyboard, mouse
-- F1..F12 (USB #3A..#45) never reach the Spectrum keyboard: F9 / F10 / F11 / F12 are OSD keys (they came out as
-- I / J, the Profi entries of the key map)
-- the keyboard report of the MCU (simulation: of the test bench)
kbd <= kbd_mcu when SIM = 0 else SIM_KBD;

-- the GUI may take the keyboard (kbd_capture): then no key reaches the Spectrum; nor does any with Win held
-- (bits 3 / 7 of the modifiers: the OSD hotkeys Win + Left / Right, Win + P ...)
kbd_win <= kbd(3) or kbd(7);
G_KF: for i in 1 to 6 generate
	kbd_f(i*8+7 downto i*8) <= x"00" when (kbd(i*8+7 downto i*8) >= x"3A" and kbd(i*8+7 downto i*8) <= x"45") or
										 gui_kcap = '1' or kbd_win = '1' else kbd(i*8+7 downto i*8);
end generate;
kbd_f(7 downto 0) <= x"00" when gui_kcap = '1' or kbd_win = '1' else kbd(7 downto 0);

U6: entity work.hid_parser
generic map(
	NUM_KEYS 		=> 4,
	ALLOW_KEYCODE  => false
)
port map (
	CLK 				=> clk_bus_i,
	RESET 			=> areset_i,
	KB_STATUS 		=> kbd_f(7 downto 0),
	KB_DAT0 			=> kbd_f(15 downto 8),
	KB_DAT1 			=> kbd_f(23 downto 16),
	KB_DAT2 			=> kbd_f(31 downto 24),
	KB_DAT3 			=> kbd_f(39 downto 32),
	KB_DAT4 			=> kbd_f(47 downto 40),
	KB_DAT5 			=> kbd_f(55 downto 48),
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

-- #FE: taken at the end of the write strobe (strobe_reg, as in Profi); loaded by a restore
U8: entity work.strobe_reg
generic map(
	W					=> 8
)
port map(
	CLK				=> clk_bus_i,
	STROBE_N			=> cpu_wr_n,
	EN					=> cs_xxfe,
	D					=> cpu_do_bus,
	LOAD				=> ts_ld_ports,
	LD_D				=> ts_ld_fe,
	Q					=> port_xxfe_reg
);

process (reset, clk_bus_i)
begin
	if reset = '1' then
		port_7ffd_reg <= (others => '0');
		port_e3_reg <= (others => '0');
	elsif rising_edge(clk_bus_i) then
		if ts_ld_ports = '1' then
			port_7ffd_reg <= ts_ld_7ffd;
			port_e3_reg <= ts_ld_e3;
		end if;
		if cs_7ffd = '1' and cpu_wr_n = '0' and port_7ffd_reg(5) = '0' then
			port_7ffd_reg <= cpu_do_bus;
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

-- a restore writes the AY registers over the same bus (ts_ay_own)
ay_bdir_m <= ts_ay_bdir when ts_ay_own = '1' else ay_bdir;
ay_bc_m <= ts_ay_bc when ts_ay_own = '1' else ay_bc;
ay_di_m <= ts_ay_di when ts_ay_own = '1' else cpu_do_bus;

U9: entity work.ym2149
port map (
	CLK				=> clk_bus_i,
	CE					=> ena_div8,   -- 3.5 MHz, SEL = 1: divided by 2 (1.75 MHz AY)
	RESET				=> reset,
	BDIR				=> ay_bdir_m,
	BC					=> ay_bc_m,
	DI					=> ay_di_m,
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
	IOB_out			=> open,
	REGS				=> ay_regs,
	ADDR_O			=> ay_addr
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
		if loader_act = '1' or ts_hold = '1' then   -- the pause, the hold of "Pause on rewind"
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
		elsif ts_ld_ports = '1' then
			zc_cs_n <= ts_ld_sd_cs_n;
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

-- a restore clears the automap state (snapshots are taken only with nothing of DivMMC paged in)
divmmc_rst <= reset or ts_ld_ports;

U11: entity work.divmmc_map
port map(
	CLK				=> clk_bus_i,
	RESET				=> divmmc_rst,
	DIVMMC_EN		=> divmmc_en,
	A					=> cpu_a_bus,
	M1_N				=> cpu_m1_n,
	MREQ_N			=> cpu_mreq_n,
	MAPCOND			=> mapcond,
	AUTOMAP			=> automap
);

-- ------------------------------------------------------------------------------------------------- timeshift
div_mapped <= automap or mapcond or port_e3_reg(7);

U12: entity work.ts_engine
generic map (
	WINDOW			=> TS_WINDOW,
	SIM_PERIOD		=> TS_SIM_PERIOD
)
port map (
	clk				=> clk_bus_i,
	rst				=> areset_i,
	mreset			=> reset,
	ena_cpu			=> ena_cpu,
	freeze			=> ts_freeze,
	cpu_rst			=> ts_cpu_rst,
	cpu_dirset		=> ts_dirset,
	cpu_dir			=> ts_dir,
	cpu_bound		=> cpu_bound,
	cpu_reg			=> cpu_reg,
	cpu_mreq_n		=> cpu_mreq_n,
	cpu_wr_n			=> cpu_wr_n,
	cpu_a				=> cpu_a_bus,
	int_n				=> vid_int_n,
	p7ffd				=> port_7ffd_reg,
	pfe				=> port_xxfe_reg,
	pe3				=> port_e3_reg,
	sd_cs_n			=> zc_cs_n,
	ay_addr			=> ay_addr,
	ay_regs			=> ay_regs,
	div_mapped		=> div_mapped,
	ld_ports			=> ts_ld_ports,
	ld_7ffd			=> ts_ld_7ffd,
	ld_fe				=> ts_ld_fe,
	ld_e3				=> ts_ld_e3,
	ld_sd_cs_n		=> ts_ld_sd_cs_n,
	ay_own			=> ts_ay_own,
	ay_bdir			=> ts_ay_bdir,
	ay_bc				=> ts_ay_bc,
	ay_di				=> ts_ay_di,
	ts_on				=> ts_on,
	ts_period		=> ts_period,
	key_back			=> ts_back,
	key_fwd			=> ts_fwd,
	pause				=> kb_pause,
	rw_pause			=> ts_rw_pause,
	idle_stop		=> ts_idle_stop,
	activity			=> ts_activity,
	idle				=> ts_idle,
	frozen			=> ts_frozen,
	hold				=> ts_hold,
	gui_goto			=> gui_goto,
	gui_slot			=> gui_slot,
	gui_resume		=> gui_resume,
	gui_hold			=> gui_hold,
	st_oldest		=> st_oldest,
	st_newest		=> st_newest,
	st_empty			=> st_empty,
	st_live			=> st_live,
	snap_cnt			=> snap_cnt,
	snap_slot		=> snap_slot,
	key_cnt			=> ts_key_cnt,
	dma_req			=> dma_req,
	dma_we			=> dma_we,
	dma_a				=> dma_a,
	dma_d				=> dma_d,
	dma_ack			=> dma_ack,
	dma_q				=> dma_q,
	sd_ready			=> sd_ready,
	sd_idle			=> sd_idle,
	sd_req			=> sd_req,
	sd_we				=> sd_we,
	sd_addr			=> sd_addr,
	sd_bwr			=> sd_bwr,
	sd_bsel			=> sd_bsel,
	sd_bdata			=> sd_bdata,
	sd_start			=> sd_start,
	sd_wdata			=> sd_wdata,
	sd_wr_next		=> sd_wr_next,
	sd_rd_valid		=> sd_rd_valid,
	sd_rdata			=> sd_rdata,
	busy				=> ts_busy,
	test_res			=> ts_test_res,
	test_show		=> ts_test_show,
	dbg_st			=> ts_dbg_st,
	dbg_t0			=> ts_dbg_t0,
	dbg_log			=> ts_dbg_log,
	dbg_pos			=> ts_dbg_pos,
	dbg_count		=> ts_dbg_count
);

TS_DBG <= "0000000" & ts_dbg_log & ts_dbg_t0 & ts_test_res & ts_test_show & sd_cal_pass & port_7ffd_reg & ts_dbg_count & ts_dbg_pos & ts_dbg_st & ts_busy & ts_freeze & ts_cpu_rst & cpu_bound;
TS_REG <= cpu_reg;

-- the SDRAM of the board (32 MB): the snapshots, in clk_bus
U13: entity work.ts_sdram
port map (
	clk				=> clk_bus_i,
	rst				=> areset_i,
	ready				=> sd_ready,
	idle				=> sd_idle,
	cal_pass			=> sd_cal_pass,
	cal_ok			=> sd_cal_ok,
	req				=> sd_req,
	we					=> sd_we,
	addr				=> sd_addr,
	bwr				=> sd_bwr,
	bsel				=> sd_bsel,
	bdata				=> sd_bdata,
	start				=> sd_start,
	wdata				=> sd_wdata,
	wr_next			=> sd_wr_next,
	rd_valid			=> sd_rd_valid,
	rdata				=> sd_rdata,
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

-- ------------------------------------------------------------------------------------------------- GUI
-- its program: the ROM item of core.json at #400000 (loader kind 0, addresses #400000..#7FFFFF; memory.vhd takes
-- only those below #200000); its CPU waits in reset while the MCU loads
gui_rst <= (areset_i or mcu_busy or loader_act) when SIM = 0 else areset_i;
gui_ld_wr <= ld_wr when ld_kind = "00" and ld_addr(31 downto 22) = "0000000001" and SIM = 0 else '0';

U14: entity work.gui_soc
generic map (
	SIM				=> SIM
)
port map (
	clk				=> clk_bus_i,
	rst				=> gui_rst,
	ld_wr				=> gui_ld_wr,
	ld_a				=> ld_addr(13 downto 0),
	ld_d				=> ld_data,
	clk_v				=> clk_rgb_i,
	hc					=> vid_hc,
	vc					=> vid_vc,
	ovl_hit			=> gui_hit,
	ovl_ix			=> gui_ix,
	kbd				=> kbd,
	border			=> port_xxfe_reg(2 downto 0),
	osd				=> gui_osd,
	int_n				=> vid_int_n,
	ts_oldest		=> st_oldest,
	ts_newest		=> st_newest,
	ts_pos			=> ts_dbg_pos,
	ts_empty			=> st_empty,
	ts_live			=> st_live,
	ts_on				=> ts_on,
	ts_busy			=> ts_busy,
	ts_held			=> ts_hold,
	ts_idle			=> ts_idle,
	ts_frozen		=> ts_frozen,
	ts_snap_cnt		=> snap_cnt,
	ts_snap_slot	=> snap_slot,
	ts_key_cnt		=> ts_key_cnt,
	ts_goto			=> gui_goto,
	ts_goto_slot	=> gui_slot,
	ts_resume		=> gui_resume,
	gui_hold			=> gui_hold,
	kbd_capture		=> gui_kcap,
	rtc_a				=> gui_rtc_a,
	rtc_do			=> gui_rtc_do
);

-- ------------------------------------------------------------------------------------------------- CPU data bus
process (ram_oe_n, ram_do_bus, cs_xxfe, cpu_rd_n, cpu_iorq_n, cpu_m1_n, kb_do_bus, TAPE_IN, loa, hia, cpu_a_bus,
			divmmc_en, zc_do_bus, ay_do, ms_x, ms_y, ms_z, ms_b, vid_pff_cs, vid_attr)
begin
	if ram_oe_n = '0' then
		cpu_di_bus <= ram_do_bus;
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
