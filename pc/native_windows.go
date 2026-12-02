//go:build windows

package main

// Windows dialogs, clipboard, message box, start at login and UI language,
// through the Win32 API (no PowerShell: it would flash a console window).

import (
	"os"
	"path/filepath"
	"runtime"
	"syscall"
	"unsafe"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

var (
	comdlg32  = windows.NewLazySystemDLL("comdlg32.dll")
	shell32   = windows.NewLazySystemDLL("shell32.dll")
	user32    = windows.NewLazySystemDLL("user32.dll")
	kernel32  = windows.NewLazySystemDLL("kernel32.dll")
	ole32     = windows.NewLazySystemDLL("ole32.dll")
	pGetOpen  = comdlg32.NewProc("GetOpenFileNameW")
	pBrowse   = shell32.NewProc("SHBrowseForFolderW")
	pPathFrom = shell32.NewProc("SHGetPathFromIDListW")
	pMsgBox   = user32.NewProc("MessageBoxW")
	pSendMsg  = user32.NewProc("SendMessageW")
	pOpenCB   = user32.NewProc("OpenClipboard")
	pCloseCB  = user32.NewProc("CloseClipboard")
	pGetCB    = user32.NewProc("GetClipboardData")
	pGLock    = kernel32.NewProc("GlobalLock")
	pGUnlock  = kernel32.NewProc("GlobalUnlock")
	pUILang   = kernel32.NewProc("GetUserDefaultUILanguage")
	pCoInit   = ole32.NewProc("CoInitializeEx")
	pCoUninit = ole32.NewProc("CoUninitialize")
	pTaskFree = ole32.NewProc("CoTaskMemFree")
)

type openFileName struct {
	structSize    uint32
	owner         uintptr
	instance      uintptr
	filter        *uint16
	customFilter  *uint16
	maxCustFilter uint32
	filterIndex   uint32
	file          *uint16
	maxFile       uint32
	fileTitle     *uint16
	maxFileTitle  uint32
	initialDir    *uint16
	title         *uint16
	flags         uint32
	fileOffset    uint16
	fileExtension uint16
	defExt        *uint16
	custData      uintptr
	hook          uintptr
	templateName  *uint16
	reserved      uintptr
	reservedFlags uint32
	flagsEx       uint32
}

// withCOM runs f on one locked thread with COM set up (the dialogs need it).
func withCOM(f func()) {
	done := make(chan struct{})
	go func() {
		runtime.LockOSThread()
		defer runtime.UnlockOSThread()
		pCoInit.Call(0, 2) // COINIT_APARTMENTTHREADED
		defer pCoUninit.Call()
		f()
		close(done)
	}()
	<-done
}

func utf16Ptr(s string) *uint16 {
	if s == "" {
		return nil
	}
	p, _ := windows.UTF16PtrFromString(s)
	return p
}

// nativePickFiles shows the Open dialog; several files can be chosen.
func nativePickFiles(title, dir string) []string {
	var files []string
	withCOM(func() {
		buf := make([]uint16, 64*1024)
		ofn := openFileName{
			file: &buf[0], maxFile: uint32(len(buf)),
			title: utf16Ptr(title), initialDir: utf16Ptr(dir),
			// OFN_EXPLORER | OFN_ALLOWMULTISELECT | OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR
			flags: 0x80000 | 0x200 | 0x1000 | 0x800 | 0x8,
		}
		ofn.structSize = uint32(unsafe.Sizeof(ofn))
		if r, _, _ := pGetOpen.Call(uintptr(unsafe.Pointer(&ofn))); r == 0 {
			return
		}
		// one file: its full path; several: the folder, then the names; all end in NUL, then NUL
		var parts []string
		start := 0
		for i, c := range buf {
			if c == 0 {
				if i == start {
					break
				}
				parts = append(parts, windows.UTF16ToString(buf[start:i]))
				start = i + 1
			}
		}
		if len(parts) == 1 {
			files = parts
		} else if len(parts) > 1 {
			for _, n := range parts[1:] {
				files = append(files, filepath.Join(parts[0], n))
			}
		}
	})
	return files
}

type browseInfo struct {
	owner       uintptr
	root        uintptr
	displayName *uint16
	title       *uint16
	flags       uint32
	callback    uintptr
	lParam      uintptr
	image       int32
}

var browseCallback = syscall.NewCallback(func(hwnd, msg, lParam, data uintptr) uintptr {
	const BFFM_INITIALIZED, BFFM_SETSELECTIONW = 1, 0x400 + 103
	if msg == BFFM_INITIALIZED && data != 0 {
		pSendMsg.Call(hwnd, BFFM_SETSELECTIONW, 1, data)
	}
	return 0
})

// nativePickFolder shows the folder chooser, opened in start.
func nativePickFolder(title, start string) string {
	out := ""
	withCOM(func() {
		name := make([]uint16, windows.MAX_PATH)
		startPtr := utf16Ptr(start)
		bi := browseInfo{displayName: &name[0], title: utf16Ptr(title),
			flags:    0x1 | 0x40 | 0x10, // BIF_RETURNONLYFSDIRS | BIF_NEWDIALOGSTYLE | BIF_EDITBOX
			callback: browseCallback, lParam: uintptr(unsafe.Pointer(startPtr))}
		pidl, _, _ := pBrowse.Call(uintptr(unsafe.Pointer(&bi)))
		runtime.KeepAlive(startPtr)
		if pidl == 0 {
			return
		}
		defer pTaskFree.Call(pidl)
		path := make([]uint16, 32768)
		if r, _, _ := pPathFrom.Call(pidl, uintptr(unsafe.Pointer(&path[0]))); r != 0 {
			out = windows.UTF16ToString(path)
		}
	})
	return out
}

func nativeClipboard() (string, bool) {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	for i := 0; i < 10; i++ {
		if r, _, _ := pOpenCB.Call(0); r != 0 {
			break
		}
		if i == 9 {
			return "", false
		}
		windowsSleep(20)
	}
	defer pCloseCB.Call()
	const CF_UNICODETEXT = 13
	h, _, _ := pGetCB.Call(CF_UNICODETEXT)
	if h == 0 {
		return "", false
	}
	p, _, _ := pGLock.Call(h)
	if p == 0 {
		return "", false
	}
	defer pGUnlock.Call(h)
	ptr := *(*unsafe.Pointer)(unsafe.Pointer(&p)) // memory owned by the clipboard, locked above
	return windows.UTF16PtrToString((*uint16)(ptr)), true
}

func windowsSleep(ms uint32) { windows.SleepEx(ms, false) }

func errorBox(msg string) {
	const MB_OK_ICONERROR = 0x10
	pMsgBox.Call(0, uintptr(unsafe.Pointer(utf16Ptr(msg))), uintptr(unsafe.Pointer(utf16Ptr("MSXRemote"))), MB_OK_ICONERROR)
}

func spanishUI() bool {
	id, _, _ := pUILang.Call()
	return id&0x3ff == 0x0a // LANG_SPANISH
}

const runKey = `Software\Microsoft\Windows\CurrentVersion\Run`

func autostartEnabled() bool {
	k, err := registry.OpenKey(registry.CURRENT_USER, runKey, registry.QUERY_VALUE)
	if err != nil {
		return false
	}
	defer k.Close()
	_, _, err = k.GetStringValue("MSXRemote")
	return err == nil
}

func setAutostart(on bool) error {
	k, _, err := registry.CreateKey(registry.CURRENT_USER, runKey, registry.SET_VALUE)
	if err != nil {
		return err
	}
	defer k.Close()
	if !on {
		if err := k.DeleteValue("MSXRemote"); err != nil && err != registry.ErrNotExist {
			return err
		}
		return nil
	}
	self, err := os.Executable()
	if err != nil {
		return err
	}
	return k.SetStringValue("MSXRemote", `"`+self+`"`)
}
