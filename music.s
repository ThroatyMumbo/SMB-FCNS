; music.s — the connect screen's tune, and the smallest sequencer that plays it.
;
; SMB's own music is not reachable from here: the screen runs in bank 0 with
; prg = 0, and both the sound engine and its data are in banks 2 and 3, under
; the same $8000 this code occupies.  So the tune is ours, and self-contained.
;
; Three channels, one byte an event, one tick a frame:
;
;   $00       a rest for the current duration
;   $01-$7F   pulses: a note — high nibble the octave above C2, low nibble the
;             semitone, 1-12, so $21 is C4 and $3C is B5.
;             percussion: $01 a click, $02 a snare
;   $80-$FE   set the duration of everything after it, in frames
;   $FF       loop to the start of this channel's stream
;
; The pulses run 792 frames and the percussion 72, which divides it, so the
; loop is seamless without a shared bar counter.

.scope mus
.segment "BOOT"
.reloc

APU_STATUS = $4015
APU_FRAME  = $4017

MU_PTR  = $4A                   ; 6 bytes, lo/hi per channel
MU_CNT  = $50                   ; 3, frames left on the note
MU_DUR  = $53                   ; 3, what the next note gets
MU_SRC  = $56                   ; 2, the indirect the fetch runs through
MU_TLO  = $58                   ; the period a note works out to
MU_THI  = $59
MU_CH   = $5A
MU_NOTE = $5B
MU_REG  = $5C                   ; ...and its first APU register, 0, 4 or $0C
MU_ENV  = $5D                   ; 2, how far each pulse is into its decay

NCH     = 3
ENV_OFF = 7                     ; the silent entry, and where a decay stops

.proc init
    lda #$40                    ; four-step sequencer, no frame IRQ
    sta APU_FRAME
    lda #$0B                    ; both pulses and the noise; no triangle
    sta APU_STATUS
    ldy #NCH-1
@ch:
    tya
    tax
    lda #$01                    ; every channel fires on the first tick, and
    sta MU_CNT,x                ; the stream's own first byte sets the duration
    sta MU_DUR,x
    txa
    asl a
    tax
    lda strm_lo,y
    sta MU_PTR,x
    lda strm_hi,y
    sta MU_PTR+1,x
    dey
    bpl @ch
    ldx #$01
    lda #ENV_OFF
@e:
    sta MU_ENV,x
    dex
    bpl @e
    rts
.endproc

.proc tick
    lda #$00
    sta MU_CH
@ch:
    ldx MU_CH
    dec MU_CNT,x
    bne @next
    jsr event
@next:
    inc MU_CH
    lda MU_CH
    cmp #NCH
    bcc @ch
    ; fall through to the decay
.endproc

; One step down the envelope for each pulse, stopping on the silent entry.
; This is what plucks a note: the length counter is halted, so nothing else
; ever ends it.
.proc envelope
    ldx #$01
@ch:
    ldy MU_ENV,x
    lda env,y
    ora duty,x
    ldy regofs,x
    sta $4000,y
    ldy MU_ENV,x
    cpy #ENV_OFF
    bcs :+
    inc MU_ENV,x
:   dex
    bpl @ch
    rts
.endproc

; The next note on channel MU_CH, skipping past whatever precedes it.
.proc event
    lda MU_CH
    asl a
    tax
@fetch:
    lda MU_PTR,x
    sta MU_SRC
    lda MU_PTR+1,x
    sta MU_SRC+1
    ldy #$00
    lda (MU_SRC),y
    inc MU_PTR,x
    bne :+
    inc MU_PTR+1,x
:   cmp #$FF
    beq @loop
    cmp #$80
    bcs @dur
    pha
    ldx MU_CH
    lda MU_DUR,x
    sta MU_CNT,x
    pla
    jmp play
@dur:
    and #$7F
    ldx MU_CH
    sta MU_DUR,x
    lda MU_CH
    asl a
    tax
    jmp @fetch
@loop:
    ldy MU_CH
    lda strm_lo,y
    sta MU_PTR,x
    lda strm_hi,y
    sta MU_PTR+1,x
    jmp @fetch
.endproc

; A = the event byte, MU_CH = the channel it belongs to.
.proc play
    sta MU_NOTE
    ldx MU_CH
    lda regofs,x
    sta MU_REG
    cpx #$02
    beq beat
    lda MU_NOTE
    beq @rest
    jsr period                  ; clobbers X and Y
    ldx MU_REG
    lda #$08                    ; sweep off
    sta $4001,x
    lda MU_TLO
    sta $4002,x
    lda MU_THI
    ora #$08                    ; ...and a length the halt bit freezes
    sta $4003,x
    ldx MU_CH
    lda #$00                    ; a new note restarts the decay
    sta MU_ENV,x
    rts
@rest:
    ldx MU_CH
    lda #ENV_OFF
    sta MU_ENV,x
    rts
.endproc

; The percussion voice.  The register triples are PlayBeat's own, from
; smb.asm — a click is its strong beat, a snare its long one.
.proc beat
    lda MU_NOTE
    cmp #$02
    beq @snare
    cmp #$01
    beq @click
    lda #$10                    ; volume zero
    sta $400C
    rts
@click:
    ldx #$0C
    ldy #$18
    bne @go                     ; always
@snare:
    ldx #$03
    ldy #$58
@go:
    lda #$1F                    ; halted, constant volume, and 15 of 15
    sta $400C
    stx $400E
    sty $400F
    rts
.endproc

; A = a note byte -> MU_TLO/MU_THI.  Clobbers X and Y.
.proc period
    pha
    and #$0F
    sec
    sbc #$01
    tay
    lda base_lo,y
    sta MU_TLO
    lda base_hi,y
    sta MU_THI
    inc MU_TLO                  ; the register is period-1, and it is the
    bne :+                      ; period that halves per octave
    inc MU_THI
:   pla
    lsr a
    lsr a
    lsr a
    lsr a
    tax
    beq @done
@shift:
    lsr MU_THI
    ror MU_TLO
    dex
    bne @shift
@done:
    lda MU_TLO
    bne :+
    dec MU_THI
:   dec MU_TLO
    rts
.endproc

.proc silence
    lda #$B0
    sta $4000
    lda #$70
    sta $4004
    lda #$10
    sta $400C
    lda #$00
    sta APU_STATUS
    rts
.endproc

; SMB's AreaMusicEnvData, in the order the engine walks it: a note is loud for
; one frame and gone in eight — its shape, scaled 8 -> 15 to reach the top of
; the nibble.
env:    .byte 15, 13, 11, 9, 9, 8, 8, 0

; 50% for the melody, 25% under it; both constant volume with the length
; counter halted, so the envelope above is the only thing that ends a note.
duty:   .byte $B0, $70
regofs: .byte $00, $04, $0C

; C2 to B2, NTSC: round(1789773 / (16 * f)) - 1.  Every other octave is this
; one shifted, which is exact enough — A4 comes out 253, the published value.
base_lo: .byte $AD, $4D, $F3, $9D, $4C, $00, $B8, $74, $34, $F8, $BF, $89
base_hi: .byte $06, $06, $05, $05, $05, $05, $04, $04, $04, $03, $03, $03

O2 = $00
O3 = $10
O4 = $20
O5 = $30

NC  =  1
NCS =  2
ND  =  3
NDS =  4
NE  =  5
NF  =  6
NFS =  7
NG  =  8
NGS =  9
NA  = 10
NAS = 11
NB  = 12
R   =  0

CLICK = 1
SNARE = 2

; A unit is 6 frames, a bar 12 units.  The beat is three units, split two and
; one, which is the triplet swing the percussion plays.
D_6  = $80 + 6
D_12 = $80 + 12
D_18 = $80 + 18
D_24 = $80 + 24
D_30 = $80 + 30
D_36 = $80 + 36
D_72 = $80 + 72                 ; one bar, and one snare of breathing room

strm_lo: .byte <melody, <harmony, <perc
strm_hi: .byte >melody, >harmony, >perc

; SMB's own opening (GroundM_P1Data, square 2) transposed from C major into
; E-flat, then four notes of D/D# leaning on the tonic.  Phrase, a bar's rest,
; phrase, four bars' rest — 792 frames.
melody:
    .byte D_30, O5+NDS
    .byte D_24, O4+NAS
    .byte D_36, O4+NG
    .byte D_12, O5+NC
    .byte D_18, O5+ND
    .byte D_6,  O5+NCS
    .byte D_18, O5+NC, O4+NAS
    .byte D_12, O4+ND
    .byte D_18, O4+NDS
    .byte D_6,  O4+ND
    .byte D_18, O4+NDS
    .byte D_72, R
    .byte D_30, O5+NDS
    .byte D_24, O4+NAS
    .byte D_36, O4+NG
    .byte D_12, O5+NC
    .byte D_18, O5+ND
    .byte D_6,  O5+NCS
    .byte D_18, O5+NC, O4+NAS
    .byte D_12, O4+ND
    .byte D_18, O4+NDS
    .byte D_6,  O4+ND
    .byte D_18, O4+NDS
    .byte D_72, R, R, R, R
    .byte $FF

; SMB's own square 1 for those notes, transposed with them — fifths as well as
; sixths, and the E natural under note 6 is its chromatic approach chord.
harmony:
    .byte D_30, O4+NG
    .byte D_24, O4+NDS
    .byte D_36, O3+NAS
    .byte D_12, O4+NDS
    .byte D_18, O4+NF
    .byte D_6,  O4+NE
    .byte D_18, O4+NDS, O4+NDS
    .byte D_12, O3+NF
    .byte D_18, O3+NG
    .byte D_6,  O3+NF
    .byte D_18, O3+NG
    .byte D_72, R
    .byte D_30, O4+NG
    .byte D_24, O4+NDS
    .byte D_36, O3+NAS
    .byte D_12, O4+NDS
    .byte D_18, O4+NF
    .byte D_6,  O4+NE
    .byte D_18, O4+NDS, O4+NDS
    .byte D_12, O3+NF
    .byte D_18, O3+NG
    .byte D_6,  O3+NF
    .byte D_18, O3+NG
    .byte D_72, R, R, R, R
    .byte $FF

; One bar, and it loops on its own: snare on the beat, then the swung pairs.
perc:
    .byte D_18, SNARE
    .byte D_12, CLICK
    .byte D_6,  CLICK
    .byte D_12, CLICK
    .byte D_6,  CLICK
    .byte D_12, CLICK
    .byte D_6,  CLICK
    .byte $FF

.endscope
