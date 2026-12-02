// msxdrop: send files from the PC to an MSX over UNAPI TCP/IP, receive the
// files MSXSEND sends, and drive the MSX that has MSXR loaded.
package main

import (
	"encoding/json"
	"fmt"
	"io"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"time"
)

// defaultCmd is what runs with no arguments. MSXRemote.exe (Windows, no
// console) and MSXRemote.app are built with -X main.defaultCmd=tray.
var defaultCmd = ""

// gui: there is no terminal to write to; errors go to a message box.
var gui = false

func die(msg string) {
	if gui {
		errorBox(msg)
	} else {
		fmt.Fprintln(os.Stderr, "msxdrop: "+msg)
	}
	os.Exit(1)
}

type stateHead struct {
	Running bool `json:"running"`
	PID     int  `json:"pid"`
	Port    int  `json:"port"`
}

// readStateFile reads the head of the state file the service writes.
func readStateFile() (stateHead, error) {
	var s stateHead
	data, err := os.ReadFile(StateFile)
	if err == nil {
		err = json.Unmarshal(data, &s)
	}
	return s, err
}

func quietLog() *log.Logger { return log.New(io.Discard, "", 0) }

// ---------------------------------------------------------------- arguments

// args: options may come before or after the positional arguments, as with
// argparse. "--" ends the options.
type args struct {
	pos   []string
	flags map[string]string
}

type spec struct {
	bools  []string // -o --overwrite
	values []string // --port N
}

func parseArgs(in []string, sp spec, alias map[string]string) args {
	a := args{flags: map[string]string{}}
	isIn := func(l []string, s string) bool {
		for _, x := range l {
			if x == s {
				return true
			}
		}
		return false
	}
	for i := 0; i < len(in); i++ {
		s := in[i]
		if s == "--" {
			a.pos = append(a.pos, in[i+1:]...)
			break
		}
		if len(s) < 2 || s[0] != '-' || (s[1] >= '0' && s[1] <= '9') {
			a.pos = append(a.pos, s)
			continue
		}
		name, val, hasVal := strings.Cut(s, "=")
		if full, ok := alias[name]; ok {
			name = full
		}
		switch {
		case isIn(sp.bools, name):
			a.flags[name] = "1"
		case isIn(sp.values, name):
			if !hasVal {
				if i+1 >= len(in) {
					die("falta el valor de " + name)
				}
				i++
				val = in[i]
			}
			a.flags[name] = val
		default:
			die("opción desconocida: " + s)
		}
	}
	return a
}

func (a args) has(k string) bool { _, ok := a.flags[k]; return ok }

func (a args) float(k string, def float64) float64 {
	v, ok := a.flags[k]
	if !ok {
		return def
	}
	f, err := strconv.ParseFloat(strings.ReplaceAll(v, ",", "."), 64)
	if err != nil {
		die(k + ": no es un número: " + v)
	}
	return f
}

func (a args) int(k string, def int) int {
	v, ok := a.flags[k]
	if !ok {
		return def
	}
	n, err := strconv.Atoi(v)
	if err != nil {
		die(k + ": no es un número: " + v)
	}
	return n
}

const usage = `msxdrop %s: envía archivos del PC a un MSX por UNAPI TCP/IP

Uso: msxdrop ORDEN [opciones]

  serve [--port N] [--bind IP] [--no-announce] [--no-ap] [--fault P] [-v]
                       servicio (lo arranca systemd: msxdrop on)
  on | off | toggle    arrancar o parar el servicio
  status [--json]      estado
  send [-o] ARCHIVO... poner archivos en la cola (-o: sobrescribir en el MSX)
  pick [-o]            elegir archivos con el selector y enviarlos
  cancel [ID]          cancelar un envío (o todos)
  resend [-o] ID       reenviar un archivo del historial
  clear                vaciar el historial
  ui                   abrir la página web (arranca el servicio si hace falta)
  tray                 servicio con icono en la bandeja (Windows, Linux, FreeBSD) o la barra de menús (macOS)
  inbox [DIR] [--pick] [--open]
                       carpeta donde se guarda lo que manda MSXSEND
  remote screen|type|paste|console|info|put|get|run ...
                       manejar el MSX que tiene MSXR cargado
      type TEXTO [--raw] [--wait SEG] [--slow SEG]   \n o \r = Enter
      paste [TEXTO | -]                              del portapapeles si no hay texto
      console [--interval SEG]
      put [-o] ARCHIVO [NOMBRE.EXT]
      get NOMBRE.EXT [DESTINO]
      run PROGRAMA.BAS [--wait SEG]
      screen [--json]
  setup-ap --ifname X [--ssid S] [--psk K] [--channel N]
                       crear la red wifi de 2,4 GHz (NetworkManager)
  remove-ap            borrar la red wifi
  --version
`

func main() {
	argv := os.Args[1:]
	if len(argv) == 0 && defaultCmd != "" {
		argv = []string{defaultCmd}
		gui = defaultCmd == "tray"
	}
	if len(argv) == 0 {
		if runtime.GOOS == "windows" || runtime.GOOS == "darwin" {
			argv = []string{"ui"} // double click
		} else {
			fmt.Fprintf(os.Stderr, usage, Version)
			os.Exit(2)
		}
	}
	cmd, rest := argv[0], argv[1:]
	over := spec{bools: []string{"--overwrite"}}
	oAlias := map[string]string{"-o": "--overwrite"}
	switch cmd {
	case "--version", "-V":
		fmt.Println(Version)
	case "-h", "--help", "help":
		fmt.Printf(usage, Version)
	case "serve":
		a := parseArgs(rest, spec{bools: []string{"--no-announce", "--no-ap", "--verbose"},
			values: []string{"--port", "--bind", "--fault"}}, map[string]string{"-v": "--verbose"})
		bind := a.flags["--bind"]
		if bind == "" {
			bind = "0.0.0.0"
		}
		err := serve(serveOpts{port: a.int("--port", 0), bind: bind, noAnnounce: a.has("--no-announce"),
			noAP: a.has("--no-ap"), fault: a.float("--fault", 0), verbose: a.has("--verbose")})
		if err != nil {
			die(err.Error())
		}
	case "on":
		cmdOn()
	case "off":
		cmdOff()
	case "toggle":
		if _, err := os.Stat(StateFile); err == nil {
			cmdOff()
		} else {
			cmdOn()
		}
	case "status":
		cmdStatus(parseArgs(rest, spec{bools: []string{"--json"}}, nil))
	case "send":
		a := parseArgs(rest, over, oAlias)
		if len(a.pos) == 0 {
			die("send ARCHIVO...")
		}
		cmdSend(a.pos, a.has("--overwrite"))
	case "pick":
		a := parseArgs(rest, over, oAlias)
		if files := pickFiles("Enviar al MSX"); len(files) > 0 {
			cmdSend(files, a.has("--overwrite"))
		}
	case "cancel":
		a := parseArgs(rest, spec{}, nil)
		req := Request{Cmd: "cancel"}
		if len(a.pos) > 0 {
			n, err := strconv.Atoi(a.pos[0])
			if err != nil {
				die("cancel [ID]")
			}
			req.ID = &n
		}
		call(req)
	case "resend":
		a := parseArgs(rest, over, oAlias)
		if len(a.pos) != 1 {
			die("resend [-o] ID")
		}
		n, err := strconv.Atoi(a.pos[0])
		if err != nil {
			die("resend [-o] ID")
		}
		call(Request{Cmd: "resend", ID: &n, Overwrite: a.has("--overwrite")})
	case "clear":
		call(Request{Cmd: "clear"})
	case "ui":
		cmdUI()
	case "tray":
		cmdTray()
	case "inbox":
		cmdInbox(parseArgs(rest, spec{bools: []string{"--pick", "--open"}}, nil))
	case "remote":
		a := parseArgs(rest, spec{bools: []string{"--overwrite", "--raw", "--json"},
			values: []string{"--wait", "--slow", "--interval"}}, oAlias)
		cmdRemote(a)
	case "setup-ap":
		cmdSetupAP(parseArgs(rest, spec{values: []string{"--ifname", "--ssid", "--psk", "--channel"}}, nil))
	case "remove-ap":
		nmcli("connection", "delete", APCon)
		cfg := loadConfig()
		cfg.AP.Ifname = ""
		if err := saveConfig(cfg); err != nil {
			die(err.Error())
		}
	default:
		fmt.Fprintf(os.Stderr, usage, Version)
		os.Exit(2)
	}
}

// ---------------------------------------------------------------- commands

func cmdSend(files []string, overwrite bool) {
	for i, f := range files {
		files[i] = absPath(f)
	}
	res := call(Request{Cmd: "send", Files: files, Overwrite: overwrite})
	added, _ := res["added"].([]any)
	for _, x := range added {
		i := x.(map[string]any)
		fmt.Printf("%-12s %9.0f  %s\n", i["name"], i["size"], i["path"])
	}
}

func cmdStatus(a args) {
	data, err := os.ReadFile(StateFile)
	var s struct {
		Running bool `json:"running"`
		PID     int  `json:"pid"`
	}
	live := err == nil && json.Unmarshal(data, &s) == nil && s.Running && pidAlive(s.PID)
	t := strconv.FormatFloat(now(), 'f', -1, 64)
	if a.has("--json") {
		if live {
			// keep the service's key order: tests and tools grep it
			raw := strings.TrimRight(strings.TrimSpace(string(data)), "}")
			fmt.Println(raw + `,"now":` + t + "}")
		} else {
			conf := loadConfig().AP.Ifname != ""
			fmt.Printf(`{"running":false,"ap":{"configured":%t},"now":%s}`+"\n", conf, t)
		}
		return
	}
	if !live {
		fmt.Println("apagado")
		return
	}
	var st Snapshot
	if err := json.Unmarshal(data, &st); err != nil {
		die(err.Error())
	}
	m, r := st.MSX, st.Remote
	switch {
	case m.Connected && r.Connected:
		fmt.Printf("MSX: conectado (%s) y %s\n", strings.TrimSpace(deref(m.Name)+" "+deref(m.IP)), strings.TrimSpace(deref(r.Agent)+" "+deref(r.IP)))
	case m.Connected:
		fmt.Printf("MSX: conectado (%s)\n", strings.TrimSpace(deref(m.Name)+" "+deref(m.IP)))
	case r.Connected:
		fmt.Printf("MSX: conectado (%s)\n", strings.TrimSpace(deref(r.Agent)+" "+deref(r.IP)))
	default:
		fmt.Println("MSX: esperando")
	}
	for _, i := range st.Queue {
		fmt.Printf("  %4d %-8s %-12s %d/%d  %s\n", i.ID, i.Status, i.Name, i.Done, i.Size, i.Path)
	}
	for n, i := range st.History {
		if n == 5 {
			break
		}
		fmt.Printf("  %4d %-8s %-12s %d\n", i.ID, i.Status, i.Name, i.Size)
	}
	if len(st.Incoming) > 0 {
		fmt.Println("Del MSX ->", st.Inbox)
		for n, u := range st.Incoming {
			if n == 5 {
				break
			}
			fmt.Printf("       %-9s %-12s %d/%d\n", u.Status, u.Name, u.Done, u.Size)
		}
	}
}

func deref(s *string) string {
	if s == nil {
		return ""
	}
	return *s
}

func cmdInbox(a args) {
	current := ""
	isRunning := false
	if res, err := callRaw(Request{Cmd: "inbox"}); err == nil {
		current, _ = res["inbox"].(string)
		isRunning = true
	} else {
		current = inboxDir(loadConfig())
	}
	dir := ""
	if len(a.pos) > 0 {
		dir = a.pos[0]
	}
	if a.has("--pick") {
		dir = pickFolder("Carpeta para lo que llegue del MSX", current)
		if dir == "" {
			return
		}
	}
	if dir != "" {
		if isRunning {
			current, _ = call(Request{Cmd: "inbox", Dir: dir})["inbox"].(string)
		} else {
			dir = absPath(dir)
			if err := os.MkdirAll(dir, 0o755); err != nil {
				die(err.Error())
			}
			cfg := loadConfig()
			cfg.Inbox = dir
			if err := saveConfig(cfg); err != nil {
				die(err.Error())
			}
			current = dir
		}
	}
	if a.has("--open") {
		openFolder(current)
		return
	}
	fmt.Println(current)
}

// cmdUI opens the web page; it starts the service here if it is not running.
func cmdUI() {
	port := loadConfig().Port
	if data, err := os.ReadFile(StateFile); err == nil {
		var s struct {
			PID  int `json:"pid"`
			Port int `json:"port"`
		}
		if json.Unmarshal(data, &s) == nil && pidAlive(s.PID) {
			if s.Port != 0 {
				port = s.Port
			}
			url := fmt.Sprintf("http://localhost:%d/", port)
			openThing(url)
			fmt.Println(url)
			return
		}
	}
	err := serve(serveOpts{bind: "0.0.0.0", noAP: true, onReady: func(p int) {
		url := fmt.Sprintf("http://localhost:%d/", p)
		fmt.Printf("%s  (Ctrl+C para parar el servicio)\n", url)
		time.AfterFunc(time.Second, func() { openThing(url) })
	}})
	if err != nil {
		die(err.Error())
	}
}

func cmdSetupAP(a args) {
	cfg := loadConfig()
	ap := &cfg.AP
	if v, ok := a.flags["--ifname"]; ok {
		ap.Ifname = v
	}
	if v, ok := a.flags["--ssid"]; ok {
		ap.SSID = v
	}
	if v, ok := a.flags["--psk"]; ok {
		ap.PSK = v
	}
	ap.Channel = a.int("--channel", ap.Channel)
	if ap.Ifname == "" {
		die("falta --ifname (el adaptador wifi, por ejemplo wlan1; mira 'nmcli device')")
	}
	if len(ap.PSK) < 8 {
		die("la clave WPA2 necesita al menos 8 caracteres")
	}
	if ap.Channel < 1 || ap.Channel > 13 {
		die("el canal debe ser de 2,4 GHz (1-13; mejor 1, 6 u 11)")
	}
	nmcli("connection", "delete", APCon)
	_, errOut, err := nmcli("connection", "add", "type", "wifi", "con-name", APCon, "ifname", ap.Ifname,
		"autoconnect", "no", "ssid", ap.SSID,
		"802-11-wireless.mode", "ap", "802-11-wireless.band", "bg",
		"802-11-wireless.channel", strconv.Itoa(ap.Channel),
		"802-11-wireless.powersave", "2", // rtw88 (RTL88x2BU) sends no beacons otherwise
		"wifi-sec.key-mgmt", "wpa-psk", "wifi-sec.proto", "rsn",
		"wifi-sec.pairwise", "ccmp", "wifi-sec.group", "ccmp", "wifi-sec.psk", ap.PSK,
		"ipv4.method", "shared", "ipv4.addresses", "10.42.0.1/24", "ipv6.method", "disabled")
	if err != nil {
		if errOut == "" {
			errOut = err.Error()
		}
		die(strings.TrimSpace(errOut))
	}
	if err := saveConfig(cfg); err != nil {
		die(err.Error())
	}
	fmt.Printf("Red %s (2,4 GHz, canal %d, WPA2) creada en %s. IP del PC: 10.42.0.1\n", ap.SSID, ap.Channel, ap.Ifname)
	if _, err := exec.LookPath("dnsmasq"); err != nil {
		fmt.Println("AVISO: falta dnsmasq (NetworkManager lo usa para dar IP al MSX): sudo pacman -S dnsmasq")
	}
}

// ---------------------------------------------------------------- file choosers

// pickScript opens the desktop portal's file chooser, as omarchy-file-select
// does, but in a given folder (current_folder). Needs the system python with gi.
const pickScript = `
import os, sys
from gi.repository import Gio, GLib
title, folder, kind = sys.argv[1], sys.argv[2], sys.argv[3]
bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
loop = GLib.MainLoop()
uris = []
def on_response(c, s, path, i, sig, params):
    code, res = params.unpack()
    if code == 0:
        uris.extend(res.get("uris", []))
    loop.quit()
def sub(path):
    bus.signal_subscribe("org.freedesktop.portal.Desktop", "org.freedesktop.portal.Request",
                         "Response", path, None, Gio.DBusSignalFlags.NONE, on_response)
token = "msxdrop%d" % os.getpid()
predicted = "/org/freedesktop/portal/desktop/request/%s/%s" % (
    bus.get_unique_name()[1:].replace(".", "_"), token)
sub(predicted)
opts = {"handle_token": GLib.Variant("s", token), "multiple": GLib.Variant("b", kind == "files")}
if kind == "dir":
    opts["directory"] = GLib.Variant("b", True)
if folder:
    opts["current_folder"] = GLib.Variant("ay", os.fsencode(folder) + b"\0")
h = bus.call_sync("org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop",
                  "org.freedesktop.portal.FileChooser", "OpenFile",
                  GLib.Variant("(ssa{sv})", ("", title, opts)), None,
                  Gio.DBusCallFlags.NONE, -1, None).unpack()[0]
if h != predicted:
    sub(h)
GLib.timeout_add_seconds(600, loop.quit)
loop.run()
for u in uris:
    print(GLib.filename_from_uri(u)[0])
`

func lines(out []byte) []string {
	var l []string
	for _, s := range strings.Split(strings.ReplaceAll(string(out), "\r\n", "\n"), "\n") {
		if s != "" {
			l = append(l, s)
		}
	}
	return l
}

func isDir(p string) bool {
	fi, err := os.Stat(p)
	return err == nil && fi.IsDir()
}

func lastDirFile() string {
	return filepath.Join(envOr("XDG_STATE_HOME", filepath.Join(home(), ".local", "state")), "msxdrop", "last-dir")
}

// portalPick runs the portal chooser; ok=false if it could not run.
func portalPick(title, folder, kind string) ([]string, bool) {
	if runtime.GOOS == "windows" || runtime.GOOS == "darwin" {
		return nil, false
	}
	out, err := exec.Command("/usr/bin/python3", "-I", "-c", pickScript, title, folder, kind).Output()
	if err != nil {
		return nil, false
	}
	return lines(out), true
}

// pickFiles: files chosen by the user. Opens in the folder of the last pick if
// it still exists; else the chooser decides (Recent).
func pickFiles(title string) []string {
	folder := ""
	if b, err := os.ReadFile(lastDirFile()); err == nil {
		folder = strings.TrimSpace(string(b))
	}
	if !isDir(folder) {
		folder = ""
	}
	files, done := portalPick(title, folder, "files")
	if !done {
		switch runtime.GOOS {
		case "darwin":
			files = osaPick(fmt.Sprintf(`set l to choose file with prompt %q with multiple selections allowed
set o to ""
repeat with f in l
set o to o & POSIX path of f & linefeed
end repeat
return o`, title))
		case "windows":
			files = nativePickFiles(title, folder)
		default: // no portal: the desktop's own chooser
			files = toolPick(title, folder, false)
		}
	}
	if len(files) > 0 {
		os.MkdirAll(filepath.Dir(lastDirFile()), 0o755)
		os.WriteFile(lastDirFile(), []byte(filepath.Dir(absPath(files[0]))+"\n"), 0o644)
	}
	return files
}

func pickFolder(title, startDir string) string {
	if !isDir(startDir) {
		startDir = ""
	}
	out, done := portalPick(title, startDir, "dir")
	if !done {
		switch runtime.GOOS {
		case "darwin":
			out = osaPick(fmt.Sprintf("return POSIX path of (choose folder with prompt %q)", title))
		case "windows":
			if d := nativePickFolder(title, startDir); d != "" {
				out = []string{d}
			}
		default:
			out = toolPick(title, startDir, true)
		}
	}
	if len(out) == 0 {
		return ""
	}
	return out[0]
}

// toolPick asks kdialog (KDE), zenity (GNOME, XFCE) or omarchy-file-select,
// the first one installed.
func toolPick(title, dir string, folder bool) []string {
	if dir == "" {
		dir = home()
	}
	var cmd []string
	switch {
	case has("kdialog") && folder:
		cmd = []string{"kdialog", "--title", title, "--getexistingdirectory", dir}
	case has("kdialog"):
		cmd = []string{"kdialog", "--title", title, "--multiple", "--separate-output", "--getopenfilename", dir}
	case has("zenity") && folder:
		cmd = []string{"zenity", "--file-selection", "--directory", "--title", title, "--filename", dir + "/"}
	case has("zenity"):
		cmd = []string{"zenity", "--file-selection", "--multiple", "--separator", "\n", "--title", title, "--filename", dir + "/"}
	case folder:
		cmd = []string{"omarchy-file-select", "--title", title, "--directory"}
	default:
		cmd = []string{"omarchy-file-select", "--title", title, "--multiple"}
	}
	out, _ := exec.Command(cmd[0], cmd[1:]...).Output()
	return lines(out)
}

func has(prog string) bool {
	_, err := exec.LookPath(prog)
	return err == nil
}

func osaPick(script string) []string {
	out, _ := exec.Command("osascript", "-e", script).Output()
	return lines(out)
}
