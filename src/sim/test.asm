; test.asm: a quick test ROM for sim/run_sim.sh test (in place of the 128 ROM at #100000).
; Fills the screen of page 5 with a known pattern: bitmap byte = L xor H at #4000..#57FF, attribute = L and #7F
; at #5800..#5AFF (no FLASH); red border. Then the paging of 7FFD: #FFFF of every page 0..7 gets #A0 + page, read
; back; a wrong page sets #5AFF to #FF (the pattern has #7F there). Blue border at the end.
; 512 KB: pages 0..31, 7FFD = page bits 2..0 + bits 4, 3 in D7, D6.
; tools/frame2png.py --test checks the screen against the pattern.
;
;	sjasmplus sim/test.asm --raw=sim/work/test.bin

	org #0000
	di
	ld sp,#BFFF
	ld a,2
	out (#FE),a

	; bitmap
	ld hl,#4000
.bmp:
	ld a,l
	xor h
	ld (hl),a
	inc hl
	ld a,h
	cp #58
	jr nz,.bmp
	; attributes
.att:
	ld a,l
	and #7F
	ld (hl),a
	inc hl
	ld a,h
	cp #5B
	jr nz,.att

	; the pages at #C000: #FFFF of page n = #A0 + n (outside the screen of page 5), written 31..0, read back
	ld e,31
.wr:
	call page
	ld a,e
	add a,#A0
	ld (#FFFF),a
	dec e
	jp p,.wr
	ld e,31
.rd:
	call page
	ld a,(#FFFF)
	sub #A0
	cp e
	jr nz,.bad
	dec e
	jp p,.rd
	jr .done			; 7FFD = 0 again (the last OUT): page 0, screen 5, ROM 0
.bad:
	ld a,#FF		; a wrong page: #5AFF = #FF (the pattern has #7F there)
	ld (#5AFF),a
.done:
	ld a,1
	out (#FE),a		; blue border: finished
.end:
	jr .end

; page E (0..31) at #C000: OUT (#7FFD), (E and 7) or (E and #18) << 3
page:
	ld a,e
	and #18
	add a,a
	add a,a
	add a,a
	ld d,a
	ld a,e
	and 7
	or d
	ld bc,#7FFD
	out (c),a
	ret
