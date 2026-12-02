#!/bin/bash
# End-to-end test in openMSX with the UnapiNet extension and Nextor.
# Usage: emu-test.sh RUNDIR SECONDS "MSXDROP ARGS" [server args...]
# RUNDIR/files holds the files to send. Needs test/local/{base.dsk,home}
# (see test/README.md) and the openMSX build with UnapiNet (OPENMSX=...).
set -u
here=$(cd "$(dirname "$0")" && pwd)
. "$here/lib.sh"
run=$(abspath "$1"); secs=$2; margs=$3; shift 3
dsk=$run/hd.dsk

copy_file "$local/base.dsk" "$dsk"
fat "$dsk" del AUTOEXEC.BAT
printf 'SET PATH=A:\\\r\nRAMHELPR I\r\nUNAPINET\r\nMSXDROP %s\r\n' "$margs" > "$run/autoexec.bat"
fat "$dsk" put "$run/autoexec.bat" AUTOEXEC.BAT
fat "$dsk" put "$here/../msx/build/MSXDROP.COM" MSXDROP.COM

export XDG_RUNTIME_DIR=$(short_runtime msxdrop-emu-test)
start_server "$run/server.log" --no-ap --bind 127.0.0.1 -v "$@"
"$msxdrop" send "$run"/files/* > "$run/queue.txt"
# files-o/: sent with overwrite
if [[ -d $run/files-o ]]; then "$msxdrop" send -o "$run"/files-o/* >> "$run/queue.txt"; fi
cat "$run/queue.txt"

run_openmsx "$secs" -machine Philips_NMS_8250 -ext NextorEmu -ext unapinet -hda "$dsk" > "$run/openmsx.log" 2>&1

"$msxdrop" status > "$run/status.txt"
stop_server

echo "--- screen"
cat "$run/screen.txt"
echo "--- check"
mkdir -p "$run/got"
fails=0
while IFS= read -r line; do
  line=${line%$'\r'}
  name=$(awk '{print $1}' <<<"$line")
  path=$(sed -E 's/^[^ ]+ +[0-9]+  //' <<<"$line")
  fat "$dsk" get "$name" "$run/got/$name"
  if [[ -f $run/got/$name ]] && cmp -s "$run/got/$name" "$path"; then
    echo "OK    $name"
  else
    echo "FALLO $name"; fails=$((fails + 1))
  fi
done < "$run/queue.txt"
grep -c 'FAULT' "$run/server.log" | sed 's/^/fallos inyectados: /'
fat "$dsk" ls | grep -F 'MSXDROP.$$$' && echo "AVISO: queda el temporal"
exit $fails
