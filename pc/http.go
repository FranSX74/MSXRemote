package main

// The MSX always opens the connection (MSXDROP.COM polls this server).
// Protocol (HTTP/1.0, one request per connection, numbers in hex):
//   GET /h?n=NAME            heartbeat                -> "OK"
//   GET /q                   next file in the queue   -> "id size flags NAME.EXT\n" or empty
//   GET /f/<id>/<off>/<len>  chunk of data            -> raw bytes, header X-CRC: hhhh
//   GET /d/<id>?r=<result>   end of file (ok, err, exist)
// MSXSEND (MSX -> PC):
//   GET /u?n=NAME&s=SIZE     start                    -> "id"
//   POST /u/<id>/<off>       chunk, header X-CRC      -> "OK"
//   GET /e/<id>              end                      -> final name
//   GET /x/<id>              cancel
// Every request counts as a heartbeat.

import (
	"errors"
	"fmt"
	"io"
	"math/rand/v2"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

type Server struct{ st *State }

// reply writes a response with only the headers the MSX needs.
func reply(w http.ResponseWriter, code int, body []byte, headers ...string) {
	h := w.Header()
	h["Date"] = nil
	if h.Get("Content-Type") == "" {
		h["Content-Type"] = nil
	}
	for i := 0; i+1 < len(headers); i += 2 {
		h[headers[i]] = []string{headers[i+1]}
	}
	h["Content-Length"] = []string{strconv.Itoa(len(body))}
	w.WriteHeader(code)
	w.Write(body)
}

func clientIP(r *http.Request) string {
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		return r.RemoteAddr
	}
	return host
}

func hex(s string) (int, error) {
	v, err := strconv.ParseInt(strings.TrimSpace(s), 16, 64)
	return int(v), err
}

// hijackClose drops the connection without an answer (fault injection).
func hijackClose(w http.ResponseWriter, raw []byte) {
	hj, ok := w.(http.Hijacker)
	if !ok {
		return
	}
	conn, bw, err := hj.Hijack()
	if err != nil {
		return
	}
	if raw != nil {
		bw.Write(raw)
		bw.Flush()
	}
	conn.Close()
}

func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	st := s.st
	if st.verbose {
		st.log(clientIP(r), r.Method, r.URL.RequestURI())
	}
	if s.web(w, r) {
		return
	}
	q := r.URL.Query()
	var parts []string
	for _, p := range strings.Split(r.URL.Path, "/") {
		if p != "" {
			parts = append(parts, p)
		}
	}
	bad := func() { reply(w, 400, []byte("bad request\r\n")) }
	if r.Method == "POST" {
		st.seen(clientIP(r), "")
		if r.ContentLength < 0 || r.ContentLength > MaxChunk {
			reply(w, 400, []byte("length\r\n"))
			return
		}
		body := make([]byte, r.ContentLength)
		if _, err := io.ReadFull(r.Body, body); err != nil {
			bad()
			return
		}
		if len(parts) == 3 && parts[0] == "u" {
			id, e1 := hex(parts[1])
			off, e2 := hex(parts[2])
			crc, e3 := hex(r.Header.Get("X-Crc"))
			if e1 != nil || e2 != nil || e3 != nil {
				bad()
				return
			}
			s.upChunk(w, id, off, body, crc)
			return
		}
		reply(w, 404, []byte("not found\r\n"))
		return
	}
	if r.Method != "GET" && r.Method != "HEAD" {
		reply(w, 405, []byte("method\r\n"))
		return
	}
	st.seen(clientIP(r), q.Get("n"))
	switch {
	case len(parts) == 0 || parts[0] == "h":
		reply(w, 200, []byte("OK\r\n"))
	case parts[0] == "q":
		s.getQueue(w)
	case parts[0] == "f" && len(parts) == 4:
		id, e1 := hex(parts[1])
		off, e2 := hex(parts[2])
		n, e3 := hex(parts[3])
		if e1 != nil || e2 != nil || e3 != nil {
			bad()
			return
		}
		s.getChunk(w, id, off, n)
	case parts[0] == "d" && len(parts) == 2:
		id, err := hex(parts[1])
		if err != nil {
			bad()
			return
		}
		res := q.Get("r")
		if res == "" {
			res = "ok"
		}
		s.getDone(w, id, res)
	case parts[0] == "u" && len(parts) == 1:
		size, err := hex(q.Get("s"))
		if err != nil {
			bad()
			return
		}
		s.upStart(w, r, q.Get("n"), size)
	case parts[0] == "e" && len(parts) == 2:
		id, err := hex(parts[1])
		if err != nil {
			bad()
			return
		}
		s.upEnd(w, id)
	case parts[0] == "x" && len(parts) == 2:
		id, err := hex(parts[1])
		if err != nil {
			bad()
			return
		}
		s.upCancel(w, id)
	default:
		reply(w, 404, []byte("not found\r\n"))
	}
}

// ---------------------------------------------------------------- PC -> MSX

func (s *Server) getQueue(w http.ResponseWriter) {
	st := s.st
	st.mu.Lock()
	if len(st.queue) == 0 {
		st.mu.Unlock()
		reply(w, 200, nil)
		return
	}
	it := st.queue[0]
	if it.Status == "queued" {
		it.Status = "sending"
		st.log("start", it.Name, it.Size)
		st.touch()
	}
	flag := "-"
	if it.Overwrite {
		flag = "O"
	}
	line := fmt.Sprintf("%04X %08X %s %s\r\n", it.ID, it.Size, flag, it.Name)
	st.mu.Unlock()
	reply(w, 200, []byte(line))
}

func (s *Server) getChunk(w http.ResponseWriter, id, off, n int) {
	st := s.st
	st.mu.Lock()
	it := st.find(id)
	if it == nil {
		st.mu.Unlock()
		reply(w, 410, []byte("gone\r\n"))
		return
	}
	if n > MaxChunk || off > it.Size || off < 0 || n < 0 {
		st.mu.Unlock()
		reply(w, 416, []byte("range\r\n"))
		return
	}
	data := it.Data[off:min(off+n, it.Size)]
	if it.served[off] {
		it.Retries++
	}
	it.served[off] = true
	it.Status = "sending"
	it.Done = max(it.Done, off)
	name := it.Name
	st.mu.Unlock()
	st.touch()
	crc := fmt.Sprintf("%04X", crc16(data))
	if st.fault > 0 && rand.Float64() < st.fault {
		kind := []string{"flip", "short", "drop"}[rand.IntN(3)]
		st.log("FAULT", kind, name, fmt.Sprintf("0x%x", off))
		switch {
		case kind == "flip" && len(data) > 0:
			b := append([]byte(nil), data...)
			b[rand.IntN(len(b))] ^= 0x5A
			data = b
		case kind == "short":
			head := fmt.Sprintf("HTTP/1.0 200 OK\r\nContent-Length: %d\r\nX-CRC: %s\r\n\r\n", len(data), crc)
			hijackClose(w, append([]byte(head), data[:len(data)/2]...))
			return
		case kind == "drop":
			hijackClose(w, nil)
			return
		}
	}
	reply(w, 200, data, "X-CRC", crc)
}

func (s *Server) getDone(w http.ResponseWriter, id int, result string) {
	st := s.st
	st.mu.Lock()
	it := st.find(id)
	if it != nil {
		switch result {
		case "ok":
			it.Done = it.Size
			st.finish(it, "ok")
			st.log("done", it.Name)
			notify("Enviado al MSX", fmt.Sprintf("%s (%s)", it.Name, human(it.Size)), false)
		case "exist":
			st.finish(it, "exist")
			notify("Ya existe en el MSX", it.Name+": reenvía con sobrescribir", true)
		default:
			st.finish(it, "err")
			notify("Fallo al enviar al MSX", fmt.Sprintf("%s (%s)", it.Name, result), true)
		}
	}
	st.mu.Unlock()
	reply(w, 200, []byte("OK\r\n"))
}

// ---------------------------------------------------------------- MSX -> PC (MSXSEND)

func (s *Server) upStart(w http.ResponseWriter, r *http.Request, name string, size int) {
	st := s.st
	name = safeMSXName(name)
	if size < 0 || size > MaxUpload {
		reply(w, 413, []byte("too large\r\n"))
		return
	}
	st.mu.Lock()
	err := os.MkdirAll(st.inbox, 0o755)
	if err == nil {
		var free uint64
		if free, err = diskFree(st.inbox); err == nil && free < uint64(size)+16*1024*1024 {
			st.mu.Unlock()
			reply(w, 507, []byte("no space\r\n"))
			return
		}
	}
	var u *Upload
	if err == nil {
		u, err = newUpload(name, size, st.inbox, clientIP(r))
	}
	if err != nil {
		st.log("upload", name, err)
		st.mu.Unlock()
		reply(w, 507, []byte("cannot write\r\n"))
		return
	}
	if old := st.uploads[u.ID]; old != nil {
		old.drop("err")
	}
	st.uploads[u.ID] = u
	st.incoming = append([]*Upload{u}, st.incoming...)
	if len(st.incoming) > History {
		st.incoming = st.incoming[:History]
	}
	st.log("upload start", name, size)
	st.mu.Unlock()
	st.touch()
	reply(w, 200, []byte(fmt.Sprintf("%04X\r\n", u.ID)))
}

func (s *Server) upChunk(w http.ResponseWriter, id, off int, body []byte, crc int) {
	st := s.st
	if int(crc16(body)) != crc {
		st.mu.Lock()
		if u := st.uploads[id]; u != nil {
			u.Retries++
		}
		st.mu.Unlock()
		reply(w, 400, []byte("crc\r\n"))
		return
	}
	st.mu.Lock()
	u := st.uploads[id]
	if u == nil {
		st.mu.Unlock()
		reply(w, 410, []byte("gone\r\n"))
		return
	}
	u.Last = now()
	switch {
	case off == u.Received && off+len(body) <= u.Size:
		if _, err := u.fh.Write(body); err != nil {
			st.mu.Unlock()
			reply(w, 507, []byte("cannot write\r\n"))
			return
		}
		u.Received += len(body)
	case off+len(body) <= u.Received:
		u.Retries++ // sent again: our answer got lost
	default:
		st.mu.Unlock()
		reply(w, 409, []byte("offset\r\n"))
		return
	}
	name := u.Name
	st.mu.Unlock()
	st.touch()
	if st.fault > 0 && rand.Float64() < st.fault {
		kind := []string{"bad", "lost"}[rand.IntN(2)]
		st.log("FAULT", kind, name, fmt.Sprintf("0x%x", off))
		if kind == "bad" { // as if the chunk came broken (it is already written: the MSX sends it again)
			reply(w, 400, []byte("fault\r\n"))
		} else { // chunk kept, answer lost
			hijackClose(w, nil)
		}
		return
	}
	reply(w, 200, []byte("OK\r\n"))
}

func (s *Server) upEnd(w http.ResponseWriter, id int) {
	st := s.st
	st.mu.Lock()
	u := st.uploads[id]
	if u == nil {
		for _, x := range st.incoming {
			if x.ID == id && x.Status == "ok" { // asked again: our answer got lost
				st.mu.Unlock()
				reply(w, 200, []byte(filepath.Base(x.Final)+"\r\n"))
				return
			}
		}
		st.mu.Unlock()
		reply(w, 410, []byte("gone\r\n"))
		return
	}
	if u.Received != u.Size {
		st.mu.Unlock()
		reply(w, 409, []byte("size\r\n"))
		return
	}
	err := u.fh.Sync()
	if e := u.fh.Close(); err == nil {
		err = e
	}
	u.fh = nil
	final := ""
	if err == nil {
		final = filepath.Join(u.Folder, freeName(u.Folder, u.Name))
		err = os.Rename(u.tmp, final)
	}
	delete(st.uploads, id)
	if err != nil {
		st.log("upload end", u.Name, err)
		u.drop("err")
		st.mu.Unlock()
		st.touch()
		reply(w, 507, []byte("cannot write\r\n"))
		return
	}
	u.Final = final
	u.Status = "ok"
	t := now()
	u.Finished = &t
	st.log("upload done", final)
	size := u.Size
	st.mu.Unlock()
	st.touch()
	notify("Recibido del MSX", fmt.Sprintf("%s (%s)", filepath.Base(final), human(size)), false)
	reply(w, 200, []byte(filepath.Base(final)+"\r\n"))
}

func (s *Server) upCancel(w http.ResponseWriter, id int) {
	st := s.st
	st.mu.Lock()
	if u := st.uploads[id]; u != nil {
		delete(st.uploads, id)
		u.drop("cancelled")
		st.touch()
	}
	st.mu.Unlock()
	reply(w, 200, []byte("OK\r\n"))
}

var errTooLarge = errors.New("demasiado grande")
