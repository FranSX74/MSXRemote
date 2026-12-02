// fakemsx: end-to-end test of msxdrop without an emulator, for any system.
// It starts the service, then plays MSXDROP, MSXSEND and MSXR against it and
// drives the msxdrop CLI. Usage: fakemsx PATH-TO-MSXDROP [PORT]
package main

import (
	"bytes"
	"crypto/rand"
	"encoding/binary"
	"fmt"
	"io"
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

var (
	bin   string
	port  = 18290
	env   []string
	fails int
	tmp   string
)

func check(ok bool, what string, a ...any) {
	if ok {
		fmt.Println("OK    " + what)
	} else {
		fails++
		fmt.Println("FALLO "+what, fmt.Sprint(a...))
	}
}

func run(args ...string) (string, error) {
	c := exec.Command(bin, args...)
	c.Env = env
	out, err := c.CombinedOutput()
	return string(out), err
}

func crc16(data []byte) uint16 {
	crc := uint16(0xFFFF)
	for _, b := range data {
		crc ^= uint16(b) << 8
		for range 8 {
			if crc&0x8000 != 0 {
				crc = crc<<1 ^ 0x1021
			} else {
				crc <<= 1
			}
		}
	}
	return crc
}

func url(p string) string { return fmt.Sprintf("http://127.0.0.1:%d%s", port, p) }

func get(p string) (string, []byte, http.Header) {
	r, err := http.Get(url(p))
	if err != nil {
		return "ERR " + err.Error(), nil, nil
	}
	defer r.Body.Close()
	b, _ := io.ReadAll(r.Body)
	return strconv.Itoa(r.StatusCode), b, r.Header
}

func main() {
	bin, _ = filepath.Abs(os.Args[1])
	if len(os.Args) > 2 {
		port, _ = strconv.Atoi(os.Args[2])
	}
	tmp, _ = os.MkdirTemp("", "fakemsx")
	defer os.RemoveAll(tmp)
	rt, cfg, inbox, files := filepath.Join(tmp, "rt"), filepath.Join(tmp, "cfg"), filepath.Join(tmp, "inbox"), filepath.Join(tmp, "files")
	for _, d := range []string{rt, filepath.Join(cfg, "msxdrop"), inbox, files} {
		os.MkdirAll(d, 0o755)
	}
	os.WriteFile(filepath.Join(cfg, "msxdrop", "config.json"),
		[]byte(fmt.Sprintf(`{"port": %d, "inbox": %q}`, port, inbox)), 0o644)
	env = append(os.Environ(), "XDG_RUNTIME_DIR="+rt, "XDG_CONFIG_HOME="+cfg, "MSXDROP_NO_SYSTEMD=1")

	srv := exec.Command(bin, "serve", "--bind", "127.0.0.1", "--no-ap", "--no-announce", "-v")
	srv.Env = env
	var log bytes.Buffer
	srv.Stdout, srv.Stderr = &log, &log
	if err := srv.Start(); err != nil {
		fmt.Println("no arranca:", err)
		os.Exit(99)
	}
	up := false
	for range 50 {
		if code, _, _ := get("/h"); code == "200" {
			up = true
			break
		}
		time.Sleep(100 * time.Millisecond)
	}
	check(up, "el servicio responde")

	// ---- PC -> MSX (MSXDROP)
	sizes := map[string]int{"vacio.bin": 0, "uno.txt": 1, "exacto.bin": 4096, "grande.rom": 100003, "Juego Ñandú largo.dsk": 9000}
	want := map[string][]byte{}
	var paths []string
	for n, s := range sizes {
		b := make([]byte, s)
		rand.Read(b)
		p := filepath.Join(files, n)
		os.WriteFile(p, b, 0o644)
		paths = append(paths, p)
	}
	out, err := run(append([]string{"send"}, paths...)...)
	check(err == nil && strings.Count(out, "\n") == len(paths), "send", out)
	for _, l := range strings.Split(strings.TrimSpace(out), "\n") {
		f := strings.Fields(l)
		if len(f) >= 3 {
			path := l[strings.Index(l, " "+f[1]+"  ")+len(f[1])+3:]
			want[f[0]], _ = os.ReadFile(path)
		}
	}
	check(want["JUEGON~1.DSK"] != nil, "nombre 8.3 con acentos", out)
	get("/h?n=FAKEMSX")
	got := 0
	for range 10 {
		_, line, _ := get("/q")
		f := strings.Fields(string(line))
		if len(f) < 4 {
			break
		}
		id, size := f[0], 0
		s64, _ := strconv.ParseInt(f[1], 16, 64)
		size = int(s64)
		var data []byte
		for off := 0; off < size || (size == 0 && off == 0); off += 4096 {
			code, b, h := get(fmt.Sprintf("/f/%s/%X/%X", id, off, 4096))
			c, _ := strconv.ParseUint(h.Get("X-CRC"), 16, 16)
			if code != "200" || uint16(c) != crc16(b) {
				check(false, "trozo "+f[3], code)
			}
			data = append(data, b...)
			if size == 0 {
				break
			}
		}
		get("/d/" + id + "?r=ok")
		check(bytes.Equal(data, want[f[3]]), "MSXDROP recibe "+f[3])
		got++
	}
	check(got == len(paths), "todos los archivos de la cola")
	out, _ = run("status")
	check(strings.Count(out, " ok ") == len(paths) || strings.Count(out, " ok ") == 5, "status muestra ok", out)
	out, _ = run("status", "--json")
	check(strings.Contains(out, `"running":true`) && strings.Contains(out, `"now":`), "status --json")

	// ---- MSX -> PC (MSXSEND)
	payload := make([]byte, 10000)
	rand.Read(payload)
	_, idb, _ := get(fmt.Sprintf("/u?n=SUBIDA.BIN&s=%X", len(payload)))
	id := strings.TrimSpace(string(idb))
	for off := 0; off < len(payload); off += 512 {
		chunk := payload[off:min(off+512, len(payload))]
		req, _ := http.NewRequest("POST", url(fmt.Sprintf("/u/%s/%X", id, off)), bytes.NewReader(chunk))
		req.Header.Set("X-CRC", fmt.Sprintf("%04X", crc16(chunk)))
		if r, err := http.DefaultClient.Do(req); err != nil || r.StatusCode != 200 {
			check(false, "POST trozo", err)
		} else {
			r.Body.Close()
		}
	}
	_, fin, _ := get("/e/" + id)
	saved, _ := os.ReadFile(filepath.Join(inbox, strings.TrimSpace(string(fin))))
	check(bytes.Equal(saved, payload), "MSXSEND llega a la carpeta", string(fin))

	// ---- web
	code, page, _ := get("/")
	check(code == "200" && bytes.Contains(page, []byte("<html")), "página web", code)
	code, _, _ = get("/api/status")
	check(code == "403", "API sin cabecera = 403", code)
	req, _ := http.NewRequest("GET", url("/api/status"), nil)
	req.Header.Set("X-MSXRemote", "1")
	r, err := http.DefaultClient.Do(req)
	check(err == nil && r.StatusCode == 200 && r.Header.Get("Content-Type") == "application/json", "API status")

	// ---- MSXR
	var mu sync.Mutex
	var typed []byte
	disk := map[string][]byte{}
	conn, err := net.Dial("tcp", fmt.Sprintf("127.0.0.1:%d", port+2))
	check(err == nil, "MSXR conecta", err)
	if err == nil {
		send := func(k byte, p []byte) {
			h := []byte{k, 0, 0}
			binary.LittleEndian.PutUint16(h[1:], uint16(len(p)))
			conn.Write(append(h, p...))
		}
		send('H', []byte("MSXR falso"))
		go func() {
			var cur string
			for {
				h := make([]byte, 3)
				if _, err := io.ReadFull(conn, h); err != nil {
					return
				}
				p := make([]byte, binary.LittleEndian.Uint16(h[1:]))
				io.ReadFull(conn, p)
				mu.Lock()
				switch h[0] {
				case 'K':
					typed = append(typed, p...)
					send('k', nil)
				case 'S':
					sc := []byte{0, 40, 2, 0, 0, 40}
					sc = append(sc, []byte(fmt.Sprintf("%-40s%-40s", "Ok", "Hola \xa4"))...)
					send('S', sc)
				case 'F':
					cur = string(bytes.TrimRight(p[1:], "\x00"))
					if _, ok := disk[cur]; ok && p[0] != 'O' {
						send('f', []byte{1})
					} else {
						disk[cur] = []byte{}
						send('f', []byte{0})
					}
				case 'D':
					disk[cur] = append(disk[cur], p...)
					send('d', []byte{0})
				case 'E':
					send('e', []byte{0})
				case 'U':
					d, ok := disk[string(bytes.TrimRight(p, "\x00"))]
					if !ok {
						send('u', []byte{2})
						break
					}
					sz := make([]byte, 5)
					binary.LittleEndian.PutUint32(sz[1:], uint32(len(d)))
					send('u', sz)
					for o := 0; o < len(d); o += 1024 {
						send('D', d[o:min(o+1024, len(d))])
					}
					send('Z', []byte{0})
				}
				mu.Unlock()
			}
		}()
		time.Sleep(300 * time.Millisecond)
		out, _ = run("remote", "info")
		check(strings.Contains(out, "MSXR falso"), "remote info", out)
		out, err = run("remote", "type", `PRINT "ñ"\n`)
		mu.Lock()
		check(err == nil && string(typed) == "PRINT \"\xa4\"\r", "remote type", fmt.Sprintf("%q %q", typed, out))
		mu.Unlock()
		out, _ = run("remote", "screen")
		check(strings.Contains(out, "Hola ñ"), "remote screen", out)
		big := make([]byte, 50000)
		rand.Read(big)
		p := filepath.Join(tmp, "put.bin")
		os.WriteFile(p, big, 0o644)
		out, err = run("remote", "put", p, "PUT.BIN")
		check(err == nil, "remote put", out)
		out, err = run("remote", "put", p, "PUT.BIN")
		check(err != nil && strings.Contains(out, "ya existe"), "remote put sin -o no pisa", out)
		back := filepath.Join(tmp, "back.bin")
		out, err = run("remote", "get", "PUT.BIN", back)
		b, _ := os.ReadFile(back)
		check(err == nil && bytes.Equal(b, big), "remote get", out)
		out, _ = run("remote", "paste", "10 PRINT 1", "")
		check(strings.Contains(out, "1 líneas"), "remote paste", out)
		conn.Close()
	}

	// ---- inbox, cancel, off/on without systemd
	out, _ = run("inbox")
	check(strings.TrimSpace(out) == inbox, "inbox", out)
	run("send", paths[0])
	out, _ = run("cancel")
	check(err == nil, "cancel", out)
	out, err = run("off")
	done := make(chan error, 1)
	go func() { done <- srv.Wait() }()
	select {
	case <-done:
		check(err == nil, "off para el servicio", out)
	case <-time.After(5 * time.Second):
		check(false, "off para el servicio", out)
		srv.Process.Kill()
	}
	out, _ = run("status")
	check(strings.TrimSpace(out) == "apagado", "status apagado", out)
	out, err = run("on")
	ok := false
	for range 30 {
		time.Sleep(200 * time.Millisecond)
		if s, _ := run("status"); strings.Contains(s, "MSX:") {
			ok = true
			break
		}
	}
	check(err == nil && ok, "on arranca el servicio en segundo plano", out)
	// the announce goes out once a second
	if pc, err := net.ListenPacket("udp4", ":8091"); err == nil {
		pc.SetReadDeadline(time.Now().Add(4 * time.Second))
		buf := make([]byte, 64)
		n, _, err := pc.ReadFrom(buf)
		check(err == nil && bytes.HasPrefix(buf[:n], []byte("MSXD!")), "anuncio UDP", err)
		pc.Close()
	} else {
		fmt.Println("(puerto 8091 ocupado: no se prueba el anuncio)")
	}
	out, err = run("off")
	time.Sleep(time.Second)
	s, _ := run("status")
	check(err == nil && strings.TrimSpace(s) == "apagado", "off otra vez", out+s)
	if fails > 0 {
		fmt.Println("--- registro del servicio\n" + log.String())
	}
	fmt.Printf("fallos: %d\n", fails)
	os.Exit(fails)
}
