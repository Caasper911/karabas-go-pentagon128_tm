/* The GUI of the timeshift core (runs on the VexRiscv of gui_soc, rv32i).
 *
 * The timeline panel: when the machine is held after F9 / F10 (OSD "Pause on rewind") the panel opens in the
 * top border (256 x 32 points, 2 lines above the paper): a line of text (the snapshot number from the oldest /
 * the snapshots in the ring, the time it was taken by the RTC of the MCU) and the timeline (a point per slot,
 * the newest at the right end) with the marker of the current snapshot.
 *   Left / Right: the snapshot before / after (restored at once; held: repeats)   Up / Down: 10 back / forward
 *   Enter: run on from this one now       Esc: back to "now" (the newest) and run on
 *   3 s without a key (arrows, F9, F10): run on (as the hold of "Pause on rewind" does)
 * While the panel is open the keyboard is the GUI's (gui_soc kbd_capture) and the GUI holds the machine.
 * The times: taken at each snapshot event (TS1 counter) from the RTC (MC146818 layout: 0 s, 2 min, 4 h, B: bit 2 =
 * binary, else BCD).
 */
#include <stdint.h>
#include "mmio.h"

#define WIN_Y     286          /* the first line of the window: 320 - 32 - 2 (paper at 0, top border 256..319) */
#define WIN_H     32
#define IDLE_F    150          /* 3 s */
#define REP_FIRST 20           /* key repeat: first after 0.4 s, then every 3 frames */
#define REP_NEXT  3

/* ------------------------------------------------------------------------------------------- the font */
extern const uint8_t font[96][8];          /* src/roms/font.bin (font.S): ASCII 32..127 */

/* ------------------------------------------------------------------------------------------- the panel */
static uint32_t pix[WIN_H][32];    /* the panel drawn here, then copied to the window */

static void put(int x, int y, int c)
{
	if (x < 0 || x > 255 || y < 0 || y >= WIN_H) return;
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



static void fill(int c)
{
	uint32_t w = (uint32_t)c * 0x11111111u;
	for (int y = 0; y < WIN_H; y++)
		for (int i = 0; i < 32; i++)
			pix[y][i] = w;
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

static void bcd2(char *d, uint8_t v)
{
	d[0] = '0' + (v >> 4);
	d[1] = '0' + (v & 15);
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

/* the time of each slot: h, m, s in BCD, set when the snapshot is taken */
static uint8_t t_h[SLOTS], t_m[SLOTS], t_s[SLOTS], t_ok[SLOTS];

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
	return (uint8_t)((v >> 4) * 10 + (v & 15));     /* x * 10: shifts and adds for rv32i */
}

/* register B: bit 2 = binary (else BCD), bit 1 = 24 h (else 12 h with PM in bit 7 of the hours) */
static void stamp(int slot)
{
	uint8_t b = rtc(0x0B);
	uint8_t s = rtc(0), m = rtc(2), h = rtc(4);
	uint8_t pm = h & 0x80;
	h &= 0x7F;
	if (!(b & 0x04)) { s = from_bcd(s); m = from_bcd(m); h = from_bcd(h); }
	if (!(b & 0x02)) {
		if (h == 12) h = 0;
		if (pm) h += 12;
	}
	t_h[slot] = to_bcd(h); t_m[slot] = to_bcd(m); t_s[slot] = to_bcd(s); t_ok[slot] = 1;
}

/* ------------------------------------------------------------------------------------------- the panel drawn */
#define CORNER 5
static int dash(int i, int n)
{
	if (i < CORNER || i >= n - CORNER) return 1;
	return ((i - CORNER) & 3) >= 2;
}

/* The background is transparent: the border of the machine shows through. The colours of the points are chosen
   against the border colour: black on a light border (green, cyan, yellow, white), white on a dark one; the text
   has an outline of the other one, the marker an accent colour unlike the border. */
static void draw(uint32_t ts0)
{
	int oldest = (ts0 >> 8) & 0xFF, newest = (ts0 >> 16) & 0xFF, pos = (ts0 >> 24) & 0xFF;
	int count = (ts0 & TS0_EMPTY) ? 0 : ring_n(oldest, newest) + 1;
	int idx = ring_n(oldest, pos);           /* 0 = the oldest */
	int border = R_BORDER & 7;
	int light = border >= 4;                 /* G set: green, cyan, yellow, white */
	int fg = light ? C_BLACK : C_WHITE, ol = light ? C_WHITE : C_BLACK;
	int accent = (border == 6 || border == 2 || border == 3) ? C_CYAN : (light ? 10 : C_YELLOW);   /* 10: bright red */
	char buf[10];

	fill(C_NONE);
	/* the dashed frame around the window: a solid L of 5 points at each corner, between them 2 points off, 2 on,
	   ..., 2 off: (256 - 10) and (32 - 10) are both 2 + 4n, so every side is the mirror of itself */
	for (int x = 0; x < 256; x++)
		if (dash(x, 256)) { put(x, 0, fg); put(x, WIN_H - 1, fg); }
	for (int y = 0; y < WIN_H; y++)
		if (dash(y, WIN_H)) { put(0, y, fg); put(255, y, fg); }

	if (count) {
		buf[0] = '#';
		dec3(buf + 1, idx + 1);
		buf[4] = '/';
		dec3(buf + 5, count);
		buf[8] = 0;
		text(6, 3, buf, fg, ol);
		if (t_ok[pos]) {
			bcd2(buf, t_h[pos]); buf[2] = ':';
			bcd2(buf + 3, t_m[pos]); buf[5] = ':';
			bcd2(buf + 6, t_s[pos]); buf[8] = 0;
		} else {
			buf[0] = '-'; buf[1] = '-'; buf[2] = ':'; buf[3] = '-'; buf[4] = '-'; buf[5] = ':'; buf[6] = '-'; buf[7] = '-';
			buf[8] = 0;
		}
		text(256 - 6 - 64, 3, buf, fg, ol);
	}
	/* the timeline: the newest at the right end (inside the frame), a point per snapshot: a long tick every
	   tenth from the newest, a short one else */
	int x0 = 254 - count;
	for (int x = 2; x < 254; x++)
		put(x, 19, fg);
	for (int i = 0; i < count; i++) {
		int from_new = count - 1 - i;
		while (from_new >= 10) from_new -= 10;
		int top = (from_new == 0) ? 14 : 16;
		for (int y = top; y < 19; y++)
			put(x0 + i, y, fg);
	}
	if (count) {
		int xm = x0 + idx;
		for (int y = 12; y < 22; y++) {
			put(xm - 1, y, ol);
			put(xm, y, accent);
			put(xm + 1, y, ol);
		}
		for (int r = 0; r < 5; r++)              /* the marker under it */
			for (int x = xm - r; x <= xm + r; x++)
				put(x, 23 + r, accent);
	}
	show();
}

/* ------------------------------------------------------------------------------------------- keys */
enum { K_LEFT = 0x50, K_RIGHT = 0x4F, K_UP = 0x52, K_DOWN = 0x51, K_ENTER = 0x28, K_ESC = 0x29, K_F9 = 0x42,
       K_F10 = 0x43 };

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
	if (!key_down(code)) {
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
	int open = 0, idle = 0, was_held = 0;
	uint8_t last_cnt = (uint8_t)R_TS1;

	R_CTRL = 0;
	R_OVL = WIN_Y | (WIN_H << 16);

	for (;;) {
		wait_frame();
		uint32_t ts0 = R_TS0, ts1 = R_TS1;

		/* a snapshot was taken: its time */
		if ((uint8_t)ts1 != last_cnt) {
			last_cnt = (uint8_t)ts1;
			stamp((ts1 >> 8) & 0xFF);
		}

		int held = (ts0 & TS0_HELD) != 0;
		int fkey = key_down(K_F9) || key_down(K_F10);
		if (!open) {
			/* opens when the machine gets held with snapshots in the ring (F9 / F10 with "Pause on rewind"), or
			   at F9 / F10 while held */
			if (held && !(ts0 & TS0_EMPTY) && (!was_held || fkey)) {
				open = 1;
				idle = 0;
				rep_code = 0;
				R_CTRL = CTRL_WIN | CTRL_KCAP | CTRL_HOLD;
			}
		}
		was_held = held;
		if (!open)
			continue;

		draw(ts0);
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
		    key_down(K_DOWN))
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
			R_CTRL = 0;
			R_CMD = CMD_RESUME;
			open = 0;
		}
	}
}
