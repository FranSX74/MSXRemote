#!/bin/sh
# Build MSXDROP.COM, MSXSEND.COM and MSXR.BIN with Nestor80 (N80). Set N80=/path/to/N80 if it is not in PATH.
set -e
cd "$(dirname "$0")"
N80=${N80:-$(command -v N80 || echo ~/Work/msx-screensaver/tools/n80/N80)}
mkdir -p build
"$N80" msxdrop.asm build/MSXDROP.COM --direct-output-write -arl | grep -E 'ERROR|WARN|^Assembly' || true
"$N80" msxsend.asm build/MSXSEND.COM --direct-output-write -arl | grep -E 'ERROR|WARN|^Assembly' || true
"$N80" msxr.asm build/MSXR.BIN --direct-output-write -arl | grep -E 'ERROR|WARN|^Assembly' || true
test -s build/MSXDROP.COM && test -s build/MSXSEND.COM && test -s build/MSXR.BIN
ls -l build/MSXDROP.COM build/MSXSEND.COM build/MSXR.BIN
