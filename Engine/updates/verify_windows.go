package updates

import (
	"encoding/binary"
	"os"
	"path/filepath"
	"runtime"
	"syscall"
	"unsafe"
)

var kernel32 = syscall.NewLazyDLL("kernel32.dll")

func elevated() bool {
	t, err := syscall.OpenCurrentProcessToken()
	if err != nil {
		return true
	}
	defer t.Close()
	var result, n uint32
	err = syscall.GetTokenInformation(t, syscall.TokenElevation, (*byte)(unsafe.Pointer(&result)), 4, &n)
	return err != nil || n != 4 || result != 0
}

func processPath(pid int) string {
	if pid <= 1 || pid > 1<<32-1 {
		return ""
	}
	const queryLimitedInformation = 0x1000
	h, err := syscall.OpenProcess(queryLimitedInformation, false, uint32(pid))
	if err != nil {
		return ""
	}
	defer syscall.CloseHandle(h)
	var buf [32768]uint16
	n := uint32(len(buf))
	ok, _, _ := kernel32.NewProc("QueryFullProcessImageNameW").Call(uintptr(h), 0, uintptr(unsafe.Pointer(&buf[0])), uintptr(unsafe.Pointer(&n)))
	if ok == 0 || n == 0 || n > uint32(len(buf)) {
		return ""
	}
	return syscall.UTF16ToString(buf[:n])
}

// Check PE32+ AMD64 executable headers without loading the binary.
func validPE(file string) bool {
	f, err := os.Open(file)
	if err != nil {
		return false
	}
	defer f.Close()
	var dos [64]byte
	var pe [26]byte
	le := binary.LittleEndian
	if _, err = f.ReadAt(dos[:], 0); err != nil || string(dos[:2]) != "MZ" {
		return false
	}
	_, err = f.ReadAt(pe[:], int64(le.Uint32(dos[60:])))
	return err == nil && string(pe[:4]) == "PE\x00\x00" && le.Uint16(pe[4:]) == 0x8664 &&
		le.Uint16(pe[22:])&0x2002 == 2 && le.Uint16(pe[24:]) == 0x20b
}

func verifyPackage(dir, version string) bool {
	path := filepath.Join(dir, winHost)
	if runtime.GOARCH != "amd64" || !validPE(path) || !validPE(filepath.Join(dir, winHelper)) {
		return false
	}
	// Never search a portable install directory for version.dll.
	var system [32768]uint16
	n, _, _ := kernel32.NewProc("GetSystemDirectoryW").Call(uintptr(unsafe.Pointer(&system[0])), uintptr(len(system)))
	if n == 0 || n >= uintptr(len(system)) {
		return false
	}
	dll := syscall.NewLazyDLL(filepath.Join(syscall.UTF16ToString(system[:n]), "version.dll"))
	if dll.Load() != nil {
		return false
	}
	file, err := syscall.UTF16PtrFromString(path)
	if err != nil {
		return false
	}
	size, _, _ := dll.NewProc("GetFileVersionInfoSizeW").Call(uintptr(unsafe.Pointer(file)), 0)
	if size == 0 || size > 1<<20 {
		return false
	}
	b := make([]byte, size)
	ok, _, _ := dll.NewProc("GetFileVersionInfoW").Call(uintptr(unsafe.Pointer(file)), 0, size, uintptr(unsafe.Pointer(&b[0])))
	if ok == 0 {
		return false
	}
	for field, want := range map[string]string{"ProductName": "Codex Pulse", "ProductVersion": version, "OriginalFilename": "CodexPulse.dll"} {
		key, _ := syscall.UTF16PtrFromString(`\StringFileInfo\000004b0\` + field)
		var ptr *uint16
		var length uint32
		ok, _, _ = dll.NewProc("VerQueryValueW").Call(uintptr(unsafe.Pointer(&b[0])), uintptr(unsafe.Pointer(key)), uintptr(unsafe.Pointer(&ptr)), uintptr(unsafe.Pointer(&length)))
		if ok == 0 || length == 0 || length > 256 || ptr == nil || syscall.UTF16ToString(unsafe.Slice(ptr, length)) != want {
			return false
		}
	}
	runtime.KeepAlive(b)
	return true
}
