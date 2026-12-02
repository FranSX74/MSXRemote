package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

func now() float64 { return float64(time.Now().UnixNano()) / 1e9 }

// ---------------------------------------------------------------- queue item

var nextItemID = 1

type Item struct {
	ID        int
	Path      string
	Name      string
	Overwrite bool
	Data      []byte
	Size      int
	Done      int    // highest byte served
	Retries   int    // chunks asked more than once
	Status    string // queued sending ok err exist cancelled
	Added     float64
	Finished  *float64
	served    map[int]bool
}

type ItemJSON struct {
	ID        int      `json:"id"`
	Path      string   `json:"path"`
	Name      string   `json:"name"`
	Size      int      `json:"size"`
	Done      int      `json:"done"`
	Retries   int      `json:"retries"`
	Status    string   `json:"status"`
	Overwrite bool     `json:"overwrite"`
	Added     float64  `json:"added"`
	Finished  *float64 `json:"finished"`
}

// newItem reads the file; the caller holds the state lock (for the id).
func newItem(path, name83 string, overwrite bool) (*Item, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	data := make([]byte, 0, 4096)
	buf := make([]byte, 64*1024)
	for {
		n, err := f.Read(buf)
		data = append(data, buf[:n]...)
		if len(data) > MaxFile {
			return nil, fmt.Errorf("%s: larger than %d bytes", path, MaxFile)
		}
		if err != nil {
			break
		}
	}
	it := &Item{ID: nextItemID, Path: path, Name: name83, Overwrite: overwrite, Data: data,
		Size: len(data), Status: "queued", Added: now(), served: map[int]bool{}}
	nextItemID = nextItemID%0xFFFF + 1
	return it, nil
}

func (i *Item) public() ItemJSON {
	return ItemJSON{ID: i.ID, Path: i.Path, Name: i.Name, Size: i.Size, Done: min(i.Done, i.Size),
		Retries: i.Retries, Status: i.Status, Overwrite: i.Overwrite, Added: i.Added, Finished: i.Finished}
}

// ---------------------------------------------------------------- upload (MSXSEND)

var nextUploadID = 1

type Upload struct {
	ID       int
	Name     string
	Size     int
	Folder   string
	IP       string
	Received int
	Retries  int
	Status   string
	Final    string
	Started  float64
	Last     float64
	Finished *float64
	tmp      string
	fh       *os.File
}

type UploadJSON struct {
	ID       int      `json:"id"`
	Name     string   `json:"name"`
	Size     int      `json:"size"`
	Done     int      `json:"done"`
	Status   string   `json:"status"`
	Retries  int      `json:"retries"`
	Path     *string  `json:"path"`
	Started  float64  `json:"started"`
	Finished *float64 `json:"finished"`
}

// newUpload opens the temporary file; the caller holds the state lock.
func newUpload(name string, size int, folder, ip string) (*Upload, error) {
	id := nextUploadID
	tmp := filepath.Join(folder, fmt.Sprintf(".msxsend-%04X.part", id))
	fh, err := os.Create(tmp)
	if err != nil {
		return nil, err
	}
	nextUploadID = nextUploadID%0xFFFF + 1
	t := now()
	return &Upload{ID: id, Name: name, Size: size, Folder: folder, IP: ip, Status: "receiving",
		Started: t, Last: t, tmp: tmp, fh: fh}, nil
}

func (u *Upload) drop(status string) {
	if u.fh != nil {
		u.fh.Close()
		u.fh = nil
	}
	os.Remove(u.tmp)
	u.Status = status
	t := now()
	u.Finished = &t
}

func (u *Upload) public() UploadJSON {
	j := UploadJSON{ID: u.ID, Name: u.Name, Size: u.Size, Done: u.Received, Status: u.Status,
		Retries: u.Retries, Started: u.Started, Finished: u.Finished}
	if u.Final != "" {
		j.Name = filepath.Base(u.Final)
		f := u.Final
		j.Path = &f
	}
	return j
}

// ---------------------------------------------------------------- state

type APState struct {
	Configured bool    `json:"configured"`
	Active     bool    `json:"active"`
	IP         *string `json:"ip"`
	Error      *string `json:"error"`
}

type State struct {
	mu       sync.Mutex
	cfg      Config
	fault    float64
	verbose  bool
	queue    []*Item
	history  []*Item
	msxIP    *string
	msxName  *string
	msxSeen  float64
	ap       APState
	port     int
	remote   *Remote
	inbox    string
	uploads  map[int]*Upload // in progress
	incoming []*Upload       // recent uploads, newest first
	dirty    chan struct{}
	webSeq   int
}

func NewState(cfg Config, fault float64, verbose bool) *State {
	st := &State{cfg: cfg, fault: fault, verbose: verbose, port: cfg.Port,
		ap:      APState{Configured: cfg.AP.Ifname != ""},
		inbox:   inboxDir(cfg),
		uploads: map[int]*Upload{},
		dirty:   make(chan struct{}, 1)}
	st.remote = NewRemote(st)
	st.write()
	return st
}

func (st *State) log(a ...any) {
	if st.verbose {
		fmt.Fprintln(os.Stderr, append([]any{time.Now().Format("15:04:05")}, a...)...)
	}
}

type MSXJSON struct {
	Connected bool     `json:"connected"`
	IP        *string  `json:"ip"`
	Name      *string  `json:"name"`
	Seen      *float64 `json:"seen"`
}

type Snapshot struct {
	Version   string       `json:"version"`
	Running   bool         `json:"running"`
	PID       int          `json:"pid"`
	Port      int          `json:"port"`
	Addresses []Address    `json:"addresses"`
	AP        APState      `json:"ap"`
	MSX       MSXJSON      `json:"msx"`
	Remote    RemoteJSON   `json:"remote"`
	Queue     []ItemJSON   `json:"queue"`
	History   []ItemJSON   `json:"history"`
	Inbox     string       `json:"inbox"`
	Incoming  []UploadJSON `json:"incoming"`
	Time      float64      `json:"time"`
}

func (st *State) snapshot() Snapshot {
	remote := st.remote.public() // before st.mu: the remote may take st.mu while it holds its own
	addrs := localAddresses()
	st.mu.Lock()
	defer st.mu.Unlock()
	t := now()
	s := Snapshot{Version: Version, Running: true, PID: os.Getpid(), Port: st.port,
		Addresses: addrs, AP: st.ap, Remote: remote, Inbox: st.inbox, Time: t,
		Queue: []ItemJSON{}, History: []ItemJSON{}, Incoming: []UploadJSON{}}
	s.MSX = MSXJSON{Connected: t-st.msxSeen < SeenTimeout, IP: st.msxIP, Name: st.msxName}
	if st.msxSeen != 0 {
		seen := st.msxSeen
		s.MSX.Seen = &seen
	}
	for _, i := range st.queue {
		s.Queue = append(s.Queue, i.public())
	}
	for _, i := range st.history {
		s.History = append(s.History, i.public())
	}
	for n, u := range st.incoming {
		if n >= History {
			break
		}
		s.Incoming = append(s.Incoming, u.public())
	}
	return s
}

func (st *State) write() {
	os.MkdirAll(Runtime, 0o700)
	data, _ := json.Marshal(st.snapshot())
	tmp := StateFile + ".tmp"
	if os.WriteFile(tmp, data, 0o644) == nil {
		os.Rename(tmp, StateFile)
	}
}

func (st *State) touch() {
	select {
	case st.dirty <- struct{}{}:
	default:
	}
}

func (st *State) writerLoop(stop <-chan struct{}) {
	var last *bool
	for {
		select {
		case <-stop:
			return
		case <-st.dirty:
		case <-time.After(time.Second):
		}
		st.dropStale()
		st.mu.Lock()
		conn := now()-st.msxSeen < SeenTimeout
		who := ""
		if st.msxName != nil {
			who = *st.msxName
		} else if st.msxIP != nil {
			who = *st.msxIP
		}
		st.mu.Unlock()
		if last != nil && conn != *last {
			if conn {
				notify("MSX conectado", who, false)
			} else {
				notify("MSX desconectado", who, false)
			}
		}
		last = &conn
		st.write()
	}
}

// ---------------------------------------------------------------- queue operations

func (st *State) add(paths []string, overwrite bool) ([]ItemJSON, error) {
	added := []ItemJSON{}
	st.mu.Lock()
	for _, p := range paths {
		p = absPath(p)
		if fi, err := os.Stat(p); err != nil || !fi.Mode().IsRegular() {
			st.mu.Unlock()
			return nil, fmt.Errorf("no es un archivo: %s", p)
		}
		taken := map[string]bool{}
		for _, i := range st.queue {
			taken[i.Name] = true
		}
		name, err := to83(filepath.Base(p), taken)
		if err == nil {
			var it *Item
			if it, err = newItem(p, name, overwrite); err == nil {
				st.queue = append(st.queue, it)
				added = append(added, it.public())
			}
		}
		if err != nil {
			st.mu.Unlock()
			return nil, err
		}
	}
	st.mu.Unlock()
	st.touch()
	return added, nil
}

// find returns the queued item with this id; the caller holds st.mu.
func (st *State) find(id int) *Item {
	for _, i := range st.queue {
		if i.ID == id {
			return i
		}
	}
	return nil
}

func (st *State) inQueue(it *Item) bool {
	for _, i := range st.queue {
		if i == it {
			return true
		}
	}
	return false
}

// finish moves the item to the history; the caller holds st.mu.
func (st *State) finish(it *Item, status string) {
	it.Status = status
	t := now()
	it.Finished = &t
	it.Data = nil
	for n, i := range st.queue {
		if i == it {
			st.queue = append(st.queue[:n:n], st.queue[n+1:]...)
			break
		}
	}
	st.history = append([]*Item{it}, st.history...)
	if len(st.history) > History {
		st.history = st.history[:History]
	}
	st.touch()
}

func (st *State) cancel(id *int) int {
	st.mu.Lock()
	defer st.mu.Unlock()
	var items []*Item
	for _, i := range st.queue {
		if id == nil || i.ID == *id {
			items = append(items, i)
		}
	}
	for _, i := range items {
		st.finish(i, "cancelled")
	}
	return len(items)
}

func (st *State) resend(id int, overwrite bool) ([]ItemJSON, error) {
	st.mu.Lock()
	path := ""
	for _, h := range st.history {
		if h.ID == id {
			path = h.Path
			break
		}
	}
	st.mu.Unlock()
	if path == "" {
		return nil, errors.New("no está en el historial")
	}
	return st.add([]string{path}, overwrite)
}

func (st *State) clearHistory() {
	st.mu.Lock()
	st.history = nil
	var keep []*Upload
	for _, u := range st.incoming {
		if u.Status == "receiving" {
			keep = append(keep, u)
		}
	}
	st.incoming = keep
	st.mu.Unlock()
	st.touch()
}

// ---------------------------------------------------------------- uploads from MSXSEND

func (st *State) setInbox(folder string) (string, error) {
	folder = absPath(folder)
	if err := os.MkdirAll(folder, 0o755); err != nil {
		return "", err
	}
	st.mu.Lock()
	st.inbox = folder
	cfg := loadConfig()
	cfg.Inbox = folder
	err := saveConfig(cfg)
	st.mu.Unlock()
	st.touch()
	return folder, err
}

func (st *State) dropStale() {
	st.mu.Lock()
	defer st.mu.Unlock()
	t := now()
	for id, u := range st.uploads {
		if t-u.Last > UpStale {
			delete(st.uploads, id)
			u.drop("err")
			notify("Fallo al recibir del MSX", u.Name+": el MSX dejó de enviar", true)
			st.touch()
		}
	}
}

func (st *State) seen(ip string, name string) {
	st.mu.Lock()
	st.msxIP = &ip
	if name != "" {
		st.msxName = &name
	}
	st.msxSeen = now()
	st.mu.Unlock()
	st.touch()
}

// ---------------------------------------------------------------- addresses

type Address struct {
	Dev       string `json:"dev"`
	IP        string `json:"ip"`
	broadcast net.IP
}

var virtualDevs = []string{"docker", "br-", "veth", "virbr", "tun", "tap", "bmsx", "lo", "bridge", "utun", "vboxnet"}

func localAddresses() []Address {
	out := []Address{}
	ifs, err := net.Interfaces()
	if err != nil {
		return out
	}
	for _, ifc := range ifs {
		if ifc.Flags&net.FlagUp == 0 || ifc.Flags&net.FlagLoopback != 0 {
			continue
		}
		virtual := false
		for _, v := range virtualDevs {
			if strings.HasPrefix(ifc.Name, v) {
				virtual = true
			}
		}
		if virtual {
			continue
		}
		addrs, _ := ifc.Addrs()
		for _, a := range addrs {
			n, ok := a.(*net.IPNet)
			if !ok {
				continue
			}
			ip4 := n.IP.To4()
			if ip4 == nil || ip4.IsLoopback() || ip4.IsLinkLocalUnicast() {
				continue
			}
			bc := make(net.IP, 4)
			mask := n.Mask
			if len(mask) == 16 {
				mask = mask[12:]
			}
			for k := range 4 {
				bc[k] = ip4[k] | ^mask[k]
			}
			out = append(out, Address{Dev: ifc.Name, IP: ip4.String(), broadcast: bc})
		}
	}
	return out
}
