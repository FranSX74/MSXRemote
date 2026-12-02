package main

// fakemsx msxr PORT [WIDTH]: a fake MSXR that keeps a 40x24 text screen
// (WIDTH 32 to 80 columns). Typed keys land on it, so "msxdrop remote
// console" and the web page can be tried on any system.

import (
	"encoding/binary"
	"fmt"
	"io"
	"net"
	"os"
	"strconv"
	"time"
)

func fakeMSXR(port, w int) {
	const h = 24
	scr := make([]byte, w*h)
	for i := range scr {
		scr[i] = ' '
	}
	x, y := 0, 0
	put := func(s string) {
		for i := 0; i < len(s); i++ {
			scr[y*w+x] = s[i]
			x++
		}
	}
	newline := func() {
		x = 0
		if y++; y == h {
			copy(scr, scr[w:])
			for i := w * (h - 1); i < w*h; i++ {
				scr[i] = ' '
			}
			y = h - 1
		}
	}
	put("MSXR falso")
	newline()
	put("Ok")
	newline()
	for {
		conn, err := net.Dial("tcp", fmt.Sprintf("127.0.0.1:%d", port+2))
		if err != nil {
			time.Sleep(300 * time.Millisecond)
			continue
		}
		send := func(k byte, p []byte) {
			b := []byte{k, 0, 0}
			binary.LittleEndian.PutUint16(b[1:], uint16(len(p)))
			conn.Write(append(b, p...))
		}
		send('H', []byte("MSXR falso"))
		go func() {
			for range time.Tick(3 * time.Second) {
				send('H', []byte("MSXR falso"))
			}
		}()
		for {
			hd := make([]byte, 3)
			if _, err := io.ReadFull(conn, hd); err != nil {
				os.Exit(0)
			}
			p := make([]byte, binary.LittleEndian.Uint16(hd[1:]))
			io.ReadFull(conn, p)
			switch hd[0] {
			case 'K':
				for _, c := range p {
					switch {
					case c == '\r':
						newline()
					case c == 0x08 && x > 0:
						x--
						scr[y*w+x] = ' '
					case c == 0x1c && x < w-1:
						x++
					case c == 0x1d && x > 0:
						x--
					case c == 0x1e && y > 0:
						y--
					case c == 0x1f && y < h-1:
						y++
					case c >= 32 && c != 0x7f:
						scr[y*w+x] = c
						if x++; x == w {
							newline()
						}
					}
				}
				send('k', nil)
			case 'S':
				send('S', append([]byte{0, byte(w), h, byte(x), byte(y), byte(w)}, scr...))
			}
		}
	}
}

func init() {
	if (len(os.Args) == 3 || len(os.Args) == 4) && os.Args[1] == "msxr" {
		port, _ := strconv.Atoi(os.Args[2])
		w := 40
		if len(os.Args) == 4 {
			w, _ = strconv.Atoi(os.Args[3])
		}
		fakeMSXR(port, min(80, max(32, w)))
		os.Exit(0)
	}
}
