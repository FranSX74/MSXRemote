package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"unicode"

	"golang.org/x/text/encoding/charmap"
	"golang.org/x/text/unicode/norm"
)

const (
	Version      = "0.4.0"
	DefaultPort  = 8090
	AnnouncePort = 8091
	MaxFile      = 32 * 1024 * 1024
	MaxChunk     = 8192
	SeenTimeout  = 20.0
	History      = 20
	APCon        = "msxdrop-ap"
	UpStale      = 300.0 // an upload with no news for this long is dropped
	MaxUpload    = 256 * 1024 * 1024
)

var (
	Runtime    = filepath.Join(runtimeBase(), "msxdrop")
	StateFile  = filepath.Join(Runtime, "state.json")
	SockFile   = filepath.Join(Runtime, "control.sock")
	ConfigFile = filepath.Join(envOr("XDG_CONFIG_HOME", filepath.Join(home(), ".config")), "msxdrop", "config.json")
)

func home() string {
	h, err := os.UserHomeDir()
	if err != nil {
		return "."
	}
	return h
}

func envOr(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}

func runtimeBase() string {
	if d := os.Getenv("XDG_RUNTIME_DIR"); d != "" {
		return d
	}
	user := envOr("USER", envOr("USERNAME", "user"))
	return filepath.Join(os.TempDir(), "msxdrop-"+user)
}

// expandUser turns ~ and ~/x into the home folder, like os.path.expanduser.
func expandUser(p string) string {
	if p == "~" {
		return home()
	}
	if strings.HasPrefix(p, "~/") || strings.HasPrefix(p, `~\`) {
		return filepath.Join(home(), p[2:])
	}
	return p
}

func absPath(p string) string {
	a, err := filepath.Abs(expandUser(p))
	if err != nil {
		return p
	}
	return a
}

// ---------------------------------------------------------------- config

type APConfig struct {
	Ifname  string `json:"ifname"`
	SSID    string `json:"ssid"`
	PSK     string `json:"psk"`
	Channel int    `json:"channel"`
}

type Config struct {
	Port     int      `json:"port"`
	Announce bool     `json:"announce"`
	Inbox    string   `json:"inbox"` // where files from MSXSEND go; empty = Downloads/MSX
	AP       APConfig `json:"ap"`
}

func loadConfig() Config {
	cfg := Config{Port: DefaultPort, Announce: true,
		AP: APConfig{SSID: "MSXDROP", PSK: "msxdrop1", Channel: 6}}
	data, err := os.ReadFile(ConfigFile)
	if err == nil {
		// the defaults stay for every key the file leaves out
		if err := json.Unmarshal(data, &cfg); err != nil {
			fmt.Fprintf(os.Stderr, "msxdrop: %s: %v\n", ConfigFile, err)
		}
	}
	return cfg
}

func saveConfig(cfg Config) error {
	if err := os.MkdirAll(filepath.Dir(ConfigFile), 0o755); err != nil {
		return err
	}
	data, _ := json.MarshalIndent(cfg, "", "  ")
	return os.WriteFile(ConfigFile, append(data, '\n'), 0o644)
}

// ---------------------------------------------------------------- CRC

var crcTable [256]uint16

func init() {
	for i := range crcTable {
		c := uint16(i) << 8
		for range 8 {
			if c&0x8000 != 0 {
				c = c<<1 ^ 0x1021
			} else {
				c <<= 1
			}
		}
		crcTable[i] = c
	}
}

// crc16 is CRC-16/CCITT-FALSE (poly 0x1021, init 0xFFFF).
func crc16(data []byte) uint16 {
	crc := uint16(0xFFFF)
	for _, b := range data {
		crc = crc<<8 ^ crcTable[byte(crc>>8)^b]
	}
	return crc
}

// ---------------------------------------------------------------- names

const fatOK = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!#$%&'()-@^_`{}~"

// stripAccents decomposes s (NFKD) and drops the combining marks.
func stripAccents(s string) string {
	var b strings.Builder
	for _, r := range norm.NFKD.String(s) {
		if !unicode.Is(unicode.Mn, r) {
			b.WriteRune(r)
		}
	}
	return b.String()
}

func fatPart(s string, n int) (string, bool) {
	s = strings.ToUpper(stripAccents(s))
	var out strings.Builder
	for _, c := range s {
		if c == ' ' || c == '.' {
			continue
		}
		if c < 128 && strings.ContainsRune(fatOK, c) {
			out.WriteRune(c)
		} else {
			out.WriteByte('_')
		}
	}
	o := out.String()
	plain := strings.NewReplacer(" ", "", ".", "").Replace(s)
	lossy := len(o) > n || o != plain
	if len(o) > n {
		o = o[:n]
	}
	return o, lossy
}

// to83 returns an 8.3 name for filename that is not in taken.
func to83(filename string, taken map[string]bool) (string, error) {
	stem, ext := filename, ""
	if i := strings.LastIndex(filename, "."); i > 0 {
		stem, ext = filename[:i], filename[i+1:]
	}
	base, lossy := fatPart(stem, 8)
	ext, _ = fatPart(ext, 3)
	if base == "" {
		base = "FILE"
	}
	dotExt := ""
	if ext != "" {
		dotExt = "." + ext
	}
	name := base + dotExt
	if !lossy && !taken[name] {
		return name, nil
	}
	for n := 1; n < 10000; n++ {
		tag := fmt.Sprintf("~%d", n)
		b := base
		if len(b) > 8-len(tag) {
			b = b[:8-len(tag)]
		}
		if cand := b + tag + dotExt; !taken[cand] {
			return cand, nil
		}
	}
	return "", errors.New("no free 8.3 name")
}

func must83(filename string) string {
	n, err := to83(filename, nil)
	if err != nil {
		return "ARCHIVO"
	}
	return n
}

const safeName = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-!#$%&'()@^{}~"

// baseName is os.path.basename: what follows the last slash (may be empty).
func baseName(p string) string {
	p = strings.ReplaceAll(p, `\`, "/")
	return p[strings.LastIndex(p, "/")+1:]
}

func safeMSXName(name string) string {
	name = strings.Trim(baseName(name), ". ")
	var b strings.Builder
	for _, c := range name {
		if c < 128 && strings.ContainsRune(safeName, c) {
			b.WriteRune(c)
		} else {
			b.WriteByte('_')
		}
	}
	if b.Len() == 0 {
		return "MSX.BIN"
	}
	return b.String()
}

// freeName is name, or NAME(1).EXT, NAME(2).EXT... if it is taken in folder.
func freeName(folder, name string) string {
	ext := filepath.Ext(name)
	stem := strings.TrimSuffix(name, ext)
	for n := 0; ; n++ {
		cand := name
		if n > 0 {
			cand = fmt.Sprintf("%s(%d)%s", stem, n, ext)
		}
		if _, err := os.Lstat(filepath.Join(folder, cand)); errors.Is(err, os.ErrNotExist) {
			return cand
		}
	}
}

// ---------------------------------------------------------------- MSX text

// toMSXKeys turns text into bytes for the MSX keyboard buffer. The MSX
// international charset matches CP437 in 80h-AFh (accents, ñ, ¿, ¡); anything
// else loses its accent.
func toMSXKeys(text string) []byte {
	text = strings.ReplaceAll(text, "\r\n", "\n")
	text = strings.ReplaceAll(text, "\n", "\r")
	out := make([]byte, 0, len(text))
	for _, c := range text {
		if c < 128 {
			out = append(out, byte(c))
			continue
		}
		if b, ok := charmap.CodePage437.EncodeRune(c); ok && b >= 0x80 && b <= 0xAF {
			out = append(out, b)
			continue
		}
		n := len(out)
		for _, p := range stripAccents(string(c)) {
			if p < 128 {
				out = append(out, byte(p))
			}
		}
		if len(out) == n {
			out = append(out, '?')
		}
	}
	return out
}

var msxChars = map[byte]rune{0x17: '─', 0x16: '│', 0x18: '┌', 0x19: '┐', 0x1A: '└', 0x1B: '┘', 0x15: '┼', 0xFF: '█'}

// msxText shows screen bytes as text: ASCII as is, the rest as a neutral mark.
func msxText(b []byte) string {
	var s strings.Builder
	for _, c := range b {
		switch {
		case c >= 32 && c < 127:
			s.WriteByte(c)
		case c >= 0x80 && c <= 0xAF:
			s.WriteRune(charmap.CodePage437.DecodeByte(c))
		default:
			if r, ok := msxChars[c]; ok {
				s.WriteRune(r)
			} else {
				s.WriteRune('·')
			}
		}
	}
	return s.String()
}

// latin1 carries raw bytes in a JSON string (one rune per byte), as the
// Python version did with latin-1.
func latin1(b []byte) string {
	r := make([]rune, len(b))
	for i, c := range b {
		r[i] = rune(c)
	}
	return string(r)
}

func fromLatin1(s string) []byte {
	out := make([]byte, 0, len(s))
	for _, r := range s {
		if r > 255 {
			r = '?'
		}
		out = append(out, byte(r))
	}
	return out
}

// ---------------------------------------------------------------- desktop

// trayNotify, when set, shows notifications from the tray icon.
var trayNotify func(title, body string)

func notify(title, body string, critical bool) {
	if trayNotify != nil {
		trayNotify(title, body)
		return
	}
	switch runtime.GOOS {
	case "windows":
		return
	case "darwin":
		script := fmt.Sprintf("display notification %q with title %q", body, title)
		start("osascript", "-e", script)
		return
	}
	for _, cmd := range [][]string{{"omarchy-notification-send", "-g", "󰇚"}, {"notify-send", "-a", "msxdrop"}} {
		if _, err := exec.LookPath(cmd[0]); err == nil {
			args := cmd[1:]
			if critical {
				args = append(args, "-u", "critical")
			}
			start(cmd[0], append(args, title, body)...)
			return
		}
	}
}

// start runs a program in the background and forgets it.
func start(name string, args ...string) {
	c := exec.Command(name, args...)
	detach(c)
	if c.Start() == nil {
		go c.Wait()
	}
}

func human(n int) string {
	switch {
	case n < 1024:
		return fmt.Sprintf("%d B", n)
	case n < 1048576:
		return fmt.Sprintf("%.1f KB", float64(n)/1024)
	}
	return fmt.Sprintf("%.1f MB", float64(n)/1048576)
}

func defaultInbox() string {
	d := ""
	if runtime.GOOS != "windows" && runtime.GOOS != "darwin" {
		if out, err := exec.Command("xdg-user-dir", "DOWNLOAD").Output(); err == nil {
			d = strings.TrimSpace(string(out))
		}
	}
	if d == "" || d == home() {
		d = filepath.Join(home(), "Downloads")
	}
	return filepath.Join(d, "MSX")
}

func inboxDir(cfg Config) string {
	if cfg.Inbox != "" {
		return absPath(cfg.Inbox)
	}
	return defaultInbox()
}

func openFolder(path string) {
	os.MkdirAll(path, 0o755)
	openThing(path)
}

func openThing(target string) {
	switch runtime.GOOS {
	case "windows":
		start("rundll32", "url.dll,FileProtocolHandler", target)
	case "darwin":
		start("open", target)
	default:
		start("xdg-open", target)
	}
}

func nmcli(args ...string) (string, string, error) {
	c := exec.Command("nmcli", args...)
	var out, errb strings.Builder
	c.Stdout, c.Stderr = &out, &errb
	err := c.Run()
	return out.String(), errb.String(), err
}
