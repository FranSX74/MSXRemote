# Product

<!-- impeccable:product-schema 1 -->

## Platform

web

## Stack

Static single-file page (`pc/web/index.html`: HTML, CSS and JavaScript inline, no external resources), served by the `msxdrop` Python service (standard library only) at `http://localhost:8090/`. Delegated to Claude and confirmed by the user ("déjala hecha").

## Users

- MSX hobbyists with real hardware (MSX1/MSX2/MSXBook/SM-X with a UNAPI network cartridge or ESP), on Windows, macOS or Linux, sitting next to the MSX.
- MSX developers who move binaries and BASIC programs to real hardware, run them and look at the result from the PC.

## Product Purpose

MSXRemote links an MSX with the PC over the local network: files both ways and control of the MSX from the PC. The web page does everything the Omarchy bar plugin does, for people who do not use Omarchy.

## Positioning

The MSX always opens the connection (works with weak ESP stacks), and MSXR lets the PC type on the MSX and read its text screen while BASIC waits for a key. No other tool combines PC→MSX, MSX→PC and remote BASIC control over UNAPI.

## Operating Context

- PC side: the `msxdrop` service; Omarchy plugin; CLI (`msxdrop send`, `remote …`, `inbox`).
- MSX side: `MSXDROP.COM` (receives), `MSXSEND.COM` (sends), `MSXR.BIN` (`BLOAD"MSXR.BIN",R`, resident in BASIC).
- The ESP is slow: screen reads every 0.5 s for 3 s after a key, every 2 s when idle.

## Capabilities and Constraints

- Send files to the MSX (queue, progress, cancel, recent, resend, overwrite).
- Receive files from MSXSEND into a configurable folder (default Downloads/MSX); never overwrites (NAME(1).EXT).
- MSXR: text screen (SCREEN 0/1, 40/80 columns), type keys, paste text (accents mapped to the MSX charset, lines up to 255 characters), get/put files. CTRL+STOP cannot be sent. MSXR serves only while the MSX waits for a key; files are refused while the MSX is in MSX-DOS.
- The page answers only to this PC (loopback, Host check, custom header), because port 8090 is open to the LAN for the MSX.
- Language: the browser's, Spanish or English.

## Brand Commitments

- Name MSXRemote; programs MSXDROP, MSXSEND, MSXR; CLI `msxdrop`.
- MSXR shows a magenta (MSX colour 13) cursor while the PC can drive the MSX; the user chose it.
- Plain, direct Spanish; no emojis.

## Evidence on Hand

- Measured on a real MSXBook: screen read 0.28 s, typing 0.35 s, 100 KB round trip 12 s.
- No screenshots, testimonials or user counts exist; do not invent them.

## Product Principles

1. The MSX is the slow, fragile side: never flood it; show honestly when it is busy.
2. Nothing is lost or overwritten without the user asking.
3. Same capabilities everywhere: CLI, Omarchy plugin and web page.
4. Works offline on a home network.
