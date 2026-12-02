#!/bin/bash
# Install MSXRemote for the current user: msxdrop (with the web page inside) + systemd user service + Omarchy bar plugin.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)

if command -v go >/dev/null; then
  "$here/pc/build.sh"
elif [[ ! -x $here/pc/dist/msxdrop ]]; then
  echo "Falta Go para compilar. Otra opción: baja el ejecutable de tu sistema de Releases y guárdalo como pc/dist/msxdrop." >&2
  exit 1
fi
install -Dm755 "$here/pc/dist/msxdrop" ~/.local/bin/msxdrop
rm -rf ~/.local/share/msxdrop/web   # the Python version kept the page here; now it is in the binary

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

if [[ -d ~/.config/omarchy ]]; then
  mkdir -p ~/.config/omarchy/plugins
  rm -rf ~/.config/omarchy/plugins/msxdrop
  cp -r "$here/plugin/msxdrop" ~/.config/omarchy/plugins/msxdrop
  omarchy-shell shell rescanPlugins >/dev/null 2>&1 || true
  sleep 2
  omarchy plugin enable msxdrop || true
fi

command -v dnsmasq >/dev/null || echo "Aviso: para la red wifi propia falta dnsmasq: sudo pacman -S dnsmasq"
echo "Hecho. Arranca con 'msxdrop on' o con clic derecho en el icono de la barra."
