# Super Mario Bros as an FCNS card.  `make` builds main.nes.

CA65 = ca65
LD65 = ld65
SMB  = smb-disassembly
LIB  = lib

.PHONY: all clean

all: main.nes

main.nes: smbfcns.o fcns-smb.cfg patch.py
	$(LD65) --dbgfile $@.dbg -C fcns-smb.cfg -o $@ smbfcns.o
	@python3 patch.py $@

smbfcns.o: smbfcns.s boot.s link.s cpu2boot.s music.s callscreen.s \
           $(LIB)/display.s $(LIB)/cpu2_drv.s $(LIB)/font.chr \
           $(SMB)/src/main.asm $(SMB)/src/smb.asm
	$(CA65) -g --debug-info -o $@ smbfcns.s

clean:
	rm -f main.nes main.nes.dbg smbfcns.o
