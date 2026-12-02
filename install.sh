#!/bin/bash
# Install MSXRemote for the current user: msxdrop (with the web page inside) + systemd user service,
# and the Omarchy bar plugin or, on other desktops (KDE, GNOME, XFCE...), an MSXRemote entry in the
# applications menu that runs the tray icon (msxdrop tray).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)

if command -v go >/dev/null; then
  "$here/pc/build.sh"
elif [[ ! -x $here/pc/dist/msxdrop ]]; then
  echo "Falta Go para compilar. Otra opción: baja el ejecutable de tu sistema de Releases y guárdalo como pc/dist/msxdrop." >&2
  exit 1
fi
mkdir -p ~/.local/bin   # (BSD install has no -D)
install -m755 "$here/pc/dist/msxdrop" ~/.local/bin/msxdrop
rm -rf ~/.local/share/msxdrop/web   # the Python version kept the page here; now it is in the binary

if command -v systemctl >/dev/null; then   # Linux; FreeBSD has no systemd
mkdir -p ~/.config/systemd/user
cat > ~/.config/systemd/user/msxdrop.service <<UNIT
[Unit]
Description=MSXDrop: send files to an MSX over UNAPI TCP/IP
After=network.target NetworkManager.service

[Service]
ExecStart=%h/.local/bin/msxdrop serve
Environment=PATH=/usr/share/omarchy/bin:/usr/local/bin:/usr/bin
Restart=on-failure

[Install]
WantedBy=default.target
UNIT
systemctl --user daemon-reload
fi

if [[ -d ~/.config/omarchy ]]; then
  mkdir -p ~/.config/omarchy/plugins
  rm -rf ~/.config/omarchy/plugins/msxdrop
  cp -r "$here/plugin/msxdrop" ~/.config/omarchy/plugins/msxdrop
  omarchy-shell shell rescanPlugins >/dev/null 2>&1 || true
  sleep 2
  omarchy plugin enable msxdrop || true
else
  mkdir -p ~/.local/share/icons/hicolor/256x256/apps ~/.local/share/applications
  cp "$here/pc/icons/app.png" ~/.local/share/icons/hicolor/256x256/apps/msxremote.png
  cat > ~/.local/share/applications/msxremote.desktop <<DESKTOP
[Desktop Entry]
Type=Application
Name=MSXRemote
Comment=MSXDrop: archivos y teclado para el MSX
Exec=$HOME/.local/bin/msxdrop tray
Icon=msxremote
Terminal=false
Categories=Network;FileTransfer;
DESKTOP
  update-desktop-database ~/.local/share/applications >/dev/null 2>&1 || true
  gtk-update-icon-cache -q ~/.local/share/icons/hicolor >/dev/null 2>&1 || true
fi

[[ $(uname -s) != Linux ]] || command -v dnsmasq >/dev/null || echo "Aviso: para la red wifi propia falta dnsmasq: sudo pacman -S dnsmasq"
if [[ -d ~/.config/omarchy ]]; then
  echo "Hecho. Arranca con 'msxdrop on' o con clic derecho en el icono de la barra."
else
  echo "Hecho. Abre MSXRemote desde el menú de aplicaciones (o 'msxdrop tray'): pone un icono en la bandeja."
fi
