/* The panel of gui.c drawn on the PC: the same drawing code, the registers faked; preview.ppm shows the window
   (256 x 32) over each of the 8 border colours, a ring of 120 snapshots, the marker at 87.
   Build: make preview (-> ../sim/out/panel_preview.png) */
#include <stdio.h>
#include <stdint.h>
static uint32_t fake[64], fake_fb[2048];
#define REG(o) fake[(o) / 4]
#define FB fake_fb
#define main gui_main
#include "gui.c"
#undef main

int main(void)
{
	static unsigned char img[8 * 40][256 * 3];
	static const unsigned char pal[16][3] = {
		{0,0,0},{0,0,205},{205,0,0},{205,0,205},{0,205,0},{0,205,205},{205,205,0},{205,205,205},
		{0,0,0},{0,0,255},{255,0,0},{255,0,255},{0,255,0},{0,255,255},{255,255,0},{255,255,255}};
	for (int s = 0; s < 120; s++) { t_ok[s] = 1; t_h[s] = 0x14; t_m[s] = 0x25; t_s[s] = (uint8_t)(s % 10); }
	for (int b = 0; b < 8; b++) {
		fake[0x18 / 4] = b;
		uint32_t ts0 = (uint32_t)(10 + 86) << 24 | (uint32_t)(10 + 119) << 16 | 10u << 8;   /* oldest 10, newest 129, pos 96 */
		draw(ts0);
		for (int y = 0; y < 40; y++)
			for (int x = 0; x < 256; x++) {
				int c = b;
				if (y >= 4 && y < 36) {
					int p = (fake_fb[(y - 4) * 32 + x / 8] >> ((x & 7) * 4)) & 15;
					if (p) c = p;
				}
				for (int k = 0; k < 3; k++) img[b * 40 + y][x * 3 + k] = pal[c][k];
			}
	}
	FILE *f = fopen("preview.ppm", "wb");
	fprintf(f, "P6 256 320 255\n");
	fwrite(img, 1, sizeof img, f);
	fclose(f);
	return 0;
}
