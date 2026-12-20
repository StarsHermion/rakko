import AppKit
import ObjectiveC.runtime
import QuartzCore

@MainActor
private final class GlassReveal: NSView {
    private let surface: NSView
    private let clip = CAShapeLayer()
    override var isFlipped: Bool { true }

    init(surface: NSView) {
        self.surface = surface
        super.init(frame: .zero)
        wantsLayer = true
        layer?.mask = clip
        addSubview(surface)
    }

    required init?(coder: NSCoder) { nil }

    func update(material: CGRect, reveal: CGRect, radius: CGFloat, opacity: CGFloat = 1) -> Bool {
        let needsPreparation = isHidden || frame.size != material.size || reveal.isEmpty
        isHidden = material.isEmpty
        guard !isHidden else { return false }
        if frame != material { frame = material }
        if surface.frame != bounds {
            surface.frame = bounds
            clip.frame = bounds
        }
        if alphaValue != opacity { alphaValue = opacity }

        if reveal.isEmpty {
            clip.path = nil
        } else if reveal == material {
            clip.path = CGPath(rect: bounds, transform: nil)
        } else {
            let local = reveal.offsetBy(dx: -material.minX, dy: -material.minY)
            clip.path = CGPath(roundedRect: local, cornerWidth: radius, cornerHeight: radius, transform: nil)
        }
        return needsPreparation
    }
}

@MainActor
private final class GlassShadowView: NSView {
    private let caster = CALayer()
    private let outside = CAShapeLayer()
    override var isFlipped: Bool { true }

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        caster.shadowColor = NSColor.black.cgColor
        caster.shadowOpacity = 0.24
        caster.shadowRadius = 8
        caster.shadowOffset = CGSize(width: 0, height: 3)
        outside.fillRule = .evenOdd
        layer?.addSublayer(caster)
        layer?.mask = outside
    }

    required init?(coder: NSCoder) { nil }

    func update(path: CGPath, opacity: CGFloat) {
        let mask = CGMutablePath()
        mask.addRect(bounds)
        mask.addPath(path)
        caster.frame = bounds
        caster.shadowPath = path
        outside.frame = bounds
        outside.path = mask
        layer?.opacity = Float(opacity)
    }
}

private struct GlassShadowOutline {
    let path: CGPath
    let opacity: CGFloat

    init(path: CGPath, opacity: CGFloat) {
        self.path = path
        self.opacity = opacity
    }

    init?(box: CGRect, radius: CGFloat, opacity: CGFloat) {
        guard !box.isEmpty, opacity > 0 else { return nil }
        self.init(path: CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil), opacity: opacity)
    }
}

@MainActor
private final class GlassShadows: NSPanel {
    private static let margin: CGFloat = 20
    private let hostView = NSView()
    private let panes = (0..<3).map { _ in GlassShadowView(frame: .zero) }

    init(window: NSWindow) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = window.level
        collectionBehavior = window.collectionBehavior
        animationBehavior = .none
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        contentView = hostView
        for pane in panes { hostView.addSubview(pane) }
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    func update(window: NSWindow, outlines: [GlassShadowOutline?]) {
        let margin = Self.margin
        let fullFrame = window.frame.insetBy(dx: -margin, dy: -margin)
        if frame != fullFrame { setFrame(fullFrame, display: false) }
        var padding = CGAffineTransform(translationX: margin, y: margin)
        for (pane, outline) in zip(panes, outlines) {
            guard let outline, let path = outline.path.copy(using: &padding) else {
                pane.isHidden = true
                continue
            }
            if pane.frame != hostView.bounds { pane.frame = hostView.bounds }
            pane.update(path: path, opacity: outline.opacity)
            pane.isHidden = false
        }
        if parent == nil { window.addChildWindow(self, ordered: .below) }
        if !isVisible { order(.below, relativeTo: window.windowNumber) }
    }

    func hide() {
        parent?.removeChildWindow(self)
        if isVisible { orderOut(nil) }
    }
}

@MainActor
private final class NotchGlassBackdrop: NSView {
    static var association: UInt8 = 0

    private let shellGlass: SoftGlassEffectView = GlassEnhancements.supported
        ? FocusStableGlassView() : SoftGlassEffectView()
    private let shell: GlassReveal
    private let shade = NotchShade()
    private let resultsGlass = SmokeGlassSurface(cornerRadius: 28)
    private let results: GlassReveal
    private let originalNavigation = SmokeGlassSurface(cornerRadius: 18, tunesSystemFilterUpdates: true)
    private let trayNavigation = SmokeGlassSurface(cornerRadius: 18, tunesSystemFilterUpdates: true, matchesTray: true)
    private var effect: GlassEffect = .standard
    private var shadows: GlassShadows?
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        shell = GlassReveal(surface: shellGlass)
        results = GlassReveal(surface: resultsGlass)
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        ExpandedMenuGlass.apply(to: shellGlass)
        trayNavigation.effect = .deep
        for view in [shell, shade, results, originalNavigation, trayNavigation] {
            view.isHidden = true
            addSubview(view)
        }
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func detach(from window: NSWindow) {
        shadows?.hide()
        shadows = nil
        removeFromSuperview()
        objc_setAssociatedObject(window, &Self.association, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    // NotchGlassFrame in Go: three panes (5 doubles each), three shell
    // fields, two material panes, style and radius. Read only during this call.
    func update(_ values: UnsafePointer<Double>) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let selected: GlassEffect = values[28] == 2 ? .deep : .standard
        if effect != selected {
            effect = selected
            shade.effect = effect
            resultsGlass.effect = effect
        }
        let progress = values[16]
        let page: GlassPage = values[17] == 1 ? .search : .tray
        let box = paneFrame(values, at: 0)
        let material = paneFrame(values, at: 18)
        let island = values[29] > 0
        let radius: CGFloat = island ? values[29] : (page == .search ? 23 : 20)
        let revealRadius = min(island ? radius : radius * progress, box.width / 2, box.height / 2)
        let materialRadius = min(radius, material.width / 2, material.height / 2)
        let radiusChanged = !material.isEmpty && shellGlass.cornerRadius != materialRadius
        let shellNeedsPreparation = shell.update(material: material, reveal: box, radius: revealRadius)
        if radiusChanged { shellGlass.cornerRadius = materialRadius }
        if shellNeedsPreparation || radiusChanged {
            shellGlass.layoutSubtreeIfNeeded()
            shellGlass.prepareBackdrop()
        }
        shade.isHidden = box.isEmpty
        var shellShadow: GlassShadowOutline?
        if !shade.isHidden {
            let ear = island ? 0 : 7 * progress
            shade.frame = box.insetBy(dx: -ear, dy: 0)
            let outline = shade.shape(width: box.width, height: box.height, notchHeight: values[15],
                                      radius: revealRadius, progress: progress, page: page, island: island)
            if effect == .deep, progress > 0 {
                var shift = CGAffineTransform(translationX: shade.frame.minX, y: shade.frame.minY)
                if let path = outline.copy(using: &shift) { shellShadow = GlassShadowOutline(path: path, opacity: progress) }
            }
        }
        let resultsShadow = placeResults(values)
        let navShadow = placeNavigation(values)
        if effect == .deep, let window, window.isVisible, shellShadow != nil || resultsShadow != nil || navShadow != nil {
            if shadows == nil { shadows = GlassShadows(window: window) }
            shadows?.update(window: window, outlines: [shellShadow, resultsShadow, navShadow])
        } else {
            shadows?.hide()
        }
    }

    private func placeResults(_ values: UnsafePointer<Double>) -> GlassShadowOutline? {
        let box = paneFrame(values, at: 5)
        let target = paneFrame(values, at: 23)
        // A smaller result batch can arrive during the spring. Keep the old
        // backing glass until the reveal fits inside the new target.
        let width = box.width > target.width ? max(results.frame.width, box.width) : target.width
        let height = box.height > target.height ? max(results.frame.height, box.height) : target.height
        let material = CGRect(x: target.midX - width / 2, y: target.minY, width: width, height: height)
        let opacity = box.isEmpty ? 1 : values[9]
        let radius = min(resultsGlass.cornerRadius, box.width / 2, box.height / 2)
        if results.update(material: material, reveal: box, radius: radius, opacity: opacity) {
            resultsGlass.prepareBackdrop()
        }
        return effect == .deep ? GlassShadowOutline(box: box, radius: radius, opacity: opacity) : nil
    }

    private func paneFrame(_ values: UnsafePointer<Double>, at offset: Int) -> NSRect {
        NSRect(x: values[offset], y: values[offset + 1], width: values[offset + 2], height: values[offset + 3])
    }

    private func placeNavigation(_ values: UnsafePointer<Double>) -> GlassShadowOutline? {
        let navigation = effect == .deep ? trayNavigation : originalNavigation
        let inactiveNavigation = effect == .deep ? originalNavigation : trayNavigation
        inactiveNavigation.isHidden = true
        let frame = paneFrame(values, at: 10)
        let opacity = values[14]
        let needsPreparation = navigation.isHidden || navigation.frame.size != frame.size
        navigation.isHidden = frame.isEmpty || opacity <= 0
        guard !navigation.isHidden else { return nil }
        if navigation.frame != frame { navigation.frame = frame }
        if navigation.alphaValue != opacity { navigation.alphaValue = opacity }
        // Tune on layout and first display; observing filter changes and
        // writing them back makes AppKit and the app compete for the layer.
        if needsPreparation { navigation.prepareBackdrop() }
        return effect == .deep ? GlassShadowOutline(box: frame, radius: navigation.cornerRadius, opacity: opacity) : nil
    }
}

@_cdecl("rakko_install_notch_glass")
public func installNotchGlass(_ rawWindow: UnsafeMutableRawPointer?) -> Int32 {
    guard let rawWindow, Thread.isMainThread else { return 0 }
    let address = UInt(bitPattern: rawWindow)
    return MainActor.assumeIsolated {
        let window = Unmanaged<NSWindow>.fromOpaque(UnsafeRawPointer(bitPattern: address)!).takeUnretainedValue()
        if objc_getAssociatedObject(window, &NotchGlassBackdrop.association) != nil { return 1 }
        guard let root = window.contentView, let surface = root.subviews.first else { return 0 }
        let backdrop = NotchGlassBackdrop(frame: root.bounds)
        root.addSubview(backdrop, positioned: .below, relativeTo: surface)
        objc_setAssociatedObject(window, &NotchGlassBackdrop.association, backdrop, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return 1
    }
}

@_cdecl("rakko_update_notch_glass")
public func updateNotchGlass(_ rawWindow: UnsafeMutableRawPointer?, _ values: UnsafePointer<Double>?) {
    guard let rawWindow, Thread.isMainThread else { return }
    let windowAddress = UInt(bitPattern: rawWindow)
    let frameAddress = UInt(bitPattern: values)
    MainActor.assumeIsolated {
        let window = Unmanaged<NSWindow>.fromOpaque(UnsafeRawPointer(bitPattern: windowAddress)!).takeUnretainedValue()
        let backdrop = objc_getAssociatedObject(window, &NotchGlassBackdrop.association) as? NotchGlassBackdrop
        if let frame = UnsafePointer<Double>(bitPattern: frameAddress) {
            backdrop?.update(frame)
        } else {
            backdrop?.detach(from: window)
        }
    }
}
