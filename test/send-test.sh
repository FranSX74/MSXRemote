#!/bin/bash
# End-to-end test of MSXSEND.COM in openMSX (UnapiNet + Nextor).
# Usage: send-test.sh RUNDIR SECONDS ["MSXSEND ARGS"] [server args...]
# Puts test files on the MSX disk, runs MSXSEND on them and compares what
# arrives in the inbox. Uses its own port (18090): the real service can stay on.
set -u
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
rm -rf "$1"
run=$(abspath "$1"); secs=$2; margs=${3:-'*.BIN A:\DATOS.TXT NOHAY.XYZ 127.0.0.1:18090'}; shift 3 || shift $#
dsk=$run/hd.dsk

mkdir -p "$run/files" "$run/inbox" "$run/cfg/msxdrop"
copy_file "$local/base.dsk" "$dsk"
: > "$run/files/ZERO.BIN"
printf 'x' > "$run/files/ONE.BIN"
head -c 4096 /dev/urandom > "$run/files/K4.BIN"
head -c 4097 /dev/urandom > "$run/files/K4P1.BIN"
head -c 100000 /dev/urandom > "$run/files/K100.BIN"
printf 'Hola desde el MSX\r\n' > "$run/files/DATOS.TXT"
for f in ZERO ONE K4 K4P1 K100; do fat "$dsk" put "$run/files/$f.BIN" "$f.BIN"; done
fat "$dsk" put "$run/files/DATOS.TXT" DATOS.TXT
# ONE.BIN is already in the inbox: it must arrive as ONE(1).BIN
printf 'viejo' > "$run/inbox/ONE.BIN"

fat "$dsk" del AUTOEXEC.BAT
printf 'SET PATH=A:\\\r\nRAMHELPR I\r\nUNAPINET\r\nMSXSEND %s\r\n' "$margs" > "$run/autoexec.bat"
fat "$dsk" put "$run/autoexec.bat" AUTOEXEC.BAT
fat "$dsk" put "$here/../msx/build/MSXSEND.COM" MSXSEND.COM

export XDG_RUNTIME_DIR=$(short_runtime msxsend-test) XDG_CONFIG_HOME=$(winpath "$run/cfg")
inbox=$(winpath "$run/inbox")
printf '{"inbox": "%s"}\n' "$inbox" > "$run/cfg/msxdrop/config.json"
start_server "$run/server.log" --no-ap --no-announce --bind 127.0.0.1 --port 18090 -v "$@"

run_openmsx "$secs" -machine Philips_NMS_8250 -ext NextorEmu -ext unapinet -hda "$dsk" > "$run/openmsx.log" 2>&1

"$msxdrop" status > "$run/status.txt"
stop_server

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
