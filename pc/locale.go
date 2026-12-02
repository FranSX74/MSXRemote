//go:build !windows

package main

import (
	"os"
	"strings"
)

func spanishUI() bool {
	for _, k := range []string{"LC_ALL", "LC_MESSAGES", "LANG"} {
		if v := os.Getenv(k); v != "" {
			return strings.HasPrefix(v, "es")
		}
	}
	return false
}
