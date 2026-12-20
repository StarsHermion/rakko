//go:build !darwin

package platform

func NotchGlassAvailable() bool                  { return false }
func InstallNotchGlass(uintptr) bool             { return false }
func UpdateNotchGlass(uintptr, *NotchGlassFrame) {}
