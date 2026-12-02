#!/bin/bash
# Build MSXRemote.app on a Mac (the menu bar icon needs cgo): a universal
# binary (arm64 + x86_64), the bundle, an ad hoc signature and the zip
# dist/MSXRemote-VERSION-macos.zip with MSXRemote.app and msxdrop (terminal).
# Needs Go and the Xcode command line tools.
set -euo pipefail
cd "$(dirname "$0")/.."
v=$(sed -n 's/.*Version *= "\([^"]*\)".*/\1/p' util.go)
out=dist/macos; app=$out/MSXRemote.app
rm -rf "$out"; mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

for arch in arm64 amd64; do
  CGO_ENABLED=1 GOOS=darwin GOARCH=$arch go build -trimpath \
    -ldflags "-s -w -X main.defaultCmd=tray" -o "$out/tray-$arch" .
  CGO_ENABLED=0 GOOS=darwin GOARCH=$arch go build -trimpath -ldflags "-s -w" -o "$out/cli-$arch" .
done
lipo -create -output "$app/Contents/MacOS/MSXRemote" "$out/tray-arm64" "$out/tray-amd64"
lipo -create -output "$out/msxdrop" "$out/cli-arm64" "$out/cli-amd64"
rm "$out"/tray-* "$out"/cli-*

# icon: app.png (256 px) at every size iconutil wants
set=$out/app.iconset; mkdir -p "$set"
for s in 16 32 128 256; do
  sips -z $s $s icons/app.png --out "$set/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2)); [[ $d -le 256 ]] && sips -z $d $d icons/app.png --out "$set/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns -o "$app/Contents/Resources/app.icns" "$set"; rm -rf "$set"

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleName</key><string>MSXRemote</string>
	<key>CFBundleDisplayName</key><string>MSXRemote</string>
	<key>CFBundleIdentifier</key><string>io.github.fransx74.msxremote</string>
	<key>CFBundleExecutable</key><string>MSXRemote</string>
	<key>CFBundleIconFile</key><string>app</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>$v</string>
	<key>CFBundleVersion</key><string>$v</string>
	<key>LSMinimumSystemVersion</key><string>11.0</string>
	<key>LSUIElement</key><true/>
	<key>NSHighResolutionCapable</key><true/>
	<key>NSHumanReadableCopyright</key><string>FranSX74, MIT</string>
</dict>
</plist>
PLIST

# no Apple ID: an ad hoc signature (Apple Silicon runs nothing unsigned)
codesign --force --deep -s - "$app"
codesign --force -s - "$out/msxdrop"
rm -f "dist/MSXRemote-$v-macos.zip"
(cd "$out" && ditto -c -k --keepParent MSXRemote.app "../MSXRemote-$v-macos.zip" && zip -q "../MSXRemote-$v-macos.zip" msxdrop)
echo "$app"; echo "dist/MSXRemote-$v-macos.zip"
