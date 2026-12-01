#!/bin/bash
# Install MSXRemote for the current user: CLI + web page + systemd user service + Omarchy bar plugin.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)

install -Dm755 "$here/pc/msxdrop" ~/.local/bin/msxdrop
install -Dm644 "$here/pc/web/index.html" ~/.local/share/msxdrop/web/index.html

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
