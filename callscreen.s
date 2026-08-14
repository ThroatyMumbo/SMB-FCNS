; callscreen.s — the connect screen SMB's title screen leads to, and the
; HVC-051 keypad it reads.
;
; link.s's takeover calls it with prg = 0 and the machine already ours, and
; resets SMB when it returns — so it may trash zero page and SMB's RAM freely,
; and anything meant to survive goes in card SRAM.
;
; It draws in SMB's own tiles, and three things follow that none of display.s's
; text routines survive: the background pattern table is 1, the blank tile is
; $24, and SMB's '0' is tile $00, so a NUL-terminated string ends at a digit.
;
; The background is built from SMB's metatiles, one per attribute quadrant, so
; an attribute clash is unrepresentable.  Scene and palettes come from its LFSR.

; A scope, for the same reason display.s has one: SMB has already defined most
; of this vocabulary.
.scope cs
.segment "BOOT"
.reloc

JOY1      = $4016
PPU_CTRL  = $2000
PPU_MASK  = $2001
PPU_DATA  = $2007
REG_40AC  = $40AC

; The keypad's.
ZP_D0     = $10                 ; 3 bytes, D0 lines
ZP_D1     = $13                 ; 3 bytes, D1
ZP_HELD   = $16                 ; 3 bytes, merged
ZP_PAD    = $19                 ; clocks 0-7: EXECUTE, INDEX, prev, next, D-pad
ZP_NEW    = $1A                 ; this frame's presses
ZP_PREV   = $1B
ZP_ENDPRV = $2B                 ; clocks 16-23; END CALL is the only one used
ZP_ENDNEW = $2C

; The screen's own.  It runs after SMB has booted, so every one of these is
; live SMB state — which the cold boot on the way out puts back.
SC_STATE  = $2D
SC_TRIES  = $2E
SC_CODE   = $2F
SC_HAS    = $30                 ; ...and whether there is one to show
SC_MSG    = $31                 ; 2 bytes
SC_SIDE   = $33
SC_STR    = $34                 ; 2 bytes
SC_EXPECT = $36                 ; $80 dialing, $82 answering
SC_BACK   = $37                 ; the state a retry re-enters
SC_THEME  = $38                 ; 0 day, 1 night, 2 underground
SC_SEL    = $39                 ; the menu cursor: 0 dial, 1 answer
SC_CURD   = $3A                 ; ...and whether it has moved since it was drawn
SC_MAP    = $3B                 ; 2 bytes, the scene walker
SC_MAP2   = $3D                 ; 2 bytes, one metatile row below it
SC_ODD    = $3F                 ; which half of a metatile row is being drawn
SC_ROW    = $40
SC_TMP    = $41
SC_ANIM   = $42                 ; the screen's own frame counter
SC_ROT    = $43                 ; ...and how far the block/coin cycle has run
SC_EY     = $45                 ; the far end's y, counting out of the pipe
SC_OY     = $46                 ; oam_put's three arguments
SC_OX     = $47
SC_OA     = $48

PAD_EXEC  = $80                 ; 実行, the A button
PAD_INDEX = $40                 ; 目次, the B button
PAD_SEL   = $20                 ; ◀ 前ページ, which is SELECT — HVC-051_KEYMAP.md
PAD_UP    = $08                 ; D-pad, clocks 4 and 5
PAD_DOWN  = $04
KEY_END   = $01                 ; 通信終了, clock 23 of ZP_HELD+0

SC_CHOOSE = 0
SC_DIAL   = 1
SC_ANSWER = 2
SC_ARM    = 3
SC_WAIT   = 4
SC_UP     = 5
SC_FAIL   = 6
SC_DONE   = 7

RETRIES   = 3                   ; ours, not the cards': SMC redials only when a
                                ; human presses EXECUTE again
DIAL_WAIT = 3600                ; frames to wait for the $80, ~60 s
ANS_WAIT  = 3900                ; ...and for the $82, deliberately longer than
                                ; CPU2's own ring wait so its report wins
UP_HOLD   = 180                 ; frames CONNECTED stays up before SMB starts,
                                ; long enough to watch the far end climb out

; $02's ring-wait timeout is in 20-second units.  Two cadence-validated rings is
; the case proven on hardware (captures/probe/ans12); >= $80 would answer
; immediately and could only be armed after the far end had already dialed.
ANS_TMO   = $03
ANS_RINGS = $02

ROW_STATUS = 19                 ; between the two players, a rim above the bush
COL_LEFT   = 6
FIELD_W    = 20                 ; ...and centered on the screen
ROW_TITLE  = 5
COL_TITLE  = 9                  ; "ON-LINE MATCH", centered
ROW_OPT1   = 8
ROW_OPT2   = 10
COL_OPT    = 8
COL_CUR    = 6
TILE_CUR   = $CE                ; SMB's own mushroom selector, smb.asm:1042

OAM        = $0200              ; SMB's sprite page; its RAM is ours until reset
NEAR_X     = 40                 ; centered on the left pipe's two metatiles, and
FAR_X      = 200                ; ...on the right one's
STAND_Y    = 143                ; feet on a pipe rim, tile row 20
HIDE_Y     = 175                ; a rim lower: inside the shaft, behind it

.proc fcns_call_screen
    jsr scr_theme               ; before set_cursor, which owns $08-$09
    jsr scr_init
    jsr mus::init
    lda #$00
    sta SC_CODE
    sta SC_HAS
    sta SC_SIDE
    sta SC_SEL
    sta ZP_PREV
    sta ZP_ENDPRV
    lda #$01
    sta SC_CURD
    lda #RETRIES
    sta SC_TRIES
    lda #SC_CHOOSE
    sta SC_STATE
    lda #<sc_m_ready
    ldx #>sc_m_ready
    jsr sc_set_msg
    ; boot.s ran the bring-up long before this, and with no screen in front of
    ; it its three statuses have had nowhere to go.  This is that nowhere.
    jsr bringup_ok
    bcc @loop
    lda #<sc_m_nocpu2
    ldx #>sc_m_nocpu2
    jsr sc_set_msg
    jsr bringup_code
    jsr sc_show
    lda #SC_FAIL
    sta SC_STATE
@loop:
    jsr scr_frame
    jsr key_read
    jsr sc_step
    jsr oam_build               ; outside vblank; scr_frame DMAs what it leaves
    jsr mus::tick
    lda SC_STATE
    cmp #SC_DONE
    bne @loop

    jsr mus::silence            ; SMB's own reset re-inits the APU, but not
    jsr scr_sync                ; before a note has hung over the title screen
    lda #$00                    ; ...and rendering off, or two frames of this
    sta PPU_MASK                ; screen bleed into SMB's
    sta PPU_CTRL                ; ...and the NMI off, before bank 3's vector is
    rts                         ; the live one again
.endproc

; ---------------------------------------------------------------------------
; the screen, in SMB's tiles
; ---------------------------------------------------------------------------
.proc scr_init
    jsr scr_palette
    jsr scr_scene
    jsr scr_attrs
    jsr oam_init

    ldx #COL_TITLE
    ldy #ROW_TITLE
    jsr disp::set_cursor
    lda #<sc_banner
    ldx #>sc_banner
    jsr scr_str

    ldx #COL_OPT
    ldy #ROW_OPT1
    jsr disp::set_cursor
    lda #<sc_k_dial
    ldx #>sc_k_dial
    jsr scr_str

    ldx #COL_OPT
    ldy #ROW_OPT2
    jsr disp::set_cursor
    lda #<sc_k_ans
    ldx #>sc_k_ans
    jsr scr_str

    lda #$90                    ; SMB's background tiles live at $1000, and the
    sta PPU_CTRL                ; NMI is this screen's clock — see fcns_nmi
    jsr disp::reset_scroll
    lda #$1E                    ; background and sprites on, no left-column clip
    sta PPU_MASK
    rts
.endproc

; SMB's LFSR and frame counter, both churning every frame the title screen ran,
; so the theme is the moment the player pressed Start.  smb.asm:776-791.
.proc scr_theme
    lda $07A7
    eor $09
@mod:
    sec
    sbc #3
    bcs @mod
    adc #3
    sta SC_THEME
    rts
.endproc

; One frame: vblank, the watchdog, the status line, scroll.  Everything else in
; this file runs outside vblank and may take as long as it takes.
; One pass a frame, and mus::tick rides on it, so this is also the tune's tempo.
; Waiting on fcns_nmi's count rather than on $2002 is what keeps it exact: the
; flag can be read out from under the PPU, and the NMI cannot.
.proc scr_sync
    lda ZP_FRAME
:   cmp ZP_FRAME
    beq :-
    rts
.endproc

.proc scr_frame
    jsr scr_sync
    bit REG_40AC                ; link.s's thunk is not the one running here

    lda #$00
    sta $2003
    lda #>OAM
    sta $4014

    jsr scr_rotate
    jsr scr_status
    lda SC_CURD
    beq @out
    lda #$00
    sta SC_CURD
    ldx #COL_CUR
    ldy #ROW_OPT1
    jsr disp::set_cursor
    ldx #$00
    jsr scr_cursor
    ldx #COL_CUR
    ldy #ROW_OPT2
    jsr disp::set_cursor
    ldx #$01
    jsr scr_cursor
@out:
    jmp disp::reset_scroll
.endproc

; SMB's own block and coin shimmer, and the whole of it: the two metatiles are
; on background palette 3, and SMB cycles that palette's color 1 through six
; entries every eighth frame.  smb.asm:1929.
.proc scr_rotate
    lda SC_ANIM
    and #$07
    bne @out
    ldx #$3F
    ldy #$0D
    jsr disp::ppu_set_addr
    ldy SC_ROT
    lda pal_rot,y
    sta PPU_DATA
    iny
    cpy #pal_rot_len
    bcc :+
    ldy #$00
:   sty SC_ROT
@out:
    rts
.endproc

; The mushroom on option X, SMB's blank on the other.
.proc scr_cursor
    txa
    cmp SC_SEL
    beq @on
    lda #$24
    bne @put
@on:
    lda #TILE_CUR
@put:
    sta PPU_DATA
    rts
.endproc

; SC_MAP and SC_MAP2 walk the theme's map one metatile row apart.
.proc scene_ptr
    lda SC_THEME
    cmp #2
    bcc @over
    lda #<scene_under
    ldx #>scene_under
    jmp @set
@over:
    lda #<scene_over
    ldx #>scene_over
@set:
    sta SC_MAP
    stx SC_MAP+1
    clc
    adc #16
    sta SC_MAP2
    txa
    adc #$00
    sta SC_MAP2+1
    rts
.endproc

; 15 metatile rows into 960 tiles.  A metatile is stored TL, BL, TR, BR, so one
; pass over the row emits its top halves and the next its bottoms.
.proc scr_scene
    jsr scene_ptr
    ldx #$20
    ldy #$00
    jsr disp::ppu_set_addr
    lda #15
    sta SC_ROW
@mrow:
    lda #$00
    sta SC_ODD
@half:
    ldy #$00
@col:
    lda (SC_MAP),y
    asl a
    asl a
    clc
    adc SC_ODD
    tax
    lda mt_tiles+0,x
    sta PPU_DATA
    lda mt_tiles+2,x
    sta PPU_DATA
    iny
    cpy #16
    bne @col
    lda SC_ODD
    eor #$01
    sta SC_ODD
    bne @half
    lda SC_MAP
    clc
    adc #16
    sta SC_MAP
    bcc :+
    inc SC_MAP+1
:   dec SC_ROW
    bne @mrow
    rts
.endproc

; 64 attribute bytes, each four metatiles' own palettes packed BR, BL, TR, TL.
; Row 7 reads the map's sixteenth row, which is why the maps carry one more row
; than the screen shows.
.proc scr_attrs
    jsr scene_ptr
    ldx #$23
    ldy #$C0
    jsr disp::ppu_set_addr
    lda #8
    sta SC_ROW
@arow:
    ldy #$00
@acol:
    iny
    lda (SC_MAP2),y
    tax
    lda mt_pal,x
    sta SC_TMP
    dey
    lda (SC_MAP2),y
    tax
    lda mt_pal,x
    asl SC_TMP
    asl SC_TMP
    ora SC_TMP
    sta SC_TMP
    iny
    lda (SC_MAP),y
    tax
    lda mt_pal,x
    asl SC_TMP
    asl SC_TMP
    ora SC_TMP
    sta SC_TMP
    dey
    lda (SC_MAP),y
    tax
    lda mt_pal,x
    asl SC_TMP
    asl SC_TMP
    ora SC_TMP
    sta PPU_DATA
    iny
    iny
    cpy #16
    bne @acol
    lda SC_MAP
    clc
    adc #32
    sta SC_MAP
    bcc :+
    inc SC_MAP+1
:   lda SC_MAP2
    clc
    adc #32
    sta SC_MAP2
    bcc :+
    inc SC_MAP2+1
:   dec SC_ROW
    bne @arow
    rts
.endproc

; The theme's sixteen background entries, then the two players' sprite rows —
; which are SMB's own and do not vary by area.
.proc scr_palette
    jsr disp::ppu_clear_palette
    lda SC_THEME
    asl a
    asl a
    asl a
    asl a
    sta SC_TMP
    ldx #$3F
    ldy #$00
    jsr disp::ppu_set_addr
    ldx SC_TMP
    ldy #16
:   lda pal_bg,x
    sta PPU_DATA
    inx
    dey
    bne :-
    ldx #$00
    ldy #8
:   lda pal_spr,x
    sta PPU_DATA
    inx
    dey
    bne :-

    ldx #$3F                    ; $3F10 is $3F00, so the sprite rows just wrote
    ldy #$00                    ; over the backdrop.  Put the sky back.
    jsr disp::ppu_set_addr
    ldx SC_TMP
    lda pal_bg,x
    sta PPU_DATA
    rts
.endproc

; A = low, X = high of an $FF-terminated run of SMB tiles.  Returns Y = the
; count, which is what lets scr_field pad without measuring twice.
.proc scr_str
    sta SC_STR
    stx SC_STR+1
    ldy #$00
@l: lda (SC_STR),y
    cmp #$FF
    beq @out
    sta PPU_DATA
    iny
    bne @l
@out:
    rts
.endproc

; SC_TMP = the tiles the status line needs, its code included.
.proc scr_width
    lda SC_MSG
    sta SC_STR
    lda SC_MSG+1
    sta SC_STR+1
    ldy #$00
:   lda (SC_STR),y
    cmp #$FF
    beq :+
    iny
    bne :-
:   lda SC_HAS
    beq :+
    iny
    iny
    iny                         ; a space and two hex digits
:   sty SC_TMP
    rts
.endproc

; The status line, centered in the band between the two pipes.  All FIELD_W
; tiles are written every frame, so a shorter message erases a longer one.
.proc scr_status
    jsr scr_width
    lda #FIELD_W
    sec
    sbc SC_TMP
    lsr a
    sta SC_ROW                  ; the leading blanks
    ldx #COL_LEFT
    ldy #ROW_STATUS
    jsr disp::set_cursor
    ldy SC_ROW
    beq @text
    lda #$24
:   sta PPU_DATA
    dey
    bne :-
@text:
    lda SC_MSG
    ldx SC_MSG+1
    jsr scr_str
    lda SC_HAS
    beq @pad
    lda #$24
    sta PPU_DATA
    lda SC_CODE
    jsr scr_hex
@pad:
    lda SC_ROW
    clc
    adc SC_TMP
    tay
    lda #$24
:   cpy #FIELD_W
    bcs @out
    sta PPU_DATA
    iny
    bne :-
@out:
    rts
.endproc

; A as two tiles.  SMB's digits are tiles $00-$09 and its letters run from $0A,
; so the nibble IS the tile and hex needs no table at all.
.proc scr_hex
    pha
    lsr a
    lsr a
    lsr a
    lsr a
    sta PPU_DATA
    pla
    and #$0F
    sta PPU_DATA
    rts
.endproc

; ---------------------------------------------------------------------------
; the two players, in SMB's own small-player tiles.  Luigi is Mario with a
; different palette (smb.asm:1406-1407), so the pair costs one OAM bit.
; ---------------------------------------------------------------------------
.proc oam_init
    lda #$F8
    ldx #$00
:   sta OAM,x
    inx
    bne :-
    lda #$00
    sta SC_ANIM
    sta SC_ROT
    lda #HIDE_Y
    sta SC_EY
    rts
.endproc

; You stand on the near pipe, facing the far one; the far end waits inside it,
; facing back.  Which of the two you are follows the menu, so the sprite
; changes as the cursor moves.
.proc oam_build
    inc SC_ANIM
    lda #NEAR_X
    sta SC_OX
    lda #STAND_Y
    sta SC_OY
    lda SC_SEL
    sta SC_OA
    ldx #$00
    jsr oam_put

    lda SC_EY
    sta SC_OY
    lda #FAR_X
    sta SC_OX
    lda SC_SEL
    eor #$01
    ora #$60                    ; facing back, and behind the pipe he is in
    sta SC_OA
    ldx #16
    jmp oam_put
.endproc

; Four sprites at OAM byte X, from SC_OY/SC_OX/SC_OA.
.proc oam_put
    lda SC_OY
    sta OAM+0,x
    sta OAM+4,x
    clc
    adc #8
    sta OAM+8,x
    sta OAM+12,x
    lda SC_OX
    sta OAM+3,x
    sta OAM+11,x
    clc
    adc #8
    sta OAM+7,x
    sta OAM+15,x

    lda SC_OA
    and #$40
    bne @flip
    lda gfx_stand+0
    sta OAM+1,x
    lda gfx_stand+1
    sta OAM+5,x
    lda gfx_stand+2
    sta OAM+9,x
    lda gfx_stand+3
    sta OAM+13,x
    lda SC_OA
    sta OAM+2,x
    sta OAM+6,x
    sta OAM+10,x
    eor #$40                    ; the bottom pair is one tile drawn twice
    sta OAM+14,x
    rts
@flip:                          ; mirroring a 2-wide sprite swaps its columns
    lda gfx_stand+1
    sta OAM+1,x
    lda gfx_stand+0
    sta OAM+5,x
    lda gfx_stand+3
    sta OAM+9,x
    lda gfx_stand+2
    sta OAM+13,x
    lda SC_OA
    sta OAM+2,x
    sta OAM+6,x
    sta OAM+14,x
    eor #$40                    ; ...so the mirror moves which one of it flips
    sta OAM+10,x
    rts
.endproc

; A = low, X = high of the status string.
.proc sc_set_msg
    sta SC_MSG
    stx SC_MSG+1
    lda #$00
    sta SC_HAS
    rts
.endproc

.proc sc_show
    sta SC_CODE
    lda #$01
    sta SC_HAS
    rts
.endproc

; ---------------------------------------------------------------------------
; the state machine.  One step per frame; a step may block for a whole mailbox
; transaction, which is why it runs after the vblank work rather than in it.
; ---------------------------------------------------------------------------
.proc sc_step
    lda SC_STATE
    asl a
    tax
    lda sc_tbl+0,x
    sta disp::ZP_TMP_C
    lda sc_tbl+1,x
    sta disp::ZP_TMP_D
    jmp (disp::ZP_TMP_C)
.endproc

sc_tbl:
    .word sc_choose, sc_do_dial, sc_answer, sc_arm, sc_wait, sc_up, sc_fail

; Dialing and answering are the same choice as which player this machine owns,
; which is what makes "both machines are player 1" unrepresentable.
.proc sc_choose
    lda ZP_NEW
    and #PAD_SEL                ; SELECT cycles, as it does on SMB's own title
    bne @cycle
    lda ZP_NEW
    and #PAD_UP
    bne @up
    lda ZP_NEW
    and #PAD_DOWN
    bne @down
    lda ZP_NEW
    and #PAD_EXEC
    bne @go
    lda ZP_NEW
    and #PAD_INDEX
    beq @out
    lda #SC_DONE                ; back to the title with LK_MENU still clear,
    sta SC_STATE                ; which is SMB's own one-player game
@out:
    rts
@cycle:
    lda SC_SEL
    eor #$01
    jmp @move
@up:
    lda #$00
    beq @move
@down:
    lda #$01
@move:
    sta SC_SEL
    lda #$01
    sta SC_CURD
    rts
@go:
    lda SC_SEL                  ; whoever dials is player 1
    sta SC_SIDE
    beq @dial
    lda #SC_ANSWER
    sta SC_STATE
    rts
@dial:
    lda #SC_DIAL
    sta SC_STATE
    rts
.endproc

; Command $65, count 2: the line onto the TV speaker, the way JRA-PAT's line
; test does it.  Legal in modes 0, 2 and 5, so it fits both before a call and at
; the connect, and it raises no response to drain.  A failed send costs the
; monitor, not the call, so TX_STATUS is not read.
.proc sc_audio_on
    lda #<aud_on
    ldy #>aud_on
    jmp sc_audio
.endproc

.proc sc_audio_off
    lda #<aud_off
    ldy #>aud_off
    jmp sc_audio
.endproc

.proc sc_audio
    ldx #aud_len
    jsr fcns_payload
    lda #$65
    ldx #aud_len
    jmp send_drained
.endproc

; $60 first: $85 = $00 would leave CPU2 in phase 3's COM wait, and an answering
; card ($85 = $80) by design sends no COM, so both ends carry the same config.
; Then "B1 <number>", and no "$g%": the W and g
; opcodes answer NTT supervision that a homebrew call has no reason to carry.
.proc sc_do_dial
    jsr sc_audio_on
    lda #<cfg_60
    ldy #>cfg_60
    ldx #cfg_60_len
    jsr fcns_payload
    lda #$60
    ldx #cfg_60_len
    jsr send_drained
    lda TX_STATUS
    beq @cfg
    jmp sc_mbxfail
@cfg:
    lda #<str_dial
    ldy #>str_dial
    ldx #dial_len
    jsr fcns_payload
    lda #$00                    ; command $00 = hook + dial
    ldx #dial_len
    jsr send_drained
    lda TX_STATUS
    sta LK_DIAL
    beq @ok
    jmp sc_mbxfail
@ok:
    lda #$80                    ; CPU2 answers a dial with $80
    sta SC_EXPECT
    lda #SC_DIAL
    sta SC_BACK
    lda #<sc_m_dialing
    ldx #>sc_m_dialing
    jsr sc_set_msg
    lda #SC_WAIT
    sta SC_STATE
    lda #<DIAL_WAIT
    ldx #>DIAL_WAIT
    jmp set_timer
.endproc

; Answer mode wants $84 = $01 and $85 = $80 configured before the $02, and
; $85 = $00 after a CPU2 reset is a guaranteed status $08.
.proc sc_answer
    jsr sc_audio_on
    lda #<cfg_60
    ldy #>cfg_60
    ldx #cfg_60_len
    jsr fcns_payload
    lda #$60
    ldx #cfg_60_len
    jsr send_drained
    lda TX_STATUS
    beq @ok
    jmp sc_mbxfail
@ok:
    lda #SC_ARM
    sta SC_STATE
    rts
.endproc

; ...and the arm itself, which is also all a retry has to re-send: $84 and $85
; are already where the $60 put them.
.proc sc_arm
    lda #<arm_02
    ldy #>arm_02
    ldx #arm_02_len
    jsr fcns_payload
    lda #$02
    ldx #arm_02_len
    jsr send_drained
    lda TX_STATUS
    beq @ok
    jmp sc_mbxfail
@ok:
    lda #$82                    ; ...and an answer with $82
    sta SC_EXPECT
    lda #SC_ARM
    sta SC_BACK
    lda #<sc_m_waiting
    ldx #>sc_m_waiting
    jsr sc_set_msg
    lda #SC_WAIT
    sta SC_STATE
    lda #<ANS_WAIT
    ldx #>ANS_WAIT
    jmp set_timer
.endproc

.proc sc_mbxfail
    lda #<sc_m_mbxfail
    ldx #>sc_m_mbxfail
    jsr sc_set_msg
    lda TX_STATUS
    jsr sc_show
    lda #SC_FAIL
    sta SC_STATE
    rts
.endproc

; CPU2 answers a dial with $80, and byte 0 of its payload is the outcome.
.proc sc_wait
    lda ZP_ENDNEW               ; 通信終了: $61 is legal in mode 1 and raises no
    and #KEY_END                ; response, so nothing is left to drain
    beq @poll
    jsr sc_abort
    lda #<sc_m_ended
    ldx #>sc_m_ended
    jsr sc_set_msg
    lda #SC_CHOOSE
    sta SC_STATE
    rts

@poll:
    jsr cpu2_recv
    lda RX_STATUS
    bne @waiting
    lda RX_CMD
    cmp SC_EXPECT
    bne @waiting
    lda RX_PAYLOAD
    sta LK_LINE
    beq @up
    jsr sc_show

; CPU2 has already gone on-hook and back to mode 0 by itself, so a failure is
; never hung up — it is retried or shown.
    jsr sc_fatal
    bcs @dead
    dec SC_TRIES
    beq @dead
    lda SC_BACK
    sta SC_STATE
    rts
@dead:
    jsr sc_reason
    jsr sc_set_msg
    lda #$01
    sta SC_HAS
    lda #SC_FAIL
    sta SC_STATE
    rts

; The originate ladder mutes itself at its step 1 ($EC75); the answer ladder has
; no $E22C in it at all, so the screech would run for the whole game.
@up:
    jsr sc_audio_off
    lda #<sc_m_up
    ldx #>sc_m_up
    jsr sc_set_msg
    lda #<UP_HOLD
    ldx #>UP_HOLD
    jsr set_timer
    lda #SC_UP
    sta SC_STATE
    rts

@waiting:
    jsr tick_timer
    bcc @out
    lda #<sc_m_timeout
    ldx #>sc_m_timeout
    jsr sc_set_msg
    lda #SC_FAIL
    sta SC_STATE
@out:
    rts
.endproc

; Connected.  Hold it on screen long enough to read, then arm the link and let
; the caller reset SMB into the game.  The hold drains: Rx is up before the far
; end has finished training, and with $8A = $00 that junk is 30 records a second
; into CPU2's 13 response slots.
.proc sc_up
    jsr drain
    lda SC_EY                   ; the far end climbs out of the pipe, revealed a
    cmp #STAND_Y                ; scanline at a time by the sprite's own
    beq :+                      ; background priority
    lda SC_ANIM                 ; every other frame: half of the climb is still
    lsr a                       ; inside the pipe, which is the beat before it
    bcs :+                      ; appears
    dec SC_EY
:   jsr tick_timer
    bcc @out
    jsr rep_reset               ; the timeline starts at the reset after this
    lda #$01
    sta LK_REP_ON
    sta LK_DUO_ON
    sta LK_MENU
    lda SC_SIDE
    sta LK_SIDE
    lda #SC_DONE
    sta SC_STATE
@out:
    rts
.endproc

; A retry re-enters the side that was chosen — the answering path has to re-send
; its $60 as well, and dialing from it would call out instead of listening.
.proc sc_fail
    lda ZP_NEW
    and #PAD_EXEC
    beq @index
    lda #RETRIES
    sta SC_TRIES
    lda SC_SIDE
    beq @dial
    lda #SC_ANSWER
    sta SC_STATE
    rts
@dial:
    lda #SC_DIAL
    sta SC_STATE
    rts
@index:
    lda ZP_NEW
    and #PAD_INDEX
    beq @out
    lda #SC_DONE
    sta SC_STATE
@out:
    rts
.endproc

; Carry set when SC_CODE means retrying cannot help.
;
; Dialing: $01 is the loop never closing — the manual's no dial tone, and the
; one that really means no line — and $02 is a call already arriving.  Both are
; the line, not the far end.
;
; Answering: $06 is loop current lost during the handshake, and $08 is $85 == 0,
; a configuration this screen sets itself and so a bug rather than a line
; fault.  $01 there is only the ring wait expiring, which is worth another go.
.proc sc_fatal
    lda SC_EXPECT
    cmp #$82
    beq @answer
    lda SC_CODE
    cmp #$03
    bcc @yes                    ; $01 and $02
    clc
    rts
@answer:
    lda SC_CODE
    cmp #$06
    beq @yes
    cmp #$08
    beq @yes
    clc
    rts
@yes:
    sec
    rts
.endproc

; A/X = the message that names it.
.proc sc_reason
    lda SC_EXPECT
    cmp #$82
    beq @answer
    lda SC_CODE
    cmp #$03
    bcs @nolink
@noline:
    lda #<sc_m_noline
    ldx #>sc_m_noline
    rts
@nolink:
    lda #<sc_m_nolink
    ldx #>sc_m_nolink
    rts
@answer:
    lda SC_CODE
    cmp #$06
    beq @noline
    lda #<sc_m_nocall
    ldx #>sc_m_nocall
    rts
.endproc

; Command $61, count 0: CPU2 disarms its tick, resets the modem and UART and
; drops to mode 0.  It raises no response, which is why it is safe here and a
; mode-2-only $01 would not be — that queues an $E1 nobody drains.
.proc sc_abort
    lda #$61
    ldx #$00
    jmp send_drained
.endproc

; ---------------------------------------------------------------------------
; the HVC-051 front-port keypad — never the hardwired pad.  24 clocks, D0 and
; D1 merged, with the absent-port guard on the two TRAILING groups only.
; ---------------------------------------------------------------------------
.proc key_read
    lda #$01
    sta JOY1
    lda #$00
    sta JOY1

    ldx #$02
@group:
    ldy #$08
@bit:
    lda JOY1
    lsr a
    rol ZP_D0,x
    lsr a
    rol ZP_D1,x
    dey
    bne @bit
    dex
    bpl @group

    lda ZP_D0+0
    and ZP_D0+1
    cmp #$FF
    bne :+
    lda #$00
    sta ZP_D0+0
    sta ZP_D0+1
:   lda ZP_D1+0
    and ZP_D1+1
    cmp #$FF
    bne :+
    lda #$00
    sta ZP_D1+0
    sta ZP_D1+1

:   ldx #$02
@merge:
    lda ZP_D0,x
    ora ZP_D1,x
    sta ZP_HELD,x
    dex
    bpl @merge

    lda ZP_HELD+2
    sta ZP_PAD
    eor ZP_PREV
    and ZP_PAD                  ; held now, not held last frame
    sta ZP_NEW
    lda ZP_PAD
    sta ZP_PREV

    lda ZP_HELD+0               ; clocks 16-23; all eight bits of ZP_PAD are
    and #KEY_END                ; taken, so END CALL gets its own edge
    tax
    eor ZP_ENDPRV
    and #KEY_END
    sta ZP_ENDNEW
    stx ZP_ENDPRV
    rts
.endproc

; The dial string is ASCII on the wire, so it stays outside the charmap block
; below — mapped, its 'B' would go out as tile $0B.
str_dial:      .byte "B1 0356026222"
dial_len       = * - str_dial

; $60, sent by both sides: $84 = $01 picks each ladder's $01 table — boot.s's
; $7D patch keeps the answer one inside its table — and $85 = $80 means CPU2
; contributes no application bytes, sends no COM and waits for none.
cfg_60:        .byte $01, $80, $00, $00, $00, $00
cfg_60_len     = * - cfg_60

arm_02:        .byte ANS_TMO, ANS_RINGS
arm_02_len     = * - arm_02

; Command $65 byte 0: $01 = /Phone Audio Enable on, $02+ = off.  Byte 1 is
; $4127.7, which nothing here drives.
aud_on:        .byte $01, $00
aud_off:       .byte $02, $00
aud_len        = * - aud_off

; ---------------------------------------------------------------------------
; SMB's own graphics data, copied rather than reached: banks 2 and 3 are not
; mapped while this screen runs.
; ---------------------------------------------------------------------------

; The area palettes, smb.asm:2219 and :2231, with $3F00 taken from
; BackgroundColors (smb.asm:1402) rather than from the tables, which all
; start black.
pal_bg:
    .byte $22, $29, $1A, $0F,  $0F, $36, $17, $0F      ; day
    .byte $0F, $30, $21, $0F,  $0F, $27, $17, $0F
    .byte $0F, $29, $1A, $0F,  $0F, $36, $17, $0F      ; the same level at night
    .byte $0F, $30, $21, $0F,  $0F, $27, $17, $0F
    .byte $0F, $29, $1A, $09,  $0F, $3C, $1C, $0F      ; underground
    .byte $0F, $30, $21, $1C,  $0F, $27, $17, $1C

; Colour 1 of background palette 2 is $30 in all three, which is why the text
; and the clouds can share it.
pal_spr:
    .byte $0F, $16, $27, $18                            ; Mario, smb.asm:1406
    .byte $0F, $30, $27, $19                            ; Luigi

; ColorRotatePalette, smb.asm:1917 — six steps of background palette 3's
; color 1, which is the blocks' and the coins' own.
pal_rot:       .byte $27, $27, $27, $17, $07, $17
pal_rot_len    = * - pal_rot

; The metatiles, TL/BL/TR/BR as SMB stores them (smb.asm:2095-2202), and the
; palette each one carries into its attribute quadrant.
mt_tiles:
    .byte $24, $24, $24, $24    ;  0 sky, void
    .byte $24, $24, $24, $35    ;  1 cloud top left
    .byte $36, $25, $37, $25    ;  2 cloud top middle
    .byte $24, $38, $24, $24    ;  3 cloud top right
    .byte $24, $24, $39, $24    ;  4 cloud bottom left
    .byte $3A, $24, $3B, $24    ;  5 cloud bottom middle
    .byte $3C, $24, $24, $24    ;  6 cloud bottom right
    .byte $24, $24, $24, $35    ;  7 bush left
    .byte $36, $25, $37, $25    ;  8 bush middle
    .byte $24, $38, $24, $24    ;  9 bush right
    .byte $24, $30, $30, $26    ; 10 hill top left
    .byte $24, $31, $24, $32    ; 11 hill top middle
    .byte $33, $26, $24, $33    ; 12 hill top right
    .byte $26, $26, $34, $26    ; 13 hill body
    .byte $26, $26, $26, $26    ; 14 hill fill
    .byte $34, $26, $26, $26    ; 15 hill bottom right
    .byte $60, $64, $61, $65    ; 16 pipe rim left
    .byte $62, $66, $63, $67    ; 17 pipe rim right
    .byte $68, $68, $69, $69    ; 18 pipe shaft left
    .byte $26, $26, $6A, $6A    ; 19 pipe shaft right
    .byte $47, $47, $47, $47    ; 20 brick
    .byte $B4, $B6, $B5, $B7    ; 21 ground floor
    .byte $53, $55, $54, $56    ; 22 question block
    .byte $A5, $A7, $A6, $A8    ; 23 coin
    .byte $24, $24, $24, $24    ; 24 the cursor's own cell

mt_pal:
    .byte 2, 2, 2, 2, 2, 2, 2
    .byte 0, 0, 0, 0, 0, 0, 0, 0, 0
    .byte 0, 0, 0, 0
    .byte 1, 1
    .byte 3, 3, 3

; PlayerGraphicsTable's small-player standing row, smb.asm:14362, as TL/TR/BL/BR.
; $4F is half a body: SMB draws it twice and mirrors the right one, which is
; what ChkForPlayerAttrib (smb.asm:14666) is doing for this frame.
gfx_stand:     .byte $3A, $37, $4F, $4F

; ---------------------------------------------------------------------------
; SMB's charmap, for this file's screen text only: space is tile $24, '0'-'9'
; are $00-$09 and 'A'-'Z' run from $0A.  main.asm:3-83.  $FF ends a string,
; because $00 is a digit here.
; ---------------------------------------------------------------------------
.charmap $20, $24
.charmap $2D, $28
.repeat 10, i
    .charmap $30+i, i
.endrepeat
.repeat 26, i
    .charmap $41+i, $0A+i
.endrepeat

sc_banner:     .byte "ON-LINE MATCH", $FF
sc_k_dial:     .byte "DIAL - PLAYER 1", $FF
sc_k_ans:      .byte "ANSWER - PLAYER 2", $FF
sc_m_ready:    .byte "READY", $FF
sc_m_nocpu2:   .byte "CPU2 NO ANSWER", $FF
sc_m_dialing:  .byte "DIALING", $FF
sc_m_waiting:  .byte "WAITING FOR CALL", $FF
sc_m_nocall:   .byte "NO CALL", $FF
sc_m_up:       .byte "CONNECTED", $FF
sc_m_nolink:   .byte "NO LINK", $FF
sc_m_noline:   .byte "NO PHONE LINE", $FF
sc_m_timeout:  .byte "NO ANSWER", $FF
sc_m_mbxfail:  .byte "MAILBOX FAILED", $FF
sc_m_ended:    .byte "ENDED", $FF

.repeat 256, i
    .charmap i, i
.endrepeat

; ---------------------------------------------------------------------------
; the scenes, one character per metatile.  Sixteen rows: the screen shows the
; first fifteen and scr_attrs reads one past them.  Rows 2, 4, 5 and 9 are the
; bands the text is drawn into, and stay clear across the columns it uses —
; row 9 being the one the two players stand up into, off their pipes.
; ---------------------------------------------------------------------------
.charmap $2E,  0                ; .  sky, void
.charmap $63,  1                ; c  cloud, top row
.charmap $64,  2                ; d
.charmap $65,  3                ; e
.charmap $66,  4                ; f  cloud, bottom row
.charmap $67,  5                ; g
.charmap $68,  6                ; h
.charmap $62,  7                ; b  bush
.charmap $6E,  8                ; n
.charmap $6D,  9                ; m
.charmap $4C, 10                ; L  hill, top row
.charmap $4D, 11                ; M
.charmap $52, 12                ; R
.charmap $77, 13                ; w  hill, bottom row
.charmap $78, 14                ; x
.charmap $72, 15                ; r
.charmap $50, 16                ; P  pipe rim
.charmap $51, 17                ; Q
.charmap $70, 18                ; p  pipe shaft
.charmap $71, 19                ; q
.charmap $23, 20                ; #  brick
.charmap $3D, 21                ; =  ground floor
.charmap $3F, 22                ; ?  question block
.charmap $6F, 23                ; o  coin
.charmap $2A, 24                ; *  the cursor's cell, on its own palette

scene_over:
    .byte "................"
    .byte "cde..........cde"
    .byte "fgh..........fgh"
    .byte "................"
    .byte "...*............"
    .byte "...*............"
    .byte "..o.o.o..cde...."
    .byte "..#?#?#..fgh...."
    .byte "................"
    .byte "................"
    .byte "..PQ........PQ.."
    .byte "..pq..bnm...pq.."
    .byte "================"
    .byte "================"
    .byte "================"
    .byte "================"

scene_under:
    .byte "################"
    .byte "################"
    .byte "................"
    .byte "................"
    .byte "...*............"
    .byte "...*............"
    .byte "..o.o.o.....o..."
    .byte "..#?#?#........."
    .byte "................"
    .byte "................"
    .byte "..PQ........PQ.."
    .byte "..pq...##...pq.."
    .byte "################"
    .byte "################"
    .byte "################"
    .byte "################"

.repeat 256, i                  ; and back to identity, as smbfcns.s left it
    .charmap i, i
.endrepeat

.endscope
