package main

import (
	"bufio"
	"encoding/json"
	"os"
	"path/filepath"
	"runtime"
	"sync"

	"pulse/updates"
)

func main() {
	if updates.RunInstaller() {
		return
	}
	base, err := os.UserConfigDir()
	if runtime.GOOS == "windows" && os.Getenv("LOCALAPPDATA") != "" {
		base = os.Getenv("LOCALAPPDATA")
	}
	if err != nil || !filepath.IsAbs(base) {
		return
	}
	dir := filepath.Join(base, "Codex Pulse")
	home := os.Getenv("CODEX_HOME")
	if home == "" {
		h, e := os.UserHomeDir()
		if e != nil {
			return
		}
		home = filepath.Join(h, ".codex")
	}
	home, err = filepath.Abs(home)
	if err != nil {
		return
	}

	var output sync.Mutex
	writer := json.NewEncoder(os.Stdout)
	send := func(v any) {
		output.Lock()
		defer output.Unlock()
		if writer.Encode(v) != nil {
			os.Exit(1)
		}
	}
	commands := make(chan []byte, 16)
	go func() {
		defer close(commands)
		scanner := bufio.NewScanner(os.Stdin)
		scanner.Buffer(make([]byte, 4096), 1<<20)
		for scanner.Scan() {
			commands <- append([]byte(nil), scanner.Bytes()...)
		}
	}()
	manager := updates.New(dir, send)
	manager.Start()
	index, err := openIndex(home, filepath.Join(dir, "profiles", digest(canonical(home))))
	if err == nil {
		defer index.db.Close()
	}
	server := service{index: index, updater: manager, send: send}
	server.run(commands)
}
