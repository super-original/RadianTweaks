import AppKit
import SwiftUI

private final class ThemeLayer: CALayer {
    // Repeat one fixed tile so the texture stays still during edits and resizing.
    private static let tile: CGImage = {
        let bytes = (0..<(256*256)).map { _ in UInt8.random(in: 0...255) }
        return CGImage(width: 256, height: 256, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 256,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: CGDataProvider(data: Data(bytes) as CFData)!,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }()
    private let rows = CAReplicatorLayer()
    let grain = CALayer()
    private let columns = CAReplicatorLayer()
    private let tileLayer = CALayer()

    override init() {
        super.init()
        masksToBounds = true
        tileLayer.contents = Self.tile
        columns.addSublayer(tileLayer)
        rows.addSublayer(columns)
        // A separate blend keeps grain visible even when the selected tint is gray.
        grain.masksToBounds = true
        grain.compositingFilter = "overlayBlendMode"
        grain.zPosition = 2
        grain.addSublayer(rows)
    }

    func setGrain(_ amount: Double, scale: CGFloat) {
        let step = 256 / scale
        if grain.superlayer !== superlayer { superlayer?.addSublayer(grain) }
        grain.frame = frame
        grain.opacity = Float(amount * 0.22) * opacity
        rows.frame = bounds
        rows.instanceCount = max(1, Int(ceil(bounds.height / step)))
        rows.instanceTransform = CATransform3DMakeTranslation(0, step, 0)
        columns.frame = CGRect(x: 0, y: 0, width: bounds.width, height: step)
        columns.instanceCount = max(1, Int(ceil(bounds.width / step)))
        columns.instanceTransform = CATransform3DMakeTranslation(step, 0, 0)
        tileLayer.frame = CGRect(x: 0, y: 0, width: step, height: step)
    }

    var space: Int?
    private weak var cutout: CAShapeLayer?
    private var pathObservation: NSKeyValueObservation?

    // Radian can finish restoring the sidebar after laying out the material.
    // Its page cutout changes even when the frame itself never changes size.
    func follow(_ shape: CAShapeLayer?) {
        if shape !== cutout {
            pathObservation?.invalidate()
            cutout = shape
            pathObservation = shape?.observe(\.path) { [weak self] source, _ in
                self?.syncMasks(source.path)
            }
        }
        syncMasks(shape?.path)
    }

    private func syncMasks(_ path: CGPath?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for target in [self, grain] {
            guard let path else { target.mask = nil; continue }
            let mask = target.mask as? CAShapeLayer ?? CAShapeLayer()
            mask.frame = target.bounds
            mask.fillRule = .evenOdd
            mask.path = path
            if target.mask !== mask { target.mask = mask }
        }
    }

    func remove() {
        pathObservation?.invalidate()
        grain.removeFromSuperlayer()
        removeFromSuperlayer()
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }
}

@objc final class RTBrowserTheme: NSObject {
    private static let key = "browserThemePalette"
    private static var popover: ThemePopover?
    private static weak var editingWindow: NSWindow?
    private static let frames = NSHashTable<NSView>.weakObjects()
    private static var transitioning = false
    private final class Theme {
        var palette: BrowserPalette
        var textures: [Bool: CGImage] = [:]
        init(_ palette: BrowserPalette) { self.palette = palette }
    }
    private static var themes: [Int: Theme] = [:]
    private static let originals = NSMapTable<NSWindow, SavedAppearance>.weakToStrongObjects()
    private final class SavedAppearance {
        let value: NSAppearance?
        init(_ window: NSWindow) { value = window.appearance }
    }

    private static func space(_ window: NSWindow) -> Int? {
        Spaces.shown(in: window, state: ())?.intValue
    }

    private static func theme(_ id: Int) -> Theme {
        if let cached = themes[id] { return cached }
        func load(_ name: String) -> BrowserPalette? {
            guard let data = RTDefaults().data(forKey: name),
                  let saved = try? JSONDecoder().decode(BrowserPalette.self, from: data), saved.valid else { return nil }
            return saved
        }
        let result = Theme(load("\(key).\(id)") ?? load(key) ?? BrowserPalette())
        themes[id] = result
        return result
    }

    static func save(_ palette: BrowserPalette, in id: Int) {
        let current = theme(id)
        let old = current.palette
        guard old != palette, palette.valid else { return }
        current.palette = palette
        if old.points != palette.points { current.textures.removeAll(keepingCapacity: true) }
        transitioning = old.mode != palette.mode || old.points.count != palette.points.count ||
            (old.points != palette.points && BrowserPalette.presets.contains(palette.points))
        defer { transitioning = false }
        RTDefaults().set(try? JSONEncoder().encode(palette), forKey: "\(key).\(id)")
        if old.mode != palette.mode { popover?.appearance = appearance(palette) }
        guard RTPatchOn("browserTheme") else { return }
        for view in frames.allObjects where view.window.flatMap(space) == id { update(view) }
    }

    private static func appearance(_ palette: BrowserPalette) -> NSAppearance? {
        switch palette.mode {
        case .system: return nil
        case .dark: return NSAppearance(named: .darkAqua)
        case .light: return NSAppearance(named: .aqua)
        }
    }

    private static func show(for window: NSWindow, at anchor: NSView, point: NSPoint, sidebar: NSView? = nil) {
        guard let id = space(window) else { return }
        popover?.close()
        let palette = theme(id).palette
        let popup = ThemePopover(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        popup.appearance = appearance(palette)
        popover = popup
        editingWindow = window
        popup.present(ThemeEditor(palette: palette, space: id), from: anchor, point: point, sidebar: sidebar)
    }

    static func customize() {
        let sidebars: [NSView] = RTViews(RTRadianSidebar)
        guard let window = NSApp.orderedWindows.first(where: { w in sidebars.contains { $0.window === w } }) else {
            NSSound.beep()
            return
        }
        if let event = NSApp.currentEvent, let view = event.window?.contentView, event.window !== window {
            let p = view.convert(event.locationInWindow, from: nil)
            show(for: window, at: view, point: p)
        } else if let sidebar = sidebars.first(where: { $0.window === window }) {
            present(sidebar)
        }
    }

    private static func present(_ sidebar: NSView) {
        guard let window = sidebar.window, let shell = window.contentView else { return }
        let center = sidebar.convert(NSPoint(x: sidebar.bounds.maxX, y: sidebar.bounds.midY), to: shell)
        show(for: window, at: shell, point: center, sidebar: sidebar)
    }

    @objc static func extend(_ menu: NSMenu, from hit: NSView) {
        guard let sidebar = RTViews(RTRadianSidebar).first(where: { hit.isDescendant(of: $0) }),
              !menu.items.contains(where: { $0.action == #selector(openEditor(_:)) }) else { return }
        let item = NSMenuItem(title: "Customize…", action: #selector(openEditor(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = sidebar
        item.image = NSImage(systemSymbolName: "paintpalette", accessibilityDescription: nil)
        menu.addItem(.separator())
        menu.addItem(item)
    }

    @objc private static func openEditor(_ item: NSMenuItem) {
        guard let sidebar = item.representedObject as? NSView else { return }
        DispatchQueue.main.async { present(sidebar) }
    }

    @objc static func refresh(_ window: NSWindow) {
        guard let id = space(window) else { return }
        for view in frames.allObjects where view.window === window && layer(in: view)?.space != id {
            update(view)
        }
    }

    // Radian composites its translucent glyphs separately from the glass.
    // Scale their live alpha (including hover/disabled states) without
    // overriding the individual layers or affecting the backdrop.
    @objc static func updateInk(_ view: NSView) {
        guard let layer = view.layer else { return }
        let light = view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
        var navigation = false
        var ancestor = view.superview
        while let node = ancestor, !node.isKind(of: RTClass(RTRadianSidebar)) {
            if let type = RTClass(RTRadianSidebarNavigation), node.isKind(of: type) { navigation = true }
            ancestor = node.superview
        }
        setInkContrast(layer, enabled: light && ancestor != nil && view.window != nil, navigation: navigation)
    }

    private static func setInkContrast(_ layer: CALayer, enabled: Bool, navigation: Bool = false) {
        let name = navigation ? "RTNavigationInk" : "RTSidebarInk"
        let filters = layer.filters ?? []
        let existing = filters.compactMap { ($0 as? CIFilter)?.name }.first {
            $0 == "RTSidebarInk" || $0 == "RTNavigationInk"
        }
        guard existing != (enabled ? name : nil) else { return }
        var remaining = filters
        if let existing { remaining.removeAll { ($0 as? CIFilter)?.name == existing } }
        if enabled, let filter = CIFilter(name: navigation ? "CIColorPolynomial" : "CIColorMatrix") {
            filter.name = name
            if navigation {
                // Back and Reload drop to 19% on an empty tab. Keep the
                // response monotonic, lifting 19% to 53% and 55% to 92%.
                filter.setValue(CIVector(x: 0, y: 3.6, z: -4.6, w: 2), forKey: "inputAlphaCoefficients")
            } else {
                filter.setValue(CIVector(x: 0, y: 0, z: 0, w: 1.38), forKey: "inputAVector")
            }
            remaining.append(filter)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.filters = remaining.isEmpty ? nil : remaining
        CATransaction.commit()
    }

    // Keep the native hover, selection, glass and favicon layers above the
    // additional fill. Track tile membership so unpinned rows lose the fill.
    private static let surfaces = NSMapTable<NSView, NSMutableArray>.weakToStrongObjects()

    @objc static func updateSurfaces(_ view: NSView) {
        let field = RTClass(RTRadianFieldInput).map { view.isKind(of: $0) } ?? false
        let light = view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
        var targets: [NSView] = []
        if light && view.window != nil {
            if field {
                var parent = view.superview
                while let node = parent {
                    if let type = RTClass(RTRadianSidebarOmnibox), node.isKind(of: type) { targets = [view]; break }
                    parent = node.superview
                }
            } else {
                targets = pairs(child(view, "tiles")).compactMap { $0.value as? NSView }
            }
        }
        let old = surfaces.object(forKey: view) as? [CALayer] ?? []
        if old.isEmpty && targets.isEmpty { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        var current: [CALayer] = []
        for target in targets {
            guard let host = target.layer else { continue }
            let fill = old.first { $0.superlayer === host } ?? CALayer()
            if fill.superlayer == nil {
                fill.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
                fill.backgroundColor = CGColor(gray: 0, alpha: field ? 0.08 : 0.09)
                fill.borderColor = CGColor(gray: 0, alpha: 0.13)
                fill.borderWidth = 0.75
                fill.cornerCurve = .continuous
                host.insertSublayer(fill, at: 0)
            }
            fill.frame = host.bounds
            fill.cornerRadius = field ? host.bounds.height / 2 : 12
            current.append(fill)
        }
        for fill in old where !current.contains(fill) { fill.removeFromSuperlayer() }
        if current.isEmpty { surfaces.removeObject(forKey: view) }
        else { surfaces.setObject(NSMutableArray(array: current), forKey: view) }
    }

    @objc static func enable(_ enabled: Bool) {
        if enabled {
            for view in RTViews(RTRadianFrame) { update(view) }
            for view in RTViews(RTRadianToolbarSurface) { update(view) }
            for view in RTViews(RTRadianGlassInk) { updateInk(view) }
            for view in RTViews(RTRadianFieldInput) + RTViews(RTRadianTabList) { updateSurfaces(view) }
        } else {
            for layers in surfaces.objectEnumerator()?.allObjects as? [[CALayer]] ?? [] {
                for layer in layers { layer.removeFromSuperlayer() }
            }
            surfaces.removeAllObjects()
            popover?.close()
            popover = nil
            for view in frames.allObjects { layer(in: view)?.remove() }
            frames.removeAllObjects()
            for window in originals.keyEnumerator().allObjects as? [NSWindow] ?? [] {
                window.appearance = originals.object(forKey: window)?.value
            }
            originals.removeAllObjects()
            for view in RTViews(RTRadianGlassInk) {
                if let layer = view.layer { setInkContrast(layer, enabled: false) }
            }
        }
    }

    private static func layer(in view: NSView) -> ThemeLayer? {
        view.layer?.sublayers?.first { $0 is ThemeLayer } as? ThemeLayer
    }

    @objc static func applied(_ view: NSView) -> Bool { layer(in: view)?.contents != nil }

    @objc static func update(_ view: NSView) {
        guard let window = view.window, let root = view.layer else { return }
        let toolbar = RTClass(RTRadianToolbarSurface).map { view.isKind(of: $0) } ?? false
        guard toolbar || view.superview?.isKind(of: RTClass(RTRadianShell)) == true else { return }
        if toolbar && view.bounds.isEmpty {
            layer(in: view)?.remove()
            return
        }
        frames.add(view)
        if originals.object(forKey: window) == nil { originals.setObject(SavedAppearance(window), forKey: window) }
        let id = space(window) ?? -1
        let current = theme(id)
        let palette = current.palette
        let desired = appearance(palette)
        if !toolbar && window.appearance != desired { window.appearance = desired }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let wash = layer(in: view) ?? ThemeLayer()
        if wash.superlayer == nil {
            // Tint Radian’s material without replacing the luminosity that its
            // label colors and vibrancy rely on.
            wash.compositingFilter = "colorBlendMode"
            wash.zPosition = 1
            root.addSublayer(wash)
        }
        wash.frame = root.bounds
        let dark = window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if current.textures[dark] == nil { current.textures[dark] = palette.gradient(dark: dark) }
        let switched = wash.space != nil && wash.space != id
        if switched && editingWindow === window { popover?.close() }
        wash.space = id
        let animate = (switched || transitioning) && wash.contents != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        func fade(_ layer: CALayer, _ key: String, to value: Any) {
            guard animate else { layer.removeAnimation(forKey: key); return }
            let animation = CABasicAnimation(keyPath: key)
            animation.fromValue = (layer.presentation() ?? layer).value(forKey: key)
            animation.toValue = value
            animation.duration = 0.24
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(animation, forKey: key)
        }
        if let texture = current.textures[dark], (wash.contents as AnyObject?) !== texture {
            fade(wash, "contents", to: texture)
            wash.contents = texture
        }
        let opacity = Float(palette.intensity * (toolbar ? 0.42 : 1))
        let grain = Float(palette.grain * 0.22) * opacity
        if wash.opacity != opacity { fade(wash, "opacity", to: opacity) }
        if wash.grain.opacity != grain { fade(wash.grain, "opacity", to: grain) }
        wash.opacity = opacity
        wash.setGrain(palette.grain, scale: window.backingScaleFactor)
        if toolbar {
            // Radian draws the page toolbar above the pane, separate from the frame.
            // Crop the same gradient to its position without touching the web view.
            if let shell = window.contentView, !shell.bounds.isEmpty {
                let rect = view.convert(view.bounds, to: shell)
                let top = shell.isFlipped ? rect.minY : shell.bounds.maxY - rect.maxY
                wash.contentsRect = CGRect(x: rect.minX / shell.bounds.width, y: top / shell.bounds.height,
                                           width: rect.width / shell.bounds.width, height: rect.height / shell.bounds.height)
            }
            return
        }
        // Respect the same page cutouts as Radian's own space color.
        let shapes = view.subviews.flatMap { $0.layer?.sublayers ?? [] }.compactMap { $0 as? CAShapeLayer }
        wash.follow(shapes.first { $0.fillRule == .evenOdd && $0.bounds.size == root.bounds.size })
    }
}
