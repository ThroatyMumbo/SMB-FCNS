# SMB FCNS

A patch for Super Mario Bros. that allows it to run on the Famicom Network System.

Why? So you can play against your friends, of course! Not that anybody would actually do this.
There's much easier ways in 2026 to play Super Mario Bros. online against others.

Like most of my projects, this is really just a neat proof of concept.

---

## What you need

`cc65` (ca65 + ld65), `make`, and `python3`.

```sh
sudo apt install cc65 make python3
```

**The base ROM**, obviously (MD5 `811b027eaf99c2def7b933c5208636de`). The build reads the game's CHR data straight out of it.

**The disassembly**, see Setup below.

## Setup

```sh
git clone https://github.com/threecreepio/smb-disassembly
cp "/path/to/Super Mario Bros. (World).nes" smb-disassembly/
```

## Build

```sh
make            # -> main.nes
make clean
```

## Hardware

If you really want to try this yourself:
- Two Famicoms + FCNS units (ideally rev11+)
- Two [Flash-FNS](https://github.com/benboldtumd/flash-fns) carts, or any FCNS flash cart for running custom software
- A phone line simulator (either DLE-200B or DLE-300) or **an actual landline** (untested)
- Phone cables, of course

Live demo using a DLE-200B phone sim: https://youtu.be/xiyCKUl93Uo?t=3007
