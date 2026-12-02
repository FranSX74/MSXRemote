package main

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
)

// ---------------------------------------------------------------- announce

func announcer(st *State, stop <-chan struct{}, loopbackOnly bool) {
	conn, err := net.ListenPacket("udp4", ":0") // Go sets SO_BROADCAST on UDP sockets
	if err != nil {
		st.log("anuncio:", err)
		return
	}
	defer conn.Close()
	name, _ := os.Hostname()
	nb := []byte{}
	for _, c := range name {
		if c >= 128 {
			c = '?'
		}
		nb = append(nb, byte(c))
		if len(nb) == 16 {
			break
		}
	}
	msg := append([]byte{'M', 'S', 'X', 'D', '!', byte(st.port), byte(st.port >> 8)}, nb...)
	for {
		select {
		case <-stop:
			return
		case <-time.After(time.Second):
		}
		// Emulators on this same PC (openMSX UnapiNet listens on any address):
		// 127.255.255.255 reaches them on Linux; macOS and Windows need 127.0.0.1.
		targets := map[string]bool{"127.255.255.255": true, "127.0.0.1": true}
		if !loopbackOnly {
			targets["255.255.255.255"] = true
			for _, a := range localAddresses() {
				targets[a.broadcast.String()] = true
			}
		}
		for t := range targets {
			conn.WriteTo(msg, &net.UDPAddr{IP: net.ParseIP(t), Port: AnnouncePort})
		}
	}
}

// ---------------------------------------------------------------- access point (NetworkManager)

func apUp(st *State) {
	ifname := st.cfg.AP.Ifname
	if ifname == "" {
		return
	}
	out, errOut, err := nmcli("connection", "up", APCon, "ifname", ifname)
	st.mu.Lock()
	st.ap.Active = err == nil
	st.ap.Error = nil
	if err != nil {
		msg := strings.TrimSpace(errOut)
		if msg == "" {
			msg = strings.TrimSpace(out)
		}
		st.ap.Error = &msg
	}
	st.mu.Unlock()
	if err == nil {
		ip, _, _ := nmcli("-g", "IP4.ADDRESS", "device", "show", ifname)
		ip = strings.SplitN(strings.TrimSpace(ip), "/", 2)[0]
		st.mu.Lock()
		if ip != "" {
			st.ap.IP = &ip
		}
		st.mu.Unlock()
	}
	st.touch()
}

func apDown(st *State) {
	st.mu.Lock()
	active := st.ap.Active
	st.mu.Unlock()
	if active {
		nmcli("connection", "down", APCon)
	}
}

// ---------------------------------------------------------------- control socket

// Request is one line of JSON on the control socket.
type Request struct {
	Cmd       string   `json:"cmd"`
	Files     []string `json:"files,omitempty"`
	Overwrite bool     `json:"overwrite,omitempty"`
	ID        *int     `json:"id,omitempty"`
	Dir       string   `json:"dir,omitempty"`
	Op        string   `json:"op,omitempty"`
	Text      string   `json:"text,omitempty"`
	Wait      *float64 `json:"wait,omitempty"`
	Path      string   `json:"path,omitempty"`
	Name      *string  `json:"name,omitempty"`
	Dest      string   `json:"dest,omitempty"`
}

func controlLoop(st *State, stop chan struct{}, quit func()) (net.Listener, error) {
	os.Remove(SockFile)
	ln, err := net.Listen("unix", SockFile)
	if err != nil {
		return nil, err
	}
	os.Chmod(SockFile, 0o600)
	go func() {
		for {
			conn, err := ln.Accept()
			if err != nil {
				return
			}
			go controlClient(st, conn, quit)
		}
	}()
	return ln, nil
}

func controlClient(st *State, conn net.Conn, quit func()) {
	defer conn.Close()
	var res map[string]any
	line, err := bufio.NewReader(conn).ReadBytes('\n')
	var req Request
	if err == nil {
		err = json.Unmarshal(line, &req)
	}
	if err == nil {
		res, err = handleCommand(st, req, quit)
	}
	if err != nil {
		res = map[string]any{"ok": false, "error": err.Error()}
	}
	data, _ := json.Marshal(res)
	conn.Write(append(data, '\n'))
}

func ok(kv ...any) map[string]any {
	m := map[string]any{"ok": true}
	for i := 0; i+1 < len(kv); i += 2 {
		m[kv[i].(string)] = kv[i+1]
	}
	return m
}

func handleCommand(st *State, req Request, quit func()) (map[string]any, error) {
	switch req.Cmd {
	case "send":
		added, err := st.add(req.Files, req.Overwrite)
		if err != nil {
			return nil, err
		}
		return ok("added", added), nil
	case "cancel":
		return ok("cancelled", st.cancel(req.ID)), nil
	case "resend":
		if req.ID == nil {
			return nil, errors.New("falta id")
		}
		added, err := st.resend(*req.ID, req.Overwrite)
		if err != nil {
			return nil, err
		}
		return ok("added", added), nil
	case "clear":
		st.clearHistory()
		return ok(), nil
	case "status":
		return ok("state", st.snapshot()), nil
	case "inbox":
		if req.Dir != "" {
			dir, err := st.setInbox(req.Dir)
			if err != nil {
				return nil, err
			}
			return ok("inbox", dir), nil
		}
		st.mu.Lock()
		defer st.mu.Unlock()
		return ok("inbox", st.inbox), nil
	case "remote":
		return remoteCommand(st, req)
	case "quit":
		quit()
		return ok(), nil
	}
	return nil, fmt.Errorf("orden desconocida: %s", req.Cmd)
}

func remoteCommand(st *State, req Request) (map[string]any, error) {
	r := st.remote
	switch req.Op {
	case "screen":
		sc, err := r.readScreen(8)
		if err != nil {
			return nil, err
		}
		return ok("screen", sc), nil
	case "type":
		wait := 30.0
		if req.Wait != nil {
			wait = *req.Wait
		}
		typed, err := r.typeKeys(fromLatin1(req.Text), wait)
		if err != nil {
			return nil, err
		}
		return ok("typed", typed), nil
	case "info":
		return ok("remote", r.public()), nil
	case "put":
		fi, err := os.Stat(req.Path)
		if err != nil {
			return nil, err
		}
		if fi.Size() > MaxFile {
			return nil, errors.New("archivo demasiado grande")
		}
		data, err := os.ReadFile(req.Path)
		if err != nil {
			return nil, err
		}
		name := ""
		if req.Name != nil {
			name = *req.Name
		}
		if name == "" {
			name = must83(filepath.Base(req.Path))
		}
		name = strings.ToUpper(name)
		if err := r.putFile(data, name, req.Overwrite, nil); err != nil {
			return nil, err
		}
		return ok("name", name, "size", len(data)), nil
	case "get":
		name := ""
		if req.Name != nil {
			name = *req.Name
		}
		data, err := r.getFile(strings.ToUpper(name))
		if err != nil {
			return nil, err
		}
		if err := os.WriteFile(req.Dest, data, 0o644); err != nil {
			return nil, err
		}
		return ok("size", len(data)), nil
	}
	return nil, fmt.Errorf("operación remota desconocida: %s", req.Op)
}

// call sends one request to the service. A failed connection is an error
// of type *net.OpError; an answer with ok=false comes back as res.
func callRaw(req Request) (map[string]any, error) {
	conn, err := net.Dial("unix", SockFile)
	if err != nil {
		return nil, err
	}
	defer conn.Close()
	data, _ := json.Marshal(req)
	if _, err := conn.Write(append(data, '\n')); err != nil {
		return nil, err
	}
	line, err := bufio.NewReader(conn).ReadBytes('\n')
	if err != nil {
		return nil, err
	}
	var res map[string]any
	if err := json.Unmarshal(line, &res); err != nil {
		return nil, err
	}
	return res, nil
}

// call is callRaw that ends the program on any failure.
func call(req Request) map[string]any {
	res, err := callRaw(req)
	if err != nil {
		var oe *net.OpError
		if errors.As(err, &oe) && oe.Op == "dial" {
			die("el servicio no está en marcha (msxdrop on)")
		}
		die(err.Error())
	}
	if b, _ := res["ok"].(bool); !b {
		e, _ := res["error"].(string)
		if e == "" {
			e = "error"
		}
		die(e)
	}
	return res
}

// ---------------------------------------------------------------- serve

type serveOpts struct {
	port       int
	bind       string
	noAnnounce bool
	noAP       bool
	fault      float64
	verbose    bool
	onReady    func(port int)
	started    func(st *State, quit func()) // the tray uses it to read the state and to stop
}

func serve(o serveOpts) error {
	cfg := loadConfig()
	if o.port != 0 {
		cfg.Port = o.port
	}
	if o.noAnnounce {
		cfg.Announce = false
	}
	if err := os.MkdirAll(Runtime, 0o700); err != nil {
		return err
	}
	httpLn, err := net.Listen("tcp4", net.JoinHostPort(o.bind, strconv.Itoa(cfg.Port)))
	if err != nil {
		return err
	}
	remoteLn, err := net.Listen("tcp4", net.JoinHostPort(o.bind, strconv.Itoa(cfg.Port+2)))
	if err != nil {
		httpLn.Close()
		return err
	}
	st := NewState(cfg, o.fault, o.verbose)
	stop := make(chan struct{})
	var once sync.Once
	quit := func() { once.Do(func() { close(stop) }) }

	ctl, err := controlLoop(st, stop, quit)
	if err != nil {
		st.log("sin socket de control:", err, "(usa la página web)")
	}
	srv := &http.Server{Handler: &Server{st}, ReadHeaderTimeout: 30 * time.Second, ErrorLog: quietLog()}
	go srv.Serve(httpLn)
	go st.remote.serve(remoteLn)
	go st.writerLoop(stop)
	go remoteDeliver(st, stop)
	if cfg.Announce {
		go announcer(st, stop, strings.HasPrefix(o.bind, "127."))
	}
	sig := make(chan os.Signal, 1)
	stopSignals(sig)
	go func() {
		select {
		case <-sig:
			quit()
		case <-stop:
		}
	}()
	st.log(fmt.Sprintf("msxdrop %s en el puerto %d", Version, cfg.Port))
	if !o.noAP {
		go apUp(st)
	}
	if o.onReady != nil {
		o.onReady(cfg.Port)
	}
	if o.started != nil {
		o.started(st, quit)
	}
	<-stop
	srv.Close()
	remoteLn.Close()
	if ctl != nil {
		ctl.Close()
		os.Remove(SockFile)
	}
	if !o.noAP {
		apDown(st)
	}
	os.Remove(StateFile)
	return nil
}

func systemctl(args ...string) (string, error) {
	out, err := exec.Command("systemctl", append([]string{"--user"}, args...)...).CombinedOutput()
	return strings.TrimSpace(string(out)), err
}

// hasUnit: the service is installed for systemd (install.sh does it on Linux).
// MSXDROP_NO_SYSTEMD=1 leaves systemd out (tests).
func hasUnit() bool {
	if os.Getenv("MSXDROP_NO_SYSTEMD") != "" {
		return false
	}
	if _, err := exec.LookPath("systemctl"); err != nil {
		return false
	}
	_, err := systemctl("cat", "msxdrop.service")
	return err == nil
}

func cmdOn() {
	if running() { // maybe MSXRemote (the tray) runs it
		return
	}
	if hasUnit() {
		if out, err := systemctl("start", "msxdrop.service"); err != nil {
			die(out)
		}
		return
	}
	if running() {
		return
	}
	self, err := os.Executable()
	if err != nil {
		die(err.Error())
	}
	c := exec.Command(self, "serve")
	detach(c)
	if err := c.Start(); err != nil {
		die(err.Error())
	}
	c.Process.Release()
}

func cmdOff() {
	if hasUnit() {
		if out, err := systemctl("stop", "msxdrop.service"); err != nil {
			die(out)
		}
		if !running() {
			return
		}
		// still running: MSXRemote (the tray), not the systemd unit
	}
	if _, err := callRaw(Request{Cmd: "quit"}); err != nil && running() {
		die(err.Error())
	}
}

// running: the state file names a live process.
func running() bool {
	data, err := os.ReadFile(StateFile)
	if err != nil {
		return false
	}
	var s struct {
		PID int `json:"pid"`
	}
	return json.Unmarshal(data, &s) == nil && pidAlive(s.PID)
}
