package updates

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"sync/atomic"
	"testing"
	"time"
)

type messages chan []byte

func (msgs messages) send(v any) {
	b, err := json.Marshal(v)
	if err != nil {
		panic(err)
	}
	msgs <- b
}
func (msgs messages) want(t *testing.T, status string) update {
	t.Helper()
	select {
	case b := <-msgs:
		var fields map[string]json.RawMessage
		var got update
		if json.Unmarshal(b, &got) != nil || got.Type != "update" || got.Status != status {
			t.Fatalf("want update %s, got %s", status, b)
		}
		if err := json.Unmarshal(b, &fields); err != nil {
			t.Fatal(err)
		}
		for _, field := range []string{"type", "status", "version", "notes", "auto", "message", "progress"} {
			if _, ok := fields[field]; !ok {
				t.Fatalf("missing %s in %s", field, b)
			}
		}
		return got
	case <-time.After(3 * time.Second):
		t.Fatalf("timed out waiting for %s", status)
	}
	return update{}
}

func managerFixture(t *testing.T, dir string) (*Manager, messages, *atomic.Int32) {
	t.Helper()
	t.Setenv("CODEX_PULSE_UPDATE_FAILED", "")
	ch := make(messages, 20)
	m := New(dir, ch.send)
	r, _ := fixtureRelease([]byte("fixture zip"))
	suffix := map[string]string{"darwin/arm64": "macOS-arm64.zip", "darwin/amd64": "macOS-x64.zip", "windows/amd64": "Windows-x64.zip"}[runtime.GOOS+"/"+runtime.GOARCH]
	if suffix == "" {
		t.Skip("platform does not distribute Pulse")
	}
	r.Assets[0] = fixtureAsset("Codex-Pulse-1.10.0-"+suffix, []byte("fixture zip"))
	raw, err := json.Marshal(r)
	if err != nil {
		t.Fatal(err)
	}
	n := new(atomic.Int32)
	m.client = clientFor(func(u string) []byte {
		n.Add(1)
		if u == testLatest {
			return raw
		}
		return nil
	})
	return m, ch, n
}

func TestAutoChecksPersistAndNeverDownload(t *testing.T) {
	dir := t.TempDir()
	m, msgs, n := managerFixture(t, dir)
	m.Start()
	if !msgs.want(t, "idle").Auto {
		t.Fatal("automatic checks disabled by default")
	}
	msgs.want(t, "checking")
	r := msgs.want(t, "available")
	if r.Version != "1.10.0" || r.Notes != "release notes" || n.Load() != 1 {
		t.Fatalf("bad status or downloaded early: %+v, %d requests", r, n.Load())
	}
	m2, msgs2, n2 := managerFixture(t, dir)
	m2.Start()
	if r != msgs2.want(t, "available") {
		t.Fatal("restart lost release information")
	}
	m2.Replay()
	if r != msgs2.want(t, "available") || n2.Load() != 0 {
		t.Fatal("repeated check before due")
	}
	m2.check(false, time.Now().Add(25*time.Hour))
	msgs2.want(t, "checking")
	msgs2.want(t, "available")
	if n2.Load() != 1 {
		t.Fatal("missed daily check")
	}
	m2.Handle([]byte(`{"type":"check"}`))
	msgs2.want(t, "checking")
	msgs2.want(t, "available")
	if n2.Load() != 2 {
		t.Fatal("manual check throttled")
	}
}

func TestDisabledSurvivesRestartAndManualStillWorks(t *testing.T) {
	dir := t.TempDir()
	m, msgs, n := managerFixture(t, dir)
	m.Handle([]byte(`{"type":"auto","enabled":false}`))
	if msgs.want(t, "idle").Auto || n.Load() != 0 {
		t.Fatal("unexpected automatic check")
	}
	m2, msgs2, n2 := managerFixture(t, dir)
	m2.Start()
	if msgs2.want(t, "idle").Auto {
		t.Fatal("lost disabled preference")
	}
	m2.check(false, time.Now().Add(25*time.Hour))
	m2.Replay()
	msgs2.want(t, "idle")
	if n2.Load() != 0 {
		t.Fatal("automatic check when disabled")
	}
	m2.Handle([]byte(`{"type":"check"}`))
	msgs2.want(t, "checking")
	if msgs2.want(t, "available").Auto || n2.Load() != 1 {
		t.Fatal("manual check changed preference")
	}
}

func TestInvalidInstallCannotQuitOrDownload(t *testing.T) {
	m, msgs, n := managerFixture(t, t.TempDir())
	m.Handle([]byte(`{"type":"install","pid":42,"path":"/tmp/Other.app"}`))
	m.Replay()
	msgs.want(t, "idle")
	m.Handle([]byte(`{"type":"check"}`))
	msgs.want(t, "checking")
	msgs.want(t, "available")
	m.Handle(fmt.Appendf(nil, `{"type":"install","pid":%d,"path":"relative"}`, os.Getppid()))
	if got := msgs.want(t, "manual"); got.Message != "install" || n.Load() != 1 {
		t.Fatalf("unguarded install: %+v", got)
	}
	m.Replay()
	msgs.want(t, "manual")
}

func TestCurrentOfflineUnsupportedAndRollback(t *testing.T) {
	m, msgs, _ := managerFixture(t, t.TempDir())
	r, _ := fixtureRelease([]byte("fixture"))
	r.Assets = nil
	m.client = clientFor(func(u string) []byte { b, _ := json.Marshal(r); return b })
	m.Handle([]byte(`{"type":"check"}`))
	msgs.want(t, "checking")
	if got := msgs.want(t, "manual"); got.Message != "unsupported" {
		t.Fatalf("no fallback: %+v", got)
	}
	r.Tag = "v1.9.0"
	r.URL = testRepo + "/tag/v1.9.0"
	m.Handle([]byte(`{"type":"check"}`))
	msgs.want(t, "checking")
	msgs.want(t, "current")
	m.client = clientFor(func(u string) []byte { return nil })
	m.Handle([]byte(`{"type":"check"}`))
	msgs.want(t, "checking")
	if got := msgs.want(t, "error"); got.Message != "network" {
		t.Fatal(got)
	}
	t.Setenv("CODEX_PULSE_UPDATE_FAILED", "1")
	m = New(t.TempDir(), msgs.send)
	m.client = clientFor(func(u string) []byte { return nil })
	m.Start()
	if got := msgs.want(t, "manual"); got.Message != "install" {
		t.Fatal(got)
	}
	m.Replay()
	msgs.want(t, "manual")
}

func TestSettingsFailureVisible(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "file")
	if err := os.WriteFile(dir, nil, 0600); err != nil {
		t.Fatal(err)
	}
	m, msgs, _ := managerFixture(t, dir)
	m.Handle([]byte(`{"type":"auto","enabled":false}`))
	if got := msgs.want(t, "error"); got.Message != "settings" {
		t.Fatal(got)
	}
}
