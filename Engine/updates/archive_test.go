package updates

import (
	"archive/zip"
	"bytes"
	"crypto/sha256"
	"fmt"
	"os"
	"path/filepath"
	"testing"
)

type entry struct {
	name string
	mode os.FileMode
}

func archiveFixture(t *testing.T, files []entry) string {
	t.Helper()
	var b bytes.Buffer
	zw := zip.NewWriter(&b)
	for _, e := range files {
		h := &zip.FileHeader{Name: e.name}
		h.SetMode(e.mode)
		w, err := zw.CreateHeader(h)
		if err != nil {
			t.Fatal(err)
		}
		if !e.mode.IsDir() {
			if _, err := w.Write([]byte("fixture file")); err != nil {
				t.Fatal(err)
			}
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	name := filepath.Join(t.TempDir(), "update.zip")
	if err := os.WriteFile(name, b.Bytes(), 0600); err != nil {
		t.Fatal(err)
	}
	return name
}

func extractFixture(name, destination, goos string) error {
	b, err := os.ReadFile(name)
	if err != nil {
		return err
	}
	return extract(name, destination, goos, fmt.Sprintf("sha256:%x", sha256.Sum256(b)))
}

func windowsFiles() []entry {
	return []entry{{"CodexPulse.exe", 0755}, {"PulseStats.exe", 0755}, {"LICENSE", 0644}, {"README.zh-CN.md", 0644}}
}

func TestUnsafeOrDamagedArchives(t *testing.T) {
	outside := filepath.Join(t.TempDir(), "outside")
	files := windowsFiles()
	cases := [][]entry{
		files[1:], append(windowsFiles(), files[1]), append(windowsFiles(), entry{"../outside", 0644}),
		append(windowsFiles(), entry{"..\\outside", 0644}), append(windowsFiles(), entry{outside, 0644}),
		append(windowsFiles(), entry{"CodexPulse.exe:hidden", 0644}), append(windowsFiles(), entry{"PULSESTATS.EXE", 0644}),
		append(windowsFiles(), entry{"other.dll", 0644}), append(windowsFiles(), entry{"__MACOSX/", os.ModeDir | 0755}),
		append(files[:0:0], entry{"CodexPulse.exe", os.ModeSymlink | 0777}, files[1], files[2], files[3]),
	}
	for _, f := range cases {
		if err := extractFixture(archiveFixture(t, f), t.TempDir(), "windows"); err == nil {
			t.Errorf("accepted %+v", f)
		}
	}
	if _, err := os.Lstat(outside); !os.IsNotExist(err) {
		t.Fatal("wrote outside staging root")
	}
	name := archiveFixture(t, files)
	b, err := os.ReadFile(name)
	if err != nil {
		t.Fatal(err)
	}
	b = bytes.Replace(b, []byte("fixture file"), []byte("damaged file"), 1)
	if err = os.WriteFile(name, b, 0600); err != nil {
		t.Fatal(err)
	}
	if err = extractFixture(name, t.TempDir(), "windows"); err == nil {
		t.Fatal("accepted corrupt archive")
	}
}

func TestExtractBothPlatforms(t *testing.T) {
	for _, tc := range []struct {
		os    string
		files []entry
	}{
		{"windows", windowsFiles()},
		{"darwin", []entry{
			{"Codex Pulse.app/", os.ModeDir | 0755},
			{"Codex Pulse.app/Contents/", os.ModeDir | 0755},
			{"Codex Pulse.app/Contents/Info.plist", 0644},
			{"Codex Pulse.app/Contents/MacOS/CodexPulse", 0755},
			{"Codex Pulse.app/Contents/Helpers/PulseStats", 0755},
			{"Codex Pulse.app/Contents/Helpers/PulseGuard", 0755},
			{"Codex Pulse.app/Contents/_CodeSignature/CodeResources", 0644},
			{"Codex Pulse.app/Contents/Resources/Dashboard.html", 0644},
			{"Codex Pulse.app/Contents/Resources/LICENSE", 0644},
			{"Codex Pulse.app/Contents/Resources/Composer.js", 0644},
			{"Codex Pulse.app/Contents/Resources/Pulse.icns", 0644},
		}},
	} {
		dest := t.TempDir()
		if err := extractFixture(archiveFixture(t, tc.files), dest, tc.os); err != nil {
			t.Fatal(err)
		}
		for _, e := range tc.files {
			if e.mode.IsDir() {
				continue
			}
			path := filepath.Join(dest, e.name)
			b, err := os.ReadFile(path)
			if err != nil || string(b) != "fixture file" {
				t.Errorf("missing %s", path)
			}
			if tc.os == "darwin" {
				info, err := os.Stat(path)
				if err != nil || info.Mode().Perm()&0111 != e.mode&0111 {
					t.Errorf("wrong executable bits for %s", path)
				}
			}
		}
	}
}

func TestExistingTargetNeverOverwritten(t *testing.T) {
	dest := t.TempDir()
	existing := filepath.Join(dest, "PulseStats.exe")
	if err := os.WriteFile(existing, []byte("mine"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := extractFixture(archiveFixture(t, windowsFiles()), dest, "windows"); err == nil {
		t.Fatal("existing target accepted")
	}
	b, err := os.ReadFile(existing)
	if err != nil || string(b) != "mine" {
		t.Fatal("existing file overwritten")
	}
}

func TestRejectUnboundedZipDirectory(t *testing.T) {
	// Pulse artifacts are small, ordinary archives without split disks, ZIP64 or comments.
	name := archiveFixture(t, windowsFiles())
	b, err := os.ReadFile(name)
	if err != nil {
		t.Fatal(err)
	}
	// A false directory size is tolerated by archive/zip. The updater must reject
	// the ambiguous offset before allowing an unbounded central directory scan.
	b[len(b)-10] = 0
	b[len(b)-9] = 0
	if err := os.WriteFile(name, b, 0600); err != nil {
		t.Fatal(err)
	}
	if err := extractFixture(name, t.TempDir(), "windows"); err == nil {
		t.Fatal("accepted inconsistent directory size")
	}
}
