package updates

import (
	"archive/zip"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

// Three signed copies of this test executable stand in for Pulse, its helper
// and the detached installer. All resources live under t.TempDir().
func TestMain(m *testing.M) {
	if RunInstaller() {
		return
	}
	if root := os.Getenv("PULSE_FIXTURE_DIR"); root != "" {
		if err := runFixture(root); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		return
	}
	os.Exit(m.Run())
}

func runFixture(root string) error {
	if len(os.Args) == 1 {
		failed := os.Getenv("CODEX_PULSE_UPDATE_FAILED")
		if failed == "0" && os.Getenv("PULSE_FIXTURE_FAIL") == "true" {
			return fmt.Errorf("simulated startup error")
		}
		if err := os.WriteFile(filepath.Join(root, "launched"), []byte(failed), 0600); err != nil {
			return err
		}
		time.Sleep(4 * time.Second)
		return nil
	}
	if os.Args[1] == "host" {
		cmd := exec.Command(filepath.Join(root, macHelper), "helper")
		cmd.Stderr = os.Stderr
		return cmd.Run()
	}
	b, err := os.ReadFile(filepath.Join(root, "release.zip"))
	if err != nil {
		return err
	}
	r, sums := fixtureRelease(b)
	if runtime.GOARCH == "amd64" {
		r.Assets[0] = fixtureAsset("Codex-Pulse-1.10.0-macOS-x64.zip", b)
		sums = []byte(strings.ReplaceAll(string(sums), "arm64", "x64"))
		r.Assets[1] = fixtureAsset("SHA256SUMS.txt", sums)
	}
	raw, _ := json.Marshal(r)
	ch := make(messages, 256)
	manager := New(root, ch.send)
	manager.client = clientFor(func(u string) []byte {
		switch u {
		case testLatest:
			return raw
		case r.Assets[0].URL:
			return b
		case r.Assets[1].URL:
			return sums
		}
		return nil
	})
	manager.Handle([]byte(`{"type":"check"}`))
	ready := false
	for {
		select {
		case data := <-ch:
			var u update
			if err := json.Unmarshal(data, &u); err != nil {
				return err
			}
			if u.Type == "quitForUpdate" && ready {
				return nil
			}
			switch u.Status {
			case "available":
				command, _ := json.Marshal(map[string]any{"type": "install", "pid": os.Getppid(), "path": filepath.Join(root, bundle)})
				manager.Handle(command)
			case "installing":
				ready = u.Progress == 100
			case "checking", "downloading":
			default:
				return fmt.Errorf("unexpected message %s", data)
			}
		case <-time.After(time.Minute):
			return fmt.Errorf("timed out waiting for installer")
		}
	}
}

func TestInstallerLifecycle(t *testing.T) {
	if elevated() {
		t.Skip("installer deliberately refuses elevation")
	}
	for _, fail := range []bool{false, true} {
		t.Run(fmt.Sprintf("startup_failure_%v", fail), func(t *testing.T) {
			t.Parallel()
			root, _ := signedFixture(t, installed)
			incoming, _ := signedFixture(t, "1.10.0")
			file, err := os.Create(filepath.Join(root, "release.zip"))
			if err != nil {
				t.Fatal(err)
			}
			z := zip.NewWriter(file)
			for name, mode := range layout("darwin") {
				h := &zip.FileHeader{Name: name}
				h.SetMode(mode)
				w, err := z.CreateHeader(h)
				if err != nil {
					t.Fatal(err)
				}
				src, err := os.Open(filepath.Join(incoming, name))
				if err != nil {
					t.Fatal(err)
				}
				_, err = io.Copy(w, src)
				src.Close()
				if err != nil {
					t.Fatal(err)
				}
			}
			if err := z.Close(); err != nil {
				t.Fatal(err)
			}
			if err := file.Close(); err != nil {
				t.Fatal(err)
			}
			cmd := exec.Command(filepath.Join(root, macHost), "host")
			cmd.Env = append(os.Environ(), "PULSE_FIXTURE_DIR="+root, fmt.Sprintf("PULSE_FIXTURE_FAIL=%t", fail), "CODEX_PULSE_UPDATE_FAILED=")
			if out, err := cmd.CombinedOutput(); err != nil {
				t.Fatalf("host failed: %v %s", err, out)
			}
			deadline := time.Now().Add(25 * time.Second)
			for {
				stage, err := filepath.Glob(filepath.Join(root, ".pulse-update-*"))
				if err != nil {
					t.Fatal(err)
				}
				if len(stage) == 0 {
					break
				}
				if time.Now().After(deadline) {
					t.Fatalf("installer did not finish: %v", stage)
				}
				time.Sleep(100 * time.Millisecond)
			}
			wantFlag, wantVersion := "0", "1.10.0"
			if fail {
				wantFlag, wantVersion = "1", installed
			}
			b, err := os.ReadFile(filepath.Join(root, "launched"))
			if err != nil || string(b) != wantFlag || !verifyPackage(root, wantVersion) {
				t.Fatalf("incorrect launch/rollback: %q %v", b, err)
			}
		})
	}
}
