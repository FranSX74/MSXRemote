package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"runtime"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"golang.org/x/term"
)

const typeHelp = "el MSX no ha tecleado todo todavía (¿está ejecutando algo?)"

func cmdRemote(a args) {
	if len(a.pos) == 0 {
		die("remote screen|type|paste|console|info|put|get|run")
	}
	op, text := a.pos[0], a.pos[1:]
	switch op {
	case "screen":
		res := call(Request{Cmd: "remote", Op: "screen"})
		if a.has("--json") {
			data, _ := json.Marshal(res["screen"])
			fmt.Println(string(data))
			return
		}
		sc := res["screen"].(map[string]any)
		ls := toStrings(sc["lines"])
		if len(ls) == 0 {
			fmt.Printf("(SCREEN %v: no es un modo de texto)\n", sc["mode"])
		}
		for len(ls) > 0 && ls[len(ls)-1] == "" {
			ls = ls[:len(ls)-1]
		}
		fmt.Println(strings.Join(ls, "\n"))
	case "type":
		t := strings.Join(text, " ")
		if !a.has("--raw") {
			t = unescape(t)
		}
		keys := toMSXKeys(strings.ReplaceAll(t, "\r\n", "\r"))
		slow := a.float("--slow", 0)
		wait := a.float("--wait", 30)
		pieces := [][]byte{keys}
		if slow > 0 {
			pieces = nil
			for _, k := range keys {
				pieces = append(pieces, []byte{k})
			}
		}
		for _, p := range pieces {
			res := call(Request{Cmd: "remote", Op: "type", Text: latin1(p), Wait: &wait})
			if b, _ := res["typed"].(bool); !b {
				die(typeHelp)
			}
			if slow > 0 {
				d := slow
				if p[0] == '\r' {
					d *= 6
				}
				time.Sleep(time.Duration(d * float64(time.Second)))
			}
		}
	case "paste":
		cmdRemotePaste(text)
	case "console":
		cmdRemoteConsole(a.float("--interval", 2))
	case "info":
		data, _ := json.Marshal(call(Request{Cmd: "remote", Op: "info"})["remote"])
		fmt.Println(string(data))
	case "put":
		if len(text) == 0 {
			die("remote put ARCHIVO [NOMBRE.EXT]")
		}
		req := Request{Cmd: "remote", Op: "put", Path: absPath(text[0]), Overwrite: a.has("--overwrite")}
		if len(text) > 1 {
			req.Name = &text[1]
		}
		res := call(req)
		fmt.Printf("%v: %v bytes\n", res["name"], res["size"])
	case "get":
		if len(text) == 0 {
			die("remote get NOMBRE.EXT [DESTINO]")
		}
		dest := strings.ToLower(text[0])
		if len(text) > 1 {
			dest = text[1]
		}
		dest = absPath(dest)
		res := call(Request{Cmd: "remote", Op: "get", Name: &text[0], Dest: dest})
		fmt.Printf("%s: %v bytes\n", dest, res["size"])
	case "run":
		// send an ASCII BASIC program, LOAD and RUN it, show the screen when it is back at Ok
		if len(text) == 0 {
			die("remote run PROGRAMA.BAS")
		}
		name := must83(baseName(text[0]))
		call(Request{Cmd: "remote", Op: "put", Path: absPath(text[0]), Name: &name, Overwrite: true})
		w := 30.0
		call(Request{Cmd: "remote", Op: "type", Text: `LOAD"` + name + "\"\rRUN\r", Wait: &w})
		end := time.Now().Add(time.Duration(a.float("--wait", 30) * float64(time.Second)))
		for {
			res, err := callRaw(Request{Cmd: "remote", Op: "screen"})
			if err == nil {
				if b, _ := res["ok"].(bool); b {
					sc := res["screen"].(map[string]any)
					fmt.Println(strings.TrimRight(strings.Join(toStrings(sc["lines"]), "\n"), " \t\r\n"))
					return
				}
			}
			if time.Now().After(end) {
				die("el programa sigue en marcha (o espera algo que no es una tecla)")
			}
			if err != nil {
				time.Sleep(500 * time.Millisecond)
			}
		}
	default:
		die("operación remota desconocida: " + op)
	}
}

func toStrings(v any) []string {
	l, _ := v.([]any)
	out := make([]string, 0, len(l))
	for _, x := range l {
		s, _ := x.(string)
		out = append(out, s)
	}
	return out
}

// unescape reads \n \r \t \\ \xHH \uXXXX and the like, as Python's unicode_escape.
func unescape(s string) string {
	var b strings.Builder
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c != '\\' || i+1 >= len(s) {
			b.WriteByte(c)
			continue
		}
		i++
		switch e := s[i]; e {
		case 'n':
			b.WriteByte('\n')
		case 'r':
			b.WriteByte('\r')
		case 't':
			b.WriteByte('\t')
		case 'a':
			b.WriteByte('\a')
		case 'b':
			b.WriteByte('\b')
		case 'f':
			b.WriteByte('\f')
		case 'v':
			b.WriteByte('\v')
		case '\\', '\'', '"':
			b.WriteByte(e)
		case 'x', 'u', 'U':
			n := map[byte]int{'x': 2, 'u': 4, 'U': 8}[e]
			if i+1+n <= len(s) {
				if v, err := strconv.ParseUint(s[i+1:i+1+n], 16, 32); err == nil {
					b.WriteRune(rune(v))
					i += n
					continue
				}
			}
			b.WriteByte('\\')
			b.WriteByte(e)
		default:
			b.WriteByte('\\')
			b.WriteByte(e)
		}
	}
	return b.String()
}

func typeBytes(data []byte, wait float64) bool {
	res := call(Request{Cmd: "remote", Op: "type", Text: latin1(data), Wait: &wait})
	b, _ := res["typed"].(bool)
	return b
}

func clipboard() (string, error) {
	if runtime.GOOS == "windows" {
		if t, ok := nativeClipboard(); ok {
			return t, nil
		}
		return "", fmt.Errorf("el portapapeles no tiene texto")
	}
	var c *exec.Cmd
	switch runtime.GOOS {
	case "darwin":
		c = exec.Command("pbpaste")
	default:
		c = exec.Command("wl-paste", "--no-newline", "--type", "text/plain")
		if os.Getenv("WAYLAND_DISPLAY") == "" {
			if _, err := exec.LookPath("xclip"); err == nil {
				c = exec.Command("xclip", "-selection", "clipboard", "-o")
			}
		}
	}
	out, err := c.Output()
	return string(out), err
}

// pasteKeys turns pasted text into MSX keys: one Enter per line, trailing
// blanks and empty lines at the end dropped. It also gives the number of
// lines and the lines (up to 10) longer than BASIC takes.
func pasteKeys(t string) ([]byte, int, []int) {
	var ls []string
	for _, l := range strings.Split(strings.ReplaceAll(t, "\r\n", "\n"), "\n") {
		ls = append(ls, strings.TrimRight(l, " \t\r"))
	}
	for len(ls) > 0 && ls[len(ls)-1] == "" {
		ls = ls[:len(ls)-1]
	}
	if len(ls) == 0 {
		return nil, 0, nil
	}
	var long []int
	for i, l := range ls {
		if utf8.RuneCountInString(l) > 255 && len(long) < 10 {
			long = append(long, i+1)
		}
	}
	return toMSXKeys(strings.Join(ls, "\n") + "\n"), len(ls), long
}

func cmdRemotePaste(text []string) {
	var t string
	switch {
	case len(text) == 1 && text[0] == "-":
		b, _ := io.ReadAll(os.Stdin)
		t = string(b)
	case len(text) > 0:
		t = strings.Join(text, " ")
	default:
		var err error
		if t, err = clipboard(); err != nil {
			die("el portapapeles está vacío o no tiene texto")
		}
	}
	data, n, long := pasteKeys(t)
	if n == 0 {
		die("no hay nada que teclear")
	}
	if len(long) > 0 {
		fmt.Fprintf(os.Stderr, "aviso: líneas de más de 255 caracteres (BASIC las corta): %v\n", long)
	}
	if !typeBytes(data, max(30, float64(len(data))/20)) {
		die(typeHelp)
	}
	fmt.Printf("%d líneas, %d teclas\n", n, len(data))
}

// ---------------------------------------------------------------- console

// Terminal keys to MSX key codes.
var consoleKeys = map[string]string{
	"\x1b[A": "\x1e", "\x1b[B": "\x1f", "\x1b[C": "\x1c", "\x1b[D": "\x1d",
	"\x1bOA": "\x1e", "\x1bOB": "\x1f", "\x1bOC": "\x1c", "\x1bOD": "\x1d",
	"\x1b[H": "\x0b", "\x1b[1~": "\x0b", "\x1bOH": "\x0b", // HOME
	"\x1b[2~": "\x12", "\x1b[3~": "\x7f", // INS, DEL
	"\x1bOP": "color ", "\x1bOQ": "auto ", "\x1bOR": "goto ", // F1-F5 as
	"\x1bOS": "list \r", "\x1b[15~": "run\r", // in BASIC
	"\x7f": "\x08", "\n": "\r",
}

var consoleQuit = [][]byte{{0x11}, {0x1d}, []byte("\x1b[21~")} // Ctrl+Q, Ctrl+], F10

// consoleKeysOf splits what the terminal sent into MSX key codes.
func consoleKeysOf(raw []byte) []byte {
	var out []byte
	for i := 0; i < len(raw); {
		if raw[i] == 0x1b && i+1 < len(raw) {
			j := i + 2
			if raw[i+1] == '[' || raw[i+1] == 'O' {
				for j < len(raw) && !(raw[j] >= 0x40 && raw[j] <= 0x7e) {
					j++
				}
				j++
			}
			j = min(j, len(raw))
			seq := string(raw[i:j])
			if k, ok := consoleKeys[seq]; ok {
				out = append(out, k...)
			} else if len(seq) <= 2 {
				out = append(out, 0x1b)
			}
			i = j
			continue
		}
		if k, ok := consoleKeys[string(raw[i:i+1])]; ok {
			out = append(out, k...)
			i++
			continue
		}
		if raw[i] < 0x80 {
			out = append(out, raw[i])
			i++
			continue
		}
		n := 2 // one UTF-8 character
		if raw[i] >= 0xf0 {
			n = 4
		} else if raw[i] >= 0xe0 {
			n = 3
		}
		n = min(n, len(raw)-i)
		out = append(out, toMSXKeys(strings.ToValidUTF8(string(raw[i:i+n]), "�"))...)
		i += n
	}
	return out
}

// splitUTF8Tail keeps apart an incomplete UTF-8 character at the end of b.
func splitUTF8Tail(b []byte) ([]byte, []byte) {
	for i := len(b) - 1; i >= 0 && i >= len(b)-3; i-- {
		if b[i] < 0x80 {
			break
		}
		if b[i] >= 0xc0 { // lead byte
			if !utf8.FullRune(b[i:]) {
				return b[:i], append([]byte(nil), b[i:]...)
			}
			break
		}
	}
	return b, nil
}

func padRight(s string, w int) string {
	r := []rune(s)
	if len(r) > w {
		return string(r[:w])
	}
	return s + strings.Repeat(" ", w-len(r))
}

// cmdRemoteConsole shows the MSX screen in this terminal; keys go to the MSX.
// The screen is asked for sparingly: the ESP is slow. Fast after a key, slow when idle.
func cmdRemoteConsole(interval float64) {
	fd := int(os.Stdin.Fd())
	if !term.IsTerminal(fd) {
		die("remote console necesita un terminal")
	}
	const fast, fastFor = 0.5, 3.0
	idle := max(0.5, interval)
	var mu sync.Mutex
	var lastKey time.Time
	var shown map[string]any
	shownJSON, curMsg := "", ""
	wake := make(chan struct{}, 1)
	quit := make(chan struct{})
	out := os.Stdout

	draw := func(sc map[string]any, msg string) {
		ls := []string{}
		rows, width := 24, 40
		if sc != nil {
			ls = toStrings(sc["lines"])
			if v, ok := sc["rows"].(float64); ok {
				rows = int(v)
			}
			if v, ok := sc["width"].(float64); ok {
				width = max(40, int(v))
			}
		}
		for len(ls) < rows {
			ls = append(ls, "")
		}
		var buf bytes.Buffer
		buf.WriteString("\x1b[H")
		for _, l := range ls[:rows] {
			buf.WriteString(padRight(l, width) + "\x1b[K\r\n")
		}
		buf.WriteString("\x1b[7m" + padRight(msg, width) + "\x1b[0m\x1b[K\x1b[J")
		out.Write(buf.Bytes())
	}
	status := func(text string) {
		mu.Lock()
		defer mu.Unlock()
		curMsg = text
		draw(shown, text)
	}

	go func() { // poller
		for {
			select {
			case <-quit:
				return
			default:
			}
			res, err := callRaw(Request{Cmd: "remote", Op: "screen"})
			every := idle
			if err != nil {
				res = map[string]any{"ok": false, "error": "el servicio no está en marcha"}
			}
			if b, _ := res["ok"].(bool); b {
				sc, _ := res["screen"].(map[string]any)
				mu.Lock()
				if time.Since(lastKey).Seconds() < fastFor {
					every = fast
				}
				msg := fmt.Sprintf(" MSXR · Ctrl+Q sale · cada %g s", every)
				if len(toStrings(sc["lines"])) == 0 {
					msg = fmt.Sprintf(" SCREEN %v: no es un modo de texto ·", sc["mode"]) + msg
				}
				j, _ := json.Marshal(sc)
				if string(j) != shownJSON || msg != curMsg {
					shown, shownJSON, curMsg = sc, string(j), msg
					draw(sc, msg)
				}
				mu.Unlock()
			} else {
				e, _ := res["error"].(string)
				status(" " + e + " · Ctrl+Q sale")
			}
			select {
			case <-quit:
				return
			case <-wake:
			case <-time.After(time.Duration(every * float64(time.Second))):
			}
		}
	}()

	saved, err := term.MakeRaw(fd)
	if err != nil {
		die(err.Error())
	}
	restoreVT := enableVT()
	out.WriteString("\x1b[?1049h\x1b[?25l\x1b[2J")
	defer func() {
		close(quit)
		term.Restore(fd, saved)
		out.WriteString("\x1b[?25h\x1b[?1049l")
		restoreVT()
	}()
	buf := make([]byte, 256)
	var pending []byte // a UTF-8 character cut between two reads
	for {
		n, err := os.Stdin.Read(buf)
		if err != nil || n == 0 {
			return
		}
		raw := append(pending, buf[:n]...)
		raw, pending = splitUTF8Tail(raw)
		for _, q := range consoleQuit {
			if bytes.Contains(raw, q) {
				return
			}
		}
		keys := consoleKeysOf(raw)
		if len(keys) == 0 {
			continue
		}
		w := 0.3
		res, err := callRaw(Request{Cmd: "remote", Op: "type", Text: latin1(keys), Wait: &w})
		if err != nil {
			status(" el servicio no está en marcha · Ctrl+Q sale")
		} else if b, _ := res["ok"].(bool); !b {
			e, _ := res["error"].(string)
			status(" " + e + " · Ctrl+Q sale")
		}
		mu.Lock()
		lastKey = time.Now()
		mu.Unlock()
		select {
		case wake <- struct{}{}:
		default:
		}
	}
}
