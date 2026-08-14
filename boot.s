; boot.s — bring the FCNS adapter up, fill its CHR-RAM from PRG, install the
; resident link service in card SRAM, then hand the machine to Super Mario Bros
; in banks 2 and 3.
;
; The mailbox work happens HERE, before SMB's NMI exists, so nothing can
; interrupt a transaction while the machine is still ours.

; smb.asm's `.org $8000` leaves the assembler in absolute mode, and it stays
; there across segments — our code is placed by the linker instead.
.reloc

.import __SMBCHR_LOAD__
.import __LINK_LOAD__, __LINK_RUN__, __LINK_SIZE__

FCNS_40A3 = $40A3
FCNS_40A8 = $40A8
FCNS_40AB = $40AB
FCNS_40AD = $40AD
FCNS_40AE = $40AE
FCNS_40B1 = $40B1
FCNS_40C0 = $40C0
FCNS_40D3 = $40D3
FCNS_40D4 = $40D4

MMC1_CTRL = $8000
MMC1_PRG  = $E000

FCNS_TRAMP = $0300          ; SMB's InitializeMemory clears page 3 afterwards
ZP_HAVE_FCNS = $23          ; the CIC gate opened, so there is an adapter
ZP_FRAME     = $1F          ; fcns_nmi's count, and the connect screen's clock

.segment "HEADER"
    .byte $4E, $45, $53, $1A    ; literal: smb.asm's .charmap is in force here
    .byte 8                     ; 8 * 16KB = 128KB PRG
    .byte 0                     ; CHR-RAM
    .byte $10                   ; mapper 1 low nibble
    .byte $00                   ; flags7 must be 0 or Mesen parses NES 2.0
    .res 8, 0

.segment "BOOT"

; Both power-on mappings and both recovery stubs arrive here.
fcns_boot:
    sei
    cld
    ldx #$FF
    txs
    lda #$00
    sta $2000
    sta $2001
    bit $2002
@vbl1:
    bit $2002
    bpl @vbl1
@vbl2:
    bit $2002
    bpl @vbl2

    ; CIC gate, bounded at ~0.3 s: on real hardware it opens in ~25 ms, and an
    ; emulator has no $40C0 at all and would spin here forever.  Whether it
    ; opened is also the answer to "is there an adapter", which is what decides
    ; whether there is a call to make.
    ldx #$00
    ldy #$00
    stx ZP_HAVE_FCNS
@cic:
    bit FCNS_40C0
    bmi @cic_open
    dey
    bne @cic
    dex
    bne @cic
    beq @cic_timeout
@cic_open:
    inc ZP_HAVE_FCNS
@cic_timeout:

    ; RF5C66 bring-up; this ordering is the adapter's own.  $40AD = $00 is
    ; vertical mirroring, which is what SMB wants.
    lda #$00
    sta FCNS_40A8
    sta FCNS_40AB
    sta FCNS_40AD
    sta FCNS_40AE
    sta FCNS_40C0
    lda #$2F
    sta FCNS_40A3
    lda #$FF
    sta FCNS_40B1
    sta FCNS_40D3
    sta FCNS_40D4

    ldx #$10                    ; reset-propagation delay
@rstdly:
    dex
    bne @rstdly

    lda #$F7                    ; release CPU2: new rev first, then old rev
    sta FCNS_40B1
    lda #$04
    sta FCNS_40C0
    lda #$01
    sta FCNS_40AE               ; card SRAM at $6000-$7FFF, where link.s runs
    lda #$05
    sta FCNS_40C0

    ; MMC1 control = $02: 32 KB PRG mode, 8 KB CHR mode, vertical mirroring.
    ; Only D0 of each write reaches the shift register.
    lda #$80
    sta MMC1_CTRL               ; reset the shift register
    lda #$02
    sta MMC1_CTRL               ; bit 0 = 0
    lsr a
    sta MMC1_CTRL               ; bit 1 = 1
    lsr a
    sta MMC1_CTRL               ; bit 2 = 0
    sta MMC1_CTRL               ; bit 3 = 0
    sta MMC1_CTRL               ; bit 4 = 0, commits

    ; The resident link service, into card SRAM.  Whole pages: the tail of the
    ; last one is bank filler landing on SRAM nobody reads.
    lda #<__LINK_LOAD__
    sta $00
    lda #>__LINK_LOAD__
    sta $01
    lda #<__LINK_RUN__
    sta $02
    lda #>__LINK_RUN__
    sta $03
    ldx #$00
    ldy #$00
@link:
    lda ($00),y
    sta ($02),y
    iny
    bne @link
    inc $01
    inc $03
    inx
    cpx #<((__LINK_SIZE__ + 255) >> 8)
    bne @link

    jsr rep_reset                   ; the replay channel's state is card SRAM,
                                    ; which survives a power cycle

    ; ...which is also why these are zeroed here and not only on the CIC-open
    ; path: a stale LK_MENU would start a two-player game with no line behind it.
    lda #$00
    sta LK_HAVE
    sta LK_MENU
    sta LK_TAKE
    sta LK_ARMED

    ; CPU2's bring-up happens here, where nothing can interrupt a mailbox
    ; transaction, and the connect screen starts from its result.  No adapter,
    ; no call: the same image then boots straight into SMB in an emulator.
    lda ZP_HAVE_FCNS
    beq @no_link
    sta LK_HAVE
    jsr fcns_bringup
@no_link:

    ; The card has no CHR ROM, so SMB's 8 KB of tiles are PRG data until now.
    ; This overwrites the screen's font, which is why it happens last.
    bit $2002
    lda #$00
    sta $2006
    sta $2006
    lda #<__SMBCHR_LOAD__
    sta $00
    lda #>__SMBCHR_LOAD__
    sta $01
    ldx #$20                    ; 32 pages = 8192 bytes
    ldy #$00
@chr:
    lda ($00),y
    sta $2007
    iny
    bne @chr
    inc $01
    dex
    bne @chr

    ; SMB warm-boots on $07FF = $A5 with six valid score digits, and a warm
    ; boot keeps $07D6-$07FF — including WorldSelectEnableFlag and
    ; ContinueWorld.  Two machines must not disagree about which path they took.
    lda #$00
    sta $07FF

    ; The last write re-maps the bank this code is running from, so it has to
    ; happen from RAM.
    ldx #(fcns_tramp_end - fcns_tramp - 1)
@copy:
    lda fcns_tramp,x
    sta FCNS_TRAMP,x
    dex
    bpl @copy
    jmp FCNS_TRAMP

; Copied to RAM and run there.  prg = $02 selects 16 KB banks 2 and 3.
fcns_tramp:
    lda #$02
    sta MMC1_PRG
    lsr a
    sta MMC1_PRG
    lsr a
    sta MMC1_PRG
    sta MMC1_PRG
    sta MMC1_PRG
    jmp Start
fcns_tramp_end:

; A/Y = source, X = count, into TX_PAYLOAD.
.proc fcns_payload
    sta $00
    sty $01
    ldy #$00
:   lda ($00),y
    sta TX_PAYLOAD,y
    iny
    dex
    bne :-
    rts
.endproc

; JRA-PAT's $7D patch, CRC and all, but with the $0102 vector pointing at
; $E839 rather than their $011A stub: that stub bumps the ladder step on every
; NMI, which suits their nine-entry table and runs our six-entry one off its
; end.  $0109 parks CPU2's retry counter $29 at $90, out of reach of $FA62's
; tenth-retry panic.
patch_7d:
    .byte $77, $0A
    .byte $01, $02
    .byte $39, $E8, $09, $01, $06, $E0, $D5
    .byte $A2, $90, $A5, $29, $F0, $06, $C9, $FF, $D0, $04
    .byte $A2, $01, $86, $29, $4C, $20, $F4
    .byte $AD, $32, $00, $C9, $05, $D0, $03, $EE, $32, $00, $4C, $39, $E8

; $69 seeds -> CPU2 $8A..$93: $8A = $00 no Rx terminator and $8F = $04 packet
; size, which is the fixed-length framing link.s frames to.  $8C = $14 is the
; carrier-loss persistence, and 0 there would disable both carrier checks.
coef_69:
    .byte $00, $04, $14, $1D, $28, $04, $00, $30, $26, $21

.assert fcns_boot = $8000, lderror, "boot entry must sit at $8000"
.assert (fcns_tramp_end - fcns_tramp) <= 32, error, "trampoline outgrew its copy loop"

; Recovery from a stray D7 write, which pins $C000-$FFFF to bank 7.  It never
; touches ctrl again, so it can never unmap itself the way a ctrl = $00 stub
; would once prg is 2.
.macro FCNS_MMC1_RECOVER
    sei
    cld
    ldx #$FF
    txs
    lda #$80
    sta MMC1_CTRL
    lda #$00
    sta MMC1_PRG
    sta MMC1_PRG
    sta MMC1_PRG
    sta MMC1_PRG
    sta MMC1_PRG
    jmp fcns_boot
.endmacro

.segment "STUB1"
fcns_stub1:
    FCNS_MMC1_RECOVER

.segment "STUB7"
fcns_stub7:
    FCNS_MMC1_RECOVER

; The connect screen's frame lock, and nothing else in this image takes an NMI
; through these vectors — SMB's own are in bank 3, patched to link.s.  A screen
; that polls $2002 instead loses every frame whose flag goes up on the dot its
; own read lands on: 35 in 934 measured, which the tune plays as a 4% drag.
; It lives in BOOT because bank 0 is what $8000-$BFFF holds whenever these
; vectors are the live ones.
.segment "BOOT"
.reloc
.proc fcns_nmi
    inc ZP_FRAME
    rti
.endproc

.segment "VECTORS"
    .word fcns_nmi
    .word fcns_stub1
    .word fcns_stub1

.segment "VEC7"
    .word fcns_stub7
    .word fcns_stub7
    .word fcns_stub7
