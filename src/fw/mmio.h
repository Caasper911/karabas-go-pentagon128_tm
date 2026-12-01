/* The registers of gui_soc (src/rtl/gui/gui_soc.v has the map). */
#ifndef MMIO_H
#define MMIO_H
#include <stdint.h>

#ifndef REG
#define REG(o) (*(volatile uint32_t *)(0x80000000u + (o)))
#endif
#define R_ID      REG(0x00)   /* "TSGU" */
#define R_FRAMES  REG(0x04)   /* INT edges */
#define R_CYCLES  REG(0x08)   /* clk_bus clocks */
#define R_KBD0    REG(0x10)   /* { key 3, key 2, key 1, modifiers } */
#define R_KBD1    REG(0x14)   /* { 0, key 6, key 5, key 4 } */
#define R_BORDER  REG(0x18)   /* the border colour of the machine: bits 2..0 G R B */
#define R_OSD     REG(0x1C)   /* OSD switches: bit 0 Timeline always */
#define R_TS0     REG(0x20)   /* { pos, newest, oldest, 0, held, busy, on, live, empty } */
#define R_TS1     REG(0x24)   /* { 0, Back / Forward presses, last snapshot slot, snapshots done } */
#define R_CMD     REG(0x30)   /* W: bit 8 goto slot [7:0], bit 9 resume */
#define R_CTRL    REG(0x34)   /* bit 0 window on, 1 keyboard captured, 2 hold the machine */
#define R_OVL     REG(0x38)   /* bits 8..0 first line (VCNT), 22..16 height */
#define R_RTC     REG(0x40)   /* W: register, R: its value */
#ifndef FB
#define FB        ((volatile uint32_t *)0x80010000u)   /* 64 lines x 32 words, 8 points of 4 bits a word */
#endif

#define TS0_EMPTY 0x01
#define TS0_LIVE  0x02
#define TS0_ON    0x04
#define TS0_BUSY  0x08
#define TS0_HELD  0x10
#define TS0_IDLE  0x20   /* the automatic snapshots stopped ("Idle stop") */
#define TS0_FROZEN 0x40  /* the CPU of the machine is held now */

#define CMD_GOTO   0x100
#define CMD_RESUME 0x200

#define CTRL_WIN   0x01
#define CTRL_KCAP  0x02
#define CTRL_HOLD  0x04

#define SLOTS 254

/* colours of the window: bit 0 B, 1 R, 2 G, 3 bright; 0 = transparent, 8 = black */
#define C_NONE   0
#define C_BLACK  8
#define C_GREY   7
#define C_WHITE  15
#define C_GREEN  4
#define C_BGREEN 12
#define C_YELLOW 14
#define C_CYAN   13

#endif
