package updates

import (
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"syscall"
	"time"
	"unsafe"
)

func elevated() bool { return os.Geteuid() == 0 }

func processPath(pid int) string {
	if pid <= 1 {
		return ""
	}
	// proc_pidpath uses PROC_INFO_CALL_PIDINFO with PROC_PIDPATHINFO.
	var buf [4096]byte
	n, _, errno := syscall.Syscall6(syscall.SYS_PROC_INFO, 2, uintptr(pid), 11, 0, uintptr(unsafe.Pointer(&buf[0])), uintptr(len(buf)))
	if errno != 0 || n >= uintptr(len(buf)) {
		return ""
	}
	for i, b := range buf {
		if b == 0 {
			return string(buf[:i])
		}
	}
	return ""
}

func verifyPackage(dir, version string) bool {
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	arch := map[string]string{"amd64": "x86_64", "arm64": "arm64"}[runtime.GOARCH]
	if arch == "" {
		return false
	}
	for file, id := range map[string]string{
		bundle: "local.codexpulse.monitor", macHelper: "local.codexpulse.stats", contents + "Helpers/PulseGuard": "local.codexpulse.guard",
	} {
		cmd := exec.CommandContext(ctx, "/usr/bin/codesign", "--verify", "--strict", "--deep", "--architecture", arch,
			`-R=identifier "`+id+`"`, filepath.Join(dir, file))
		if cmd.Run() != nil {
			return false
		}
	}
	b, err := exec.CommandContext(ctx, "/usr/bin/plutil", "-convert", "json", "-o", "-", filepath.Join(dir, contents, "Info.plist")).Output()
	var p struct{ CFBundleIdentifier, CFBundleShortVersionString, CFBundleExecutable, CFBundlePackageType string }
	return err == nil && json.Unmarshal(b, &p) == nil && p.CFBundleIdentifier == "local.codexpulse.monitor" &&
		p.CFBundleExecutable == "CodexPulse" && p.CFBundlePackageType == "APPL" && p.CFBundleShortVersionString == version
}
