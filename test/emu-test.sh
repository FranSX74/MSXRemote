#!/bin/bash
# End-to-end test in openMSX with the UnapiNet extension and Nextor.
# Usage: emu-test.sh RUNDIR SECONDS "MSXDROP ARGS" [server args...]
# RUNDIR/files holds the files to send. Needs test/local/{base.dsk,home}
# (see test/README.md) and the openMSX build with UnapiNet.
set -u
here=$(cd "$(dirname "$0")" && pwd)
run=$(realpath "$1"); secs=$2; margs=$3; shift 3
local=$here/local
openmsx=${OPENMSX:-$HOME/.local/openMSX-integracion/bin/openmsx}
fat="python3 -I $here/tools/fat.py $run/hd.dsk"
msxdrop=${MSXDROP:-$here/../pc/dist/msxdrop}

cp --reflink=auto "$local/base.dsk" "$run/hd.dsk"
$fat del AUTOEXEC.BAT
printf 'SET PATH=A:\\\r\nRAMHELPR I\r\nUNAPINET\r\nMSXDROP %s\r\n' "$margs" > "$run/autoexec.bat"
$fat put "$run/autoexec.bat" AUTOEXEC.BAT
$fat put "$here/../msx/build/MSXDROP.COM" MSXDROP.COM

export XDG_RUNTIME_DIR=$run/rt
mkdir -p "$XDG_RUNTIME_DIR"
setsid "$msxdrop" serve --no-ap --bind 127.0.0.1 -v "$@" > "$run/server.log" 2>&1 &
sleep 1
if [[ ! -S $XDG_RUNTIME_DIR/msxdrop/control.sock ]]; then
  echo "el servidor no arranca:"; cat "$run/server.log"; exit 99
fi
"$msxdrop" send "$run"/files/* > "$run/queue.txt"
# files-o/: sent with overwrite
if [[ -d $run/files-o ]]; then "$msxdrop" send -o "$run"/files-o/* >> "$run/queue.txt"; fi
cat "$run/queue.txt"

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
mkdir -p "$run/got"
fails=0
while IFS= read -r line; do
  name=$(awk '{print $1}' <<<"$line")
  path=$(sed -E 's/^[^ ]+ +[0-9]+  //' <<<"$line")
  $fat get "$name" "$run/got/$name"
  if [[ -f $run/got/$name ]] && cmp -s "$run/got/$name" "$path"; then
    echo "OK    $name"
  else
    echo "FALLO $name"; fails=$((fails + 1))
  fi
done < "$run/queue.txt"
grep -c 'FAULT' "$run/server.log" | sed 's/^/fallos inyectados: /'
$fat ls | grep -F 'MSXDROP.$$$' && echo "AVISO: queda el temporal"
exit $fails
