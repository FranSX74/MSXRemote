# Helpers for the openMSX tests, for Linux, macOS (bash 3.2) and Windows (Git Bash).
# Sourced by emu-test.sh, send-test.sh and remote-test.sh after "here" is set.

local=$here/local
case $(uname -s) in
  MINGW*|MSYS*|CYGWIN*) windows=1; exe=.exe ;;
  *) windows=; exe= ;;
esac
openmsx=${OPENMSX:-$HOME/.local/openMSX-integracion/bin/openmsx}
msxdrop=${MSXDROP:-$here/../pc/dist/msxdrop$exe}
if [[ -z ${PY:-} ]]; then
  PY=python3
  [[ $windows ]] && PY=python   # python3 there may be the Store stub
fi
export MSXDROP_NO_SYSTEMD=1      # msxdrop off stops the test server, not the user's service
export OPENMSX_HOME=$local/home/.openMSX
# native Windows programs (openMSX, msxdrop.exe) need Windows paths in variables
winpath() { if [[ $windows ]]; then cygpath -m "$1"; else echo "$1"; fi; }
OPENMSX_HOME=$(winpath "$OPENMSX_HOME")
fat() { "$PY" -I "$here/tools/fat.py" "$@"; }

# absolute path, also when it does not exist yet
abspath() { mkdir -p "$1" && (cd "$1" && pwd); }

copy_file() { cp --reflink=auto "$1" "$2" 2>/dev/null || cp "$1" "$2"; }

# a short folder for the control socket (AF_UNIX paths: about 100 bytes)
short_runtime() {
  local d
  if [[ -d /run/user/$(id -u) ]]; then d=/run/user/$(id -u)/$1
  else d=${TMPDIR:-/tmp}; d=${d%/}/$1; fi
  rm -rf "$d"; mkdir -p "$d"; winpath "$d"
}

# run_timeout SECONDS COMMAND...: kill the command if it takes longer
run_timeout() {
  local secs=$1; shift
  "$@" & local pid=$!
  ( sleep "$secs"; kill "$pid" 2>/dev/null ) & local dog=$!
  wait "$pid"; local rc=$?
  kill "$dog" 2>/dev/null; wait "$dog" 2>/dev/null
  return $rc
}

# start_server LOG ARGS...: msxdrop serve in the background; waits until it answers
start_server() {
  local log=$1; shift
  if command -v setsid >/dev/null; then setsid "$msxdrop" serve "$@" > "$log" 2>&1 &
  else "$msxdrop" serve "$@" > "$log" 2>&1 & fi
  for _ in $(seq 50); do
    "$msxdrop" status 2>/dev/null | grep -q '^MSX:' && return 0
    sleep 0.2
  done
  echo "el servidor no arranca:"; cat "$log"; exit 99
}

stop_server() { "$msxdrop" off; }

run_openmsx() {  # run_openmsx SECONDS ARGS...
  local secs=$1; shift
  SECS=$secs SCR=$(winpath "$run/screen.txt") run_timeout $((secs + 30)) "$openmsx" "$@" -script "${TCL:-$here/screen.tcl}"
}

upper() { echo "$1" | tr '[:lower:]' '[:upper:]'; }
