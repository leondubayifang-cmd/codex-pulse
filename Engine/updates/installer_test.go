package updates

import (
	"crypto/sha256"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"testing"
)

func TestSwapAndRollback(t *testing.T) {
	for _, tc := range []string{"success", "second file missing", "new app fails to launch"} {
		t.Run(tc, func(t *testing.T) {
			dir, fresh, backup := t.TempDir(), t.TempDir(), t.TempDir()
			write := func(dir, name, s string) {
				t.Helper()
				if err := os.WriteFile(filepath.Join(dir, name), []byte(s), 0600); err != nil {
					t.Fatal(err)
				}
			}
			assert := func(dir, name, s string) {
				t.Helper()
				b, err := os.ReadFile(filepath.Join(dir, name))
				if err != nil || string(b) != s {
					t.Fatalf("%s, want %q got %q, %v", name, s, b, err)
				}
			}
			for _, name := range []string{winHost, winHelper, "other.txt"} {
				write(dir, name, "old")
				if name != winHost || tc != "second file missing" {
					write(fresh, name, "new")
				}
			}
			launched := false
			err := swap(dir, fresh, backup, []string{winHelper, winHost}, func() error {
				launched = true
				for _, name := range []string{winHost, winHelper} {
					assert(dir, name, "new")
					assert(backup, name, "old")
				}
				if tc == "new app fails to launch" {
					return errors.New("launch failed")
				}
				return nil
			})
			want := "old"
			if tc == "success" {
				want = "new"
			}
			if (err == nil) != (tc == "success") || launched != (tc != "second file missing") {
				t.Fatalf("launch=%v error %v", launched, err)
			}
			assert(dir, winHost, want)
			assert(dir, winHelper, want)
			assert(dir, "other.txt", "old")
		})
	}
}

func TestSwapMacBundle(t *testing.T) {
	dir, fresh, backup := t.TempDir(), t.TempDir(), t.TempDir()
	for dest, v := range map[string]string{dir: "old", fresh: "new"} {
		if err := os.MkdirAll(filepath.Join(dest, bundle), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dest, bundle, "version"), []byte(v), 0600); err != nil {
			t.Fatal(err)
		}
	}
	if err := swap(dir, fresh, backup, []string{bundle}, func() error { return errors.New("failed") }); err == nil {
		t.Fatal("ignored failure")
	}
	b, err := os.ReadFile(filepath.Join(dir, bundle, "version"))
	if err != nil || string(b) != "old" {
		t.Fatalf("missing rollback %q, %v", b, err)
	}
}

func TestSecondDigestCheck(t *testing.T) {
	file := archiveFixture(t, windowsFiles())
	digest := fmt.Sprintf("sha256:%x", sha256.Sum256([]byte("other bytes")))
	if extract(file, t.TempDir(), "windows", digest) == nil {
		t.Fatal("accepted a changed package")
	}
}

func TestRejectDetachedInvocation(t *testing.T) {
	if RunInstaller() {
		t.Fatal("claimed normal helper invocation")
	}
	args := os.Args
	defer func() { os.Args = args }()
	os.Args = []string{args[0], "--install-pulse-update"}
	if !RunInstaller() {
		t.Fatal("malformed invocation would start normal helper")
	}
}

func TestRollbackRetainsUnrestoredBackups(t *testing.T) {
	dir, fresh, backup := t.TempDir(), t.TempDir(), t.TempDir()
	for _, base := range []string{dir, fresh} {
		if err := os.WriteFile(filepath.Join(base, winHost), []byte(base), 0600); err != nil {
			t.Fatal(err)
		}
	}
	err := swap(dir, fresh, backup, []string{winHost}, func() error {
		if err := os.Remove(filepath.Join(dir, winHost)); err != nil {
			t.Fatal(err)
		}
		if err := os.Mkdir(filepath.Join(dir, winHost), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, winHost, "lock"), nil, 0600); err != nil {
			t.Fatal(err)
		}
		if err := os.Mkdir(filepath.Join(fresh, winHost), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(fresh, winHost, "lock"), nil, 0600); err != nil {
			t.Fatal(err)
		}
		return errors.New("blocked rollback")
	})
	if !errors.Is(err, incompleteRollback) {
		t.Fatalf("unsafe to launch after %v", err)
	}
	b, err := os.ReadFile(filepath.Join(backup, winHost))
	if err != nil || string(b) != dir {
		t.Fatal("lost original")
	}
}
