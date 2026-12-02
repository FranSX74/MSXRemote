#!/bin/bash
# Tray and app icons from the bar plugin's artwork (needs ImageMagick).
# MSX + DROP in white on an MSX-blue tile; a dot shows the state:
# wait = none, conn = green (MSX connected), send = magenta (MSX colour 13), off = grey tile.
set -euo pipefail
cd "$(dirname "$0")"
src=../../plugin/msxdrop/msx-drop-text.png
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
blue='#3C3FD0'
magick "$src" -resize 220x -background none -channel RGB -evaluate set 100% +channel "$tmp/text.png"
magick -size 256x256 xc:none -fill "$blue" -draw "roundrectangle 0,0 255,255 44,44" "$tmp/text.png" -gravity center -composite "$tmp/wait.png"
magick "$tmp/wait.png" -modulate 100,0 -fill '#8A8A8A' -colorize 35 "$tmp/off.png"
magick "$tmp/wait.png" -fill '#2FB344' -stroke white -strokewidth 14 -draw "circle 200,200 200,250" "$tmp/conn.png"
magick "$tmp/wait.png" -fill '#C95BBA' -stroke white -strokewidth 14 -draw "circle 200,200 200,250" "$tmp/send.png"
for s in wait off conn send; do
  magick "$tmp/$s.png" -define icon:auto-resize=64,48,40,32,24,20,16 "$s.ico"
  magick "$tmp/$s.png" -resize 64x64 "$s.png"   # Linux and FreeBSD (StatusNotifierItem)
done
magick "$tmp/wait.png" -define icon:auto-resize=256,128,64,48,32,24,16 app.ico
# macOS menu bar: template images (black + alpha; macOS paints them for light
# or dark bars), 2x for a 22 pt bar. A dot on the right shows the state.
magick "$src" -resize x34 -channel RGB -evaluate set 0 +channel "$tmp/mtext.png"
w=$(magick identify -format %w "$tmp/mtext.png")
magick "$tmp/mtext.png" -background none -gravity west -extent $((w + 16))x40 mac-wait.png
magick mac-wait.png -fill black -draw "circle $((w + 9)),33 $((w + 9)),27" mac-conn.png
magick mac-wait.png -fill none -stroke black -strokewidth 2.5 -draw "circle $((w + 9)),33 $((w + 9)),28" mac-send.png
magick mac-wait.png -channel A -evaluate multiply 0.45 +channel mac-off.png
cp "$tmp/wait.png" app.png
