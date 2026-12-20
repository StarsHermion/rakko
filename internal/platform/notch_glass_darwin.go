//go:build darwin

package platform

//go:generate sh ../../native-glass/build.sh

import (
	"log"
	"os"
	"path/filepath"
	"sync"

	"github.com/ebitengine/purego"
	"github.com/ebitengine/purego/objc"
)

var (
	notchGlassOnce    sync.Once
	installNotchGlass func(uintptr) int32
	updateNotchGlass  func(uintptr, *NotchGlassFrame)
)

func NotchGlassAvailable() bool {
	notchGlassOnce.Do(func() {
		// NSGlassEffectView was introduced in macOS 26. Never load the
		// newer deployment target on systems without this class.
		if objc.GetClass("NSGlassEffectView") == 0 {
			return
		}
		exe, err := os.Executable()
		if err != nil {
			return
		}
		library := filepath.Join(filepath.Dir(exe), "..", "Resources", "RakkoGlass.dylib")
		// Unbundled builds and headless tests use the existing painter.
		if _, err := os.Stat(library); err != nil {
			return
		}
		handle, err := purego.Dlopen(library, purego.RTLD_NOW|purego.RTLD_LOCAL)
		if err != nil {
			log.Printf("Rakko liquid glass: %v", err)
			return
		}
		install, installErr := purego.Dlsym(handle, "rakko_install_notch_glass")
		update, updateErr := purego.Dlsym(handle, "rakko_update_notch_glass")
		if installErr != nil || updateErr != nil {
			log.Printf("Rakko liquid glass: bridge unavailable (%v, %v)", installErr, updateErr)
			_ = purego.Dlclose(handle)
			return
		}
		purego.RegisterFunc(&installNotchGlass, install)
		purego.RegisterFunc(&updateNotchGlass, update)
	})
	return installNotchGlass != nil
}

func InstallNotchGlass(window uintptr) bool {
	return window != 0 && NotchGlassAvailable() && installNotchGlass(window) == 1
}

func UpdateNotchGlass(window uintptr, frame *NotchGlassFrame) {
	if window != 0 && updateNotchGlass != nil {
		updateNotchGlass(window, frame)
	}
}
