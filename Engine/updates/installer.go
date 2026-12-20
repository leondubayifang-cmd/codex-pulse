package updates

import (
	"bufio"

	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"time"
)

const (
	installerArg  = "--install-pulse-update"
	stagePrefix   = ".pulse-update-"
	installerName = "PulseInstaller.exe"
)

// Only the anonymous pipe from the running helper carries this request.
// The installer accepts no target path, command, URL or shell arguments.
type request struct {
	PID             int
	Version, Digest string
}

func copyInstaller(self, dest string) error {
	src, err := os.Open(self)
	if err != nil {
		return err
	}
	defer src.Close()
	out, err := os.OpenFile(dest, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0700)
	if err != nil {
		return err
	}
	_, err = io.Copy(out, src)
	if closeErr := out.Close(); closeErr != nil {
		return closeErr
	}
	return err
}

func handoff(stage, self string, req request) string {
	installer := filepath.Join(stage, installerName)
	if copyInstaller(self, installer) != nil {
		return "install"
	}
	cmd := exec.Command(installer, installerArg)
	cmd.Dir = stage
	input, err := cmd.StdinPipe()
	if err != nil {
		return "install"
	}
	defer input.Close()
	output, err := cmd.StdoutPipe()
	if err != nil {
		return "install"
	}
	defer output.Close()
	if cmd.Start() != nil {
		return "install"
	}
	proceed := false
	defer func() {
		if !proceed {
			cmd.Process.Kill()
			cmd.Wait()
		}
	}()
	if json.NewEncoder(input).Encode(req) != nil {
		return "install"
	}
	ready := make(chan string, 1)
	go func() {
		line, _ := bufio.NewReader(io.LimitReader(output, 32)).ReadString('\n')
		ready <- line
	}()
	select {
	case line := <-ready:
		if line == "verify\n" {
			return "verify"
		}
		if line != "ready\n" {
			return "install"
		}
	case <-time.After(60 * time.Second):
		return "install"
	}
	if _, err = io.WriteString(input, "commit\n"); err != nil {
		return "install"
	}
	proceed = true
	go cmd.Wait()
	return ""
}

func stageName(s string) bool {
	digits, ok := strings.CutPrefix(s, stagePrefix)
	_, err := strconv.ParseUint(digits, 10, 32)
	return ok && err == nil
}

// RunInstaller must be called before the helper starts its normal event loop.
// An installer is a temporary copy of the previous helper, outside the package
// being replaced. It never stops the parent processes or requests elevation.
func RunInstaller() bool {
	if len(os.Args) < 2 || os.Args[1] != installerArg {
		return false
	}
	self, err := os.Executable()
	if err != nil || len(os.Args) != 2 || filepath.Base(self) != installerName || elevated() {
		return true
	}
	stage := filepath.Dir(self)
	if !stageName(filepath.Base(stage)) {
		return true
	}
	dir := filepath.Dir(stage)
	parent := os.Getppid()
	target, _, helper := names()
	if !samePath(processPath(parent), filepath.Join(dir, helper)) {
		return true
	}
	scanner := bufio.NewScanner(io.LimitReader(os.Stdin, 1024))
	var req request
	if !scanner.Scan() || json.Unmarshal(scanner.Bytes(), &req) != nil || !newer(req.Version) || req.PID <= 1 {
		return true
	}
	if _, ok := targetDirectory(filepath.Join(dir, target), processPath(req.PID), processPath(parent)); !ok || !verifyPackage(dir, installed) {
		return true
	}
	archive := filepath.Join(stage, "update.zip")
	fresh, backup := filepath.Join(stage, "new"), filepath.Join(stage, "previous")
	if os.Mkdir(fresh, 0700) != nil || os.Mkdir(backup, 0700) != nil {
		return true
	}
	if extract(archive, fresh, runtime.GOOS, req.Digest) != nil || !verifyPackage(fresh, req.Version) {
		fmt.Println("verify")
		return true
	}
	fmt.Println("ready")
	if !scanner.Scan() || scanner.Text() != "commit" {
		return true
	}
	deadline := time.Now().Add(60 * time.Second)
	for processPath(req.PID) != "" || processPath(parent) != "" {
		if time.Now().After(deadline) {
			os.RemoveAll(stage)
			return true
		}
		time.Sleep(100 * time.Millisecond)
	}
	if !verifyPackage(dir, installed) {
		return true
	}
	files := []string{bundle}
	if runtime.GOOS == "windows" {
		// A portable installation may share a folder with the user's own files.
		files = []string{winHelper, winHost}
	}
	err = swap(dir, fresh, backup, files, func() error {
		if !verifyPackage(dir, req.Version) {
			return invalidPackage
		}
		return launch(dir, stage, false)
	})
	if err != nil {
		// Never delete the backup if the original could not be restored.
		if errors.Is(err, incompleteRollback) || !verifyPackage(dir, installed) || launch(dir, stage, true) != nil {
			return true
		}
	}
	os.RemoveAll(stage)
	return true
}

var incompleteRollback = errors.New("rollback incomplete, keep the backup")

// A Windows process may exit just before its image lock is released.
func moveFile(from, to string) error {
	for attempt := 0; ; attempt++ {
		if _, err := os.Lstat(to); !os.IsNotExist(err) {
			return os.ErrExist
		}
		err := os.Rename(from, to)
		if err == nil || runtime.GOOS != "windows" || os.IsNotExist(err) || attempt >= 30 {
			return err
		}
		time.Sleep(100 * time.Millisecond)
	}
}

// Keep all originals on the same volume until the new Pulse stays running.
// Walk completed moves backwards on either a rename or startup failure.
func swap(dir, fresh, backup string, names []string, launch func() error) (err error) {
	type move struct{ from, to string }
	var done []move
	defer func() {
		if err == nil {
			return
		}
		for i := len(done) - 1; i >= 0; i-- {
			op := done[i]
			if restoreErr := moveFile(op.to, op.from); restoreErr != nil {
				err = errors.Join(err, incompleteRollback, restoreErr)
			}
		}
	}()
	for _, name := range names {
		old := filepath.Join(dir, name)
		for _, op := range []move{{old, filepath.Join(backup, name)}, {filepath.Join(fresh, name), old}} {
			if err = moveFile(op.from, op.to); err != nil {
				return err
			}
			done = append(done, op)
		}
	}
	return launch()
}

func launch(dir, stage string, failed bool) error {
	_, host, _ := names()
	cmd := exec.Command(filepath.Join(dir, host))
	cmd.Dir = dir
	cmd.Env = append(os.Environ(), "CODEX_PULSE_UPDATE_FAILED=0")
	if failed {
		cmd.Env = append(cmd.Env, "CODEX_PULSE_UPDATE_FAILED=1")
	}
	if runtime.GOOS == "windows" {
		cmd.Env = append(cmd.Env, "CODEX_PULSE_UPDATE_CLEANUP="+filepath.Base(stage))
	}
	if err := cmd.Start(); err != nil {
		return err
	}
	stopped := make(chan struct{})
	go func() { cmd.Wait(); close(stopped) }()
	select {
	case <-stopped:
		return errors.New("Pulse exited during startup")
	case <-time.After(3 * time.Second):
		return nil
	}
}

// Windows locks the running installer image until it exits. The new helper
// can remove just that file and its empty directory after launch.
func cleanupInstaller() {
	name := os.Getenv("CODEX_PULSE_UPDATE_CLEANUP")
	if runtime.GOOS != "windows" || !stageName(name) {
		return
	}
	self, err := os.Executable()
	if err != nil || filepath.Base(self) != winHelper {
		return
	}
	stage := filepath.Join(filepath.Dir(self), name)
	time.AfterFunc(10*time.Second, func() {
		info, err := os.Lstat(stage)
		if err == nil && info.IsDir() && info.Mode()&os.ModeSymlink == 0 {
			os.Remove(filepath.Join(stage, installerName))
			os.Remove(stage)
		}
	})
}
