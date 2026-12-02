//go:build darwin

package main

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
)

func nativePickFiles(title, dir string) []string  { return nil }
func nativePickFolder(title, start string) string { return "" }
func nativeClipboard() (string, bool)             { return "", false }

// errorBox: MSXRemote.app has no terminal, so a dialog too.
func errorBox(msg string) {
	fmt.Fprintln(os.Stderr, "msxdrop: "+msg)
	exec.Command("osascript", "-e", fmt.Sprintf("display alert %q message %q as critical", "MSXRemote", msg)).Run()
}

// Start at login: a LaunchAgent that runs this program (inside MSXRemote.app).
func agentFile() string {
	return filepath.Join(home(), "Library", "LaunchAgents", "io.github.fransx74.msxremote.plist")
}

func autostartEnabled() bool {
	_, err := os.Stat(agentFile())
	return err == nil
}

func setAutostart(on bool) error {
	f := agentFile()
	if !on {
		if err := os.Remove(f); err != nil && !os.IsNotExist(err) {
			return err
		}
		return nil
	}
	self, err := os.Executable()
	if err != nil {
		return err
	}
	if s, err := filepath.EvalSymlinks(self); err == nil {
		self = s
	}
	if err := os.MkdirAll(filepath.Dir(f), 0o755); err != nil {
		return err
	}
	esc := strings.NewReplacer("&", "&amp;", "<", "&lt;", ">", "&gt;").Replace
	return os.WriteFile(f, []byte(`<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>io.github.fransx74.msxremote</string>
	<key>ProgramArguments</key>
	<array>
		<string>`+esc(self)+`</string>
		<string>tray</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>ProcessType</key>
	<string>Interactive</string>
</dict>
</plist>
`), 0o644)
}
