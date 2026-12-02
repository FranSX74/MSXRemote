//go:build windows || linux || freebsd || (darwin && cgo)

package main

// msxdrop tray: the service plus an icon in the Windows notification area
// (or the macOS menu bar). Any click opens the menu; the full panel is the
// web page, opened in the browser.

import (
	"fmt"
	"runtime"
	"sync"
	"time"

	"fyne.io/systray"
)

var trayTexts = map[string][2]string{ // Spanish, English
	"starting":    {"Arrancando…", "Starting…"},
	"waiting":     {"Esperando al MSX", "Waiting for the MSX"},
	"connected":   {"MSX conectado (%s)", "MSX connected (%s)"},
	"sending":     {"Enviando %s · %d %%", "Sending %s · %d%%"},
	"receiving":   {"Recibiendo %s · %d %%", "Receiving %s · %d%%"},
	"hint":        {"En el MSX: MSXDROP (o MSXDROP %s)", "On the MSX: MSXDROP (or MSXDROP %s)"},
	"hintNoIP":    {"En el MSX: MSXDROP", "On the MSX: MSXDROP"},
	"send":        {"Enviar archivos…", "Send files…"},
	"sendTitle":   {"Enviar al MSX", "Send to the MSX"},
	"panel":       {"Abrir panel", "Open panel"},
	"paste":       {"Pegar en el MSX", "Paste into the MSX"},
	"pasteDone":   {"%d líneas tecleadas", "%d lines typed"},
	"pasteEmpty":  {"El portapapeles no tiene texto", "The clipboard has no text"},
	"pasteBusy":   {"El MSX no ha tecleado todo todavía", "The MSX has not typed it all yet"},
	"inbox":       {"Lo recibido del MSX", "Received from the MSX"},
	"inboxOpen":   {"Abrir la carpeta", "Open the folder"},
	"inboxPick":   {"Cambiar la carpeta…", "Change the folder…"},
	"inboxTitle":  {"Carpeta para lo que llegue del MSX", "Folder for what comes from the MSX"},
	"cancel":      {"Cancelar envíos (%d)", "Cancel sends (%d)"},
	"login":       {"Arrancar al iniciar sesión", "Start at login"},
	"quit":        {"Salir", "Quit"},
	"noTray":      {"Este escritorio no muestra iconos de bandeja (en GNOME, instala la extensión AppIndicator). El servicio sigue en marcha: usa el panel; para pararlo, msxdrop off.", "This desktop shows no tray icons (on GNOME, install the AppIndicator extension). The service keeps running: use the panel; to stop it, msxdrop off."},
	"cannotStart": {"MSXRemote no puede arrancar:\n\n%s", "MSXRemote cannot start:\n\n%s"},
	"error":       {"Error", "Error"},
}

// English titles for the service's notifications (they are written in Spanish).
var notifyTitles = map[string]string{
	"MSX conectado":            "MSX connected",
	"MSX desconectado":         "MSX disconnected",
	"Enviado al MSX":           "Sent to the MSX",
	"Ya existe en el MSX":      "Already on the MSX",
	"Fallo al enviar al MSX":   "Could not send to the MSX",
	"Recibido del MSX":         "Received from the MSX",
	"Fallo al recibir del MSX": "Could not receive from the MSX",
}

var spanish = true

func tt(k string, a ...any) string {
	v := trayTexts[k][1]
	if spanish {
		v = trayTexts[k][0]
	}
	if len(a) > 0 {
		return fmt.Sprintf(v, a...)
	}
	return v
}

// runningURL is the web page of the service already running, if any.
func runningURL() (string, bool) {
	port := loadConfig().Port
	if data, err := readStateFile(); err == nil && pidAlive(data.PID) {
		if data.Port != 0 {
			port = data.Port
		}
		return fmt.Sprintf("http://localhost:%d/", port), true
	}
	return fmt.Sprintf("http://localhost:%d/", port), false
}

func cmdTray() {
	gui = true
	spanish = spanishUI()
	if url, ok := runningURL(); ok { // already running: just show the panel
		openThing(url)
		return
	}
	systray.Run(trayReady, func() {})
}

type trayMenu struct {
	status, hint, send, panel, paste, inbox, inOpen, inPick, cancel, login, quit *systray.MenuItem
}

func trayReady() {
	traySetIcon("wait")
	systray.SetTooltip("MSXDrop")
	m := trayMenu{}
	m.status = systray.AddMenuItem(tt("starting"), "")
	m.status.Disable()
	m.hint = systray.AddMenuItem(tt("hintNoIP"), "")
	m.hint.Disable()
	systray.AddSeparator()
	m.send = systray.AddMenuItem(tt("send"), "")
	m.panel = systray.AddMenuItem(tt("panel"), "")
	m.paste = systray.AddMenuItem(tt("paste"), "")
	m.paste.Hide()
	m.inbox = systray.AddMenuItem(tt("inbox"), "")
	m.inOpen = m.inbox.AddSubMenuItem(tt("inboxOpen"), "")
	m.inPick = m.inbox.AddSubMenuItem(tt("inboxPick"), "")
	m.cancel = systray.AddMenuItem(tt("cancel", 0), "")
	m.cancel.Hide()
	systray.AddSeparator()
	m.login = systray.AddMenuItemCheckbox(tt("login"), "", autostartEnabled())
	m.quit = systray.AddMenuItem(tt("quit"), "")

	type started struct {
		st   *State
		quit func()
	}
	ready := make(chan started, 1)
	go func() {
		// Linux keeps its own wifi network (setup-ap); the others have none
		err := serve(serveOpts{bind: "0.0.0.0", noAP: runtime.GOOS != "linux", started: func(st *State, quit func()) {
			ready <- started{st, quit}
		}})
		if err != nil {
			errorBox(tt("cannotStart", err.Error()))
		}
		systray.Quit()
	}()
	go func() {
		s := <-ready
		if trayCanNotify {
			trayNotify = func(title, body string) {
				if !spanish && notifyTitles[title] != "" {
					title = notifyTitles[title]
				}
				systray.Notify(title, body)
			}
		}
		if !trayHost() {
			notify("MSXRemote", tt("noTray"), true)
			url, _ := runningURL()
			openThing(url)
		}
		go trayUpdate(s.st, m)
		trayLoop(s.st, s.quit, m)
	}()
}

// trayLoop answers the menu.
func trayLoop(st *State, quit func(), m trayMenu) {
	var busy sync.Mutex // one dialog or paste at a time
	once := func(f func()) {
		go func() {
			if busy.TryLock() {
				defer busy.Unlock()
				f()
			}
		}()
	}
	for {
		select {
		case <-m.send.ClickedCh:
			once(func() {
				if files := pickFiles(tt("sendTitle")); len(files) > 0 {
					if _, err := st.add(files, false); err != nil {
						notify(tt("error"), err.Error(), true)
					}
				}
			})
		case <-m.panel.ClickedCh:
			url, _ := runningURL()
			openThing(url)
		case <-m.paste.ClickedCh:
			once(func() { trayPaste(st) })
		case <-m.inOpen.ClickedCh:
			st.mu.Lock()
			dir := st.inbox
			st.mu.Unlock()
			openFolder(dir)
		case <-m.inPick.ClickedCh:
			once(func() {
				st.mu.Lock()
				dir := st.inbox
				st.mu.Unlock()
				if d := pickFolder(tt("inboxTitle"), dir); d != "" {
					if _, err := st.setInbox(d); err != nil {
						notify(tt("error"), err.Error(), true)
					}
				}
			})
		case <-m.cancel.ClickedCh:
			st.cancel(nil)
		case <-m.login.ClickedCh:
			on := !m.login.Checked()
			if err := setAutostart(on); err != nil {
				notify(tt("error"), err.Error(), true)
			} else if on {
				m.login.Check()
			} else {
				m.login.Uncheck()
			}
		case <-m.quit.ClickedCh:
			quit()
			return
		}
	}
}

func trayPaste(st *State) {
	text, err := clipboard()
	keys, n, _ := pasteKeys(text)
	if err != nil || n == 0 {
		notify(tt("paste"), tt("pasteEmpty"), true)
		return
	}
	typed, err := st.remote.typeKeys(keys, max(30, float64(len(keys))/20))
	switch {
	case err != nil:
		notify(tt("paste"), err.Error(), true)
	case !typed:
		notify(tt("paste"), tt("pasteBusy"), true)
	default:
		notify(tt("paste"), tt("pasteDone", n), false)
	}
}

func percent(done, size int) int {
	if size <= 0 {
		return 100
	}
	return min(100, done*100/size)
}

// trayUpdate keeps the icon, the tooltip and the menu in step with the state.
func trayUpdate(st *State, m trayMenu) {
	shown := map[string]string{}
	set := func(key, val string, f func(string)) {
		if shown[key] != val {
			shown[key] = val
			f(val)
		}
	}
	show := func(item *systray.MenuItem, key string, on bool) {
		v := fmt.Sprint(on)
		if shown[key] != v {
			shown[key] = v
			if on {
				item.Show()
			} else {
				item.Hide()
			}
		}
	}
	for {
		s := st.snapshot()
		icon, status, title := "wait", tt("waiting"), ""
		var sending *ItemJSON
		for i := range s.Queue {
			if s.Queue[i].Status == "sending" {
				sending = &s.Queue[i]
				break
			}
		}
		var receiving *UploadJSON
		for i := range s.Incoming {
			if s.Incoming[i].Status == "receiving" {
				receiving = &s.Incoming[i]
				break
			}
		}
		switch {
		case sending != nil:
			p := percent(sending.Done, sending.Size)
			icon, status, title = "send", tt("sending", sending.Name, p), fmt.Sprintf("%d%%", p)
		case receiving != nil:
			p := percent(receiving.Done, receiving.Size)
			icon, status, title = "send", tt("receiving", receiving.Name, p), fmt.Sprintf("%d%%", p)
		case s.MSX.Connected || s.Remote.Connected:
			who := deref(s.MSX.Name)
			if who == "" {
				who = deref(s.MSX.IP)
			}
			if who == "" {
				who = deref(s.Remote.IP)
			}
			icon, status = "conn", tt("connected", who)
		}
		set("icon", icon, traySetIcon)
		set("status", status, m.status.SetTitle)
		set("tooltip", "MSXDrop · "+status, systray.SetTooltip)
		set("title", title, traySetTitle)
		hint := tt("hintNoIP")
		if len(s.Addresses) > 0 {
			hint = tt("hint", s.Addresses[0].IP)
		}
		set("hint", hint, m.hint.SetTitle)
		show(m.paste, "paste", s.Remote.Connected)
		set("cancel", tt("cancel", len(s.Queue)), m.cancel.SetTitle)
		show(m.cancel, "cancelShown", len(s.Queue) > 0)
		time.Sleep(500 * time.Millisecond)
	}
}
