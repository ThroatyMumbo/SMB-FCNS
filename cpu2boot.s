; cpu2boot.s — CPU2's bring-up, and the mailbox helpers the screens share.
;
; The bring-up runs from boot.s rather than from a screen: it needs no PPU and
; no keypad, and boot.s owns the machine outright, which is the one place a
; mailbox transaction cannot be interrupted.  Its three statuses land in
; LK_BOOT, at $7E19.

.segment "BOOT"
.reloc

ZP_T_LO   = $1D                 ; a screen's frame timer
ZP_T_HI   = $1E
ZP_CMD    = $24
ZP_CNT    = $25
ZP_TRIES  = $29                 ; the bring-up's own; the timer is not live yet

; Attempts, not frames: a failed cpu2_send spends the driver's whole $40 x 256
; timeout, ~92 ms, so twenty of them is about two seconds of CPU2 STARTING.
ID_TRIES  = 20

; $03 identify until CPU2 answers it, then the $7D patch and $69's seeds.  The
; first failure stops the sequence and leaves its status in LK_BOOT for the
; screen to show.
.proc fcns_bringup
    lda #ID_TRIES
    sta ZP_TRIES
@id:
    lda #$03
    ldx #$00
    jsr send_drained
    lda TX_STATUS
    sta LK_BOOT+0
    beq @patch
    dec ZP_TRIES
    bne @id
    rts

@patch:
    lda #<patch_7d
    ldy #>patch_7d
    ldx #41
    jsr fcns_payload
    lda #$7D
    ldx #41
    jsr send_drained
    lda TX_STATUS
    sta LK_BOOT+1
    bne @out

    lda #<coef_69
    ldy #>coef_69
    ldx #10
    jsr fcns_payload
    lda #$69
    ldx #10
    jsr send_drained
    lda TX_STATUS
    sta LK_BOOT+2
@out:
    rts
.endproc

; Carry clear when all three sends succeeded.
.proc bringup_ok
    lda LK_BOOT+0
    ora LK_BOOT+1
    ora LK_BOOT+2
    beq @ok
    sec
    rts
@ok:
    clc
    rts
.endproc

; The status that stopped the bring-up, in A.  The sequence stops at its first
; failure, so the first non-zero byte is the one worth showing.
.proc bringup_code
    lda LK_BOOT+0
    bne @out
    lda LK_BOOT+1
    bne @out
    lda LK_BOOT+2
@out:
    rts
.endproc

; Empty the ring, bounded by its 13 slots.  Nothing here reads what comes back;
; the point is that the ring is the card's to empty.
.proc drain
    ldx #13
@d: jsr cpu2_recv
    lda RX_STATUS
    bne @done                   ; $E2 = empty, the normal exit
    dex
    bne @d
@done:
    rts
.endproc

; A = command, X = count.  CPU2 holds the mailbox for as long as it has a
; response the card has not taken, so a send that has not drained first fails
; with $F2 — which is what a one-message-per-frame sequence provokes and a
; back-to-back one does not.
.proc send_drained
    sta ZP_CMD
    stx ZP_CNT
    jsr drain
    lda ZP_CMD
    ldx ZP_CNT
    jmp link_send
.endproc

; TX_STATUS in A.  Carry clear = try the same state again next frame: $F2 means
; CPU2 raised a response between our drain and our send, which is a race, not a
; failure.  Anything else, or a budget spent, is fatal.
.proc send_retry
    cmp #$F2
    bne @fatal
    jmp tick_timer
@fatal:
    sec
    rts
.endproc

; A = low, X = high of a frame count.
.proc set_timer
    sta ZP_T_LO
    stx ZP_T_HI
    rts
.endproc

; Carry set when the timer has run out.
.proc tick_timer
    lda ZP_T_LO
    ora ZP_T_HI
    beq @out
    lda ZP_T_LO
    bne :+
    dec ZP_T_HI
:   dec ZP_T_LO
    clc
    rts
@out:
    sec
    rts
.endproc
