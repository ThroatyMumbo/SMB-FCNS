; smbfcns.s — Super Mario Bros, built as an FCNS card with a link beside it.
; The disassembly under smb-disassembly/ is a vendor clone and stays untouched;
; patch.py applies the eleven bytes that reach link.s, after ld65.

.include "smb-disassembly/src/main.asm"

; smb.asm's .charmap maps ASCII onto SMB's own tile numbers, and it is still in
; force here — it would translate our strings, and `'0'-1` in display.s's
; decimal printer underflows to -1.  Everything of SMB's is already emitted, so
; putting it back to identity affects nothing but the code below.
.repeat 256, i
    .charmap i, i
.endrepeat

; boot.s comes first because fcns_boot has to own the first byte of the BOOT
; segment: $8000 is where both power-on mappings and both recovery stubs land.
.include "boot.s"

; display.s defines PPU_STATUS and PPU_DATA, which smb.asm has already defined.
; A scope keeps both sets and costs nothing at run time; callscreen.s reaches
; the text engine as disp::, so this has to be assembled before it — a scope
; cannot be forward-referenced the way a label can.
.scope disp
.segment "BOOT"
.reloc                          ; smb.asm's .org leaves absolute mode in force,
                                ; and it survives a .segment — without this its
                                ; own forward `jsr`s assemble as zero page
.include "lib/display.s"
font_data:
    .incbin "lib/font.chr"
.endscope

.include "cpu2boot.s"
.include "music.s"
.include "callscreen.s"
.include "link.s"
