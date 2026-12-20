package updates

import (
	"encoding/json"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"sync"
	"time"
)

type update struct {
	Type     string `json:"type"`
	Status   string `json:"status"`
	Version  string `json:"version"`
	Notes    string `json:"notes"`
	Auto     bool   `json:"auto"`
	Message  string `json:"message"`
	Progress int    `json:"progress"`
}

type settings struct {
	Disabled bool
	Checked  time.Time
	Result   update
	Digest   string
}

// Manager lives for the lifetime of one helper process. Its send callback
// writes one complete JSON message, serialized with other host notifications.
type Manager struct {
	mu     sync.Mutex
	once   sync.Once
	file   string
	send   func(any)
	client *http.Client
	saved  settings
	state  update
	busy   bool
}

func New(dir string, send func(any)) *Manager {
	m := &Manager{file: filepath.Join(dir, "updates.json"), send: send, client: &http.Client{Timeout: 5 * time.Minute, CheckRedirect: redirect}}
	f, err := os.Open(m.file)
	if err == nil {
		defer f.Close()
		if json.NewDecoder(io.LimitReader(f, 128<<10)).Decode(&m.saved) != nil {
			m.saved = settings{Disabled: true}
		}
	}
	m.state = m.saved.Result
	switch m.state.Status {
	case "available":
		if !newer(m.state.Version) {
			m.state = update{Status: "current", Version: installed}
		}
	case "current", "error", "manual":
	default:
		m.state = update{Status: "idle"}
	}
	if os.Getenv("CODEX_PULSE_UPDATE_FAILED") == "1" {
		m.state = update{Status: "manual", Message: "install"}
		m.saved.Checked = time.Now()
	}
	return m
}

// Persist atomically, including the last attempt so a failed network request
// does not cause another automatic request on every restart.
func (m *Manager) save() error {
	dir := filepath.Dir(m.file)
	if err := os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	f, err := os.CreateTemp(dir, ".updates-")
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	err = json.NewEncoder(f).Encode(m.saved)
	if closeErr := f.Close(); closeErr != nil {
		return closeErr
	}
	if err != nil {
		return err
	}
	return os.Rename(f.Name(), m.file)
}

func (m *Manager) emit() {
	m.state.Type = "update"
	m.state.Auto = !m.saved.Disabled
	m.send(m.state)
}

func (m *Manager) Replay() {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.emit()
}

func (m *Manager) Start() {
	m.once.Do(func() {
		cleanupInstaller()
		m.Replay()
		m.check(false, time.Now())
		go func() {
			for now := range time.Tick(time.Minute) {
				m.check(false, now)
			}
		}()
	})
}

func (m *Manager) Handle(line []byte) {
	var cmd struct {
		Type    string
		Enabled *bool
		PID     int
		Path    string
	}
	if json.Unmarshal(line, &cmd) != nil {
		return
	}
	switch cmd.Type {
	case "auto":
		if cmd.Enabled == nil {
			return
		}
		m.mu.Lock()
		m.saved.Disabled = !*cmd.Enabled
		if m.save() != nil {
			m.state = update{Status: "error", Message: "settings"}
		}
		m.emit()
		m.mu.Unlock()
		if *cmd.Enabled {
			m.check(false, time.Now())
		}
	case "check":
		m.check(true, time.Now())
	case "install":
		m.mu.Lock()
		defer m.mu.Unlock()
		if m.busy || m.state.Status != "available" || !newer(m.state.Version) {
			return
		}
		m.busy = true
		go m.install(cmd.PID, cmd.Path, m.state.Version, m.saved.Digest)
	}
}

func (m *Manager) check(manual bool, now time.Time) {
	m.mu.Lock()
	defer m.mu.Unlock()
	elapsed := now.Sub(m.saved.Checked)
	if m.busy || (!manual && (m.saved.Disabled || (elapsed >= 0 && elapsed < 24*time.Hour))) {
		return
	}
	m.busy = true
	m.saved.Checked = now
	m.saved.Result = update{}
	m.saved.Digest = ""
	m.save()
	m.state = update{Status: "checking"}
	m.emit()
	go func() {
		r, code := latest(m.client)
		var c candidate
		if code == "" {
			c, code = r.candidate(runtime.GOOS, runtime.GOARCH)
		}
		result := update{Version: c.version, Message: code}
		switch {
		case code == "network":
			result.Status = "error"
		case code != "":
			result.Status = "manual"
		case newer(c.version):
			result.Status = "available"
			notes := []rune(r.Notes)
			result.Notes = string(notes[:min(len(notes), 4096)])
		default:
			result.Status = "current"
		}
		m.mu.Lock()
		defer m.mu.Unlock()
		m.busy = false
		m.saved.Result = result
		m.saved.Digest = c.archive.Digest
		m.save()
		m.state = result
		m.emit()
	}()
}

func (m *Manager) progress(percent int) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.state.Status = "downloading"
	m.state.Progress = percent
	m.emit()
}

func (m *Manager) install(pid int, path, version, digest string) {
	code := m.prepare(pid, path, version, digest)
	m.mu.Lock()
	defer m.mu.Unlock()
	if code != "" {
		m.busy = false
		m.state.Status = "manual"
		m.state.Message = code
		m.state.Progress = 0
		m.emit()
		return
	}
	m.state.Status = "installing"
	m.state.Progress = 100
	m.emit()
	m.send(map[string]string{"type": "quitForUpdate"})
}

func (m *Manager) prepare(pid int, path, version, digest string) string {
	self, err := os.Executable()
	if err != nil || pid <= 1 || pid != os.Getppid() || elevated() {
		return "install"
	}
	dir, ok := targetDirectory(path, processPath(pid), self)
	if !ok || !verifyPackage(dir, installed) {
		return "install"
	}
	m.progress(0)
	// Cached data is display-only. Re-fetch and pin the user's confirmed release
	// before using any URLs or bytes.
	r, code := latest(m.client)
	if code != "" {
		return code
	}
	c, code := r.candidate(runtime.GOOS, runtime.GOARCH)
	if code != "" {
		return code
	}
	if c.version != version || c.archive.Digest != digest || !newer(c.version) {
		return "verify"
	}
	stage, err := os.MkdirTemp(dir, stagePrefix)
	if err != nil {
		return "install"
	}
	f, err := os.OpenFile(filepath.Join(stage, "update.zip"), os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err == nil {
		code = c.download(m.client, f, m.progress)
		err = f.Close()
	}
	if err != nil {
		code = "install"
	}
	if code == "" {
		code = handoff(stage, self, request{PID: pid, Version: version, Digest: digest})
	}
	if code != "" {
		os.RemoveAll(stage)
	}
	return code
}
