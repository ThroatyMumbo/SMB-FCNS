#!/usr/bin/env python3
"""Point SMB's four hooks at the resident link service, in the built image.

The disassembly is a vendor tree that is never edited and ca65 cannot overwrite
bytes it has already emitted, so the hooks go in after ld65.  Eleven bytes, and
they are the whole of what this port changes in the game:

    EndlessLoop   jmp EndlessLoop  ->  jmp $6000    the main thread, 3 bytes
    $FFFA         NMI vector       ->  $6003        the watchdog thunk, 2 bytes
    NMI $80E7     jsr ReadJoypads  ->  jsr $6006    the replay tap, 3 bytes
    $8247         lda SavedJoypad1 ->  jsr $6009    the title screen, 3 bytes

Every address is found in the image rather than taken from a symbol file, so a
mismatched build fails loudly here instead of at run time.  A rebuilt image is
pristine, which makes this idempotent by detection.

The tap has to be where it is and not later: $06FC is overwritten in the same
frame by GameCoreRoutine, AutoControlPlayer and DisJoyp, so anything sampled
after the NMI is the engine's fake input rather than the pad.
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
IMG = os.path.join(HERE, "main.nes")

LINK_MAIN = 0x6000          # link.s: jmp link_main
LINK_NMI = 0x6003           # link.s: jmp link_nmi
LINK_JOY = 0x6006           # link.s: jmp link_joypad
LINK_MENU = 0x6009          # link.s: jmp link_menu
SMB_NMI = 0x8082            # NonMaskableInterrupt, which link.s hands control to
SMB_READJOY = 0x8E5C        # ReadJoypads, which link_joypad calls for itself
SMB_STARTW1 = 0x82E6        # StartWorld1, which link_menu jumps into
BANK2 = 16 + 2 * 16384      # SMB's 32 KB starts here, mapped at $8000

# ReadJoypads' first ten bytes: strobe $4016 high then low, x = port 1.
READJOY_HEAD = bytes([0xA9, 0x01, 0x8D, 0x16, 0x40, 0x4A, 0xAA, 0x8D, 0x16, 0x40])

# GameMenuRoutine's first ten: ldy #$00 / lda $06FC / ora $06FD / cmp #Start.
# The hook replaces the `lda`, two bytes in.
MENU_HEAD = bytes([0xA0, 0x00, 0xAD, 0xFC, 0x06, 0x0D, 0xFD, 0x06, 0xC9, 0x10])
MENU_OFF = 2

# StartWorld1: jsr LoadAreaPointer / inc Hidden1UpFlag / inc OffScr_Hidden1UpFlag.
STARTW1_HEAD = bytes([0x20, 0x03, 0x9C, 0xEE, 0x5D, 0x07, 0xEE, 0x64, 0x07])


def find_idle_loop(img):
    """The one JMP in SMB's 32 KB whose target is itself."""
    hits = [i for i in range(BANK2, BANK2 + 32768 - 2)
            if img[i] == 0x4C and
            (img[i + 1] | (img[i + 2] << 8)) == 0x8000 + (i - BANK2)]
    if len(hits) != 1:
        sys.exit(f"want exactly one self-jump in SMB's 32 KB, found {len(hits)}")
    return hits[0]


def target_is_readjoypads(img, addr):
    """Does $addr in SMB's 32 KB begin with the joypad strobe?"""
    if not 0x8000 <= addr <= 0xFFFF - len(READJOY_HEAD):
        return False
    off = BANK2 + addr - 0x8000
    return img[off:off + len(READJOY_HEAD)] == READJOY_HEAD


def find_joypad_call(img):
    """The one JSR in SMB's 32 KB that reaches ReadJoypads."""
    hits = [i for i in range(BANK2, BANK2 + 32768 - 2)
            if img[i] == 0x20 and
            target_is_readjoypads(img, img[i + 1] | (img[i + 2] << 8))]
    if len(hits) != 1:
        sys.exit(f"want exactly one jsr ReadJoypads in SMB's 32 KB, "
                 f"found {len(hits)}")
    tgt = img[hits[0] + 1] | (img[hits[0] + 2] << 8)
    if tgt != SMB_READJOY:
        sys.exit(f"ReadJoypads is at ${tgt:04X}, not ${SMB_READJOY:04X} — "
                 f"link.s calls the wrong address")
    return hits[0]


def find_once(img, head, what):
    """The one place `head` appears in SMB's 32 KB."""
    hits = [i for i in range(BANK2, BANK2 + 32768 - len(head))
            if img[i:i + len(head)] == head]
    if len(hits) != 1:
        sys.exit(f"want exactly one {what} in SMB's 32 KB, found {len(hits)}")
    return hits[0]


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else IMG
    img = bytearray(open(path, "rb").read())
    vec = BANK2 + 32768 - 6                     # $FFFA

    if (img[vec] | (img[vec + 1] << 8)) == LINK_NMI:
        print(f"{os.path.basename(path)}: already patched")
        return 0

    nmi = img[vec] | (img[vec + 1] << 8)
    if nmi != SMB_NMI:
        sys.exit(f"SMB's NMI vector is ${nmi:04X}, not ${SMB_NMI:04X} — "
                 f"link.s hands control to the wrong address")

    idle = find_idle_loop(img)
    joy = find_joypad_call(img)
    menu = find_once(img, MENU_HEAD, "GameMenuRoutine head") + MENU_OFF
    # link_menu jumps into StartWorld1 by address, so prove it is where link.s
    # says it is.
    w1 = 0x8000 + find_once(img, STARTW1_HEAD, "StartWorld1") - BANK2
    if w1 != SMB_STARTW1:
        sys.exit(f"StartWorld1 is at ${w1:04X}, not ${SMB_STARTW1:04X} — "
                 f"link_menu jumps to the wrong address")

    img[idle:idle + 3] = bytes([0x4C, LINK_MAIN & 0xFF, LINK_MAIN >> 8])
    img[vec:vec + 2] = bytes([LINK_NMI & 0xFF, LINK_NMI >> 8])
    img[joy:joy + 3] = bytes([0x20, LINK_JOY & 0xFF, LINK_JOY >> 8])
    img[menu:menu + 3] = bytes([0x20, LINK_MENU & 0xFF, LINK_MENU >> 8])
    open(path, "wb").write(img)

    print(f"{os.path.basename(path)}: patched 11 bytes")
    print(f"  ${0x8000 + idle - BANK2:04X}  EndlessLoop -> jmp ${LINK_MAIN:04X}")
    print(f"  $FFFA  NMI ${SMB_NMI:04X} -> ${LINK_NMI:04X}")
    print(f"  ${0x8000 + joy - BANK2:04X}  jsr ReadJoypads -> jsr ${LINK_JOY:04X}")
    print(f"  ${0x8000 + menu - BANK2:04X}  lda SavedJoypad1Bits -> "
          f"jsr ${LINK_MENU:04X}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
