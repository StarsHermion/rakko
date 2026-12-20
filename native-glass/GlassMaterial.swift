import AppKit
import ObjectiveC.runtime
import QuartzCore

// Optional tuning relies on AppKit internals. Unknown major versions
// use the public NSGlassEffectView material without runtime overrides.
enum GlassEnhancements {
    static let supported = (26...27).contains(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
}

enum GlassPage {
    case tray
    case search
}

enum GlassEffect {
    case standard
    case deep
}

@MainActor
final class GlassEdgeHighlight {
    let layer = CALayer()
    var effect: GlassEffect = .standard
    private let highlight = CAGradientLayer()
    private let falloff = CAGradientLayer()
    private let stroke = CAShapeLayer()
    private let innerContour = CAShapeLayer()

    init() {
        highlight.startPoint = CGPoint(x: 0, y: 0.5)
        highlight.endPoint = CGPoint(x: 1, y: 0.5)
        highlight.locations = [0, 0.20, 0.48, 0.74, 1]
        falloff.startPoint = CGPoint(x: 0.5, y: 0)
        falloff.endPoint = CGPoint(x: 0.5, y: 1)
        falloff.colors = [0, 0, 0.12, 0.57, 1].map { NSColor.white.withAlphaComponent($0).cgColor }
        stroke.fillColor = nil
        stroke.strokeColor = NSColor.white.cgColor
        stroke.lineCap = .round
        highlight.mask = stroke
        // The thin contour gives the highlight contrast against white backdrops.
        innerContour.fillColor = nil
        innerContour.lineWidth = 1.15
        layer.addSublayer(innerContour)
        layer.addSublayer(highlight)
        layer.mask = falloff
    }

    func updateAppearance(_ appearance: NSAppearance) {
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let strength: CGFloat
        if effect == .deep {
            stroke.lineWidth = 1.25
            innerContour.isHidden = false
            innerContour.strokeColor = NSColor.black.withAlphaComponent(dark ? 0.06 : 0.08).cgColor
            strength = dark ? 0.30 : 0.49
        } else {
            stroke.lineWidth = 0.7
            innerContour.isHidden = true
            strength = dark ? 0.19 : 0.33
        }
        highlight.colors = [0.27, 0.72, 1, 0.81, 0.26].map { NSColor.white.withAlphaComponent($0 * strength).cgColor }
    }

    func update(around frame: CGRect, in bounds: CGRect, cornerRadius: CGFloat, opacity: CGFloat = 1) {
        guard bounds.height > 0 else { return }
        let edgeInset = effect == .deep ? stroke.lineWidth / 2 + 0.175 : 0.65
        let inset = min(edgeInset, cornerRadius)
        let radius = cornerRadius - inset
        layer.frame = bounds
        falloff.frame = bounds
        highlight.frame = bounds
        stroke.frame = bounds
        innerContour.frame = bounds
        stroke.path = CGPath(roundedRect: frame.insetBy(dx: inset, dy: inset),
                             cornerWidth: radius, cornerHeight: radius, transform: nil)
        innerContour.path = stroke.path
        let fadeStart = frame.maxY - cornerRadius - bounds.minY - 1
        let start = max(0, min(fadeStart / bounds.height, 0.99))
        let range = 1 - start
        falloff.locations = [0, start, start + range * 0.45, start + range * 0.83, 1]
            .map { NSNumber(value: Double($0)) }
        layer.opacity = Float(opacity)
    }
}

@MainActor
final class NotchShade: NSView {
    private let gradient = CAGradientLayer()
    private let clip = CAShapeLayer()
    private let rim = GlassEdgeHighlight()
    var effect: GlassEffect = .standard {
        didSet {
            rim.effect = effect
            rim.updateAppearance(effectiveAppearance)
        }
    }
    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        gradient.startPoint = CGPoint(x: 0.5, y: 0)
        gradient.endPoint = CGPoint(x: 0.5, y: 1)
        gradient.mask = clip
        layer?.addSublayer(gradient)
        layer?.addSublayer(rim.layer)
        rim.updateAppearance(effectiveAppearance)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rim.updateAppearance(effectiveAppearance)
        CATransaction.commit()
    }

    private func notchOutline(width: CGFloat, height: CGFloat, radius: CGFloat, ear: CGFloat) -> CGPath {
        let x = ear
        let right = x + width
        let bottom = height
        let k: CGFloat = 0.55228475

        let lowerEdge = CGMutablePath()
        lowerEdge.move(to: CGPoint(x: x, y: bottom - radius))
        lowerEdge.addCurve(to: CGPoint(x: x + radius, y: bottom),
                           control1: CGPoint(x: x, y: bottom - radius * (1 - k)),
                           control2: CGPoint(x: x + radius * (1 - k), y: bottom))
        lowerEdge.addLine(to: CGPoint(x: right - radius, y: bottom))
        lowerEdge.addCurve(to: CGPoint(x: right, y: bottom - radius),
                           control1: CGPoint(x: right - radius * (1 - k), y: bottom),
                           control2: CGPoint(x: right, y: bottom - radius * (1 - k)))

        let outline = CGMutablePath()
        outline.addPath(lowerEdge)
        outline.addLine(to: CGPoint(x: right, y: ear))
        outline.addQuadCurve(to: CGPoint(x: right + ear, y: 0), control: CGPoint(x: right, y: 0))
        outline.addLine(to: .zero)
        outline.addQuadCurve(to: CGPoint(x: x, y: ear), control: CGPoint(x: x, y: 0))
        outline.closeSubpath()
        return outline
    }

    func shape(width: CGFloat, height: CGFloat, notchHeight: CGFloat, radius: CGFloat, progress: CGFloat,
               page: GlassPage, island: Bool) -> CGPath {
        let ear = island ? 0 : 7 * progress
        let panel = CGRect(x: ear, y: 0, width: width, height: height)
        let outline = island
            ? CGPath(roundedRect: panel, cornerWidth: radius, cornerHeight: radius, transform: nil)
            : notchOutline(width: width, height: height, radius: radius, ear: ear)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        clip.frame = bounds
        clip.path = outline
        let notchEnd = (notchHeight + 1) / height
        let blackEnd = min(effect == .deep ? max(notchEnd, 0.40) : notchEnd, 0.998)
        let transition = 1 - blackEnd
        let offsets: [CGFloat]
        let transmission: [CGFloat]
        if page == .search {
            offsets = [0, 0.17, 0.35, 0.55, 0.74, 0.90, 1]
            transmission = [0, 0.04, 0.14, 0.33, 0.56, 0.73, 0.82]
        } else if effect == .deep {
            offsets = [0, 0.16, 0.40, 0.70, 1]
            transmission = [0, 0.04, 0.21, 0.49, ExpandedMenuGlass.trayEdgeTransmission]
        } else {
            offsets = [0, 0.16, 1]
            transmission = [0, 0.45, ExpandedMenuGlass.trayEdgeTransmission]
        }
        let stops = [CGFloat.zero] + offsets.map { blackEnd + transition * $0 }
        let opacities = [CGFloat(1)] + transmission.map { 1 - $0 * progress }
        gradient.locations = stops.map { NSNumber(value: Double($0)) }
        gradient.colors = opacities.map {
            NSColor.black.withAlphaComponent($0).cgColor
        }
        rim.update(around: panel, in: bounds, cornerRadius: radius, opacity: progress)
        CATransaction.commit()
        return outline
    }
}

@MainActor
enum ExpandedMenuGlass {
    static let trayEdgeTransmission: CGFloat = 0.67

    static func apply(to glass: SoftGlassEffectView) {
        glass.style = .clear
        glass.appearance = NSAppearance(named: .darkAqua)
        glass.blurRadius = 2.5
        // Use the expanded menu's clear face.
        glass.clearsFaceTint = true
        glass.backdropParameters = [
            "inputFaceColorMatrixBlack": 0.075, "inputFaceColorMatrixWhite": 1.15,
            "inputInnerRefractionAmount": -63, "inputInnerRefractionHeight": 20,
            "inputBlurOpacity1": 0.40, "inputBlurOpacity2": 0.40,
            "inputClamp": 1.375824,
        ]
    }
}

@MainActor
class SoftGlassEffectView: NSGlassEffectView {
    var blurRadius = 2.5
    var backdropParameters: [String: Double] = [:]
    var clearsFaceTint = false
    var tunesSystemFilterUpdates = false

    override func layout() {
        super.layout()
        refreshBackdrop()
    }

    func refreshBackdrop() {
        // AppKit installs the backdrop at the end of the layout pass.
        DispatchQueue.main.async { [weak self] in
            self?.prepareBackdrop()
        }
    }

    func prepareBackdrop() {
        guard GlassEnhancements.supported, let layer, !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency else { return }
        let tuning = GlassBackdropTuning(blurRadius: blurRadius, parameters: backdropParameters, clearsFaceTint: clearsFaceTint)
        tuneBackdrop(in: layer, with: tuning)
    }

    private func tuneBackdrop(in layer: CALayer, with tuning: GlassBackdropTuning) {
        if let filters = layer.filters {
            let (matched, replacement) = tuning.apply(to: filters)
            if matched {
                if tunesSystemFilterUpdates { tuning.install(on: layer) }
                if let replacement { layer.filters = replacement }
                return
            }
        }
        layer.sublayers?.forEach { tuneBackdrop(in: $0, with: tuning) }
    }
}

private final class GlassBackdropTuning: NSObject {
    // The address is the association key. The value is never written.
    nonisolated(unsafe) private static var association: UInt8 = 0
    private let blurRadius: Double
    private let parameters: [String: Double]
    private let clearsFaceTint: Bool

    init(blurRadius: Double, parameters: [String: Double], clearsFaceTint: Bool) {
        self.blurRadius = blurRadius
        self.parameters = parameters
        self.clearsFaceTint = clearsFaceTint
    }

    // Copy the native filter, keeping its material, tint, and system defaults
    // for every input Rakko does not tune.
    func apply(to filters: [Any]) -> (matched: Bool, replacement: [Any]?) {
        let radiusKey = "inputBlurRadius"
        let inputKeys = NSSelectorFromString("inputKeys")
        for (index, entry) in filters.enumerated() {
            guard let filter = entry as? NSObject,
                  filter.responds(to: inputKeys),
                  let keys = filter.value(forKey: "inputKeys") as? [String],
                  keys.contains("inputInnerRefractionAmount"), keys.contains(radiusKey),
                  let radius = filter.value(forKey: radiusKey) as? NSNumber else { continue }
            var updates: [String: Any] = parameters.filter { key, value in
                guard keys.contains(key), let current = filter.value(forKey: key) as? NSNumber else { return false }
                return abs(current.doubleValue - value) > 0.001
            }
            if radius.doubleValue < blurRadius { updates[radiusKey] = blurRadius }
            let faceTintKey = "inputFaceColorMatrixFillColor"
            if clearsFaceTint, keys.contains(faceTintKey), let tint = filter.value(forKey: faceTintKey) {
                let clear = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0)
                if !CFEqual(tint as CFTypeRef, clear) { updates[faceTintKey] = clear }
            }
            guard !updates.isEmpty, filter.responds(to: NSSelectorFromString("copyWithZone:")),
                  let copy = filter.copy() as? NSObject, copy !== filter else { return (true, nil) }
            for (key, value) in updates { copy.setValue(value, forKey: key) }
            var replacement = filters
            replacement[index] = copy
            return (true, replacement)
        }
        return (false, nil)
    }

    // AppKit submits new filters as the toolbar's backdrop changes. Tune the
    // array before the original setter so the default fill never renders in
    // between writes. Only the toolbar's backdrop layer uses this subclass.
    func install(on layer: CALayer) {
        guard objc_getAssociatedObject(layer, &Self.association) == nil,
              let base = object_getClass(layer) else { return }
        let name = "RakkoTunedBackdrop_" + NSStringFromClass(base)
        let subclass: AnyClass
        if let existing = NSClassFromString(name) {
            guard class_getSuperclass(existing) === base else { return }
            subclass = existing
        } else {
            let selector = #selector(setter: CALayer.filters)
            guard let method = class_getInstanceMethod(base, selector),
                  let newClass = objc_allocateClassPair(base, name, 0) else { return }
            typealias Setter = @convention(c) (AnyObject, Selector, NSArray?) -> Void
            let original = unsafeBitCast(method_getImplementation(method), to: Setter.self)
            let setFilters: @convention(block) (AnyObject, NSArray?) -> Void = { object, filters in
                let tuning = objc_getAssociatedObject(object, &GlassBackdropTuning.association) as? GlassBackdropTuning
                let replacement = (filters as? [Any]).flatMap { tuning?.apply(to: $0).replacement }
                original(object, selector, replacement.map { $0 as NSArray } ?? filters)
            }
            let implementation = imp_implementationWithBlock(setFilters)
            guard class_addMethod(newClass, selector, implementation, method_getTypeEncoding(method)) else {
                imp_removeBlock(implementation)
                objc_disposeClassPair(newClass)
                return
            }
            objc_registerClassPair(newClass)
            subclass = newClass
        }
        objc_setAssociatedObject(layer, &Self.association, self, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        object_setClass(layer, subclass)
    }
}

@MainActor
final class FocusStableGlassView: SoftGlassEffectView {
    // AppKit subdues the material when its window loses key status. Keep the
    // current material on that transition while letting the panel release focus.
    @objc(_windowChangedKeyState)
    private func windowKeyStateChanged() {
        guard window?.isKeyWindow != false else { return }
        let selector = #selector(windowKeyStateChanged)
        guard let method = class_getInstanceMethod(NSGlassEffectView.self, selector),
              method_getNumberOfArguments(method) == 2 else { return }
        typealias KeyStateUpdate = @convention(c) (AnyObject, Selector) -> Void
        let update = unsafeBitCast(method_getImplementation(method), to: KeyStateUpdate.self)
        update(self, selector)
    }
}

@MainActor
final class SmokeGlassSurface: NSView {
    private let glass: SoftGlassEffectView = GlassEnhancements.supported
        ? FocusStableGlassView() : SoftGlassEffectView()
    private let smoke = CAGradientLayer()
    private let rim = GlassEdgeHighlight()
    override var isFlipped: Bool { true }
    var cornerRadius: CGFloat { glass.cornerRadius }
    var effect: GlassEffect = .standard {
        didSet {
            rim.effect = effect
            rim.updateAppearance(effectiveAppearance)
            needsLayout = true
        }
    }

    init(cornerRadius: CGFloat, tunesSystemFilterUpdates: Bool = false, matchesTray: Bool = false) {
        super.init(frame: .zero)
        wantsLayer = true
        glass.style = .clear
        glass.appearance = NSAppearance(named: .darkAqua)
        glass.cornerRadius = cornerRadius
        glass.blurRadius = 3.15
        glass.clearsFaceTint = true
        glass.tunesSystemFilterUpdates = tunesSystemFilterUpdates
        glass.backdropParameters = [
            "inputFaceColorMatrixBlack": 0.075, "inputFaceColorMatrixWhite": 1.15,
            "inputInnerRefractionAmount": -65, "inputInnerRefractionHeight": 20,
            "inputBlurOpacity1": 0.40, "inputBlurOpacity2": 0.40,
            "inputClamp": 1.375824,
        ]
        if matchesTray { ExpandedMenuGlass.apply(to: glass) }

        smoke.startPoint = CGPoint(x: 0.5, y: 0)
        smoke.endPoint = CGPoint(x: 0.5, y: 1)
        smoke.locations = [0, 0.55, 1]
        smoke.colors = [0.53, 0.44, 0.34].map { NSColor(white: 0.035, alpha: $0).cgColor }
        if matchesTray {
            let tint = NSColor.black.withAlphaComponent(1 - ExpandedMenuGlass.trayEdgeTransmission).cgColor
            smoke.locations = nil
            smoke.colors = [tint, tint]
        }
        smoke.cornerRadius = cornerRadius
        smoke.cornerCurve = .continuous
        let content = GlassSurfaceContent()
        content.wantsLayer = true
        content.layer?.insertSublayer(smoke, at: 0)
        content.autoresizingMask = [.width, .height]
        glass.contentView = content
        addSubview(glass)

        rim.layer.zPosition = 1
        layer?.addSublayer(rim.layer)
        rim.updateAppearance(effectiveAppearance)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rim.updateAppearance(effectiveAppearance)
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        glass.frame = bounds
        guard bounds.width > 2, bounds.height > 2 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        smoke.frame = bounds
        rim.update(around: bounds, in: bounds, cornerRadius: glass.cornerRadius)
        CATransaction.commit()
    }

    func prepareBackdrop() {
        layoutSubtreeIfNeeded()
        glass.layoutSubtreeIfNeeded()
        glass.prepareBackdrop()
    }
}

@MainActor
private final class GlassSurfaceContent: NSView {
    override var isFlipped: Bool { true }
}
