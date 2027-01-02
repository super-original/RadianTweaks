import AppKit

/// Place a switch alongside Sound and Pop-out View. Each opening can have a
/// different set of permissions and extensions, so measure the actual rows.
@objc(RTDevSiteRow) final class DevSiteRow: NSView {
    private let toggle = NSSwitch()
    private var switchSize = CGSize(width: 45, height: 20)
    private var switchInset: CGFloat = 8
    private let title = NSTextField(labelWithString: "Dev Mode")
    private let icon = NSImageView()
    private var hover: NSTrackingArea?
    private var moved: [(NSView, CGRect)] = []
    private var lines: [(CALayer, CGRect)] = []
    override var isFlipped: Bool { true }

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        icon.image = NSImage(systemSymbolName: "chevron.left.forwardslash.chevron.right", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        // Site controls use the same 60% foreground for the glyph and title.
        let ink = NSColor(name:nil) { appearance in
            let dark = appearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua
            return (dark ? NSColor.white : .black).withAlphaComponent(0.60)
        }
        icon.contentTintColor = ink
        title.font = .systemFont(ofSize: 13)
        title.textColor = ink
        toggle.setAccessibilityLabel("Dev Mode")
        toggle.target = self
        toggle.action = #selector(change)
        for view in [icon, title, toggle] { addSubview(view) }
    }
    required init?(coder: NSCoder) { nil }
    override func layout() {
        super.layout()
        icon.frame = CGRect(x: 8, y: round(bounds.midY-12), width: 24, height: 24)
        title.frame = CGRect(x: 38, y: round(bounds.midY-8.5), width: bounds.width-102, height: 17)
        // AppKit paints a regular switch at its intrinsic size. Radian
        // scales that coordinate system into a smaller frame.
        toggle.frame = CGRect(x: bounds.width-switchInset-switchSize.width,
                              y: bounds.midY-switchSize.height/2, width: switchSize.width, height: switchSize.height)
        toggle.bounds = CGRect(origin: .zero, size: toggle.intrinsicContentSize)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hover { removeTrackingArea(hover) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited,.activeInActiveApp,.inVisibleRect], owner: self)
        hover = area
        addTrackingArea(area)
    }
    override func mouseEntered(with event: NSEvent) { layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.065).cgColor }
    override func mouseExited(with event: NSEvent) { layer?.backgroundColor = nil }
    override func mouseDown(with event: NSEvent) { if toggle.isEnabled { toggle.performClick(nil) } }
    @objc private func change() {
        guard let menu = superview, let site = Self.site(menu), toggle.isEnabled else { return }
        if (toggle.state == .on) != DevMode.active(site) { DevMode.toggle(site) }
        toggle.state = DevMode.active(site) ? .on : .off
    }
    private static func site(_ menu: NSView) -> DevSite? {
        DevSite(Mirror(reflecting: menu).descendant("tab", "_navigation", "url", 0) as? URL)
    }
    private static func row(_ menu: NSView) -> DevSiteRow? {
        menu.subviews.first { $0 is DevSiteRow } as? DevSiteRow
    }
    @objc static func reset(_ menu: NSView, remove: Bool) {
        guard let row = row(menu) else { return }
        for (view, rect) in row.moved where view.superview === menu { view.frame = rect }
        for (line, rect) in row.lines { line.frame = rect }
        row.moved.removeAll()
        row.lines.removeAll()
        if remove { row.removeFromSuperview() }
    }
    @objc static func place(_ menu: NSView) {
        let children = menu.subviews.filter { !($0 is DevSiteRow) && !$0.isHidden && $0.frame.height > 0 }
        guard let site = site(menu),
              let last = children.filter({ $0.subviews.contains { $0.subviews.contains { $0 is NSSwitch } } }).max(by: { $0.frame.maxY < $1.frame.maxY }),
              let lines = Mirror(reflecting: menu).descendant("separators") as? [CALayer]
        else { row(menu)?.removeFromSuperview(); return }
        let control = row(menu) ?? DevSiteRow(frame: .zero)
        if let peer = last.subviews.flatMap({ $0.subviews }).first(where: { $0 is NSSwitch }) as? NSSwitch,
           !peer.frame.isEmpty {
            let rect = peer.convert(peer.bounds, to: last)
            control.toggle.controlSize = peer.controlSize
            control.switchSize = rect.size
            control.switchInset = last.bounds.maxX - rect.maxX
        }
        if control.superview == nil { menu.addSubview(control) }

        let parent = menu.window?.parent
        let model = RTObject(parent?.windowController,"model")
        let mode = model.flatMap { Mirror(reflecting: $0).descendant("request","mode") }
        control.toggle.isEnabled = mode.map { "\($0)" == "normal" } == true
        control.toggle.state = control.toggle.isEnabled && DevMode.active(site) ? .on : .off
        control.toolTip = "Dev Mode for this page"
        // The SwiftUI popover fixes the height. Distribute the extra row
        // across its existing groups, keeping extensions on the same line.
        let separators = lines.filter { !$0.isHidden }.sorted { $0.frame.midY < $1.frame.midY }
        var lanes = Dictionary(grouping: children, by: { $0.frame.midY })
        lanes[last.frame.maxY + 1] = [control]
        let keys = lanes.keys.sorted()
        let gap: CGFloat = 8
        let step = (menu.bounds.height - 8 - CGFloat(separators.count) * gap) / CGFloat(keys.count)
        guard step >= 26 else { control.removeFromSuperview(); return }
        var offset: CGFloat = 4
        var i = 0
        for key in keys {
            while i < separators.count && separators[i].frame.midY < key {
                let line = separators[i]
                control.lines.append((line, line.frame))
                line.frame.origin.y = round(offset + gap/2) - line.frame.height/2
                i += 1
                offset += gap
            }
            for child in lanes[key] ?? [] {
                var rect = child === control ? last.frame : child.frame
                if child !== control { control.moved.append((child, rect)) }
                rect.origin.y = round(offset)
                rect.size.height = min(34, round(offset + step) - rect.minY)
                child.frame = rect
            }
            offset += step
        }
    }
}
