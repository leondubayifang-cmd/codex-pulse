package updates

import (
	"archive/zip"
	"crypto/sha256"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"path/filepath"
	"strings"
)

const bundle = "Codex Pulse.app"
const contents = bundle + "/Contents/"
const macHost = contents + "MacOS/CodexPulse"
const macHelper = contents + "Helpers/PulseStats"
const winHost = "CodexPulse.exe"
const winHelper = "PulseStats.exe"

var invalidPackage = errors.New("invalid Pulse package")

// Accept only the exact public package layouts. Never take permissions,
// symlinks, shell commands or additional DLLs from the archive.
func layout(goos string) map[string]os.FileMode {
	switch goos {
	case "darwin":
		return map[string]os.FileMode{
			contents + "Info.plist":                   0644,
			macHost:                                   0755,
			macHelper:                                 0755,
			contents + "Helpers/PulseGuard":           0755,
			contents + "Resources/LICENSE":            0644,
			contents + "Resources/Pulse.icns":         0644,
			contents + "Resources/Composer.js":        0644,
			contents + "Resources/Dashboard.html":     0644,
			contents + "_CodeSignature/CodeResources": 0644,
		}
	case "windows":
		return map[string]os.FileMode{winHost: 0755, winHelper: 0755, "LICENSE": 0644, "README.zh-CN.md": 0644}
	}
	return nil
}

// Bound the central directory before archive/zip allocates its entries. Pulse
// ships ordinary, single-volume ZIPs without ZIP64 or an archive comment.
func boundedDirectory(f *os.File, size int64) bool {
	var footer [22]byte
	end := size - int64(len(footer))
	if _, err := f.ReadAt(footer[:], end); err != nil {
		return false
	}
	le := binary.LittleEndian
	count := le.Uint16(footer[10:])
	length := le.Uint32(footer[12:])
	offset := le.Uint32(footer[16:])
	return string(footer[:4]) == "PK\x05\x06" && le.Uint32(footer[4:]) == 0 &&
		count > 0 && count <= 32 && le.Uint16(footer[8:]) == count && length > 0 && length <= 32<<10 &&
		int64(offset)+int64(length) == end && le.Uint16(footer[20:]) == 0
}

func extract(archive, destination, goos, digest string) error {
	info, err := os.Lstat(archive)
	if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 || info.Size() > maxArchive {
		return invalidPackage
	}
	f, err := os.Open(archive)
	if err != nil {
		return err
	}
	defer f.Close()
	// Hash and parse the same open file after the out-of-process handoff.
	hash := sha256.New()
	n, err := io.Copy(hash, io.LimitReader(f, maxArchive+1))
	if err != nil || n != info.Size() || !strings.EqualFold(digest, fmt.Sprintf("sha256:%x", hash.Sum(nil))) || !boundedDirectory(f, n) {
		return invalidPackage
	}
	z, err := zip.NewReader(f, n)
	if err != nil {
		return err
	}
	files := layout(goos)
	dirs := make(map[string]bool)
	for name := range files {
		for dir := path.Dir(name); dir != "."; dir = path.Dir(dir) {
			dirs[dir+"/"] = true
		}
	}
	if len(files) == 0 || len(z.File) > len(files)+len(dirs) {
		return invalidPackage
	}
	// Validate names and size limits before creating any files.
	var total uint64
	seen := make(map[string]bool)
	for _, f := range z.File {
		if seen[f.Name] || f.Flags&1 != 0 {
			return invalidPackage
		}
		seen[f.Name] = true
		if strings.HasSuffix(f.Name, "/") {
			if !dirs[f.Name] || f.UncompressedSize64 != 0 || !f.Mode().IsDir() {
				return invalidPackage
			}
			continue
		}
		if files[f.Name] == 0 || !f.Mode().IsRegular() || f.UncompressedSize64 == 0 || f.UncompressedSize64 > maxArchive {
			return invalidPackage
		}
		total += f.UncompressedSize64
		if total > 512<<20 {
			return invalidPackage
		}
	}
	for name := range files {
		if !seen[name] {
			return invalidPackage
		}
	}
	root, err := os.OpenRoot(destination)
	if err != nil {
		return err
	}
	defer root.Close()
	for _, f := range z.File {
		if f.Mode().IsDir() {
			continue
		}
		if err = extractFile(root, f, files[f.Name]); err != nil {
			return err
		}
	}
	return nil
}

func extractFile(root *os.Root, f *zip.File, mode os.FileMode) error {
	input, err := f.Open()
	if err != nil {
		return err
	}
	defer input.Close()
	filename := filepath.FromSlash(f.Name)
	if err = root.MkdirAll(filepath.Dir(filename), 0755); err != nil {
		return err
	}
	out, err := root.OpenFile(filename, os.O_CREATE|os.O_WRONLY|os.O_EXCL, mode)
	if err != nil {
		return err
	}
	size := int64(f.UncompressedSize64)
	n, copyErr := io.Copy(out, io.LimitReader(input, size+1))
	if err = out.Close(); err != nil {
		return err
	}
	if copyErr != nil || n != size {
		return invalidPackage
	}
	return nil
}
