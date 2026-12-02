//go:build !windows && !linux && !freebsd && !darwin

package main

import (
	"fmt"
	"os"
)

// Windows-only helpers; the other systems use their own tools (see main.go).
func nativePickFiles(title, dir string) []string  { return nil }
func nativePickFolder(title, start string) string { return "" }
func nativeClipboard() (string, bool)             { return "", false }
func errorBox(msg string)                         { fmt.Fprintln(os.Stderr, "msxdrop: "+msg) }
func autostartEnabled() bool                      { return false }
func setAutostart(on bool) error                  { return fmt.Errorf("no disponible en este sistema") }
