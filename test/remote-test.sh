#!/bin/bash
# End-to-end test of MSXR (the resident agent) in openMSX.
# Usage: remote-test.sh RUNDIR SECONDS
# Boots Nextor, enters BASIC, BLOADs MSXR.BIN, then drives the MSX from the PC:
# types a program, runs it and reads the screen.
set -u
here=$(cd "$(dirname "$0")" && pwd)
run=$(realpath "$1"); secs=$2
local=$here/local
openmsx=${OPENMSX:-$HOME/.local/openMSX-integracion/bin/openmsx}
fat="python3 -I $here/tools/fat.py $run/hd.dsk"
msxdrop=$here/../pc/msxdrop

mkdir -p "$run"
cp --reflink=auto "$local/base.dsk" "$run/hd.dsk"
$fat del AUTOEXEC.BAT
printf 'SET PATH=A:\\\r\nRAMHELPR I\r\nUNAPINET\r\nBASIC LOADR.BAS\r\n' > "$run/autoexec.bat"
printf '10 BLOAD"MSXR.BIN",R\r\n' > "$run/autoexec.bas"
$fat put "$run/autoexec.bat" AUTOEXEC.BAT
$fat put "$run/autoexec.bas" LOADR.BAS
$fat put "$here/../msx/build/MSXR.BIN" MSXR.BIN

export XDG_RUNTIME_DIR=$run/rt
mkdir -p "$XDG_RUNTIME_DIR"
setsid "$msxdrop" serve --no-ap --bind 127.0.0.1 -v > "$run/server.log" 2>&1 &
sleep 1
if [[ ! -S $XDG_RUNTIME_DIR/msxdrop/control.sock ]]; then
  echo "el servidor no arranca:"; cat "$run/server.log"; exit 99
fi

SECS=$secs SCR=$run/screen.txt HOME=$local/home timeout $((secs + 30)) "$openmsx" \
  -machine Philips_NMS_8250 -ext ram1mb -ext NextorEmu -ext unapinet -hda "$run/hd.dsk" \
  -script "${TCL:-$here/screen.tcl}" > "$run/openmsx.log" 2>&1 &
emu=$!

# wait for the agent
for _ in $(seq 60); do
  "$msxdrop" status --json | grep -q '"remote": {"connected": true' && break
  sleep 1
done
"$msxdrop" remote info
t0=$(date +%s.%N)
"$msxdrop" remote type 'CLS\n10 FOR I=1 TO 3: PRINT "LINEA";I*7: NEXT\nRUN\n'
t1=$(date +%s.%N)
sleep 2
"$msxdrop" remote screen > "$run/remote-screen.txt"
t2=$(date +%s.%N)
echo "--- remote screen"
cat "$run/remote-screen.txt"
python3 -c "import sys; a,b,c=map(float,sys.argv[1:]); print(f'teclear: {b-a:.2f} s  leer pantalla: {c-b-2:.2f} s')" "$t0" "$t1" "$t2"
"$msxdrop" remote type 'PRINT FRE(0)\n'
sleep 1
"$msxdrop" remote screen | tail -4

wait $emu
python3 -I -c "
import socket,sys
s=socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); s.sendall(b'{\"cmd\":\"quit\"}\n'); s.recv(100)" \
  "$XDG_RUNTIME_DIR/msxdrop/control.sock"
fails=0
for want in "LINEA 7" "LINEA 14" "LINEA 21"; do
  grep -q "$want" "$run/remote-screen.txt" && echo "OK    $want" || { echo "FALLO $want"; fails=$((fails + 1)); }
done
exit $fails
