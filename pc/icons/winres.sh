#!/bin/bash
# Windows resources (icon, manifest, version) as .syso files that go build links.
# Needs llvm-windres (LLVM). Run it again when the version or the icon changes.
set -euo pipefail
cd "$(dirname "$0")/.."
v=$(grep -oP 'Version\s+= "\K[^"]+' util.go)
IFS=. read -r a b c <<<"$v"
cat > icons/app.rc <<RC
1 ICON "app.ico"
1 24 "app.manifest"
1 VERSIONINFO
FILEVERSION $a,$b,$c,0
PRODUCTVERSION $a,$b,$c,0
BEGIN
  BLOCK "StringFileInfo"
  BEGIN
    BLOCK "040904B0"
    BEGIN
      VALUE "CompanyName", "FranSX74"
      VALUE "FileDescription", "MSXRemote"
      VALUE "FileVersion", "$v"
      VALUE "LegalCopyright", "FranSX74, MIT"
      VALUE "ProductName", "MSXRemote"
      VALUE "ProductVersion", "$v"
    END
  END
  BLOCK "VarFileInfo"
  BEGIN
    VALUE "Translation", 0x0409, 1200
  END
END
RC
(cd icons && llvm-windres --target=pe-x86-64 -O coff -i app.rc -o ../rsrc_windows_amd64.syso)
(cd icons && llvm-windres --target=aarch64-w64-mingw32 -O coff -i app.rc -o ../rsrc_windows_arm64.syso)
rm icons/app.rc
