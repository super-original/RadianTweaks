import AppKit

private let radius: CGFloat = 18

/// What's on the card, laid out from the bottom up. Missing details take no space.
private final class Contents: NSView {
    private var memory: NSTextField?

    init?(_ details: Details, width: CGFloat) {
        super.init(frame: .zero)
        var height: CGFloat = 0
        func line(_ text: String?, font: NSFont, opacity: CGFloat) -> NSTextField? {
            guard let text, !text.isEmpty else { return nil }
            let label = NSTextField(labelWithString: text)
            label.font = font
            label.textColor = .labelColor
            label.alphaValue = opacity
            label.lineBreakMode = .byTruncatingTail
            let h = ceil(label.intrinsicContentSize.height)
            label.frame = NSRect(x: 14, y: height == 0 ? 12 : height + 3, width: width - 28, height: h)
            height = label.frame.maxY
            addSubview(label)
            return label
        }
        if let value = details.memory {
            let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            memory = line(value, font: font, opacity: 0.95)
            let caption = line("Estimated memory", font: .systemFont(ofSize: 11), opacity: 0.76)
            // Leave room for the measurement even when the first sample is pending.
            if let memory, let caption {
                let trailing: CGFloat = 76
                let leading = memory.frame.width - trailing - 8
                if leading >= ceil(caption.intrinsicContentSize.width) + 4 {
                    caption.frame = NSRect(x: 14, y: memory.frame.minY, width: leading, height: memory.frame.height)
                    memory.frame = NSRect(x: width - 14 - trailing, y: memory.frame.minY, width: trailing, height: memory.frame.height)
                    memory.alignment = .right
                    height = memory.frame.maxY
                }
            }
            if details.address != nil || details.title != nil { height += 3 }
        }
        line(details.address, font: .systemFont(ofSize: 12), opacity: 0.78)?.lineBreakMode = .byTruncatingMiddle
        _ = line(details.title, font: .systemFont(ofSize: 13, weight: .semibold), opacity: 1)
        if let image = details.image {
            let inset: CGFloat = details.bezel ? 6 : 0
            let photoWidth = width - inset * 2
            let photo = NSView(frame: NSRect(x: inset, y: height > 0 ? height + 10 : inset,
                                             width: photoWidth, height: round(photoWidth * 0.58)))
            photo.wantsLayer = true
            photo.layer?.cornerRadius = radius - inset
            photo.layer?.cornerCurve = .continuous
            photo.layer?.masksToBounds = true
            photo.layer?.contents = image
            // Keep the page header in view even for a tall window.
            let crop = photo.bounds.height * CGFloat(image.width) / (photo.bounds.width * CGFloat(image.height))
            photo.layer?.contentsRect = CGRect(x: 0, y: max(0, 1 - crop), width: 1, height: min(1, crop))
            photo.layer?.contentsGravity = .resizeAspectFill
            addSubview(photo)
            height = photo.frame.maxY + inset
        } else if height > 0 {
            height += 12
        }
        guard height > 0 else { return nil }
        setFrameSize(NSSize(width: width, height: height))
    }

    func update(_ details: Details) { memory?.stringValue = details.memory ?? "" }

    required init?(coder: NSCoder) { nil }
}

/// One card for every tab, so going down the sidebar doesn't blink.
private final class Preview: NSView {
    private let glass = NSGlassEffectView(), stage = NSView()
    private(set) var contents: Contents?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init() {
        super.init(frame: .zero)
        stage.wantsLayer = true
        stage.layer?.cornerRadius = radius
        stage.layer?.cornerCurve = .continuous
        stage.layer?.masksToBounds = true
        glass.style = .regular
        glass.cornerRadius = radius
        glass.contentView = stage
        glass.autoresizingMask = [.width, .height]
        addSubview(glass)
    }

    /// Glass blurs less the smaller it is, and a card without a picture would show the page's own text behind ours.
    private func blur() {
        layoutSubtreeIfNeeded()
        var layers = [glass.layer].compactMap { $0 }
        while let layer = layers.popLast() {
            if layer.filters?.contains(where: { ($0 as? NSObject)?.value(forKey: "name") as? String == "glassBackground" }) == true {
                // What a card with a picture gets.
                layer.setValue(0.8, forKeyPath: "filters.glassBackground.inputBlurOpacity0")
                layer.setValue(0.4, forKeyPath: "filters.glassBackground.inputBlurOpacity1")
                for key in ["MaxLuma", "MaxLumaSDR"].map({ "filters.glassBackground.inputFaceColorMatrix" + $0 }) {
                    // Only dark glass is darker when it's big.
                    if let luma = layer.value(forKeyPath: key) as? Double, luma < 0.9 { layer.setValue(0.45, forKeyPath: key) }
                }
            }
            layers += layer.sublayers ?? []
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Its layers aren't there until the next time around. The card is still fading in then.
        DispatchQueue.main.async { [weak self] in self?.blur() }
    }

    func show(_ next: Contents, frame target: NSRect) {
        contents?.removeFromSuperview()
        contents = next
        frame = target
        next.setFrameOrigin(.zero)
        stage.addSubview(next)
        if window != nil { blur() }
    }

    func fade(in appears: Bool) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            if !appears { removeFromSuperview() }
            return
        }
        if appears { alphaValue = 0 }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = appears ? 0.14 : 0.1
            animator().alphaValue = appears ? 1 : 0
        } completionHandler: { [self] in
            if !appears { removeFromSuperview() }
        }
    }

    required init?(coder: NSCoder) { nil }
}

private struct Details {
    let title, address: String?
    let image: CGImage?
    let bezel: Bool
    /// 0 while it's still being measured, and -1 if there's nothing to show.
    var bytes: Int64 = -1

    var memory: String? {
        guard bytes >= 0 else { return nil }
        return bytes == 0 ? "…" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .memory)
    }

    /// Whether a card with these has the same things on it, except for the amount of memory.
    func looksLike(_ other: Details) -> Bool {
        title == other.title && address == other.address && image === other.image && bezel == other.bezel && (bytes < 0) == (other.bytes < 0)
    }

    init(_ tab: Any, in root: NSView) {
        // Each browser window has its own effective shell preferences.
        bezel = Mirror(reflecting: root).descendant("settings", "windowBezel") as? Bool ?? false
        func show(_ key: String) -> Bool { RTPatchOn(key) }
        let fields = Mirror(reflecting: tab)
        let nav = fields.descendant("_navigation").map(Mirror.init(reflecting:))
        let name = fields.descendant("_customTitle", 0) as? String ?? nav?.descendant("title") as? String
        let url = nav?.descendant("url") as? URL
        title = show("previewTitle") ? (name?.isEmpty == false ? name : url?.host ?? "New Tab") : nil
        // Omit credentials, query parameters and fragments.
        if show("previewURL"), let url, let host = url.host, !host.isEmpty {
            let domain = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            address = domain + (url.path == "/" ? "" : url.path)
        } else {
            address = nil
        }
        // Radian takes the picture when you leave a tab, so for one that's showing it's an old one.
        let container = fields.descendant("_session", 0, "container") as? NSView
        let isShowing = container?.window != nil && container?.isHiddenOrHasHiddenAncestor == false
        if url != nil, !isShowing, show("previewThumbnail"), let snapshot = fields.descendant("_snapshot", 0) as AnyObject?,
           CFGetTypeID(snapshot) == CGImage.typeID {
            image = (snapshot as! CGImage)
        } else {
            image = nil
        }
        // A blank start page can have a prewarmed renderer, even with no website.
        if show("previewMemory"), url != nil, fields.descendant("_state").map({ "\($0)" }) == "ready", let container {
            bytes = RTPreviewMemory(container)
        }
    }
}

@objc(RTTabPreviews) final class TabPreviews: NSResponder {
    private static let owner = TabPreviews()
    private static let rows = NSMapTable<NSTrackingArea, NSView>.weakToWeakObjects()
    private weak var row: NSView?
    private var area: NSTrackingArea?
    private var preview: Preview?
    private var details: Details?
    private var timer: Timer?
    private var rest: Timer?
    private var waited = 0
    private var monitor: Any?

    private static func area(in row: NSView) -> NSTrackingArea? {
        row.trackingAreas.first { $0.owner as AnyObject? === owner }
    }

    @objc static func tracking(_ row: NSView) -> Bool { area(in: row) != nil }

    @objc static func track(_ row: NSView, enabled: Bool) {
        if let old = area(in: row) {
            if enabled && old.rect == row.bounds { return }
            if owner.area === old { dismiss() }
            rows.removeObject(forKey: old)
            row.removeTrackingArea(old)
        }
        if enabled && !row.bounds.isEmpty {
            let area = NSTrackingArea(rect: row.bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow],
                                      owner: owner, userInfo: nil)
            rows.setObject(row, forKey: area)
            row.addTrackingArea(area)
        }
    }

    @objc static func dismiss() {
        owner.close()
        owner.rest?.fire()
    }

    @objc private func close() {
        stopWatching()
        preview?.fade(in: false)
        preview = nil
        details = nil
        area = nil
        row = nil
        // Measuring takes a moment to start, so keep it going for the next tab.
        rest?.invalidate()
        rest = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { _ in RTEndPreviewMemory() }
    }

    private func stopWatching() {
        timer?.invalidate()
        timer = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        NotificationCenter.default.removeObserver(self)
    }

    private func wait(_ seconds: TimeInterval, then action: @escaping (TabPreviews) -> Void) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in self.map(action) }
    }

    override func mouseExited(with event: NSEvent) {
        guard event.trackingArea === area else { return }
        // The card stays for a moment, in case the pointer is on its way to the next tab.
        if preview == nil { close() } else { wait(0.12) { $0.close() } }
    }

    override func mouseEntered(with event: NSEvent) {
        guard NSEvent.pressedMouseButtons == 0, let area = event.trackingArea,
              let row = Self.rows.object(forKey: area),
              let window = row.window, window.isKeyWindow, row.bounds.contains(row.convert(event.locationInWindow, from: nil)) else { return close() }
        if preview?.window !== window { close() }
        stopWatching()
        rest?.invalidate()
        // Even visually identical cards need a fresh anchor on the next row.
        if self.row !== row { details = nil }
        self.area = area
        self.row = row
        waited = 0
        let center = NotificationCenter.default
        for name in [NSWindow.didResignKeyNotification, NSWindow.willCloseNotification, NSWindow.didResizeNotification] {
            center.addObserver(self, selector: #selector(close), name: name, object: window)
        }
        center.addObserver(self, selector: #selector(close), name: NSApplication.didResignActiveNotification, object: nil)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .keyDown, .scrollWheel]) { [weak self] event in
            self?.close()
            return event
        }
        if let tab = Self.tab(of: row), let root = window.contentView { _ = Details(tab, in: root) }  // starts measuring
        if preview == nil { wait(0.32) { $0.refresh() } } else { refresh() }
    }

    private static func tab(of row: NSView) -> Any? { Mirror(reflecting: row).descendant("tab", 0) }

    private func refresh() {
        guard let row, !row.isHiddenOrHasHiddenAncestor, !row.visibleRect.isEmpty,
              let root = row.window?.contentView, let tab = Self.tab(of: row) else { return close() }
        var next = Details(tab, in: root)
        waited = next.bytes == 0 ? waited + 1 : 0
        if waited > 6 { next.bytes = -1 }  // it isn't coming
        if let details, details.looksLike(next) {
            preview?.contents?.update(next)
        } else {
            let anchor = root.convert(row.bounds, from: row)
            let right = anchor.midX < root.bounds.midX
            let space = right ? root.bounds.maxX - anchor.maxX : anchor.minX - root.bounds.minX
            guard space >= 166, let contents = Contents(next, width: min(space - 26, 272)) else { return close() }
            let size = contents.frame.size
            let x = right ? anchor.maxX + 14 : anchor.minX - 14 - size.width
            let y = max(12, min(root.bounds.height - size.height - 12, anchor.midY - size.height / 2))
            let frame = NSRect(origin: NSPoint(x: x, y: round(y)), size: size)
            if let preview {
                preview.show(contents, frame: frame)
            } else {
                let card = Preview()
                card.show(contents, frame: frame)
                root.addSubview(card, positioned: .above, relativeTo: nil)
                card.fade(in: true)
                preview = card
            }
        }
        details = next
        wait(next.bytes == 0 ? 0.25 : 1.5) { $0.refresh() }
    }
}
