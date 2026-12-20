package platform

// NotchGlassPane is one painted pane in window-local points, top-left origin.
type NotchGlassPane struct {
	X, Y, Width, Height, Opacity float64
}

// NotchGlassFrame is passed synchronously to GlassBridge.swift as 30
// contiguous doubles. A nil frame detaches the renderer from its window.
type NotchGlassFrame struct {
	Shell, Results, Navigation     NotchGlassPane
	NotchHeight, Progress, Search  float64
	ShellMaterial, ResultsMaterial NotchGlassPane // fully open panes, independent of their reveals
	Effect                         float64
	IslandRadius                   float64 // nonzero for the floating panel's four rounded corners
}
