; display.s — text engine for the screens, which draw in forced blank and
; enable rendering once at the end.  Glyph index == ASCII, so print_char is a
; store to $2007.  Zero page $08-$0F: cursor address, string pointer, scratch.

PPU_CTRL      = $2000
PPU_MASK      = $2001
PPU_STATUS    = $2002
PPU_SCROLL    = $2005
PPU_ADDR      = $2006
PPU_DATA      = $2007

NAMETABLE_HI  = $20      ; high byte of $2000 (nametable 0)
PATTERN_HI    = $00      ; high byte of $0000 (CHR pattern table 0)
PALETTE_HI    = $3F      ; high byte of $3F00

ZP_CURSOR_HI  = $08
ZP_CURSOR_LO  = $09
ZP_STR_PTR_LO = $0A
ZP_STR_PTR_HI = $0B
ZP_TMP_A      = $0C
ZP_TMP_B      = $0D
ZP_TMP_C      = $0E
ZP_TMP_D      = $0F

; wait_vblank — block until the PPU enters VBlank; clears the flag on entry.
.proc wait_vblank
    bit PPU_STATUS              ; clear pending flag
:   bit PPU_STATUS
    bpl :-                      ; loop until D7 set
    rts
.endproc

; reset_scroll — t to (0,0).  Without it a $2006 batch leaves the last address
; written as the scroll origin, and the screen wraps around it.
.proc reset_scroll
    bit PPU_STATUS              ; reset write latch
    lda #$00
    sta PPU_SCROLL              ; X scroll = 0
    sta PPU_SCROLL              ; Y scroll = 0
    rts
.endproc

; enable_rendering — BG on, leftmost 8px masked.  Call in VBlank.
.proc enable_rendering
    lda #$00
    sta PPU_CTRL                ; nametable 0, NMI off
    jsr reset_scroll
    lda #$08
    sta PPU_MASK
    rts
.endproc

; ppu_set_addr — PPU_ADDR = (X<<8 | Y).
.proc ppu_set_addr
    bit PPU_STATUS              ; reset $2006 latch
    stx PPU_ADDR
    sty PPU_ADDR
    rts
.endproc

; ppu_clear_palette — $3F00-$3F1F to black, so leftover state cannot bleed.
.proc ppu_clear_palette
    ldx #PALETTE_HI
    ldy #$00
    jsr ppu_set_addr
    lda #$0F                    ; black
    ldx #$20
:   sta PPU_DATA
    dex
    bne :-
    rts
.endproc

; ppu_init_palette — bg black, fg white, accent gray.
.proc ppu_init_palette
    ldx #PALETTE_HI
    ldy #$00
    jsr ppu_set_addr
    lda #$0F                    ; $3F00 universal background = black
    sta PPU_DATA
    lda #$30                    ; $3F01 = white
    sta PPU_DATA
    lda #$10                    ; $3F02 = light gray
    sta PPU_DATA
    lda #$00                    ; $3F03 = dark gray
    sta PPU_DATA
    rts
.endproc

; upload_font — font_data's 96 tiles into CHR-RAM at $0200, so tile $20-$7F is
; ASCII $20-$7F.  smbfcns.s emits it beside this code, from lib/font.chr.
.proc upload_font
    ; Target = $0200 (= tile $20 * 16)
    ldx #PATTERN_HI
    ldy #$00
    bit PPU_STATUS
    stx PPU_ADDR
    lda #$00
    sta PPU_ADDR
    ; Skip the first $200 bytes (tiles 0-31) by writing zeros
    ldx #$02                    ; 2 pages = 512 bytes
    ldy #$00
    lda #$00
@skip:
    sta PPU_DATA
    iny
    bne @skip
    dex
    bne @skip
    ; Now upload 1536 bytes = 6 pages from font_data
    lda #<font_data
    sta ZP_STR_PTR_LO
    lda #>font_data
    sta ZP_STR_PTR_HI
    ldx #$06                    ; 6 pages
    ldy #$00
@page:
    lda (ZP_STR_PTR_LO),y
    sta PPU_DATA
    iny
    bne @page
    inc ZP_STR_PTR_HI
    dex
    bne @page
    rts
.endproc

; clear_nametable — $2000-$23BF to space, the attribute table to 0.
.proc clear_nametable
    ldx #NAMETABLE_HI
    ldy #$00
    jsr ppu_set_addr
    lda #$20                    ; space glyph
    ldx #$04                    ; 4 pages, but only first 3 + 0xC0 = 0x3C0
@fill:
    sta PPU_DATA
    iny
    bne @fill
    dex
    cpx #$01
    bne @check_done
    ; on the last page (offset $300-$3FF), switch to attribute writes
    ; after $C0 bytes of nametable
    lda #$20
    ldy #$00
@last_nt:
    sta PPU_DATA
    iny
    cpy #$C0
    bne @last_nt
    ; attributes
    lda #$00
@attr:
    sta PPU_DATA
    iny
    bne @attr
    rts
@check_done:
    cpx #$00
    bne @fill
    rts
.endproc

; set_cursor — X = column 0..31, Y = row 0..29; leaves the address it wrote to
; $2006 in ZP_CURSOR_HI/LO.  ZP_TMP_A is its scratch.
.proc set_cursor
    ; result = $2000 + Y*32 + X
    ; high = $20 + (Y >> 3)
    ; low  = (Y << 5) | X     (carry into high already handled by addition)
    tya
    lsr a
    lsr a
    lsr a                        ; Y/8
    clc
    adc #NAMETABLE_HI
    sta ZP_CURSOR_HI
    tya
    asl a
    asl a
    asl a
    asl a
    asl a                        ; Y*32, with overflow already accumulated in high
    sta ZP_TMP_A
    txa
    clc
    adc ZP_TMP_A
    sta ZP_CURSOR_LO
    bcc :+
    inc ZP_CURSOR_HI
:   bit PPU_STATUS
    lda ZP_CURSOR_HI
    sta PPU_ADDR
    lda ZP_CURSOR_LO
    sta PPU_ADDR
    rts
.endproc

; print_char — A to PPU_DATA, whose auto-increment advances the address.
.proc print_char
    sta PPU_DATA
    rts
.endproc

; print_string — the NUL-terminated string at (ZP_STR_PTR_LO/HI).
.proc print_string
    ldy #$00
@loop:
    lda (ZP_STR_PTR_LO),y
    beq @done
    sta PPU_DATA
    iny
    bne @loop
@done:
    rts
.endproc

; print_string_padded — the same, in a field A wide, space-padded.
.proc print_string_padded
    sta ZP_TMP_A                ; field width
    ldy #$00
@loop:
    cpy ZP_TMP_A
    beq @done
    lda (ZP_STR_PTR_LO),y
    beq @pad
    sta PPU_DATA
    iny
    jmp @loop
@pad:
    lda #' '
:   cpy ZP_TMP_A
    beq @done
    sta PPU_DATA
    iny
    bne :-
@done:
    rts
.endproc

; print_hex8 — A as two uppercase hex digits.
.proc print_hex8
    pha
    lsr a
    lsr a
    lsr a
    lsr a
    tax
    lda hex_chars,x
    sta PPU_DATA
    pla
    and #$0F
    tax
    lda hex_chars,x
    sta PPU_DATA
    rts
.endproc

hex_chars:
    .byte "0123456789ABCDEF"
