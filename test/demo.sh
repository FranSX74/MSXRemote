#!/bin/bash
# Demo for a screen recording: the PC drives an MSX2 in QblueMSX through MSXR.
#   demo.sh boot   start QblueMSX (NMS 8250 512K + Nextor + UnapiNet) in BASIC
#   demo.sh run    the show (MSXR must be loaded: BLOAD"MSXR.BIN",R)
# Uses the msxdrop service that is running (msxdrop on).
set -u
here=$(cd "$(dirname "$0")" && pwd)
m=${MSXDROP:-$here/../pc/dist/msxdrop}
files=$here/demo
disk=$here/local/demo.dsk
slow=${SLOW:-0.07}

say() { printf '\n\033[1;36m# %s\033[0m\n' "$*"; sleep "${PAUSE:-2}"; }
type_() { "$m" remote type --slow "$slow" "$1"; }
wait_ok() {  # until the last text line is Ok (or A:\> in DOS)
  for _ in $(seq 120); do
    "$m" remote screen 2>/dev/null | grep -v '^ *$' | grep -v '^color' | tail -2 | grep -qE "^(Ok|${1:-Ok})" && return
    sleep 1
  done
}

case ${1:-} in
boot)
  if [[ ! -f $disk ]]; then
    fat="python3 -I $here/tools/fat.py $disk"
    cp "$here/local/base.dsk" "$disk"
    $fat del AUTOEXEC.BAT
    printf 'RAMHELPR I AUTOEXE2.BAT\r\n' > "$here/local/demo-a.bat"
    printf 'SET PATH=A:\\\r\nUNAPINET\r\nBASIC\r\n' > "$here/local/demo-a2.bat"
    $fat del AUTOEXE2.BAT
    $fat put "$here/local/demo-a.bat" AUTOEXEC.BAT
    $fat put "$here/local/demo-a2.bat" AUTOEXE2.BAT
  fi
  fat="python3 -I $here/tools/fat.py $disk"
  for f in MSXR.BIN SALUDO.BAS DIBUJO.BAS; do $fat del $f 2>/dev/null; done
  $fat put "$here/../msx/build/MSXR.BIN" MSXR.BIN
  c=$HOME/.config/bluemsx/Cartridges
  setsid "${QBLUEMSX:-$HOME/Work/blueMSX-plus/build-dev/bin/qbluemsx}" \
    /machine "MSX2 - NMS-8250 512K test" \
    /rom1 "$c/Nextor-2.1.0-beta2.SunriseIDE.emulators.ROM" /romtype1 SunriseIDE \
    /special2 UNAPINET /hd1 "$disk" --agentcontrol full > "$here/local/demo-qb.log" 2>&1 &
  ;;
run)
  say "Esperando a que MSXR conecte con el PC"
  until "$m" remote info 2>/dev/null | grep -Eq '"connected": ?true'; do sleep 1; done
  "$m" remote info

  say "1. Tecleo un programa en BASIC desde el PC"
  type_ 'CLS\n'
  type_ '10 FOR I=1 TO 6\n20 PRINT TAB(I*2);"Hola desde el PC!";I\n30 NEXT\n'
  type_ 'LIST\nRUN\n'
  wait_ok

  say "2. Leo la pantalla del MSX desde el PC"
  "$m" remote screen

  say "3. Mando un programa del PC al MSX, lo cargo y lo ejecuto"
  cat "$files/dibujo.bas"
  "$m" remote put "$files/dibujo.bas" DIBUJO.BAS -o
  type_ 'LOAD"DIBUJO.BAS"\nRUN\n'
  wait_ok

  say "4. Escribo un programa en el MSX, lo guardo y me lo traigo al PC"
  type_ 'NEW\nCLS\n10 REM Hecho en el MSX\n20 PRINT "Saludos al grupo!"\nSAVE"SALUDO.BAS",A\nFILES\n'
  wait_ok
  "$m" remote get SALUDO.BAS "$here/local/saludo.bas"
  tr -d '\032' < "$here/local/saludo.bas"

  say "5. CALL MSXR enseña el estado del residente"
  type_ 'CALL MSXR\n'
  wait_ok

  say "6. Me voy a MSX-DOS 2 con CALL SYSTEM y sigo tecleando"
  type_ 'CALL SYSTEM\n'
  wait_ok 'A:\\>'
  type_ 'VER\n'
  wait_ok 'A:\\>'
  type_ 'DIR /W\n'
  wait_ok 'A:\\>'
  type_ 'TYPE SALUDO.BAS\n'
  wait_ok 'A:\\>'
  type_ 'ECHO Fin de la demo. MSXR sigue activo en DOS.\n'

  say "7. Pantalla final, leída desde el PC"
  "$m" remote screen
  ;;
*)
  echo "uso: $0 boot|run" >&2; exit 2 ;;
esac
