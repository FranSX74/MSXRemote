#!/bin/bash
# End-to-end test of MSXSEND.COM in openMSX (UnapiNet + Nextor).
# Usage: send-test.sh RUNDIR SECONDS ["MSXSEND ARGS"] [server args...]
# Puts test files on the MSX disk, runs MSXSEND on them and compares what
# arrives in the inbox. Uses its own port (18090): the real service can stay on.
set -u
here=$(cd "$(dirname "$0")" && pwd)
run=$(realpath -m "$1"); secs=$2; margs=${3:-'*.BIN A:\DATOS.TXT NOHAY.XYZ 127.0.0.1:18090'}; shift 3 || shift $#
local=$here/local
openmsx=${OPENMSX:-$HOME/.local/openMSX-integracion/bin/openmsx}
fat="python3 -I $here/tools/fat.py $run/hd.dsk"
msxdrop=${MSXDROP:-$here/../pc/dist/msxdrop}

rm -rf "$run"; mkdir -p "$run/files" "$run/inbox" "$run/cfg/msxdrop"
cp --reflink=auto "$local/base.dsk" "$run/hd.dsk"
: > "$run/files/ZERO.BIN"
printf 'x' > "$run/files/ONE.BIN"
head -c 4096 /dev/urandom > "$run/files/K4.BIN"
head -c 4097 /dev/urandom > "$run/files/K4P1.BIN"
head -c 100000 /dev/urandom > "$run/files/K100.BIN"
printf 'Hola desde el MSX\r\n' > "$run/files/DATOS.TXT"
for f in ZERO ONE K4 K4P1 K100; do $fat put "$run/files/$f.BIN" "$f.BIN"; done
$fat put "$run/files/DATOS.TXT" DATOS.TXT
# ONE.BIN is already in the inbox: it must arrive as ONE(1).BIN
printf 'viejo' > "$run/inbox/ONE.BIN"

$fat del AUTOEXEC.BAT
printf 'SET PATH=A:\\\r\nRAMHELPR I\r\nUNAPINET\r\nMSXSEND %s\r\n' "$margs" > "$run/autoexec.bat"
$fat put "$run/autoexec.bat" AUTOEXEC.BAT
$fat put "$here/../msx/build/MSXSEND.COM" MSXSEND.COM

# short path: AF_UNIX sockets have a ~108 byte limit
export XDG_RUNTIME_DIR=/run/user/$(id -u)/msxsend-test XDG_CONFIG_HOME=$run/cfg
rm -rf "$XDG_RUNTIME_DIR"; mkdir -p "$XDG_RUNTIME_DIR"
printf '{"inbox": "%s"}\n' "$run/inbox" > "$run/cfg/msxdrop/config.json"
setsid "$msxdrop" serve --no-ap --no-announce --bind 127.0.0.1 --port 18090 -v "$@" > "$run/server.log" 2>&1 &
sleep 1
if [[ ! -S $XDG_RUNTIME_DIR/msxdrop/control.sock ]]; then
  echo "el servidor no arranca:"; cat "$run/server.log"; exit 99
fi

SECS=$secs SCR=$run/screen.txt HOME=$local/home timeout $((secs + 30)) "$openmsx" \
  -machine Philips_NMS_8250 -ext NextorEmu -ext unapinet -hda "$run/hd.dsk" \
  -script "${TCL:-$here/screen.tcl}" > "$run/openmsx.log" 2>&1

"$msxdrop" status > "$run/status.txt"
python3 -I -c "
import socket,sys
s=socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); s.sendall(b'{\"cmd\":\"quit\"}\n'); s.recv(100)" \
  "$XDG_RUNTIME_DIR/msxdrop/control.sock"

echo "--- screen"
cat "$run/screen.txt"
echo "--- check"
fails=0
check() {  # check FILE-ON-MSX NAME-IN-INBOX
  if [[ -f $run/inbox/$2 ]] && cmp -s "$run/files/$1" "$run/inbox/$2"; then echo "OK    $2"
  else echo "FALLO $2"; fails=$((fails + 1)); fi
}
for f in ZERO K4 K4P1 K100; do check $f.BIN $f.BIN; done
check ONE.BIN 'ONE(1).BIN'
[[ $(cat "$run/inbox/ONE.BIN") == viejo ]] && echo "OK    no pisa ONE.BIN" || { echo "FALLO pisa ONE.BIN"; fails=$((fails + 1)); }
check DATOS.TXT DATOS.TXT
ls -A "$run/inbox" | grep -q '\.part$' && { echo "FALLO quedan temporales"; fails=$((fails + 1)); }
grep -c 'FAULT' "$run/server.log" | sed 's/^/fallos inyectados: /'
exit $fails
