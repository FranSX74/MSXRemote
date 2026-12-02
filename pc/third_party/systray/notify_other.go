//go:build !windows

package systray

// Notify is only implemented on Windows (added for MSXRemote).
func Notify(title, message string) error { return nil }
