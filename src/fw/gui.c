/* The GUI of the timeshift core (runs on the VexRiscv of gui_soc, rv32i).
 *
 * The timeline panel in the top border (256 x 40 points, 2 lines above the paper):
 *   line 1:   the number of the marked snapshot from the oldest / the snapshots in the ring, its date (mm.dd.yy) and
 *             time (by the RTC of the MCU, taken when the snapshot was made)
 *   timeline: a point per snapshot inside the dashed frame, the newest at the right end, a long tick every tenth
 *             from the newest; 251 columns: older snapshots fall off the left end, the marker stops there (the number
 *             still goes on down)
 *   line 2:   LAST and the time of the newest snapshot
 * Shown while the GUI is active (the machine held after Win + Left / Right with "Pause on rewind"). With the OSD item
 * "Timeline always" a quiet strip stays on otherwise: no text, no frame, the SDRAM slots (a column per slot, the
 * used ones and the slot written last), so the writing is seen going round the ring (the machine runs, the keys
 * are the Spectrum's).
 * Active:
 *   Left / Right: the snapshot before / after (restored at once; held: repeats)   Up / Down: 10 back / forward
 *   Enter: run on from this one now       Esc: back to "now" (the newest) and run on
 *   3 s without a key (arrows, F9, F10): run on (as the hold of "Pause on rewind" does)
 *   the keyboard is the GUI's (gui_soc kbd_capture) and the GUI holds the machine
 * The panel is drawn again only when something on it changes (a redraw takes ~1 frame).
 * RTC: MC146818 layout (0 s, 2 min, 4 h, 7 day, 8 month, 9 year; B: bit 2 = binary else BCD, bit 1 = 24 h else
 * 12 h with PM in bit 7 of the hours).
 */
#include <stdint.h>
#include "mmio.h"

#define WIN_H     40
#define WIN_Y     (320 - WIN_H - 2)  /* the first line of the window (paper at 0, top border 256..319) */
#define IDLE_F    150          /* 3 s */
#define REP_FIRST 20           /* key repeat: first after 0.4 s, then every 3 frames */
#define REP_NEXT  3
#define XL        2            /* the timeline: columns XL..XR inside the frame */
#define XR        252
#define TL_Y      20           /* its base line */

/* ------------------------------------------------------------------------------------------- the font */
extern const uint8_t font[96][8];          /* src/roms/font.bin (font.S): ASCII 32..127 */

/* ------------------------------------------------------------------------------------------- drawing */
static uint32_t pix[WIN_H][32];    /* the panel drawn here, then copied to the window */

static void put(int x, int y, int c)
{
	if ((unsigned)x > 255u || (unsigned)y >= WIN_H) return;
	uint32_t *w = &pix[y][x >> 3];
	int sh = (x & 7) * 4;
	*w = (*w & ~(0xFu << sh)) | ((uint32_t)c << sh);
}

/* a string with an outline of colour o around its points (readable on any border) */
static void text(int x, int y, const char *s, int c, int o)
{
	for (int pass = 0; pass < 2; pass++)
		for (int i = 0, cx = x; s[i]; i++, cx += 8) {
			int ch = (unsigned char)s[i];
			const uint8_t *g = font[(ch < 32 || ch > 127) ? 0 : ch - 32];
			for (int r = 0; r < 8; r++)
				for (int b = 0; b < 8; b++)
					if (g[r] & (0x80 >> b)) {
						if (pass == 0) {
							for (int dy = -1; dy <= 1; dy++)
								for (int dx = -1; dx <= 1; dx++)
									put(cx + b + dx, y + r + dy, o);
						} else
							put(cx + b, y + r, c);
					}
		}
}

/* inside the frame only (the marker at the left / right end of the timeline) */
static void put_in(int x, int y, int c)
{
	if (x >= 1 && x <= 254)
		put(x, y, c);
}

static int len(const char *s)
{
	int n = 0;
	while (s[n]) n++;
	return n;
}

static void clear(void)
{
	for (int y = 0; y < WIN_H; y++)
		for (int i = 0; i < 32; i++)
			pix[y][i] = 0;
}

static void show(void)
{
	volatile uint32_t *fb = FB;
	for (int y = 0; y < WIN_H; y++)
		for (int i = 0; i < 32; i++)
			fb[y * 32 + i] = pix[y][i];
}

/* 0..999 as three digits (no division: rv32i) */
static void dec3(char *d, int v)
{
	int h = 0, t = 0;
	while (v >= 100) { v -= 100; h++; }
	while (v >= 10) { v -= 10; t++; }
	d[0] = '0' + h; d[1] = '0' + t; d[2] = '0' + v;
}

static char *bcd2(char *d, uint8_t v)
{
	d[0] = '0' + (v >> 4);
	d[1] = '0' + (v & 15);
	return d + 2;
}

/* ------------------------------------------------------------------------------------------- the ring */
static int ring_n(int from, int to)          /* slots from 'from' to 'to' (0 .. SLOTS - 1) */
{
	int d = to - from;
	return d < 0 ? d + SLOTS : d;
}

static int ring_add(int s, int d)
{
	s += d;
	while (s >= SLOTS) s -= SLOTS;
	while (s < 0) s += SLOTS;
	return s;
}

/* ------------------------------------------------------------------------------------------- the RTC */
/* the date and time of each slot, BCD: set when the snapshot is taken */
static uint8_t t_h[SLOTS], t_m[SLOTS], t_s[SLOTS], t_dd[SLOTS], t_mo[SLOTS], t_yy[SLOTS], t_ok[SLOTS];

static uint8_t rtc(int r)
{
	R_RTC = r;
	(void)R_ID;                              /* the value comes a clock after the register */
	return (uint8_t)R_RTC;
}

static uint8_t to_bcd(uint8_t v)
{
	uint8_t t = 0;
	while (v >= 10) { v -= 10; t++; }
	return (uint8_t)((t << 4) | v);
}

static uint8_t from_bcd(uint8_t v)
{
	return (uint8_t)((v >> 4) * 10 + (v & 15));
}

static void stamp(int slot)
{
	uint8_t b = rtc(0x0B);
	uint8_t s = rtc(0), m = rtc(2), h = rtc(4), dd = rtc(7), mo = rtc(8), yy = rtc(9);
	uint8_t pm = h & 0x80;
	h &= 0x7F;
	if (!(b & 0x04)) {
		s = from_bcd(s); m = from_bcd(m); h = from_bcd(h);
		dd = from_bcd(dd); mo = from_bcd(mo); yy = from_bcd(yy);
	}
	if (!(b & 0x02)) {
		if (h == 12) h = 0;
		if (pm) h += 12;
	}
	t_h[slot] = to_bcd(h); t_m[slot] = to_bcd(m); t_s[slot] = to_bcd(s);
	t_dd[slot] = to_bcd(dd); t_mo[slot] = to_bcd(mo); t_yy[slot] = to_bcd(yy);
	t_ok[slot] = 1;
}

/* "hh:mm:ss" */
static void fmt_time(char *d, int slot)
{
	if (!t_ok[slot]) {
		const char *u = "--:--:--";
		for (int i = 0; i < 9; i++) d[i] = u[i];
		return;
	}
	d = bcd2(d, t_h[slot]); *d++ = ':';
	d = bcd2(d, t_m[slot]); *d++ = ':';
	d = bcd2(d, t_s[slot]); *d = 0;
}

/* "mm.dd.yy hh:mm:ss" */
static void fmt_datetime(char *d, int slot)
{
	if (!t_ok[slot]) {
		const char *u = "--.--.-- --:--:--";
		for (int i = 0; i < 18; i++) d[i] = u[i];
		return;
	}
	d = bcd2(d, t_mo[slot]); *d++ = '.';
	d = bcd2(d, t_dd[slot]); *d++ = '.';
	d = bcd2(d, t_yy[slot]); *d++ = ' ';
	fmt_time(d, slot);
}

/* ------------------------------------------------------------------------------------------- the panel */
#define CORNER 5
/* the dashed frame: a solid L of 5 points at each corner, between them 2 off, 2 on, ..., 2 off; 256 - 10 and 40 - 10
   are both 2 + 4n: every side is the mirror of itself */
static int dash(int i, int n)
{
	if (i < CORNER || i >= n - CORNER) return 1;
	return ((i - CORNER) & 3) >= 2;
}

/* The background is transparent: the border of the machine shows through. The colours of the points are chosen
   against the border colour: black on a light border (green, cyan, yellow, white), white on a dark one; the text
   has an outline of the other one, the marker an accent colour unlike the border. marker: the GUI is active. */
static void draw(uint32_t ts0, int border, int marker)
{
	int oldest = (ts0 >> 8) & 0xFF, newest = (ts0 >> 16) & 0xFF, pos = (ts0 >> 24) & 0xFF;
	int count = (ts0 & TS0_EMPTY) ? 0 : ring_n(oldest, newest) + 1;
	int light = border >= 4;                 /* G set: green, cyan, yellow, white */
	int fg = light ? C_BLACK : C_WHITE, ol = light ? C_WHITE : C_BLACK;
	int accent = (border == 6 || border == 2 || border == 3) ? C_CYAN : (light ? 10 : C_YELLOW);   /* 10: bright red */
	int mark = marker ? pos : newest;        /* the snapshot of line 1 */
	int idx = ring_n(oldest, mark);          /* 0 = the oldest */
	char buf[24];

	clear();
	if (!marker) {
		/* "Timeline always", the GUI not active: only a quiet strip of the SDRAM slots (column 1 + slot), the
		   used ones 3 points high, the slot written last a taller bar: the place being written runs round the
		   ring and over the old snapshots. The colour: the bright twin of the border colour (blue on black). */
		int quiet = border ? (border | 8) : 1;
		for (int i = 0; i < count; i++) {
			int s = ring_add(oldest, i);
			for (int y = TL_Y - 2; y <= TL_Y; y++)
				put(1 + s, y, quiet);
		}
		if (count && !(ts0 & TS0_IDLE))          /* stopped by "Idle stop": no bar of the place written */
			for (int y = TL_Y - 6; y <= TL_Y + 2; y++)
				put(1 + newest, y, quiet);
		show();
		return;
	}
	for (int x = 0; x < 256; x++)
		if (dash(x, 256)) { put(x, 0, fg); put(x, WIN_H - 1, fg); }
	for (int y = 0; y < WIN_H; y++)
		if (dash(y, WIN_H)) { put(0, y, fg); put(255, y, fg); }

	if (count) {
		/* line 1: #nnn/ccc and the date and time of the marked snapshot (the newest without the marker) */
		buf[0] = '#';
		if (marker) dec3(buf + 1, idx + 1); else { buf[1] = buf[2] = buf[3] = '-'; }
		buf[4] = '/';
		dec3(buf + 5, count);
		buf[8] = 0;
		text(5, 3, buf, fg, ol);
		fmt_datetime(buf, mark);
		text(251 - 8 * len(buf), 3, buf, fg, ol);
		/* line 2: the time of the newest */
		buf[0] = 'L'; buf[1] = 'A'; buf[2] = 'S'; buf[3] = 'T'; buf[4] = ' ';
		fmt_time(buf + 5, newest);
		text(251 - 8 * len(buf), 29, buf, fg, ol);
	}

	/* the timeline: column of snapshot i (0 = the oldest) = XR - (count - 1 - i), drawn from XL on */
	for (int x = XL; x <= XR; x++)
		put(x, TL_Y, fg);
	for (int i = 0; i < count; i++) {
		int from_new = count - 1 - i, x = XR - from_new;
		if (x < XL) continue;
		while (from_new >= 10) from_new -= 10;
		for (int y = (from_new == 0) ? TL_Y - 6 : TL_Y - 3; y < TL_Y; y++)
			put(x, y, fg);
	}
	if (count && marker) {
		int xm = XR - (count - 1 - idx);
		if (xm < XL) xm = XL;                     /* older ones: the marker stays at the left end */
		for (int y = TL_Y - 8; y <= TL_Y + 2; y++) {
			put_in(xm - 1, y, ol);
			put_in(xm, y, accent);
			put_in(xm + 1, y, ol);
		}
		for (int r = 0; r < 4; r++)               /* the triangle under it */
			for (int x = xm - r; x <= xm + r; x++)
				put_in(x, TL_Y + 3 + r, accent);
	}
	show();
}

/* ------------------------------------------------------------------------------------------- keys */
enum { K_LEFT = 0x50, K_RIGHT = 0x4F, K_UP = 0x52, K_DOWN = 0x51, K_ENTER = 0x28, K_ESC = 0x29 };

static int win_down(void)                  /* Win (GUI) held: the keys are OSD hotkeys (Win + Left / Right) */
{
	return (R_KBD0 & 0x88) != 0;
}

static int key_down(int code)
{
	uint32_t k0 = R_KBD0, k1 = R_KBD1;
	for (int i = 1; i < 4; i++)
		if (((k0 >> (8 * i)) & 0xFF) == (uint32_t)code) return 1;
	for (int i = 0; i < 3; i++)
		if (((k1 >> (8 * i)) & 0xFF) == (uint32_t)code) return 1;
	return 0;
}

/* a key pressed now, or repeated while held */
static int rep_code, rep_n;
static int pressed(int code)
{
	if (!key_down(code) || win_down()) {
		if (rep_code == code) rep_code = 0;
		return 0;
	}
	if (rep_code != code) {
		rep_code = code;
		rep_n = REP_FIRST;
		return 1;
	}
	if (--rep_n == 0) {
		rep_n = REP_NEXT;
		return 1;
	}
	return 0;
}

static void wait_frame(void)
{
	uint32_t f = R_FRAMES;
	while (R_FRAMES == f)
		;
}

static void wait_idle(void)
{
	while (R_TS0 & TS0_BUSY)
		;
}

/* ------------------------------------------------------------------------------------------- main */
int main(void)
{
	int open = 0, idle = 0, was_held = 0, shown = -1;
	uint32_t drawn = 0xFFFFFFFFu;
	uint8_t last_cnt = (uint8_t)R_TS1;

	R_CTRL = 0;
	R_OVL = WIN_Y | (WIN_H << 16);

	for (;;) {
		wait_frame();
		uint32_t ts0 = R_TS0, ts1 = R_TS1;
		int border = R_BORDER & 7, always = R_OSD & 1;

		/* a snapshot was taken: its date and time */
		if ((uint8_t)ts1 != last_cnt) {
			last_cnt = (uint8_t)ts1;
			stamp((ts1 >> 8) & 0xFF);
			drawn = 0xFFFFFFFFu;
		}

		int held = (ts0 & TS0_HELD) != 0;
		int fkey = win_down() && (key_down(K_LEFT) || key_down(K_RIGHT));   /* Win + Left / Right: back / forward */
		if (!open) {
			/* active when the machine gets held with snapshots in the ring (Win + Left / Right with "Pause on rewind"), or
			   at Win + Left / Right while held */
			if (held && !(ts0 & TS0_EMPTY) && (!was_held || fkey)) {
				open = 1;
				idle = 0;
				rep_code = 0;
			}
		}
		was_held = held;

		int visible = open || (always && !(ts0 & TS0_EMPTY));
		R_CTRL = (visible ? CTRL_WIN : 0) | (open ? CTRL_KCAP | CTRL_HOLD : 0);
		/* drawn again when something on it changes (not the busy bit: a restore is drawn when done) */
		uint32_t sig = (ts0 & ~(uint32_t)TS0_BUSY) ^ ((uint32_t)border << 6) ^ ((uint32_t)open << 9);
		if (visible && (sig != drawn || shown != open)) {
			if (!(ts0 & TS0_BUSY)) {
				draw(ts0, border, open);
				drawn = sig;
				shown = open;
			}
		}
		if (!open)
			continue;
		if (ts0 & TS0_BUSY)
			continue;                            /* a restore runs: the keys wait */

		int oldest = (ts0 >> 8) & 0xFF, newest = (ts0 >> 16) & 0xFF, pos = (ts0 >> 24) & 0xFF;
		int target = -1, close = 0;
		if (pressed(K_LEFT) && pos != oldest) target = ring_add(pos, -1);
		else if (pressed(K_RIGHT) && pos != newest) target = ring_add(pos, 1);
		else if (pressed(K_UP)) {
			int d = ring_n(oldest, pos);
			target = ring_add(pos, d < 10 ? -d : -10);
		} else if (pressed(K_DOWN)) {
			int d = ring_n(pos, newest);
			target = ring_add(pos, d < 10 ? d : 10);
		} else if (pressed(K_ENTER))
			close = 1;
		else if (pressed(K_ESC)) {
			target = newest;
			close = 1;
		}
		if (target == pos && !(ts0 & TS0_LIVE) && !close)
			target = -1;

		if (target >= 0 || close || fkey || key_down(K_LEFT) || key_down(K_RIGHT) || key_down(K_UP) ||
		    key_down(K_DOWN))                    /* any of them (with Win too) keeps the panel */
			idle = 0;
		else if (++idle >= IDLE_F)
			close = 1;

		if (target >= 0) {
			R_CMD = CMD_GOTO | (uint32_t)target;
			for (int n = 0; n < 2000 && !(R_TS0 & TS0_BUSY) && (R_TS0 >> 24) != (uint32_t)target; n++)
				;                                /* the engine takes it (or not: a slot it refuses) */
			wait_idle();
		}
		if (close) {
			wait_idle();
			open = 0;
			R_CTRL = (always ? CTRL_WIN : 0);
			R_CMD = CMD_RESUME;
		}
	}
}
