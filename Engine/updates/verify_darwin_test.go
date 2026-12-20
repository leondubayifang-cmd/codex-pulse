package updates

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

func signedFixture(t *testing.T, version string) (string, string) {
	t.Helper()
	dir := t.TempDir()
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	binary, err := os.ReadFile(exe)
	if err != nil {
		t.Fatal(err)
	}
	for file, mode := range layout("darwin") {
		if file == contents+"_CodeSignature/CodeResources" {
			continue
		}
		name := filepath.Join(dir, file)
		if err = os.MkdirAll(filepath.Dir(name), 0755); err != nil {
			t.Fatal(err)
		}
		b := []byte("sample")
		if mode == 0755 {
			b = binary
		}
		if file == contents+"Info.plist" {
			b = []byte(fmt.Sprintf(`<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>
   <key>CFBundleExecutable</key><string>CodexPulse</string>
   <key>CFBundleIdentifier</key><string>local.codexpulse.monitor</string>
   <key>CFBundleShortVersionString</key><string>%s</string>
   <key>CFBundlePackageType</key><string>APPL</string>
   </dict></plist>`, version))
		}
		if err = os.WriteFile(name, b, mode); err != nil {
			t.Fatal(err)
		}
	}
	for _, item := range []struct{ name, id string }{{macHelper, "local.codexpulse.stats"}, {contents + "Helpers/PulseGuard", "local.codexpulse.guard"}, {bundle, "local.codexpulse.monitor"}} {
		out, err := exec.Command("/usr/bin/codesign", "--force", "--sign", "-", "--identifier", item.id, filepath.Join(dir, item.name)).CombinedOutput()
		if err != nil {
			t.Fatalf("fixture sign: %v %s", err, out)
		}
	}
	return dir, filepath.Join(dir, bundle)
}

func TestSignedBundleVerifyAndHostGuards(t *testing.T) {
	dir, app := signedFixture(t, installed)
	if !verifyPackage(dir, installed) {
		t.Fatal("valid signed bundle rejected")
	}
	if verifyPackage(dir, "1.10.0") {
		t.Fatal("incorrect bundle version accepted")
	}
	host, helper := filepath.Join(dir, macHost), filepath.Join(dir, macHelper)
	if _, ok := targetDirectory(app, host, helper); !ok {
		t.Fatal("valid path rejected")
	}
	for _, args := range [][3]string{
		{bundle, host, helper}, {app, helper, host}, {filepath.Dir(app), host, helper}, {app, host, host}, {app, "", helper},
		{app, host, filepath.Join(t.TempDir(), "PulseStats")},
	} {
		if _, ok := targetDirectory(args[0], args[1], args[2]); ok {
			t.Errorf("unsafe target %+v", args)
		}
	}
	link := filepath.Join(t.TempDir(), bundle)
	if err := os.Symlink(app, link); err != nil {
		t.Fatal(err)
	}
	if _, ok := targetDirectory(link, host, helper); ok {
		t.Fatal("followed bundle symlink")
	}
	if err := os.WriteFile(filepath.Join(dir, contents, "Resources", "Composer.js"), []byte("changed"), 0644); err != nil {
		t.Fatal(err)
	}
	if verifyPackage(dir, installed) {
		t.Fatal("modified signed bundle accepted")
	}
}

func TestProcessIdentity(t *testing.T) {
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	got := processPath(os.Getpid())
	if !samePath(exe, got) {
		t.Fatalf("unexpected executable: %q vs %q", exe, got)
	}
	if processPath(-1) != "" {
		t.Fatal("invalid process identified")
	}
}
