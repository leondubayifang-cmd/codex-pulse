package updates

import (
	"os"
	"path/filepath"
	"testing"
)

func TestWindowsOnlyAcceptPulse(t *testing.T) {
	dir := t.TempDir()
	host, helper := filepath.Join(dir, winHost), filepath.Join(dir, winHelper)
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	if !samePath(exe, processPath(os.Getpid())) {
		t.Fatal("invalid process identity")
	}
	if !validPE(exe) {
		t.Fatal("64-bit test executable not recognized")
	}
	b, err := os.ReadFile(exe)
	if err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{host, helper} {
		if err := os.WriteFile(name, b, 0755); err != nil {
			t.Fatal(err)
		}
	}
	if _, ok := targetDirectory(host, host, helper); !ok {
		t.Fatal("valid portable layout rejected")
	}
	if _, ok := targetDirectory(host, helper, host); ok {
		t.Fatal("reversed process identities accepted")
	}
	if verifyPackage(dir, installed) {
		t.Fatal("unrelated executable accepted as Pulse")
	}
}
