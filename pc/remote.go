package main

// MSXR, the resident agent, opens a persistent TCP connection to port+2.
// Frames both ways: type (1 byte), length (2 bytes LE), payload.
//   PC -> MSX: K keys, S read screen, P ping, A heartbeat answer,
//              F/D/E/C put a file, U get a file
//   MSX -> PC: H hello/heartbeat, k keys typed, S screen, P pong,
//              f d e u D Z answers of the file transfers

import (
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net"
	"strings"
	"sync"
	"time"
)

const (
	keyChunk    = 200
	remoteChunk = 2048
	remoteDead  = 12.0
	inDOS       = "el MSX está en MSX-DOS: los archivos solo pasan con el MSX en BASIC"
)

var (
	errNotConnected = errors.New("el MSX remoto no está conectado")
	errNoAnswer     = errors.New("el MSX no contesta (¿está ocupado fuera del Ok?)")
	errRemoteInDOS  = errors.New(inDOS)
	errCancelled    = errors.New("cancelado")
)

// existsError: the file is on the MSX disk and overwrite was not asked for.
type existsError struct{ name string }

func (e existsError) Error() string {
	return e.name + " ya existe en el MSX (usa -o para sobrescribir)"
}

type frame struct {
	kind    byte
	payload []byte
}

type Remote struct {
	state     *State
	mu        sync.Mutex
	cond      *sync.Cond
	sock      net.Conn
	ip        *string
	hello     *string
	seen      float64
	keys      []byte
	credit    bool
	screen    []byte
	screenSeq int
	pongSeq   int
	replies   []frame // file transfer frames
	xfer      sync.Mutex
}

type RemoteJSON struct {
	Connected bool    `json:"connected"`
	IP        *string `json:"ip"`
	Agent     *string `json:"agent"`
}

func NewRemote(st *State) *Remote {
	r := &Remote{state: st, credit: true}
	r.cond = sync.NewCond(&r.mu)
	go func() { // timed waits: every waiter checks its deadline on each tick
		for range time.Tick(250 * time.Millisecond) {
			r.cond.Broadcast()
		}
	}()
	return r
}

// connectedLocked: the caller holds r.mu.
func (r *Remote) connectedLocked() bool {
	return r.sock != nil && now()-r.seen < remoteDead
}

func (r *Remote) connected() bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.connectedLocked()
}

func (r *Remote) public() RemoteJSON {
	r.mu.Lock()
	defer r.mu.Unlock()
	return RemoteJSON{Connected: r.connectedLocked(), IP: r.ip, Agent: r.hello}
}

func (r *Remote) serve(ln net.Listener) {
	for {
		conn, err := ln.Accept()
		if err != nil {
			return
		}
		ip := clientIPOf(conn.RemoteAddr())
		r.mu.Lock()
		old := r.sock
		r.sock, r.ip, r.seen = conn, &ip, now()
		r.keys = nil
		r.credit = true
		r.mu.Unlock()
		if old != nil {
			old.Close()
		}
		r.state.log("remoto: conectado " + ip)
		r.state.touch()
		go r.reader(conn)
	}
}

func clientIPOf(a net.Addr) string {
	host, _, err := net.SplitHostPort(a.String())
	if err != nil {
		return a.String()
	}
	return host
}

func (r *Remote) reader(conn net.Conn) {
	buf := make([]byte, 0, 8192)
	tmp := make([]byte, 4096)
	why := "fin"
	for {
		r.mu.Lock()
		mine, dead := r.sock == conn, now()-r.seen > remoteDead
		r.mu.Unlock()
		if !mine {
			break
		}
		if dead {
			why = "sin noticias del MSX"
			break
		}
		conn.SetReadDeadline(time.Now().Add(time.Second))
		n, err := conn.Read(tmp)
		if n > 0 {
			buf = append(buf, tmp[:n]...)
			for len(buf) >= 3 {
				size := int(buf[1]) | int(buf[2])<<8
				if len(buf) < 3+size {
					break
				}
				f := frame{buf[0], append([]byte(nil), buf[3:3+size]...)}
				buf = buf[3+size:]
				r.frame(f)
			}
		}
		if err != nil {
			var ne net.Error
			if errors.As(err, &ne) && ne.Timeout() {
				continue
			}
			if errors.Is(err, io.EOF) {
				why = "el MSX cerró"
			} else {
				why = err.Error()
			}
			break
		}
	}
	r.mu.Lock()
	if r.sock == conn {
		r.sock = nil
		r.cond.Broadcast()
	}
	r.mu.Unlock()
	conn.Close()
	r.state.log("remoto: desconectado (" + why + ")")
	r.state.touch()
}

func (r *Remote) frame(f frame) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.seen = now()
	switch f.kind {
	case 'H':
		h := string(f.payload)
		r.hello = &h
		r.send('A', nil) // keeps the MSX from thinking we are gone
	case 'k':
		r.credit = true
		r.pushKeys()
	case 'S':
		r.screen = f.payload
		r.screenSeq++
	case 'P':
		r.pongSeq++
	case 'f', 'd', 'e', 'u', 'D', 'Z':
		r.replies = append(r.replies, f)
	}
	r.cond.Broadcast()
}

// send writes one frame; the caller holds r.mu.
func (r *Remote) send(kind byte, payload []byte) error {
	if r.sock == nil {
		return errNotConnected
	}
	msg := make([]byte, 3, 3+len(payload))
	msg[0] = kind
	binary.LittleEndian.PutUint16(msg[1:], uint16(len(payload)))
	msg = append(msg, payload...)
	r.sock.SetWriteDeadline(time.Now().Add(10 * time.Second))
	_, err := r.sock.Write(msg)
	return err
}

// pushKeys sends the next piece of keys if the MSX has room; the caller holds r.mu.
func (r *Remote) pushKeys() {
	if r.credit && len(r.keys) > 0 && r.sock != nil {
		n := min(keyChunk, len(r.keys))
		chunk := append([]byte(nil), r.keys[:n]...)
		r.keys = r.keys[n:]
		r.credit = false
		r.send('K', chunk)
	}
}

// wait sleeps until the next event or tick; the caller holds r.mu.
func (r *Remote) wait() { r.cond.Wait() }

func deadline(secs float64) time.Time {
	return time.Now().Add(time.Duration(secs * float64(time.Second)))
}

func (r *Remote) typeKeys(data []byte, wait float64) (bool, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if !r.connectedLocked() {
		return false, errNotConnected
	}
	r.keys = append(r.keys, data...)
	r.pushKeys()
	end := deadline(wait)
	for (len(r.keys) > 0 || !r.credit) && r.sock != nil && time.Now().Before(end) {
		r.wait()
	}
	return len(r.keys) == 0 && r.credit, nil
}

type Screen struct {
	Mode   int      `json:"mode"`
	Width  int      `json:"width"`
	Rows   int      `json:"rows"`
	Cursor [2]int   `json:"cursor"`
	Lines  []string `json:"lines"`
}

func (r *Remote) readScreen(wait float64) (*Screen, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if !r.connectedLocked() {
		return nil, errNotConnected
	}
	seq := r.screenSeq
	if err := r.send('S', nil); err != nil {
		return nil, err
	}
	end := deadline(wait)
	for r.screenSeq == seq && r.sock != nil && time.Now().Before(end) {
		r.wait()
	}
	if r.screenSeq == seq {
		return nil, errNoAnswer
	}
	return decodeScreen(r.screen)
}

func decodeScreen(p []byte) (*Screen, error) {
	if len(p) < 6 {
		return nil, errors.New("pantalla incompleta")
	}
	mode, width, rows, stride := int(p[0]), int(p[1]), int(p[2]), int(p[5])
	sc := &Screen{Mode: mode, Width: width, Rows: rows, Cursor: [2]int{int(p[3]), int(p[4])}, Lines: []string{}}
	if stride > 0 {
		// narrow WIDTH in SCREEN 0 is centred in the 40/80 column name table
		left := 0
		if (mode == 0 || mode == 1) && width < stride {
			left = (stride - width + 1) / 2
		}
		text := p[6:]
		for row := range rows {
			a, b := min(row*stride, len(text)), min((row+1)*stride, len(text))
			line := text[a:b]
			line = line[min(left, len(line)):min(left+width, len(line))]
			sc.Lines = append(sc.Lines, strings.TrimRight(msxText(line), " \t"))
		}
	}
	return sc, nil
}

// reply returns the next transfer frame of one of kinds; the caller holds r.mu.
func (r *Remote) reply(kinds string, wait float64) (frame, error) {
	end := deadline(wait)
	for {
		if len(r.replies) > 0 {
			f := r.replies[0]
			r.replies = r.replies[1:]
			if strings.IndexByte(kinds, f.kind) >= 0 {
				if len(f.payload) == 0 {
					return f, errors.New("respuesta vacía del MSX")
				}
				return f, nil
			}
			continue
		}
		if r.sock == nil {
			return frame{}, errors.New("el MSX remoto se ha desconectado")
		}
		if time.Now().After(end) {
			return frame{}, errNoAnswer
		}
		r.wait()
	}
}

// putFile writes data to the MSX disk as name83. progress(done, total) false = cancel.
func (r *Remote) putFile(data []byte, name83 string, overwrite bool, progress func(int, int) bool) error {
	r.xfer.Lock()
	defer r.xfer.Unlock()
	r.mu.Lock()
	defer r.mu.Unlock()
	if !r.connectedLocked() {
		return errNotConnected
	}
	r.replies = nil
	flag := byte('-')
	if overwrite {
		flag = 'O'
	}
	if err := r.send('F', append(append([]byte{flag}, name83...), 0)); err != nil {
		return err
	}
	f, err := r.reply("f", 20)
	if err != nil {
		return err
	}
	switch f.payload[0] {
	case 0:
	case 4:
		return errRemoteInDOS
	case 1:
		return existsError{name83}
	default:
		return errors.New("error de disco en el MSX al crear el archivo")
	}
	for off := 0; off < len(data); off += remoteChunk {
		end := min(off+remoteChunk, len(data))
		if err := r.send('D', data[off:end]); err != nil {
			return err
		}
		f, err := r.reply("d", 20)
		if err != nil {
			return err
		}
		if f.payload[0] != 0 {
			return errors.New("error de disco en el MSX al escribir")
		}
		if progress != nil {
			r.mu.Unlock() // progress takes the state lock
			goOn := progress(end, len(data))
			r.mu.Lock()
			if !goOn {
				r.send('C', nil)
				r.reply("e", 20)
				return errCancelled
			}
		}
	}
	if err := r.send('E', nil); err != nil {
		return err
	}
	f, err = r.reply("e", 20)
	if err != nil {
		return err
	}
	if f.payload[0] != 0 {
		return errors.New("error de disco en el MSX al cerrar el archivo")
	}
	return nil
}

func (r *Remote) getFile(name83 string) ([]byte, error) {
	r.xfer.Lock()
	defer r.xfer.Unlock()
	r.mu.Lock()
	defer r.mu.Unlock()
	if !r.connectedLocked() {
		return nil, errNotConnected
	}
	r.replies = nil
	if err := r.send('U', append([]byte(name83), 0)); err != nil {
		return nil, err
	}
	f, err := r.reply("u", 20)
	if err != nil {
		return nil, err
	}
	if f.payload[0] == 4 {
		return nil, errRemoteInDOS
	}
	if f.payload[0] != 0 || len(f.payload) < 5 {
		return nil, fmt.Errorf("%s no existe en el MSX", name83)
	}
	size := int(binary.LittleEndian.Uint32(f.payload[1:5]))
	var data []byte
	for {
		f, err = r.reply("DZ", 20)
		if f.kind == 'D' && err != nil { // an empty data frame is fine
			err = nil
		}
		if err != nil {
			return nil, err
		}
		if f.kind == 'Z' {
			break
		}
		data = append(data, f.payload...)
	}
	if f.payload[0] != 0 || len(data) != size {
		return nil, fmt.Errorf("lectura incompleta en el MSX (%d de %d bytes)", len(data), size)
	}
	return data, nil
}

// remoteDeliver hands queued files to MSXR when the MSX is in BASIC with the agent loaded.
func remoteDeliver(st *State, stop <-chan struct{}) {
	sleep := func(d time.Duration) bool {
		select {
		case <-stop:
			return false
		case <-time.After(d):
			return true
		}
	}
	for sleep(500 * time.Millisecond) {
		r := st.remote
		if !r.connected() {
			continue
		}
		st.mu.Lock()
		var it *Item
		if len(st.queue) > 0 && st.queue[0].Status == "queued" {
			it = st.queue[0]
			it.Status = "sending"
			st.log("remoto: start", it.Name, it.Size)
		}
		var data []byte
		if it != nil {
			data = it.Data
		}
		st.mu.Unlock()
		if it == nil {
			continue
		}
		st.touch()
		progress := func(done, total int) bool {
			st.mu.Lock()
			it.Done = done
			ok := st.inQueue(it)
			st.mu.Unlock()
			st.touch()
			return ok
		}
		err := r.putFile(data, it.Name, it.Overwrite, progress)
		result := "ok"
		switch {
		case err == nil:
		case errors.As(err, new(existsError)):
			result = "exist"
		case errors.Is(err, errCancelled):
			continue
		case errors.Is(err, errRemoteInDOS): // it waits in the queue until the MSX is back in BASIC
			st.mu.Lock()
			if st.inQueue(it) {
				it.Status = "queued"
			}
			st.mu.Unlock()
			st.touch()
			sleep(5 * time.Second)
			continue
		default: // network or disk: the file goes back to the queue
			st.log("remoto:", err)
			st.mu.Lock()
			if st.inQueue(it) {
				it.Status = "queued"
				it.Retries++
				if it.Retries > 3 {
					st.finish(it, "err")
					notify("Fallo al enviar al MSX", fmt.Sprintf("%s (%v)", it.Name, err), true)
				}
			}
			st.mu.Unlock()
			continue
		}
		st.mu.Lock()
		if st.inQueue(it) {
			if result == "ok" {
				it.Done = it.Size
				st.finish(it, "ok")
				notify("Enviado al MSX", fmt.Sprintf("%s (%s)", it.Name, human(it.Size)), false)
			} else {
				st.finish(it, "exist")
				notify("Ya existe en el MSX", it.Name+": reenvía con sobrescribir", true)
			}
		}
		st.mu.Unlock()
	}
}
