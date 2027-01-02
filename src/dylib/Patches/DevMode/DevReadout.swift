import AppKit

/// A movable glass label in browser chrome, outside the sampled page.
final class DevReadout: NSGlassEffectView {
    private let text = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let dot = NSView()
    private let content = NSView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        style = .regular
        tintColor = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua,.aqua]) == .darkAqua
                ? .black.withAlphaComponent(0.52) : .white.withAlphaComponent(0.35)
        }
        cornerRadius = 16
        wantsLayer = true
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.16
        layer?.shadowRadius = 7
        layer?.shadowOffset = CGSize(width: 0, height: -2)
        isHidden = true
        contentView = content
        icon.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        icon.contentTintColor = .labelColor
        content.addSubview(icon)
        text.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        text.lineBreakMode = .byTruncatingTail
        text.textColor = .labelColor
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 9
        dot.layer?.borderWidth = 1
        dot.layer?.borderColor = NSColor.white.withAlphaComponent(0.7).cgColor
        content.addSubview(dot)
        content.addSubview(text)
    }
    required init?(coder: NSCoder) { nil }

    func update(_ value: String, mode: Int, swatch: NSColor?, selection: CGRect, pointer: CGPoint, in bounds: CGRect) {
        let arriving = isHidden && !value.isEmpty
        text.stringValue = value
        let left: CGFloat = 32
        icon.isHidden = swatch != nil
        if !icon.isHidden && icon.image == nil {
            let symbol = mode == 1 ? "camera" : (mode == 2 ? "ruler" : "textformat")
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        icon.frame = CGRect(x: 9, y: 6, width: 19, height: 20)
        let width = min(max(0, bounds.width - 16), ceil(text.intrinsicContentSize.width) + left + 11)
        let safe = bounds.insetBy(dx:8,dy:8)
        guard safe.width >= 62, safe.height >= 32 else { isHidden = true;return }
        let above = selection.isNull ? pointer.y-52 : selection.minY-42
        let below = selection.isNull ? pointer.y+20 : selection.maxY+10
        let mid = selection.isNull ? pointer.x : selection.midX
        func location(_ center:CGFloat, _ y:CGFloat) -> CGPoint {
            CGPoint(x:max(safe.minX,min(safe.maxX-width,center-width/2)).rounded(),
                    y:max(safe.minY,min(safe.maxY-32,y)).rounded())
        }
        var origin = location(mid,above)
        if swatch != nil {
            let center = pointer.x + max(144,width/2+80) > bounds.width ? pointer.x-80 : pointer.x+80
            origin = location(max(63,min(bounds.width-63,center)),max(122,pointer.y+59))
        } else {
            let candidates = [location(mid,above),location(mid,below),
                              location(pointer.x,pointer.y-50),location(pointer.x,pointer.y+18),
                              location(mid,safe.minY),location(mid,safe.maxY-32)]
            var best = CGFloat.infinity
            for point in candidates {
                let frame = CGRect(origin:point,size:CGSize(width:width,height:32))
                let overlap = frame.insetBy(dx:-4,dy:-4).intersection(selection)
                let penalty:CGFloat = frame.insetBy(dx:-10,dy:-10).contains(pointer) ? 1000000 : 0
                let cost = penalty + (overlap.isNull ? 0 : overlap.width*overlap.height)
                if cost < best { origin = point;best = cost }
                if cost == 0 { break }
            }
        }
        frame = CGRect(origin: origin, size: CGSize(width: width, height: 32))
        layer?.shadowPath = CGPath(roundedRect: self.bounds, cornerWidth: 16, cornerHeight: 16, transform: nil)
        dot.isHidden = swatch == nil
        dot.layer?.backgroundColor = swatch?.cgColor
        dot.frame = CGRect(x: 7, y: 7, width: 18, height: 18)
        // Allow the label cell its 6 pt line-fragment padding inside the
        // trailing margin. Otherwise even a six-digit hex code can truncate.
        let h = text.intrinsicContentSize.height
        text.frame = CGRect(x:left,y:(32-h)/2,width:max(0,width-left-5),height:h)
        isHidden = value.isEmpty
        if arriving { DevMotion.appear(self,lift:3) }
    }
}
