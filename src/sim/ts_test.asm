; ts_test.asm: the program of tb_ts.v (the timeshift system test). A ROM stub (in place of ROM 0) and a program
; at #8000 (page 2) that changes as much machine state as it can, all the time: the screen and the paged RAM at
; #C000 (#7FFD switched every interrupt), the border, the AY registers, a counter, R in memory, HALT now and then.
; sjasmplus ts_test.asm  ->  work/ts_rom.bin (16 KB), work/ts_ram.bin (from #8000)

	device	noslot64k

	org	#0000		; the ROM stub
rom:	di
	jp	start
	org	#0038
	jp	isr
	org	#4000
rom_end:

	org	#8000
start:	ld	sp,#BF00
	ld	bc,#7FFD
	xor	a
	out	(c),a
	im	1
	ei
main:	ld	hl,(cnt)
	inc	hl
	ld	(cnt),hl
	ld	a,h		; the screen: #4000..#57FF
	and	#17
	or	#40
	ld	d,a
	ld	e,l
	ld	a,l
	xor	h
	ld	(de),a
	ld	a,h		; the paged RAM at #C000
	and	#3F
	or	#C0
	ld	d,a
	ld	e,l
	ld	a,(frame)
	xor	l
	ld	(de),a
	ld	a,r
	ld	(#8F00),a
	exx
	ex	af,af'
	inc	hl
	add	a,l
	ex	af,af'
	exx
	ld	a,l
	and	#7F
	jr	nz,main1
	halt
main1:	jp	main

	org	#8100
isr:	push	af
	push	bc
	push	hl
	ld	a,(frame)
	inc	a
	ld	(frame),a
	ld	h,a
	and	7
	out	(#FE),a		; border
	ld	a,h
	and	7		; RAM page (not 2: that is #8000, the program), screen 5, ROM 0
	cp	2
	jr	nz,.pg
	ld	a,3
.pg:	ld	bc,#7FFD
	out	(c),a
	ld	a,h		; AY register (frame & 15) = frame
	and	15
	ld	b,#FF
	out	(c),a
	ld	a,h
	ld	b,#BF
	out	(c),a
	pop	hl
	pop	bc
	pop	af
	ei
	ret

cnt:	dw	0
frame:	db	0
ram_end:

	savebin	"work/ts_rom.bin",rom,rom_end-rom
	savebin	"work/ts_ram.bin",start,ram_end-start
