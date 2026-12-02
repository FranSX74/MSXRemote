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
msxdrop=${MSXDROP:-$here/../pc/dist/msxdrop}

mkdir -p "$run"
cp --reflink=auto "$local/base.dsk" "$run/hd.dsk"
$fat del AUTOEXEC.BAT
printf 'SET PATH=A:\\\r\nRAMHELPR I\r\nUNAPINET\r\nBASIC LOADR.BAS\r\n' > "$run/autoexec.bat"
printf '10 BLOAD"MSXR.BIN",R\r\n' > "$run/autoexec.bas"
$fat put "$run/autoexec.bat" AUTOEXEC.BAT
$fat put "$run/autoexec.bas" LOADR.BAS
$fat put "$here/../msx/build/MSXR.BIN" MSXR.BIN

fails=0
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
  "$msxdrop" status --json | grep -Eq '"remote": ?\{"connected": ?true' && break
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

# files both ways
mkdir -p "$run/files" "$run/back"
: > "$run/files/zero.bin"
printf 'x' > "$run/files/one.bin"
head -c 2048 /dev/urandom > "$run/files/k2.bin"
head -c 100000 /dev/urandom > "$run/files/k100.bin"
for f in zero one k2 k100; do
  t0=$(date +%s.%N)
  "$msxdrop" remote put "$run/files/$f.bin" "${f^^}.BIN" -o
  "$msxdrop" remote get "${f^^}.BIN" "$run/back/$f.bin"
  t1=$(date +%s.%N)
  if cmp -s "$run/files/$f.bin" "$run/back/$f.bin"; then echo "OK    $f ida y vuelta"; else echo "FALLO $f"; fails=$((fails + 1)); fi
  python3 -c "import sys,os; a,b=map(float,sys.argv[1:3]); n=os.path.getsize(sys.argv[3]); print(f'      {n} B en {b-a:.2f} s')" "$t0" "$t1" "$run/files/$f.bin"
done
"$msxdrop" remote put "$run/files/one.bin" "ONE.BIN" && { echo "FALLO: sobrescribe sin -o"; fails=$((fails + 1)); } || echo "OK    no sobrescribe sin -o"
# the normal queue (bar panel, msxdrop send) goes through MSXR too
head -c 30000 /dev/urandom > "$run/files/cola.dat"
"$msxdrop" send "$run/files/cola.dat" > /dev/null
for _ in $(seq 30); do "$msxdrop" status | grep -q ' ok .*COLA.DAT' && break; sleep 1; done
"$msxdrop" remote get COLA.DAT "$run/back/cola.dat" > /dev/null
if cmp -s "$run/files/cola.dat" "$run/back/cola.dat"; then echo "OK    cola por MSXR"; else echo "FALLO cola por MSXR"; fails=$((fails + 1)); fi
printf '10 CLS\r\n20 FOR I=1 TO 5\r\n30 PRINT "CUADRADO";I;"=";I*I\r\n40 NEXT\r\n' > "$run/files/cuad.bas"
"$msxdrop" remote run "$run/files/cuad.bas" > "$run/run.txt"
echo "--- remote run"; cat "$run/run.txt"
grep -q "CUADRADO 5 = 25" "$run/run.txt" && echo "OK    remote run" || { echo "FALLO remote run"; fails=$((fails + 1)); }

# CALL MSXR from direct mode and from a program (it must go on with the next statement)
"$msxdrop" remote type 'NEW\nCLS\nCALL MSXR\n10 _MSXR:PRINT "SIGUE";2+3\nRUN\nCALL MSXR("9.9.9")\nCALL NOEXISTE\n'
sleep 1
"$msxdrop" remote screen > "$run/call.txt"
echo "--- CALL"; grep -v '^$' "$run/call.txt"
grep -q "MSXR: conectado a 127.0.0.1:8092" "$run/call.txt" && echo "OK    CALL MSXR" || { echo "FALLO CALL MSXR"; fails=$((fails + 1)); }
grep -q "SIGUE 5" "$run/call.txt" && echo "OK    _MSXR en programa sigue" || { echo "FALLO _MSXR en programa"; fails=$((fails + 1)); }
grep -q "Uso: CALL MSXR" "$run/call.txt" && echo "OK    argumento malo" || { echo "FALLO argumento malo"; fails=$((fails + 1)); }
grep -q "Syntax error" "$run/call.txt" && echo "OK    otros CALL dan error" || { echo "FALLO otros CALL"; fails=$((fails + 1)); }

wait $emu
python3 -I -c "
import socket,sys
s=socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); s.sendall(b'{\"cmd\":\"quit\"}\n'); s.recv(100)" \
  "$XDG_RUNTIME_DIR/msxdrop/control.sock"
for want in "LINEA 7" "LINEA 14" "LINEA 21"; do
  grep -q "$want" "$run/remote-screen.txt" && echo "OK    $want" || { echo "FALLO $want"; fails=$((fails + 1)); }
done
exit $fails
