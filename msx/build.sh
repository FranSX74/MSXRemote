#!/bin/sh
# Build MSXDROP.COM with Nestor80 (N80). Set N80=/path/to/N80 if it is not in PATH.
set -e
cd "$(dirname "$0")"
N80=${N80:-$(command -v N80 || echo ~/Work/msx-screensaver/tools/n80/N80)}
mkdir -p build
"$N80" msxdrop.asm build/MSXDROP.COM --direct-output-write -arl | grep -E 'ERROR|WARN|^Assembly' || true
test -s build/MSXDROP.COM
ls -l build/MSXDROP.COM
