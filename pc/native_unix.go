//go:build linux || freebsd

package main

import (
	"fmt"
	"os"
	"path/filepath"
)

func nativePickFiles(title, dir string) []string  { return nil }
func nativePickFolder(title, start string) string { return "" }
func nativeClipboard() (string, bool)             { return "", false }

// errorBox: on the desktop there may be no terminal, so also a notification.
func errorBox(msg string) {
	fmt.Fprintln(os.Stderr, "msxdrop: "+msg)
	notify("MSXRemote", msg, true)
}

// Start at login: a .desktop file in the XDG autostart folder.
func autostartFile() string {
	return filepath.Join(envOr("XDG_CONFIG_HOME", filepath.Join(home(), ".config")), "autostart", "msxremote.desktop")
}

func autostartEnabled() bool {
	_, err := os.Stat(autostartFile())
	return err == nil
}

func setAutostart(on bool) error {
	f := autostartFile()
	if !on {
		if err := os.Remove(f); err != nil && !os.IsNotExist(err) {
			return err
		}
		return nil
	}
	self, err := os.Executable()
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(f), 0o755); err != nil {
		return err
	}
	return os.WriteFile(f, []byte(fmt.Sprintf(`[Desktop Entry]
Type=Application
Name=MSXRemote
Comment=MSXDrop: files and keyboard for the MSX
Exec="%s" tray
Icon=msxremote
Terminal=false
X-GNOME-Autostart-enabled=true
`, self)), 0o644)
}
