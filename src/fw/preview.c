/* The panel of gui.c drawn on the PC: the same drawing code, the registers faked. preview.ppm: the window over
   each of the 8 border colours; rows 0..3 a ring of 120 snapshots with the marker at 87, rows 4..5 a full ring
   (254) with the marker at #2 (the left end: the marker stays there), rows 6..7 "Timeline always" (the quiet
   strip of the SDRAM slots, 120 used, slot 129 written last). Build: make preview (-> ../sim/out/panel_preview.png) */
#include <stdio.h>
#include <stdint.h>
static uint32_t fake[64], fake_fb[2048];
#define REG(o) fake[(o) / 4]
#define FB fake_fb
#define main gui_main
#include "gui.c"
#undef main

#define PH (WIN_H + 8)
int main(int argc, char **argv)
{
	int all_always = argc > 1;   /* preview.exe always: every row in the "Timeline always" mode */
	static unsigned char img[8 * PH][256 * 3];
	static const unsigned char pal[16][3] = {
		{0,0,0},{0,0,205},{205,0,0},{205,0,205},{0,205,0},{0,205,205},{205,205,0},{205,205,205},
		{0,0,0},{0,0,255},{255,0,0},{255,0,255},{0,255,0},{0,255,255},{255,255,0},{255,255,255}};
	for (int s = 0; s < SLOTS; s++) {
		t_ok[s] = 1; t_h[s] = 0x14; t_m[s] = 0x25; t_s[s] = (uint8_t)(s % 10);
		t_mo[s] = 0x12; t_dd[s] = 0x01; t_yy[s] = 0x26;
	}
	t_s[129] = 0x52; t_m[129] = 0x31;
	for (int b = 0; b < 8; b++) {
		fake[0x18 / 4] = b;
		uint32_t ts0;
		int marker = 1;
		if (all_always) {
			ts0 = (uint32_t)(129) << 24 | (uint32_t)(129) << 16 | 10u << 8;
			marker = 0;
		} else if (b < 4)
			ts0 = (uint32_t)(10 + 86) << 24 | (uint32_t)(10 + 119) << 16 | 10u << 8;   /* oldest 10, newest 129, #87 */
		else if (b < 6)
			ts0 = (uint32_t)(11) << 24 | (uint32_t)(9) << 16 | 10u << 8;              /* full ring, #2 */
		else {
			ts0 = (uint32_t)(129) << 24 | (uint32_t)(129) << 16 | 10u << 8;          /* always, no marker */
			marker = 0;
		}
		draw(ts0, b, marker);
		for (int y = 0; y < PH; y++)
			for (int x = 0; x < 256; x++) {
				int c = b;
				if (y >= 4 && y < 4 + WIN_H) {
					int p = (fake_fb[(y - 4) * 32 + x / 8] >> ((x & 7) * 4)) & 15;
					if (p) c = p;
				}
				for (int k = 0; k < 3; k++) img[b * PH + y][x * 3 + k] = pal[c][k];
			}
	}
	FILE *f = fopen("preview.ppm", "wb");
	fprintf(f, "P6 256 %d 255\n", 8 * PH);
	fwrite(img, 1, sizeof img, f);
	fclose(f);
	return 0;
}
