#!/bin/bash
# Build msxdrop (Go). With no arguments: this machine, in pc/dist/msxdrop.
# With "all": every target in pc/dist/msxdrop-OS-ARCH[.exe].
set -euo pipefail
cd "$(dirname "$0")"
flags=(-trimpath -ldflags "-s -w")
if [[ ${1:-} != all ]]; then
  CGO_ENABLED=0 go build "${flags[@]}" -o dist/msxdrop .
  exit
fi
for t in linux/amd64 linux/arm64 freebsd/amd64 darwin/amd64 darwin/arm64 windows/amd64 windows/arm64; do
  os=${t%/*} arch=${t#*/} ext=
  [[ $os == windows ]] && ext=.exe
  CGO_ENABLED=0 GOOS=$os GOARCH=$arch go build "${flags[@]}" -o "dist/msxdrop-$os-$arch$ext" .
  echo "dist/msxdrop-$os-$arch$ext"
done
