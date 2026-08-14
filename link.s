; link.s — the resident CPU2 service.  Assembled into bank 0, copied into the
; card's own SRAM at $6000 by boot.s, and run from there: SMB fills $8000-$FFFF
; and leaves no room for it.  patch.py points SMB's four hooks here.
;
; SMB is entirely NMI-driven, which is already the split this needs: its NMI
; owns the PPU, and EndlessLoop is a free main thread.

.reloc

SMB_NMI     = $8082                 ; NonMaskableInterrupt; patch.py checks it
SMB_READJOY = $8E5C                 ; ReadJoypads; patch.py checks it too

; SMB's own latched input.  $06FC is overwritten later in the same frame by
; GameCoreRoutine, AutoControlPlayer and DisJoyp, which is why the tap is at
; ReadJoypads and not at the end of the NMI.
SMB_JOY1    = $06FC
SMB_JOY2    = $06FD

; SMB's own turn state.  CurrentPlayer is written in one place, TransposePlayers
; (smb.asm:2952), and GameCoreRoutine reads the pad slot it names.
SMB_CURPLR  = $0753
SMB_OPMODE  = $0770
SMB_GAMEMODE = $01                  ; GameModeValue, smb.asm:645

; The title screen's own, for link_menu.  NumberOfPlayers is 1 for a TWO-player
; game — smb.asm:979 toggles it off zero.  StartWorld1 is where the game begins
; and needs no registers; patch.py checks its address.
SMB_NPLAYERS = $077A
SMB_STARTW1 = $82E6
SMB_START_BTN = $10                 ; Start_Button, in $06FC's bit order

; What the takeover needs to hand the machine over and take it back.  MMC1_PRG is
; boot.s's; $8000 is Start under prg = 2, which is where every exit goes.
LK_APU      = $4015
LK_PPUCTRL  = $2000
LK_PPUMASK  = $2001
SMB_WARM    = $07FF                 ; != $A5 forces the cold boot, smb.asm:674
SMB_RESET   = $8000                 ; Start

REG_40AC    = $40AC
REG_40AD    = $40AD
REG_40AE    = $40AE
REG_40B1    = $40B1
REG_40C0    = $40C0
REG_40D3    = $40D3
REG_40D4    = $40D4

; ---- card SRAM.  SMB is NROM and never touches $6000-$7FFF, so every byte of
; the driver's state lives here and none of its RAM or zero page is disturbed.
TX_STATUS   = $7C00
TX_CMD      = $7C01
TX_COUNT    = $7C02
TX_XX       = $7C03
TX_PAYLOAD  = $7C04

RX_STATUS   = $7D00
RX_CMD      = $7D01
RX_COUNT    = $7D02
RX_XX       = $7D03
RX_PAYLOAD  = $7D04

; cpu2_drv.s uses these as scratch and never as an indirect, so "ZP" is only
; the inherited name — absolute addressing costs a cycle and buys SMB's page 0.
ZP_HSHAKE    = $7E00
ZP_40D3_FAIL = $7E01
DRV_TIMEOUT  = $7E02
DRV_OFFSET   = $7E03
DRV_CHUNK    = $7E04
TIMEOUT_OUTER = $40

; ---- the service's own state, at a round offset so the cart console can read
; it back with `u d 1E10` while the game runs.
LK_STATE    = $7E10
LK_FRAME    = LK_STATE + 0          ; 16-bit, logical frames: SMB's NMIs run
LK_PASSES   = LK_STATE + 2          ; 16-bit, one per main-loop pass
LK_LAST     = LK_STATE + 4
LK_RXN      = LK_STATE + 5          ; 16-bit, messages drained
LK_LASTRX   = LK_STATE + 7
LK_DRAINN   = LK_STATE + 8
LK_BOOT     = LK_STATE + 9          ; the three boot-sequence send statuses
LK_MAGIC    = LK_STATE + 12         ; $FC $71: the blob arrived and started
LK_DIAL     = LK_STATE + 14         ; the dial's own send status
LK_LINE     = LK_STATE + 15         ; ...and byte 0 of CPU2's $80 answer

DRAIN_MAX   = 12                    ; response-ring reads per pass

; The replay channel.  One shared 5-bit counter in byte 0, and the sixth bit of
; the offset from SEQ_BASE names the kind — leaving byte 1 free for all eight
; buttons.  $30-$6F stays clear of $03, $11, $13, $8A and $8F, so these bytes
; are legal in both directions.
REP_LEN     = 4                     ; must equal CPU2 seed $8F (boot.s)
SEQ_BASE    = $30
SEQ_SPAN    = $20                   ; the counter's own span, $30-$4F
REP_KIND    = $20                   ; added to byte 0: $50-$6F is a fix
REP_RESTART = $01                   ; fix flags bit 0: the timeline starts here
REP_UNDER   = $02                   ; ...bit 1: the ring ran dry since the last
;             $04                   ; ...bit 2 is spare; the card never sets it
REP_PLAYER  = $08                   ; ...bit 3: CurrentPlayer
REP_INGAME  = $10                   ; ...bit 4: SMB is in game mode
REP_FEED    = $20                   ; ...bit 5: this frame's pad came off the line
REP_NAK     = $40                   ; ...bit 6: go back — byte 2 is the counter
                                    ; wanted, and this fix carries no sum
REP_DEAD    = $80                   ; ...bit 7: a NAK asked for history that is
                                    ; gone; the stream cannot be repaired
REP_STATE   = REP_PLAYER | REP_INGAME | REP_FEED
REP_SLOTS   = 32                    ; a power of two, so the index masks
.assert REP_SLOTS = SEQ_SPAN, error, "a rewind counts records as slots"
REP_MAXRUN  = $FF
REP_FIXP    = 16                    ; frames between fixes; it closes the open
                                    ; run too, so it also bounds how long a
                                    ; frame can wait to reach the wire, 283 ms
                                    ; worst measured
TX_PERIOD   = 2                     ; passes per packet: 30/s ceiling, 120 B/s;
                                    ; measured peak at this cadence is 72
NAK_PERIOD  = 60                    ; frames of silence before a NAK re-sends
FREE_MIN    = 8                     ; slots the retire pass keeps free: two
                                    ; pushes a frame, four frames of slack

; The inbound pad ring, and the same SPSC with the roles swapped: the main loop
; produces here and the NMI consumes.  256 entries so head and tail wrap for
; free, which is 4.2 s of buffer.
IN_RING     = $7B00
IN_BURST    = 64                    ; pads expanded per pass; 255 at once would
                                    ; eat the 3.92 ms SMB leaves the idle thread

; The ring: four parallel arrays, so one X index addresses a record.  The blob
; ends around $62A5 and LINKRAM runs to $7BFF, so $7A00 is clear of both.
REP_K       = $7A00                 ; $00 an input run, REP_KIND a fix
REP_B1      = $7A00 + REP_SLOTS
REP_B2      = $7A00 + 2 * REP_SLOTS
REP_B3      = $7A00 + 3 * REP_SLOTS

; One console row, `u d 1E20`.
LK_REP      = $7E20
LK_ROLE     = LK_REP + 0            ; 0 = player, records.  1 = spectator
LK_IN_PAD   = LK_REP + 1            ; the byte the far end hands a spectator
LK_REP_ON   = LK_REP + 2            ; recording armed
LK_REP_HEAD = LK_REP + 3            ; the NMI's end of the ring
LK_REP_TAIL = LK_REP + 4            ; the main loop's
LK_REP_DROP = LK_REP + 5
LK_REP_TXL  = LK_REP + 6            ; 16-bit, records sent
LK_REP_TXH  = LK_REP + 7
LK_REP_PAD  = LK_REP + 8            ; the open run's pad
LK_REP_RUN  = LK_REP + 9            ; frames charged to it; 0 = no run open
LK_REP_T    = LK_REP + 10           ; LK_FRAME low byte when it opened
LK_REP_FIXC = LK_REP + 11           ; frames to the next fix
LK_REP_FIXD = LK_REP + 12           ; a fix is owed
LK_TX_SEQ   = LK_REP + 13
LK_TX_PEND  = LK_REP + 14           ; a $F2'd packet is still in TX_PAYLOAD
LK_TXST     = LK_REP + 15           ; the last send's status

; ...and the second, `u d 1E30`.
LK_REP2     = $7E30
LK_TX_CNT   = LK_REP2 + 0
LK_REP_NEW  = LK_REP2 + 1           ; the next fix carries REP_RESTART
LK_CUR_PAD  = LK_REP2 + 2
LK_KIND     = LK_REP2 + 3           ; rep_push's kind column
LK_T1       = LK_REP2 + 4           ; ...and its three body bytes, held while
LK_T2       = LK_REP2 + 5           ; X indexes the ring
LK_T3       = LK_REP2 + 6
LK_SUM_LO   = LK_REP2 + 7
LK_SUM_HI   = LK_REP2 + 8

; ...and the duo half's, filling the same row.  LK_IN_EPOCH is inbound state
; living here only because LK_IN has no space left.
LK_SIDE     = LK_REP2 + 9           ; which player this machine's human owns
LK_REP_ST   = LK_REP2 + 10          ; the state bits the last PUSHED fix carried
LK_NAKW     = LK_REP2 + 11          ; the counter an open gap is waiting for
LK_NAKP     = LK_REP2 + 12          ; a gap is open: records are being refused
LK_NAKC     = LK_REP2 + 13          ; frames of silence before the NAK re-sends
LK_DUO_FED  = LK_REP2 + 14          ; this frame's pad came off the ring
LK_IN_EPOCH = LK_REP2 + 15          ; anchors seen; written by rep_feed only

; ...and the gate's, `u d 1E50`.  A second Famicom is a second replica, and a
; frame either one invents is a desync that never heals — so a machine with no
; frame to play declines to run SMB's NMI at all.
LK_GATE     = $7E50
LK_TICK     = LK_GATE + 0           ; 16-bit, every NMI: the main loop's clock
LK_HELD     = LK_GATE + 2           ; 16-bit, frames declined
LK_IN_HOLD  = LK_GATE + 4           ; in_clear is mid-flight: the ring is not
                                    ; empty, it is unreadable
LK_DUO_ON   = LK_GATE + 5           ; a peer is on the line, whether or not it
                                    ; has said anything yet
LK_REP_KEEP = LK_GATE + 6           ; oldest sent record still held for rewind;
                                    ; main-loop owned, like LK_REP_TAIL
LK_REP_ERR  = LK_GATE + 7           ; a NAK asked for history that is gone

; ...and the connect screen's, `u d 1E58`.  These outlive SMB's own reset — the
; screen ends in one — so they are card SRAM and not zero page, which
; InitializeMemory clears.  boot.s zeroes all four unconditionally: SRAM
; survives a power cycle and a stale LK_MENU would start a game with no line.
LK_HAVE     = LK_GATE + 8           ; the CIC gate opened: there is an adapter
LK_MENU     = LK_GATE + 9           ; start a two-player game at the next title
                                    ; frame; sticky, so GAME OVER restarts one
LK_TAKE     = LK_GATE + 10          ; link_menu asks for the machine...
LK_ARMED    = LK_GATE + 11          ; ...and link_main grants it with no mailbox
                                    ; transaction in flight

; ...and the echo filter's, `u d 1E5C`.  A duo card re-encodes every frame it
; plays, so its own turn comes back under fixes marked REP_FEED — input to no
; one.  rep_feed alone reads and writes both: main-loop owned.
LK_IN_ECHO  = LK_GATE + 12          ; the last in-order fix's REP_FEED bit:
                                    ; runs behind it are our own echo
LK_IN_ECHON = LK_GATE + 13          ; run records dropped as echo

; ...and the inbound half's own, `u d 1E40`.
LK_IN       = $7E40
LK_IN_HEAD  = LK_IN + 0             ; the main loop's end of the pad ring
LK_IN_TAIL  = LK_IN + 1             ; the NMI's
LK_IN_UNDER = LK_IN + 2             ; frames the ring could not supply
LK_IN_STALL = LK_IN + 3             ; passes the drain stopped on a full ring
LK_RX_LOST  = LK_IN + 4             ; records the line ate, from the counter
LK_RX_BAD   = LK_IN + 5             ; byte 0 outside $30-$6F
LK_RX_SHORT = LK_IN + 6             ; a short $C0: the $8E flush
LK_IN_SEQ   = LK_IN + 7             ; the counter the next record should carry
LK_IN_ARM   = LK_IN + 8             ; the far end's anchor has been seen
LK_IN_UNDF  = LK_IN + 9             ; an underrun is owed to the next fix
LK_IN_PPAD  = LK_IN + 10            ; the run still being expanded
LK_IN_PN    = LK_IN + 11            ; ...and the frames left in it
LK_IN_N     = LK_IN + 12            ; 16-bit, frames queued since the anchor
LK_IN_TMP   = LK_IN + 14
LK_IN_BUD   = LK_IN + 15            ; pads left in this pass's expansion budget

.segment "LINK"

; Every hook is a jump at a fixed address, because patch.py writes their targets
; into SMB's 32 KB and none may move when this file grows.  Append only.
link_entry:
    jmp link_main
    jmp link_nmi
    jmp link_joypad
    jmp link_menu

.assert link_entry = $6000, lderror, "the link blob must run at $6000"

; SMB's NMI saves no registers and ends in RTI, so it is handed a stack frame
; that returns here — otherwise it would clobber the main thread's A/X/Y.
.proc link_nmi
    bit REG_40AC                    ; watchdog: 12.4892 s unread pulses $4126.2
    inc LK_TICK                     ; the wall clock, and the main loop's: it
    bne :+                          ; has to keep draining THROUGH a held frame
    inc LK_TICK+1                   ; or the hold never ends
:   pha                             ; both paths save all three: rep_flush needs
    txa                             ; X and Y as much as SMB's NMI does
    pha
    tya
    pha
    lda LK_ARMED                    ; link_main has stopped and the mailbox is
    bne @take                       ; idle, so the screen may have the machine
    jsr gate_hold
    bcc @run
    jsr rep_flush
    jsr rep_nak                     ; a held frame is exactly when a gap is open
    inc LK_HELD
    bne :+
    inc LK_HELD+1
:   pla
    tay
    pla
    tax
    pla
    rti

; The connect screen owns the machine from here, and never gives it back: every
; exit is SMB's own reset, which is what puts two replicas in the same state.
; Nothing below returns, so the interrupt frame and the three pushes above it
; are simply abandoned.
;
; This runs at $6000, which no MMC1 mapping can swap out, so it can bank in the
; screen itself with no trampoline in RAM.
@take:
    ldx #$FF
    txs
    lda #$00
    sta LK_APU                      ; the title music is still playing
    sta LK_PPUCTRL                  ; ...and the NMI it came in on is the last
    sta LK_PPUMASK
    sta LK_TAKE
    sta LK_ARMED                    ; or the next NMI takes the machine again

    sta MMC1_PRG                    ; prg = 0, five writes, bit 0 each
    sta MMC1_PRG
    sta MMC1_PRG
    sta MMC1_PRG
    sta MMC1_PRG
    jsr cs::fcns_call_screen

    lda #$02                        ; prg = 2: SMB, and $8000 is Start again
    sta MMC1_PRG
    lsr a
    sta MMC1_PRG
    lsr a
    sta MMC1_PRG
    sta MMC1_PRG
    sta MMC1_PRG
    sta SMB_WARM                    ; A = 0: cold boot, so the LFSR is reseeded
    jmp SMB_RESET

; Only a frame SMB actually plays advances the timeline, which is what makes
; LK_FRAME the same number on both machines and a run's t0 a shared clock.
@run:
    inc LK_FRAME
    bne :+
    inc LK_FRAME+1
:   lda #>@back
    pha
    lda #<@back
    pha
    php
    jmp SMB_NMI
@back:
    jsr rep_nak
    pla
    tay
    pla
    tax
    pla
    rti
.endproc

; Carry set: this machine has no frame to play.  A consumer with an empty ring
; would have to invent one and a producer with a full ring would have to drop
; one, and on a second Famicom either is a permanent desync.  Role 1, the
; spectator, is deliberately not gated — its input ends, and the game is
; expected to play on past it.
.proc gate_hold
    lda LK_REP_ON
    beq @go                         ; no link, and no one to stay in step with
    lda LK_ROLE
    bne @go
; NOT LK_IN_ARM.  The far end's first anchor does not arrive until it has
; something to feed, which is the first seam — so gating on the anchor leaves
; the seam itself ungated, and in_pop's dry-hold replays the pre-roll this file
; exists to delete.  Measured on hardware: 17 invented frames, uncounted.
    lda LK_DUO_ON
    beq @go
    lda SMB_CURPLR
    cmp LK_SIDE
    beq @mine

    lda LK_IN_HOLD
    bne @hold
    lda LK_IN_HEAD
    cmp LK_IN_TAIL
    beq @hold
@go:
    clc
    rts

; A forced fix closes the open run and then pushes the fix, so a state-change
; frame needs two slots, not one.  rep_tick does not check the run close.
@mine:
    lda LK_REP_HEAD
    sec
    sbc LK_REP_KEEP                 ; retained history counts as occupied, and
    and #(REP_SLOTS - 1)            ; the retire pass keeps FREE_MIN clear
    cmp #(REP_SLOTS - 2)
    bcc @go
@hold:
    sec
    rts
.endproc

; SMB's EndlessLoop, replaced.  One pass per frame: the wiki records Super
; Mario Club reading $40D3 once a frame, and a loop that polls it as fast as it
; can is the difference that makes homebrew misbehave where a card does not.
.proc link_main
    lda #$FC
    sta LK_MAGIC
    lda #$71
    sta LK_MAGIC+1
@wait:
; link_menu cannot take the machine itself: cpu2_send holds $40D3 for up to
; ~92 ms and the NMI preempts it routinely, so a screen that jumped away from
; here would leave CPU2 spinning into a reason-$02 reset.  This is the one point
; where link_step has returned and nothing is in flight — grant it here, and
; start no further transaction.
    lda LK_TAKE
    beq @tick
    sta LK_ARMED
    bne @wait
@tick:
    lda LK_TICK
    cmp LK_LAST
    beq @wait
    sta LK_LAST
    inc LK_PASSES
    bne :+
    inc LK_PASSES+1
:   jsr link_step
    jmp @wait
.endproc

; The response ring is the card's to empty, and a transaction started here has
; a whole frame minus SMB's NMI to finish in.  CPU2 gives the card ~435 ms
; before it calls that a stall.
.proc link_rx
    lda #DRAIN_MAX
    sta LK_DRAINN
    lda #IN_BURST
    sta LK_IN_BUD                   ; one expansion budget for the whole pass
@rx:
    jsr in_expand                   ; the pending run first: a full ring, or a
    lda LK_IN_PN                    ; spent budget, stalls the drain rather
    bne @out                        ; than dropping a record
    jsr cpu2_recv
    lda RX_STATUS
    sta LK_LASTRX
    bne @out                        ; $E2 = ring empty, the normal exit
    inc LK_RXN
    bne :+
    inc LK_RXN+1
:   jsr rep_feed
    dec LK_DRAINN
    bne @rx
@out:
    rts
.endproc

.proc link_step
    jsr link_rx

; The drain above is also the send's: CPU2 holds the mailbox while it has a
; response the card has not taken, so a send that has not drained first fails
; with $F2.  Never a spin, never a retry
; inside the frame — a $F2'd packet stays in TX_PAYLOAD for the next pass.
    lda LK_REP_ON
    beq @out
    jsr rep_retire
    inc LK_TX_CNT
    lda LK_TX_CNT
    cmp #TX_PERIOD
    bcc @out
    lda #TX_PERIOD
    sta LK_TX_CNT                   ; hold at the ceiling: retry next pass
    bit REG_40D3
    bvc @out
    bpl @out
    lda LK_TX_PEND
    bne @send
    lda LK_REP_HEAD
    cmp LK_REP_TAIL
    beq @out                        ; the ring is empty
    jsr rep_build
@send:
    lda #$00
    sta LK_TX_CNT
    jsr cpu2_send
    lda TX_STATUS
    sta LK_TXST
    cmp #$F2
    beq @pend
    lda #$00
    sta LK_TX_PEND
    rts
@pend:
    lda #$01
    sta LK_TX_PEND
@out:
    rts
.endproc

; ---------------------------------------------------------------------------
; the replay channel.  The encoder runs in SMB's NMI and the sender in the idle
; thread, so the ring is a real SPSC: the NMI owns head, the main loop owns
; tail, and there is no shared count byte to lose an increment from.
; ---------------------------------------------------------------------------

; SMB's `jsr ReadJoypads`, replaced.  One active pad a frame, from a port or
; from the line, and both roles fall into rep_tick — a spectator re-encoding
; what it consumed is the return channel, so the host compares two streams and
; the checksums say whether SMB stayed with the recording.
;
; A watcher never reads a port at all, which is why JoypadBitMask ($074A, read
; only inside ReadPortBits) does not have to cross the wire.  A duo card reads
; one every frame, so its own port stays de-bounced.
;
; Role 0 is CurrentPlayer-aware: it plays the side LK_SIDE names and takes the
; other side's frames off the line.  $0753 is zero before SMB's first NMI and
; TransposePlayers is its only writer, so a one-player game never leaves the
; local branch.
.proc link_joypad
    lda LK_ROLE
    bne @watch                      ; a watcher owns no side

    lda SMB_CURPLR
    cmp LK_SIDE
    bne @remote

; Our turn.  The far end's echo is the verdict channel, not input, so drop it a
; frame at a time from the consumer's end — the NMI owns tail.  Left to fill it
; stalls in_expand, which wedges link_rx's whole drain and backs CPU2 up.
@local:
    lda LK_IN_HEAD
    sta LK_IN_TAIL
    lda #$00
    sta LK_DUO_FED
    jsr SMB_READJOY
    lda SMB_JOY1
    jmp @have

; Their turn.  There is no arming test and no cushion to wait for: gate_hold
; has already refused the frame if the ring is empty, so reaching here means
; there is a real pad to take and in_pop cannot come up dry.
@remote:
    lda #$01
    sta LK_DUO_FED
    jsr in_pop
    jmp @have

@watch:
    jsr in_pop

; Both slots carry the active pad: GameCoreRoutine reads the one CurrentPlayer
; names (smb.asm:5240) and PauseRoutine reads $06FC (smb.asm:840), so this is
; what makes the two agree.  It also makes port 2 irrelevant, which is what
; determinism wants.
@have:
    sta SMB_JOY1
    sta SMB_JOY2
    jmp rep_tick
.endproc

; SMB's `lda SavedJoypad1Bits` at the head of GameMenuRoutine, replaced.  This
; is the title screen's whole decision: 2 PLAYER GAME asks for a call, and a
; call that came up starts the game.
;
; Y MUST survive — the `ldy #$00` two bytes above is read back at SelectBLogic's
; `cpy #$01` to tell Select from B.  Every path here leaves it alone.  No edge
; detection is needed either: SMB de-bounces Select and Start in ReadPortBits,
; so $06FC carries them only on the press frame.
.proc link_menu
    lda LK_MENU
    bne @start

    lda LK_HAVE                     ; no adapter, no call, and no LaiNES gate
    beq @stock                      ; ever takes another branch
    lda SMB_JOY1
    and #SMB_START_BTN
    beq @stock
    lda SMB_NPLAYERS
    beq @stock                      ; 0 = one player: SMB's own game, untouched

; The screen cannot be taken from here — link_main may be mid-transaction, and
; abandoning one leaves CPU2 spinning on $40D3 into a reason-$02 reset.  Ask,
; and eat the press so SMB does not start the game underneath the answer.
    lda #$01
    sta LK_TAKE
    lda #$00
    sta SMB_JOY1
    sta SMB_JOY2                    ; link_joypad mirrors one into the other, so
    rts                             ; `ora SavedJoypad2Bits` would put it back

@stock:
    lda SMB_JOY1
    rts

; The call is up and the timeline started at the reset behind us.  JumpEngine
; popped its own return address before dispatching here, so the only frame to
; drop is our jsr's, and StartWorld1's rts lands where GameMenuRoutine's would.
@start:
    pla
    pla
    lda #$01
    sta SMB_NPLAYERS
    jmp SMB_STARTW1
.endproc

; The state bits a fix carries, and what rep_tick compares against to know the
; state moved.  A watcher's whole stream is fed by definition, so REP_FEED is
; role 0's alone.
.proc turn_flags
    lda #$00
    ldx SMB_CURPLR
    beq :+
    lda #REP_PLAYER
:   ldx SMB_OPMODE
    cpx #SMB_GAMEMODE
    bne :+
    ora #REP_INGAME
:   ldx LK_DUO_FED
    beq :+
    ora #REP_FEED
:   rts
.endproc

; ...plus the two one-shot bits, which a dropped push goes on owing.
.proc fix_flags
    jsr turn_flags
    ldx LK_REP_NEW
    beq :+
    ora #REP_RESTART
:   ldx LK_IN_UNDF
    beq :+
    ora #REP_UNDER
:   ldx LK_REP_ERR
    beq :+
    ora #REP_DEAD
:   rts
.endproc

; A = the pad SMB latched this frame.  A run is extended while the input holds;
; it closes on a change, on a fix falling due, or before the count wraps.
.proc rep_tick
    sta LK_CUR_PAD
    lda LK_REP_ON
    bne @on
    rts

; A state change forces a fix on the frame it happened, and a forced fix closes
; the open run — so the far end reads the boundary off the record order rather
; than to within a packet.  The compare is against the last fix that LANDED, so
; a boundary dropped by a full ring re-forces itself instead of vanishing.
; A seam does NOT carry REP_RESTART.  It used to, as the delimiter the far
; end's echo was cut on — but a restart reaches in_clear on the receiver, and a
; passenger running a pipeline behind is holding real frames there.  Wiping
; them at every turn change is the exact desync this file now exists to stop.
@on:
    jsr turn_flags
    cmp LK_REP_ST
    beq @nostate
    lda #$01
    sta LK_REP_FIXD
    lda #REP_FIXP
    sta LK_REP_FIXC                 ; the periodic one restarts from the seam
@nostate:
    dec LK_REP_FIXC
    bne :+
    lda #REP_FIXP
    sta LK_REP_FIXC
    lda #$01
    sta LK_REP_FIXD
:
    lda LK_REP_RUN
    beq @norun
    lda LK_REP_FIXD
    bne @close
    lda LK_CUR_PAD
    cmp LK_REP_PAD
    bne @close
    lda LK_REP_RUN
    cmp #REP_MAXRUN
    bcs @close
    inc LK_REP_RUN
    rts

@close:
    lda #$00
    sta LK_KIND
    lda LK_REP_PAD
    ldx LK_REP_RUN
    ldy LK_REP_T
    jsr rep_push

; Falling through is what makes a fix describe the run before it: the state it
; sums is the state at the end of that run, not one frame past it.
@norun:
    lda LK_REP_FIXD
    beq @open
    jsr rep_fix

@open:
    lda LK_CUR_PAD
    sta LK_REP_PAD
    lda #$01
    sta LK_REP_RUN
    lda LK_FRAME
    sta LK_REP_T
@out:
    rts
.endproc

; The fix that closes a run: sums SMB's state, carries the flags, and takes the
; owed one-shot bits with it.  A dropped push leaves them owed and the state is
; re-announced on the next one.
.proc rep_fix
    lda #$00
    sta LK_REP_FIXD
    jsr rep_sum
    lda #REP_KIND
    sta LK_KIND
    jsr fix_flags
    ldx LK_SUM_LO
    ldy LK_SUM_HI
    jsr rep_push
    bcs @out
    jsr turn_flags
    sta LK_REP_ST
    lda #$00
    sta LK_REP_NEW
    sta LK_IN_UNDF
@out:
    rts
.endproc

; A held frame plays nothing, but it must not sit on what the far end is
; waiting for.  The run open when the hold starts is closed here, or a seam
; deadlocks both machines: the owner holding as the turn's new consumer, and
; the passenger holding for the tail of the turn it was never sent.
; A full ring leaves the run open, and the next held frame tries again.
.proc rep_flush
    lda LK_REP_ON
    beq @out
    lda LK_REP_RUN
    beq @state
    lda #$00
    sta LK_KIND
    lda LK_REP_PAD
    ldx LK_REP_RUN
    ldy LK_REP_T
    jsr rep_push
    bcs @out
    lda #$00
    sta LK_REP_RUN

; A turn changes on a held frame — that is what the hold IS at a seam — and
; rep_tick does not run on one, so without this the card never announces its
; own flip and no host tool can slice the session.  The far replica needs no
; telling: its own $0753 moved on the same logical frame.
@state:
    jsr turn_flags
    cmp LK_REP_ST
    beq @out
    jsr rep_fix
@out:
    rts
.endproc

; A/X/Y are the three body bytes, LK_KIND the column.  A full ring drops the
; record and says so; the far end sees the hole in the counter and the next fix
; is what catches what the hole cost.
.proc rep_push
    sta LK_T1
    stx LK_T2
    sty LK_T3
    ldx LK_REP_HEAD
    inx
    txa
    and #(REP_SLOTS - 1)
    cmp LK_REP_KEEP                 ; full is against the history, not the send
    beq @drop                       ; cursor: retained slots are still occupied
    ldx LK_REP_HEAD
    lda LK_KIND
    sta REP_K,x
    lda LK_T1
    sta REP_B1,x
    lda LK_T2
    sta REP_B2,x
    lda LK_T3
    sta REP_B3,x
    inx                             ; head moves last: the consumer must never
    txa                             ; see a slot before its bytes are in it
    and #(REP_SLOTS - 1)
    sta LK_REP_HEAD
    clc                             ; carry says whether it landed
    rts
@drop:
    inc LK_REP_DROP
    sec
    rts
.endproc

; One record off the ring into TX_PAYLOAD.  The kind is ADDED to the counter,
; not ORed: $30 already has that bit, so the kind lives in the offset.
.proc rep_build
    lda #$40
    sta TX_CMD
    lda #REP_LEN
    sta TX_COUNT
    lda #$00
    sta TX_XX
    ldx LK_REP_TAIL
    lda LK_TX_SEQ
    clc
    adc REP_K,x
    sta TX_PAYLOAD+0
    lda REP_B1,x
    sta TX_PAYLOAD+1
    lda REP_B2,x
    sta TX_PAYLOAD+2
    lda REP_B3,x
    sta TX_PAYLOAD+3
    inx
    txa
    and #(REP_SLOTS - 1)
    sta LK_REP_TAIL
    inc LK_REP_TXL
    bne :+
    inc LK_REP_TXH
:   jmp seq_next
.endproc

; The inbound half.  A $C0 of REP_LEN bytes is a record in the same format the
; card sends — the byte-0 span above is what makes it legal in both directions.

; One message, already in RX_*.  Anything not ours is left alone: eating a $80
; teardown here would lose the hangup.
.proc rep_feed
    lda RX_CMD
    cmp #$C0
    beq :+
    rts
:   lda RX_COUNT
    cmp #REP_LEN
    beq :+
    jmp @short

:   lda RX_PAYLOAD+0
    sec
    sbc #SEQ_BASE
    cmp #(2 * SEQ_SPAN)
    bcc :+
    jmp @bad                        ; outside $30-$6F
:   sta LK_IN_TMP                   ; the offset: bit 5 is the kind
    and #SEQ_SPAN
    beq @seq
    lda RX_PAYLOAD+1
    and #REP_RESTART
    beq :+
    jmp @anchor                     ; the anchor takes the column as it finds it
:

; The counter is one column across both kinds, so a gap in it is what the line
; ate.  A spectator still takes the record — its fix catches what the hole
; cost.  A second replica cannot absorb a hole: the record is refused, the
; counter stays on what is missing, and the far end is asked to go back to it.
; The timer re-asks only through silence — records still arriving mean the ask
; is already in flight, and asking again would replay the repair.
@seq:
    lda LK_IN_TMP
    and #(SEQ_SPAN - 1)
    cmp LK_IN_SEQ
    beq @seq_ok
    ldx LK_DUO_ON
    beq @loose
    inc LK_RX_LOST
    bne :+
    dec LK_RX_LOST                  ; saturate rather than wrap to zero
:   lda LK_IN_SEQ
    sta LK_NAKW
    lda #NAK_PERIOD
    ldx LK_NAKP
    bne :+
    lda #$00                        ; the first ask leaves this frame
:   sta LK_NAKC
    lda #$01
    sta LK_NAKP
    rts

@loose:
    lda LK_IN_TMP
    and #(SEQ_SPAN - 1)
    sec
    sbc LK_IN_SEQ
    and #(SEQ_SPAN - 1)
    clc
    adc LK_RX_LOST
    bcc :+
    lda #$FF
:   sta LK_RX_LOST
@seq_ok:
    lda #$00
    sta LK_NAKP                     ; the wanted record arrived: the gap closed
    jsr in_seq_next

    lda LK_IN_TMP
    and #SEQ_SPAN
    bne @fix

; A run under a FEED fix is our own turn coming back.  The counter moved at
; @seq_ok, so the record is acknowledged, not lost: LK_RX_LOST stays honest.
    lda LK_IN_ECHO
    beq :+
    inc LK_IN_ECHON
    bne @out
    dec LK_IN_ECHON                 ; saturate rather than wrap to zero
    rts

    ; [pad][frames][t0].  t0 is the far end's own stamp and we do not need it:
    ; the ring is the clock.
:   lda RX_PAYLOAD+2
    beq @out                        ; a zero-length run is not a frame
    sta LK_IN_PN
    lda RX_PAYLOAD+1
    sta LK_IN_PPAD
@out:
    rts

; A fix that is not the anchor says nothing — unless it asks to go back.
; k counts records back from the next unbuilt one, so zero asks for exactly
; that record and needs nothing.  Re-sending in order regenerates identical
; sequence bytes, so the rewind moves the cursor and the counter and no more.
@fix:
    lda RX_PAYLOAD+1                ; in order — record order is the law here —
    and #REP_FEED                   ; so its FEED bit names the runs behind it
    sta LK_IN_ECHO
    lda RX_PAYLOAD+1
    and #REP_NAK
    beq @out
    lda RX_PAYLOAD+2
    cmp #SEQ_SPAN
    bcs @bad                        ; a wanted outside the counter is garbage
    lda LK_TX_SEQ
    sec
    sbc #SEQ_BASE
    sec
    sbc RX_PAYLOAD+2
    and #(SEQ_SPAN - 1)
    beq @out
    sta LK_IN_TMP                   ; done naming the kind: now it holds k
    lda LK_REP_TAIL
    sec
    sbc LK_REP_KEEP
    and #(REP_SLOTS - 1)
    cmp LK_IN_TMP
    bcc @dead                       ; the history k reaches for is gone
    lda LK_REP_TAIL
    sec
    sbc LK_IN_TMP
    and #(REP_SLOTS - 1)
    sta LK_REP_TAIL
    lda RX_PAYLOAD+2
    clc
    adc #SEQ_BASE
    sta LK_TX_SEQ
    lda #$00
    sta LK_TX_PEND                  ; the packet already built is inside the span
    rts

; Refusing to serve a desync is the one honest answer left: latch it, and every
; fix from here carries REP_DEAD so the far end can say so and stop.
@dead:
    lda #$01
    sta LK_REP_ERR
    rts

; The far end's timeline starts here, so anything already queued is from before
; it and has no place in the stream.
@anchor:
    lda RX_PAYLOAD+1                ; the restart re-bases the latch with the
    and #REP_FEED                   ; rest: a host anchor carries no FEED
    sta LK_IN_ECHO
    jsr in_clear
    jsr in_seq_next
    lda #$01
    sta LK_IN_ARM
    inc LK_IN_EPOCH                 ; the NMI's proof the line was cut here, and
    rts                             ; the only safe cut: in_clear owns LK_IN_PN

@short:
    inc LK_RX_SHORT
    rts
@bad:
    inc LK_RX_BAD
    rts
.endproc

; The pending run into the ring, bounded by the pass's budget.  Head moves last,
; the same rule the outbound ring keeps for the same reason.
.proc in_expand
    lda LK_IN_PN
    beq @out
@next:
    lda LK_IN_BUD
    beq @out
    ldx LK_IN_HEAD
    inx
    cpx LK_IN_TAIL
    beq @full
    lda LK_IN_PPAD
    ldx LK_IN_HEAD
    sta IN_RING,x
    inx
    stx LK_IN_HEAD
    dec LK_IN_BUD
    inc LK_IN_N
    bne :+
    inc LK_IN_N+1
:   dec LK_IN_PN
    bne @next
@out:
    rts
@full:
    inc LK_IN_STALL
    rts
.endproc

; One pad off the ring.  Empty is an underrun: the last pad is held, because a
; spin here would deadlock — the producer is the main loop this NMI interrupted.
.proc in_pop
    lda LK_IN_TAIL
    cmp LK_IN_HEAD
    beq @dry
    ldx LK_IN_TAIL
    lda IN_RING,x
    inx
    stx LK_IN_TAIL
    sta LK_IN_PAD
    rts
@dry:
    lda LK_IN_ARM                   ; before the anchor there is nothing to be
    beq @held                       ; dry of, so it is not an underrun
    lda #$01
    sta LK_IN_UNDF
    inc LK_IN_UNDER
    bne @held
    dec LK_IN_UNDER                 ; saturate rather than wrap to zero
@held:
    lda LK_IN_PAD
    rts
.endproc

; Rewind history is whatever the ring can spare: the oldest sent records are
; retired only when the free floor needs their slots.  Main-loop owned, like
; the two cursors it moves between.
.proc rep_retire
    lda LK_REP_HEAD
    sec
    sbc LK_REP_KEEP
    and #(REP_SLOTS - 1)
    cmp #(REP_SLOTS - FREE_MIN)
    bcc @out
    lda LK_REP_KEEP
    cmp LK_REP_TAIL
    beq @out                        ; nothing sent is left to retire
    clc
    adc #$01
    and #(REP_SLOTS - 1)
    sta LK_REP_KEEP
    jmp rep_retire
@out:
    rts
.endproc

; The ask itself: a fix carrying REP_NAK and the wanted counter, pushed from
; the NMI because the outbound ring's producer is the NMI.  rep_feed arms it
; and owns the pacing; a full ring just tries again next frame.
.proc rep_nak
    lda LK_REP_ON
    beq @out
    lda LK_NAKP
    beq @out
    lda LK_NAKC
    beq @ask
    dec LK_NAKC
@out:
    rts
@ask:
    lda #REP_KIND
    sta LK_KIND
    jsr turn_flags
    ora #REP_NAK
    ldx LK_NAKW
    ldy #$00
    jsr rep_push
    bcs @out
    lda #NAK_PERIOD
    sta LK_NAKC
    rts
.endproc

; The column follows the record that arrived, not the one we expected, so a gap
; is charged once rather than on every record after it.
.proc in_seq_next
    lda LK_IN_TMP
    clc
    adc #$01
    and #(SEQ_SPAN - 1)
    sta LK_IN_SEQ
    rts
.endproc

; The hold is not tidiness: head and tail cannot be cleared in one store, and an
; NMI landing between them sees TAIL != HEAD, pops a stale pad and advances TAIL.
; Either store order leaves that window, so the NMI is told to stand off instead.
.proc in_clear
    lda #$01
    sta LK_IN_HOLD
    lda #$00
    sta LK_IN_HEAD
    sta LK_IN_TAIL
    sta LK_IN_PN
    sta LK_IN_PPAD
    sta LK_IN_N
    sta LK_IN_N+1
    sta LK_IN_HOLD
    rts
.endproc

; One counter across both kinds, in the low half of the span, so the far end
; follows the column without knowing which kind comes next.
.proc seq_next
    inc LK_TX_SEQ
    lda LK_TX_SEQ
    cmp #(SEQ_BASE + SEQ_SPAN)
    bcc :+
    lda #SEQ_BASE
    sta LK_TX_SEQ
:   rts
.endproc

; Fletcher-16 over the state a desync shows up in first.  Order-sensitive, so
; two bytes swapping places is not a match.
.macro SUMB addr
    clc
    lda LK_SUM_LO
    adc addr
    sta LK_SUM_LO
    clc
    adc LK_SUM_HI
    sta LK_SUM_HI
.endmacro

.proc rep_sum
    lda #$00
    sta LK_SUM_LO
    sta LK_SUM_HI
    SUMB $001D                      ; Player_State
    SUMB $0057                      ; Player_X_Speed
    SUMB $006D                      ; Player_PageLoc
    SUMB $0086                      ; Player_X_Position
    SUMB $00CE                      ; Player_Y_Position
    SUMB $0009                      ; FrameCounter
    SUMB $07A7                      ; PseudoRandomBitReg
    SUMB $000E                      ; GameEngineSubroutine
    SUMB $0770                      ; OperMode
    SUMB $075A                      ; NumberofLives
    SUMB $075F                      ; WorldNumber
    SUMB $0760                      ; AreaNumber
    rts
.endproc

; Called by boot.s before the game exists, and again whenever the timeline has
; to start over: the far end is handed a fix before it is handed any input.
;
; Zeroing LK_FRAME is load-bearing, not tidiness: it lives in card SRAM, which
; survives a power cycle, and nothing else clears it — so without this a run's
; t0 is the count since some earlier session, and the far end positions the
; whole timeline on it.
.proc rep_reset
    lda #$00
    sta LK_FRAME
    sta LK_FRAME+1
    sta LK_LAST
    sta LK_ROLE
    sta LK_IN_PAD
    sta LK_REP_ON
    sta LK_REP_HEAD
    sta LK_REP_TAIL
    sta LK_REP_DROP
    sta LK_REP_TXL
    sta LK_REP_TXH
    sta LK_REP_PAD
    sta LK_REP_RUN
    sta LK_REP_T
    sta LK_TX_PEND
    sta LK_TXST
    sta LK_TX_CNT
    sta LK_CUR_PAD
    sta LK_SIDE                     ; the call screen re-asserts this after
    sta LK_REP_ST
    sta LK_DUO_FED
    sta LK_IN_EPOCH
    sta LK_TICK
    sta LK_TICK+1
    sta LK_HELD
    sta LK_HELD+1
    sta LK_IN_HOLD
    sta LK_DUO_ON                   ; the call screen re-asserts this after
    lda #SEQ_BASE
    sta LK_TX_SEQ
    lda #$00                        ; LK_TX_SEQ left SEQ_BASE in A
    sta LK_IN_UNDER
    sta LK_IN_STALL
    sta LK_RX_LOST
    sta LK_RX_BAD
    sta LK_RX_SHORT
    sta LK_IN_SEQ
    sta LK_IN_ARM
    sta LK_IN_UNDF
    sta LK_IN_TMP
    sta LK_IN_BUD
    sta LK_NAKW
    sta LK_NAKP
    sta LK_NAKC
    sta LK_REP_KEEP
    sta LK_REP_ERR
    sta LK_IN_ECHO                  ; SRAM survives a power cycle: a stale
    sta LK_IN_ECHON                 ; latch would eat the first genuine turn
    jsr in_clear
    lda #REP_FIXP
    sta LK_REP_FIXC
    lda #$01
    sta LK_REP_FIXD                 ; a fix is owed immediately...
    sta LK_REP_NEW                  ; ...and it is the one that says "start here"
    rts
.endproc

; A message whose payload is already at TX_PAYLOAD.  boot.s calls this before
; SMB starts, where nothing can interrupt a transaction at all.
.proc link_send
    sta TX_CMD
    stx TX_COUNT
    lda #$00
    sta TX_XX
    jmp cpu2_send
.endproc

.include "lib/cpu2_drv.s"
