package main

import (
	"fmt"
	"testing"
)

// Expected values come from the Python version.
func TestSameAsPython(t *testing.T) {
	eq := func(what, got, want string) {
		t.Helper()
		if got != want {
			t.Errorf("%s: %q, want %q", what, got, want)
		}
	}
	for in, want := range map[string]string{
		"Juego Muy Largo (Español).dsk": "JUEGOM~1.DSK", "a.b.c.rom": "ABC.ROM", ".bashrc": "BASHRC",
		"ñandú.bas": "NANDU.BAS", "GAME.ROM": "GAME.ROM", "x": "X",
		"Árbol de navidad.txt": "ARBOLD~1.TXT", "file.jpeg": "FILE.JPE",
	} {
		got, _ := to83(in, nil)
		eq("to83 "+in, got, want)
	}
	taken := map[string]bool{"GAME.ROM": true}
	got, _ := to83("game.rom", taken)
	eq("to83 taken", got, "GAME~1.ROM")
	for in, want := range map[string]string{"../a b.txt": "a_b.txt", "...": "MSX.BIN", `dir\x?.bin`: "x_.bin", "ñ.txt": "_.txt"} {
		eq("safe "+in, safeMSXName(in), want)
	}
	eq("crc", fmt.Sprintf("%04X", crc16([]byte("123456789"))), "29B1")
	eq("keys", fmt.Sprintf("%x", toMSXKeys("¿Qué tal? ñ €ł\n")), "a85175822074616c3f20a4203f3f0d")
	eq("unescape", unescape(`a\nb\x41ñ\q\\`), "a\nbAñ\\q\\")
	a, b := splitUTF8Tail([]byte("añ\xc3"))
	eq("utf8 tail", fmt.Sprintf("%q %q", a, b), `"añ" "\xc3"`)
	a, b = splitUTF8Tail([]byte("ñ"))
	eq("utf8 whole", fmt.Sprintf("%q %q", a, b), `"ñ" ""`)
	eq("console", fmt.Sprintf("%x", consoleKeysOf([]byte("\x1b[Aab\x7f\x1bOP\x1b\xc3\xb1"))), "1e616208636f6c6f72201b3f")
}
