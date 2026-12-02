#!/bin/bash
# openMSX with MSXR loaded in BASIC and the service, to try "msxdrop remote console"
# by hand or from a script: the console needs a real terminal.
# Usage: console-test.sh RUNDIR SECONDS
# When MSXR is connected it writes RUNDIR/READY; RUNDIR/rt.txt holds the
# XDG_RUNTIME_DIR the console must use:
#   XDG_RUNTIME_DIR=$(cat RUNDIR/rt.txt) msxdrop remote console
set -u
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
rm -rf "$1"
run=$(abspath "$1"); secs=$2
dsk=$run/hd.dsk

copy_file "$local/base.dsk" "$dsk"
fat "$dsk" del AUTOEXEC.BAT
printf 'SET PATH=A:\\\r\nRAMHELPR I\r\nUNAPINET\r\nBASIC LOADR.BAS\r\n' > "$run/autoexec.bat"
printf '10 BLOAD"MSXR.BIN",R\r\n' > "$run/autoexec.bas"
fat "$dsk" put "$run/autoexec.bat" AUTOEXEC.BAT
fat "$dsk" put "$run/autoexec.bas" LOADR.BAS
fat "$dsk" put "$here/../msx/build/MSXR.BIN" MSXR.BIN

export XDG_RUNTIME_DIR=$(short_runtime msxdrop-console-test)
echo "$XDG_RUNTIME_DIR" > "$run/rt.txt"
start_server "$run/server.log" --no-ap --bind 127.0.0.1 -v
run_openmsx "$secs" -machine Philips_NMS_8250 -ext ram1mb -ext NextorEmu -ext unapinet -hda "$dsk" > "$run/openmsx.log" 2>&1 &
emu=$!
for _ in $(seq 60); do
  if "$msxdrop" status --json | grep -Eq '"remote": ?\{"connected": ?true'; then
    : > "$run/READY"; echo "MSXR conectado"; break
  fi
  sleep 1
done
wait $emu
stop_server
