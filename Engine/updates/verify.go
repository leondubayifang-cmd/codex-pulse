package updates

import (
	"os"
	"path/filepath"
	"runtime"
	"strings"
)

func samePath(a, b string) bool {
	if !filepath.IsAbs(a) || !filepath.IsAbs(b) {
		return false
	}
	first, err := filepath.EvalSymlinks(a)
	if err != nil {
		return false
	}
	second, err := filepath.EvalSymlinks(b)
	if err != nil {
		return false
	}
	return first == second || (runtime.GOOS == "windows" && strings.EqualFold(first, second))
}

func names() (target, host, helper string) {
	if runtime.GOOS == "windows" {
		return winHost, winHost, winHelper
	}
	return bundle, macHost, macHelper
}

// The host path in the message is only a claim. Bind it to both actual
// running images and the standard package layout before downloading anything.
func targetDirectory(target, host, helper string) (string, bool) {
	name, hostName, helperName := names()
	if !filepath.IsAbs(target) || filepath.Clean(target) != target || filepath.Base(target) != name ||
		strings.HasPrefix(target, `\\`) {
		return "", false
	}
	dir, err := filepath.EvalSymlinks(filepath.Dir(target))
	if err != nil {
		return "", false
	}
	if !samePath(host, filepath.Join(dir, hostName)) || !samePath(helper, filepath.Join(dir, helperName)) {
		return "", false
	}
	for _, leaf := range []string{name, hostName, helperName} {
		for rel := filepath.FromSlash(leaf); rel != "."; rel = filepath.Dir(rel) {
			info, err := os.Lstat(filepath.Join(dir, rel))
			if err != nil || info.Mode()&os.ModeSymlink != 0 {
				return "", false
			}
		}
	}
	return dir, true
}
