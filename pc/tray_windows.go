//go:build windows

package main

import (
	_ "embed"

	"fyne.io/systray"
)

var (
	//go:embed icons/wait.ico
	icoWait []byte
	//go:embed icons/conn.ico
	icoConn []byte
	//go:embed icons/send.ico
	icoSend []byte
	//go:embed icons/off.ico
	icoOff []byte
)

func traySetIcon(name string) { systray.SetIcon(trayIcons[name]) }

var trayIcons = map[string][]byte{"wait": icoWait, "conn": icoConn, "send": icoSend, "off": icoOff}

// Windows shows the notifications from the tray icon itself.
const trayCanNotify = true

// The Windows notification area has no text next to the icon: the tooltip has it.
func traySetTitle(string) {}

func trayHost() bool { return true }
