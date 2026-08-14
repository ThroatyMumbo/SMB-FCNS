; cpu2_drv.s — the CPU2 mailbox driver.  Its equates come from link.s.
;
; The two directions do not share a handshake rule.  Sending, CPU2 mirrors the
; card's $40D3 b7 and waits for the card to flip it, so the card writes a chunk
; only once b7 MATCHES its own; receiving, CPU2 writes the bytes and toggles b7
; after, so the card waits for b7 to DIFFER.  Waiting for DIFFER on the send
; side reads a stale value if the card misses a few-instruction window — one
; NMI is enough — and CPU2 then times out and soft-resets, which latches
; $0053 != $CF and kills the inbound mailbox until the next power cycle.

; cpu2_send — card -> CPU2.  Waits for CPU2's $40D3 b7 to MATCH the card's.
.proc cpu2_send
    lda #$80
    sta TX_STATUS
    lda #TIMEOUT_OUTER
    sta DRV_TIMEOUT
@wait_entry:
    ldy #$00
@inner_entry:
    bit REG_40D3
    bvc @entry_busy
    bmi @entry_ready
@entry_busy:
    dey
    bne @inner_entry
    dec DRV_TIMEOUT
    bne @wait_entry
    lda REG_40D3
    sta ZP_40D3_FAIL
    lda #$F2
    sta TX_STATUS
    rts
@entry_ready:
    lda #$7F
    sta REG_40D3
    bit REG_40D3
    bvc @send_fail_F3
    bpl @send_fail_F3
    lda #$3F
    sta REG_40D3
    lda #TIMEOUT_OUTER
    sta DRV_TIMEOUT
@wait_data_ack:
    ldy #$00
@inner_data_ack:
    bit REG_40D3
    bpl @do_chunk0
    dey
    bne @inner_data_ack
    dec DRV_TIMEOUT
    bne @wait_data_ack
    lda REG_40D3
    sta ZP_40D3_FAIL
    lda #$F4
    sta TX_STATUS
    lda #$FF                    ; $3F left held would strand CPU2 in $FC26
    sta REG_40D3
    rts
@send_fail_F3:
    lda #$FF
    sta REG_40D3
    lda #$F3
    sta TX_STATUS
    rts
@do_chunk0:
    lda TX_CMD
    sta $40D0
    lda TX_COUNT
    sta $40D1
    lda TX_XX
    sta $40D2
    lda #$BF
    sta REG_40D3
    sta ZP_HSHAKE
    lda TX_COUNT
    beq @release
    lda #$00
    sta DRV_OFFSET
@payload_next:
    lda #TIMEOUT_OUTER
    sta DRV_TIMEOUT
@wait_payload_ack:
    ldy #$00
@inner_payload_ack:
    lda ZP_HSHAKE
    and #$80
    sta DRV_CHUNK
    lda REG_40D3
    and #$80
    cmp DRV_CHUNK
    beq @do_payload             ; MATCH, not differ — see the header comment
    dey
    bne @inner_payload_ack
    dec DRV_TIMEOUT
    bne @wait_payload_ack
    lda REG_40D3
    sta ZP_40D3_FAIL
    lda #$F5
    sta TX_STATUS
    lda #$FF                    ; release the mailbox: leaving it at $BF is
    sta REG_40D3                ; what turns our timeout into CPU2's reason $02
    rts
@do_payload:
    ldx DRV_OFFSET
    lda TX_PAYLOAD,x
    sta $40D0
    inx
    cpx TX_COUNT
    bcs @short_1
    lda TX_PAYLOAD,x
    sta $40D1
    inx
    cpx TX_COUNT
    bcs @short_2
    lda TX_PAYLOAD,x
    sta $40D2
    inx
    jmp @payload_done
@short_1:
    sta $40D1
    sta $40D2
    jmp @payload_done
@short_2:
    sta $40D2
    inx
@payload_done:
    stx DRV_OFFSET
    lda ZP_HSHAKE
    eor #$80
    sta ZP_HSHAKE
    sta REG_40D3
    lda DRV_OFFSET
    cmp TX_COUNT
    bcc @payload_next
@release:
    ; Let CPU2 mirror the last chunk before letting go: storing $FF straight
    ; away leaves it ~14 cycles to notice, against an ~11-cycle sampling loop.
    ; TX_COUNT = 0 arrives here already matching, and falls through.
    lda #TIMEOUT_OUTER
    sta DRV_TIMEOUT
@wait_release:
    ldy #$00
@inner_release:
    lda ZP_HSHAKE
    and #$80
    sta DRV_CHUNK
    lda REG_40D3
    and #$80
    cmp DRV_CHUNK
    beq @do_release
    dey
    bne @inner_release
    dec DRV_TIMEOUT
    bne @wait_release
    lda REG_40D3
    sta ZP_40D3_FAIL
    lda #$F6                    ; CPU2 never mirrored the final chunk
    sta TX_STATUS
    lda #$FF
    sta REG_40D3
    rts
@do_release:
    lda #$FF
    sta REG_40D3
    lda #$00
    sta TX_STATUS
    rts
.endproc

; cpu2_recv — CPU2 -> card.  Waits for CPU2's $40D3 b7 to DIFFER from the
; card's, because here CPU2 writes the data first and toggles after.
.proc cpu2_recv
    lda #$80
    sta RX_STATUS
    bit REG_40D3
    bvs @no_data
    bmi @no_data
    lda #$7F
    sta REG_40D3
    lda #TIMEOUT_OUTER
    sta DRV_TIMEOUT
@wait_c0:
    ldy #$00
@inner_c0:
    bit REG_40D3
    bmi @read_c0
    dey
    bne @inner_c0
    dec DRV_TIMEOUT
    bne @wait_c0
    lda #$E3
    sta RX_STATUS
    lda #$FF                    ; every bailout releases the mailbox; a held
    sta REG_40D3                ; $40D3 is what turns our timeout into a panic
    rts
@no_data:
    lda #$E2
    sta RX_STATUS
    rts
@read_c0:
    lda $40D0
    sta RX_CMD
    lda $40D1
    sta RX_COUNT
    lda $40D2
    sta RX_XX
    lda #$FF
    sta REG_40D3
    sta ZP_HSHAKE
    lda RX_COUNT
    beq @finalize
    lda #$00
    sta DRV_OFFSET
@recv_next:
    lda #TIMEOUT_OUTER
    sta DRV_TIMEOUT
@wait_recv_ack:
    ldy #$00
@inner_recv_ack:
    lda ZP_HSHAKE
    and #$80
    sta DRV_CHUNK
    lda REG_40D3
    and #$80
    cmp DRV_CHUNK
    bne @do_recv
    dey
    bne @inner_recv_ack
    dec DRV_TIMEOUT
    bne @wait_recv_ack
    lda #$E4
    sta RX_STATUS
    lda #$FF
    sta REG_40D3
    rts
@do_recv:
    ldx DRV_OFFSET
    lda $40D0
    sta RX_PAYLOAD,x
    inx
    cpx RX_COUNT
    bcs @recv_chunk_end
    lda $40D1
    sta RX_PAYLOAD,x
    inx
    cpx RX_COUNT
    bcs @recv_chunk_end
    lda $40D2
    sta RX_PAYLOAD,x
    inx
@recv_chunk_end:
    stx DRV_OFFSET
    lda ZP_HSHAKE
    eor #$80
    sta ZP_HSHAKE
    sta REG_40D3
    lda DRV_OFFSET
    cmp RX_COUNT
    bcc @recv_next
@finalize:
    lda #TIMEOUT_OUTER
    sta DRV_TIMEOUT
@wait_fin:
    ldy #$00
@inner_fin:
    bit REG_40D3
    bpl @fin_not_yet
    bvc @fin_not_yet
    jmp @do_fin
@fin_not_yet:
    dey
    bne @inner_fin
    dec DRV_TIMEOUT
    bne @wait_fin
    lda #$E5
    sta RX_STATUS
    lda #$FF
    sta REG_40D3
    rts
@do_fin:
    lda #$FF
    sta REG_40D3
    lda #$00
    sta RX_STATUS
    rts
.endproc
