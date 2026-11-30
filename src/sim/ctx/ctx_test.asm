; ctx_test.asm: the program of tb_ctx.v (the T80 context save / restore test). It runs from #0000 in a flat
; 64 KB RAM and touches as much CPU state as it can, writing it to memory all the time (the test bench compares
; every bus transaction of the restored CPU with the reference one): both register sets, EX AF, IX / IY with
; DD / FD / DDCB / FDCB, R (LD A,R), I and IFF2 (LD A,I: P flag), WZ (BIT n,(HL) flags 3 / 5), HALT, DI / EI
; windows, IM 1 / IM 2 switched by the interrupt handler, I/O reads and writes.
; sjasmplus ctx_test.asm (writes work/ctx_test.bin: the whole 64 KB)

	device	noslot64k

DATA	equ	#A000		; random pointers: #A000..#BFFF
OUT	equ	#C000		; results
CNT	equ	#C100		; interrupt counter

	org	#0000
	jp	start

	org	#0038		; IM 1
	jp	isr

	org	#0100
start:	di
	ld	sp,#FF00
	ld	hl,#8000	; IM 2 table: vector #9090 for any bus byte
	ld	de,#8001
	ld	bc,#0100
	ld	(hl),#90
	ldir
	ld	a,#80
	ld	i,a
	im	2
	ld	hl,#1234
	ld	de,#5678
	ld	bc,#9ABC
	exx
	ld	hl,#4321
	ld	de,#8765
	ld	bc,#CBA9
	exx
	ld	ix,DATA+#100
	ld	iy,DATA+#200
	ld	a,#5A
	ex	af,af'
	ei

loop:	exx			; a random byte in A: LFSR in HL', mixed with R
	add	hl,hl
	jr	nc,.l1
	ld	a,l
	xor	#2D
	ld	l,a
.l1:	ld	a,r
	xor	l
	ld	b,a
	exx
	ex	af,af'
	add	a,c
	ld	c,a
	ex	af,af'
	ld	l,a		; HL = DATA + random
	and	#1F
	or	high DATA
	ld	h,a

	ld	(hl),e
	bit	5,(hl)		; flags 3 / 5 from WZ
	push	af
	pop	de
	ld	(ix+3),d
	ld	(iy-2),e
	push	hl
	ex	(sp),ix
	pop	hl
	ld	de,#BE00
	ld	bc,8
	ldir
	dec	hl
	ld	b,3
.l2:	rlc	(hl)
	djnz	.l2
	ld	a,(ix+1)
	add	a,(iy+1)
	ld	(iy+4),a
	set	2,(ix+2)
	res	1,(iy+3)
	bit	7,(ix+5)
	push	af
	pop	bc
	ld	(OUT+2),bc
	ld	a,r
	ld	(OUT),a
	rld
	neg
	daa
	cpl
	scf
	ccf
	rla
	push	af
	pop	bc
	ld	(OUT+4),bc
	ld	bc,#7FFE
	in	d,(c)
	out	(c),d
	in	a,(#FE)
	out	(#FE),a
	ld	(OUT+6),de
	ld	(OUT+8),sp
	exx
	ld	(OUT+10),hl
	ld	(OUT+12),de
	exx
	ex	af,af'
	push	af
	ex	af,af'
	pop	bc
	ld	(OUT+14),bc
	ex	de,hl
	ld	(OUT+16),hl

	ld	a,r		; sometimes HALT (interrupts are on here)
	and	#1F
	jr	nz,.nohalt
	halt
.nohalt:
	ld	a,r		; sometimes a DI window
	and	#07
	jr	nz,.nodi
	di
	ld	a,i		; P = IFF2 = 0
	push	af
	pop	bc
	ld	(OUT+18),bc
	ld	b,20
.l3:	djnz	.l3
	ei
.nodi:	ld	a,i		; P = IFF2
	push	af
	pop	bc
	ld	(OUT+20),bc
	jp	loop

isr:	push	af
	push	hl
	ld	hl,(CNT)
	inc	hl
	ld	(CNT),hl
	ld	a,l
	and	4
	jr	z,.i2
	im	1
	jr	.i3
.i2:	im	2
.i3:	ld	a,r
	ld	(CNT+2),a
	pop	hl
	pop	af
	ei
	reti

	org	#9090		; IM 2
	jp	isr

	savebin	"work/ctx_test.bin",0,65536
