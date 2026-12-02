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
  if [[ $os == windows ]]; then  # the tray program: no console window
    CGO_ENABLED=0 GOOS=$os GOARCH=$arch go build -trimpath -ldflags "-s -w -H windowsgui -X main.defaultCmd=tray" \
      -o "dist/MSXRemote-$os-$arch.exe" .
    echo "dist/MSXRemote-$os-$arch.exe"
    # the download for Windows users: both programs and a short guide
    v=$(grep -oP 'Version\s+= "\K[^"]+' util.go)
    z=$(mktemp -d)
    cp "dist/MSXRemote-$os-$arch.exe" "$z/MSXRemote.exe"
    cp "dist/msxdrop-$os-$arch.exe" "$z/msxdrop.exe"
    cp windows/LEEME.txt "$z/"
    rm -f "dist/MSXRemote-$v-$os-$arch.zip"
    (cd "$z" && zip -q -9 "$OLDPWD/dist/MSXRemote-$v-$os-$arch.zip" MSXRemote.exe msxdrop.exe LEEME.txt)
    rm -rf "$z"
    echo "dist/MSXRemote-$v-$os-$arch.zip"
  fi
done
