//go:build !darwin && !windows

package updates

func elevated() bool                         { return true }
func processPath(pid int) string             { return "" }
func verifyPackage(dir, version string) bool { return false }
