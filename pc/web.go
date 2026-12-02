package main

import (
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

//go:embed web/index.html
var webPage []byte

// isLocal: the web page and its API are only for this PC (port 8090 is open
// to the LAN for the MSX). The Host check stops DNS rebinding.
func isLocal(r *http.Request) bool {
	ip := clientIP(r)
	if !strings.HasPrefix(ip, "127.") && ip != "::1" && ip != "::ffff:127.0.0.1" {
		return false
	}
	host := r.Host
	if h, _, err := net.SplitHostPort(host); err == nil {
		host = h
	}
	host = strings.ToLower(strings.Trim(host, "[]"))
	return host == "localhost" || host == "127.0.0.1" || host == "::1"
}

func replyJSON(w http.ResponseWriter, obj any, code int) {
	data, _ := json.Marshal(obj)
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	reply(w, code, data)
}

func body(r *http.Request, limit int64) ([]byte, error) {
	if r.ContentLength > limit {
		return nil, errTooLarge
	}
	data, err := io.ReadAll(io.LimitReader(r.Body, limit+1))
	if err != nil {
		return nil, err
	}
	if int64(len(data)) > limit {
		return nil, errTooLarge
	}
	return data, nil
}

// web answers the page and /api/*; false means the request is the MSX's.
func (s *Server) web(w http.ResponseWriter, r *http.Request) bool {
	path := r.URL.Path
	if strings.HasPrefix(path, "/api/") {
		if !isLocal(r) {
			reply(w, 403, []byte("solo desde este PC\r\n"))
			return true
		}
		if r.Header.Get("X-MSXRemote") != "1" { // cross-site requests cannot set it
			reply(w, 403, []byte("falta X-MSXRemote\r\n"))
			return true
		}
		if err := s.api(w, r, path[5:]); err != nil {
			replyJSON(w, map[string]any{"ok": false, "error": err.Error()}, 400)
		}
		return true
	}
	if (path == "/" || path == "/index.html") && isLocal(r) {
		page := webPage
		if dev := os.Getenv("MSXDROP_WEB"); dev != "" { // to work on the page without rebuilding
			if p, err := os.ReadFile(dev); err == nil {
				page = p
			}
		}
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("Content-Security-Policy", "default-src 'self'; style-src 'self' 'unsafe-inline'; "+
			"script-src 'self' 'unsafe-inline'; img-src 'self' data:; frame-ancestors 'none'")
		reply(w, 200, page)
		return true
	}
	return false
}

func qInt(q map[string][]string, k string) (int, error) {
	v := ""
	if l := q[k]; len(l) > 0 {
		v = l[0]
	}
	n, err := strconv.Atoi(v)
	if err != nil {
		return 0, fmt.Errorf("falta %s o no es un número", k)
	}
	return n, nil
}

func attachment(name string) string {
	return fmt.Sprintf(`attachment; filename="%s"`, strings.ReplaceAll(name, `"`, "_"))
}

func (s *Server) api(w http.ResponseWriter, r *http.Request, path string) error {
	st := s.st
	q := r.URL.Query()
	over := q.Get("overwrite") == "1"
	if r.Method == "GET" || r.Method == "HEAD" {
		switch path {
		case "status":
			replyJSON(w, st.snapshot(), 200)
		case "incoming":
			id, err := qInt(q, "id")
			if err != nil {
				return err
			}
			final := ""
			st.mu.Lock()
			for _, u := range st.incoming {
				if u.ID == id && u.Status == "ok" {
					final = u.Final
				}
			}
			st.mu.Unlock()
			data, err := os.ReadFile(final)
			if final == "" || err != nil {
				reply(w, 404, []byte("no existe\r\n"))
				return nil
			}
			reply(w, 200, data, "Content-Type", "application/octet-stream",
				"Content-Disposition", attachment(filepath.Base(final)))
		case "remote/screen":
			sc, err := st.remote.readScreen(8)
			if err != nil {
				return err
			}
			replyJSON(w, map[string]any{"ok": true, "screen": sc}, 200)
		case "remote/get":
			name := strings.ToUpper(strings.TrimSpace(q.Get("name")))
			if name == "" {
				return errors.New("falta el nombre")
			}
			data, err := st.remote.getFile(name)
			if err != nil {
				return err
			}
			reply(w, 200, data, "Content-Type", "application/octet-stream",
				"Content-Disposition", attachment(safeMSXName(name)))
		default:
			reply(w, 404, []byte("no existe\r\n"))
		}
		return nil
	}

	switch path {
	case "send":
		data, err := body(r, MaxFile)
		if err != nil {
			return err
		}
		name := baseName(q.Get("name"))
		if name == "" || name == "." || name == ".." {
			name = "archivo"
		}
		st.mu.Lock()
		st.webSeq++
		folder := filepath.Join(Runtime, "web", strconv.Itoa(st.webSeq))
		st.mu.Unlock()
		if err := os.MkdirAll(folder, 0o700); err != nil {
			return err
		}
		dest := filepath.Join(folder, name)
		if err := os.WriteFile(dest, data, 0o600); err != nil {
			return err
		}
		added, err := st.add([]string{dest}, over)
		if err != nil {
			return err
		}
		replyJSON(w, map[string]any{"ok": true, "added": added}, 200)
	case "cancel":
		var id *int
		if q.Get("id") != "" {
			n, err := qInt(q, "id")
			if err != nil {
				return err
			}
			id = &n
		}
		replyJSON(w, map[string]any{"ok": true, "cancelled": st.cancel(id)}, 200)
	case "resend":
		id, err := qInt(q, "id")
		if err != nil {
			return err
		}
		added, err := st.resend(id, over)
		if err != nil {
			return err
		}
		replyJSON(w, map[string]any{"ok": true, "added": added}, 200)
	case "clear":
		st.clearHistory()
		replyJSON(w, map[string]any{"ok": true}, 200)
	case "inbox":
		data, err := body(r, 4096)
		if err != nil {
			return err
		}
		var req struct {
			Pick bool   `json:"pick"`
			Open bool   `json:"open"`
			Dir  string `json:"dir"`
		}
		if len(data) > 0 {
			if err := json.Unmarshal(data, &req); err != nil {
				return err
			}
		}
		st.mu.Lock()
		inbox := st.inbox
		st.mu.Unlock()
		switch {
		case req.Pick:
			if dir := pickFolder("Carpeta para lo que llegue del MSX", inbox); dir != "" {
				if _, err := st.setInbox(dir); err != nil {
					return err
				}
			}
		case req.Open:
			openFolder(inbox)
		case req.Dir != "":
			if _, err := st.setInbox(req.Dir); err != nil {
				return err
			}
		}
		st.mu.Lock()
		inbox = st.inbox
		st.mu.Unlock()
		replyJSON(w, map[string]any{"ok": true, "inbox": inbox}, 200)
	case "remote/type":
		data, err := body(r, 256*1024)
		if err != nil {
			return err
		}
		keys := toMSXKeys(strings.ToValidUTF8(string(data), "�"))
		wait := max(30.0, float64(len(keys))/20)
		if v := q.Get("wait"); v != "" {
			if wait, err = strconv.ParseFloat(v, 64); err != nil {
				return err
			}
		}
		typed, err := st.remote.typeKeys(keys, wait)
		if err != nil {
			return err
		}
		replyJSON(w, map[string]any{"ok": true, "typed": typed, "keys": len(keys)}, 200)
	case "remote/put":
		n := baseName(q.Get("name"))
		if n == "" {
			n = "ARCHIVO"
		}
		name := must83(n)
		data, err := body(r, MaxFile)
		if err != nil {
			return err
		}
		if err := st.remote.putFile(data, name, over, nil); err != nil {
			return err
		}
		replyJSON(w, map[string]any{"ok": true, "name": name, "size": len(data)}, 200)
	default:
		reply(w, 404, []byte("no existe\r\n"))
	}
	return nil
}
