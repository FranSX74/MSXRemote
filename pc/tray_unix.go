//go:build linux || freebsd

package main

import (
	_ "embed"

	"fyne.io/systray"
	"github.com/godbus/dbus/v5"
)

var (
	//go:embed icons/wait.png
	pngWait []byte
	//go:embed icons/conn.png
	pngConn []byte
	//go:embed icons/send.png
	pngSend []byte
	//go:embed icons/off.png
	pngOff []byte
)

func traySetIcon(name string) { systray.SetIcon(trayIcons[name]) }

var trayIcons = map[string][]byte{"wait": pngWait, "conn": pngConn, "send": pngSend, "off": pngOff}

// notify-send already shows the notifications.
const trayCanNotify = false

func traySetTitle(string) {}

// trayHost tells whether the desktop shows StatusNotifierItem icons (KDE,
// XFCE with its Status Tray plugin, GNOME with the AppIndicator extension).
func trayHost() bool {
	conn, err := dbus.SessionBus()
	if err != nil {
		return false
	}
	var has bool
	err = conn.BusObject().Call("org.freedesktop.DBus.NameHasOwner", 0, "org.kde.StatusNotifierWatcher").Store(&has)
	return err == nil && has
}
