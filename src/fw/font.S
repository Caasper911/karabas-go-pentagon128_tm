/* The font of the GUI: src/roms/font.bin, ASCII 32..127, 8 bytes a character (bit 7 = the left point). */
    .section .rodata.font
    .global font
font:
    .incbin "../roms/font.bin"
