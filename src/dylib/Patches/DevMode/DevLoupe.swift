import AppKit

/// Draw only the sampled pixels. At the edges, preserve the centre of
/// the magnifier instead of shifting the crosshair onto a different pixel.
final class DevLoupe: NSView {
    private var tile: CGImage?
    private var offset = CGPoint.zero
    override var isFlipped: Bool { true }

    func show(_ source: CGImage, x: Int, y: Int, in box: CGRect) {
        let area = CGRect(x: x-5, y: y-5, width: 11, height: 11)
        let visible = area.intersection(CGRect(x: 0, y: 0, width: source.width, height: source.height))
        tile = source.cropping(to: visible)
        offset = CGPoint(x: visible.minX-area.minX, y: visible.minY-area.minY)
        frame = box
        isHidden = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let tile, let context = NSGraphicsContext.current else { return }
        let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: 2, dy: 2))
        circle.addClip()
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        let image = NSImage(cgImage: tile, size: .zero)
        context.imageInterpolation = .none
        let drawRect = CGRect(x: offset.x*10, y: offset.y*10, width: CGFloat(tile.width)*10, height: CGFloat(tile.height)*10)
        image.draw(in: drawRect, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        let grid = NSBezierPath()
        grid.lineWidth = 0.5
        for i in 1...10 {
            let p = CGFloat(i*10)
            grid.move(to: CGPoint(x: 0, y: p))
            grid.line(to: CGPoint(x: 110, y: p))
            grid.move(to: CGPoint(x: p, y: 0))
            grid.line(to: CGPoint(x: p, y: 110))
        }
        NSColor.white.withAlphaComponent(0.30).setStroke()
        grid.stroke()
        grid.transform(using: AffineTransform(translationByX: 0.5, byY: 0.5))
        NSColor.black.withAlphaComponent(0.14).setStroke()
        grid.stroke()
        let pixel = NSBezierPath(rect: CGRect(x: 50, y: 50, width: 10, height: 10))
        for path in [circle,pixel] {
            path.lineWidth = path === circle ? 8 : 3.5
            NSColor.black.withAlphaComponent(0.7).setStroke()
            path.stroke()
            path.lineWidth = path === circle ? 6 : 1.5
            NSColor.white.setStroke()
            path.stroke()
        }
    }
}

/// Keep controls out of the bitmap so the loupe always reads page pixels.
final class DevColorStrip: NSGlassEffectView {
    weak var owner: DevOverlay?
    private lazy var modes = DevChoice(["HEX","RGB","HSL"]) { [weak self] in self?.owner?.chooseFormat($0) }
    private let dark = NSTextField(labelWithString:"")
    private let light = NSTextField(labelWithString:"")
    private let sample = NSView()
    private let content = NSView()
    override init(frame:CGRect) {
        super.init(frame:frame)
        style = .regular
        cornerRadius = DevStrip.outerRadius
        contentView = content
        modes.select(0)
        modes.setAccessibilityLabel("Copy color as")
        content.addSubview(modes)
        sample.wantsLayer = true
        sample.layer?.cornerRadius = DevStrip.outerRadius - 6
        sample.layer?.cornerCurve = .continuous
        sample.layer?.borderWidth = 0.5
        sample.layer?.borderColor = NSColor.gray.withAlphaComponent(0.5).cgColor
        content.addSubview(sample)
        for field in [dark,light] {
            field.font = .monospacedDigitSystemFont(ofSize:12,weight:.medium)
            field.textColor = .labelColor
            field.alignment = .center
            field.wantsLayer = true
            field.layer?.cornerRadius = 9
            content.addSubview(field)
        }
        dark.toolTip = "Contrast against black"
        light.toolTip = "Contrast against white"
    }
    required init?(coder:NSCoder){ nil }
    func update(_ color:NSColor, format:Int, in bounds:CGRect) {
        let formats = modes.intrinsicContentSize.width
        let wide = bounds.width >= formats+194
        let width = formats + (wide ? 174 : 38)
        isHidden = width+16 > bounds.width || bounds.height < 195
        guard !isHidden else { return }
        let first = frame.isEmpty
        frame = CGRect(x:round((bounds.width-width)/2),y:bounds.height-DevStrip.height-20,width:width,height:DevStrip.height)
        sample.frame = CGRect(x:6,y:6,width:22,height:22)
        sample.layer?.backgroundColor = color.cgColor
        modes.frame = CGRect(x:width-formats-DevStrip.inset,y:DevStrip.inset,width:formats,height:DevStrip.side)
        modes.select(format)
        if first { DevMotion.appear(self,lift:6) }
        dark.isHidden = !wide
        light.isHidden = !wide
        guard wide else { return }
        func linear(_ c:CGFloat) -> CGFloat { c <= 0.04045 ? c/12.92 : pow((c+0.055)/1.055,2.4) }
        let y = 0.2126*linear(color.redComponent)+0.7152*linear(color.greenComponent)+0.0722*linear(color.blueComponent)
        for (index,field) in [dark,light].enumerated() {
            let contrast = index == 0 ? (y+0.05)/0.05 : 1.05/(y+0.05)
            let label = NSMutableAttributedString(string:"●",attributes:[
                .foregroundColor:index == 0 ? NSColor.black : NSColor.white,
                .strokeColor:NSColor.gray, .strokeWidth:-2,
                .font:NSFont.systemFont(ofSize:13)])
            label.append(NSAttributedString(string:String(format:"  %.1f:1",contrast),
                attributes:[.foregroundColor:NSColor.labelColor,
                            .font:NSFont.monospacedDigitSystemFont(ofSize:12,weight:.medium)]))
            field.attributedStringValue = label
            let h = field.intrinsicContentSize.height
            field.frame = CGRect(x:CGFloat(33+index*67),y:(DevStrip.height-h)/2,width:66,height:h)
            field.setAccessibilityLabel((field.toolTip ?? "")+String(format:" %.2f to 1",contrast))
        }
    }
}
