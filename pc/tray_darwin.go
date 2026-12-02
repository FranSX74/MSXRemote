//go:build darwin && cgo

package main

import (
	_ "embed"

	"fyne.io/systray"
)

var (
	//go:embed icons/mac-wait.png
	macWait []byte
	//go:embed icons/mac-conn.png
	macConn []byte
	//go:embed icons/mac-send.png
	macSend []byte
	//go:embed icons/mac-off.png
	macOff []byte
)

var trayIcons = map[string][]byte{"wait": macWait, "conn": macConn, "send": macSend, "off": macOff}

// Template images: macOS paints them to suit a light or dark menu bar.
func traySetIcon(name string) { systray.SetTemplateIcon(trayIcons[name], trayIcons[name]) }

// osascript shows the notifications (see notify).
const trayCanNotify = false

// The menu bar has room for text next to the icon: the percentage while sending.
func traySetTitle(t string) { systray.SetTitle(t) }

func trayHost() bool { return true }
