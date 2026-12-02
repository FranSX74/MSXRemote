//go:build !windows && !linux && !freebsd && !(darwin && cgo)

package main

func cmdTray() {
	die("tray no está disponible en este sistema (en Linux, el plugin de Omarchy o la página web)")
}
