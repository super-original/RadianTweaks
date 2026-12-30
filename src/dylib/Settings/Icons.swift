// The icons on the Tweaks page, drawn like the ones Radian has for its own settings.
//
// Radian draws those from a list we can't add to. It can also show a named image, and then rounds it, lights up
// its edge and dims it like any other, so these only have what goes inside: two colors and a glyph with a shadow.
import AppKit

enum Icons {
    /// Radian uses each for a topic. They're Display P3, so in sRGB they'd be paler than its own.
    private static func colors(_ color: RTColor) -> (top: Int, bottom: Int) {
        switch color {
        case .blue: (0x56BCF9, 0x3E8BEB)
        case .deepBlue: (0x5297F7, 0x467DEA)
        case .indigo: (0x6B7FF7, 0x734EF6)
        case .pink: (0xE275D7, 0xDF44AE)
        case .orange: (0xEE8158, 0xEC6590)
        case .yellow: (0xE9B83F, 0xE38030)
        case .green: (0x6BC95B, 0x56BCA1)
        default: (0x9D9DA5, 0x7E7E8B)
        }
    }

    private static let sliders = "<path d='M8 15H18M28 15H36M8 29H14M24 29H36'/><circle cx='23' cy='15' r='4'/><circle cx='19' cy='29' r='4'/>"

    static let page = image("page", .gray, sliders)
    static let agents = image("agents", .gray, "<rect x='8.5' y='15' width='27' height='19' rx='6.5'/><path d='M17.5 23V26M26.5 23V26M22 9V15'/>")
    static func icon(of patch: OpaquePointer) -> String? { RTPatchGlyph(patch).flatMap { image(RTPatchKey(patch), RTPatchColor(patch), $0) } }

    /// An app's icon from Radian, without the margin macOS has around those. Radian rounds and outlines it.
    static func portrait(_ name: String) -> NSImage? {
        guard let icon = NSImage(named: name) else { return nil }
        return NSImage(size: icon.size, flipped: false) { all in
            icon.draw(in: all, from: all.insetBy(dx: all.width * 0.105, dy: all.height * 0.105), operation: .copy, fraction: 1)
            return true
        }
    }

    private static var images: [String: NSImage] = [:]  // macOS finds an image by name for as long as it's around

    private static func image(_ key: String, _ color: RTColor, _ glyph: String) -> String? {
        let name = "RadianTweaks/" + key
        if images[name] != nil { return name }
        guard let glyph = NSImage(data: Data(svg(glyph).utf8)) else { return nil }
        let image = NSImage(size: NSSize(width: 22, height: 22), flipped: false) { draw(glyph, colors(color), in: $0) }
        image.cacheMode = .never
        image.setName(name)
        images[name] = image
        return name
    }

    /// Radian's grid and lines. `slash` leaves room around a line from the top left to the bottom right.
    private static func svg(_ glyph: String) -> String {
        """
        <svg xmlns='http://www.w3.org/2000/svg' width='44' height='44' viewBox='0 0 44 44'>
        <clipPath id='slash'><path clip-rule='evenodd' d='M0 0H44V44H0ZM0 5L39 44H44V39L5 0H0Z'/></clipPath>
        <g fill='none' stroke='white' stroke-width='3' stroke-linecap='round' stroke-linejoin='round'>\(glyph)</g></svg>
        """
    }

    private static func draw(_ glyph: NSImage, _ colors: (top: Int, bottom: Int), in tile: NSRect) -> Bool {
        guard let context = NSGraphicsContext.current?.cgContext, let space = CGColorSpace(name: CGColorSpace.displayP3) else { return false }
        let both = [colors.top, colors.bottom].compactMap { hex in
            CGColor(colorSpace: space, components: [16, 8, 0].map { CGFloat(hex >> $0 & 0xFF) / 255 } + [1])
        }
        guard let gradient = CGGradient(colorsSpace: space, colors: both as CFArray, locations: nil) else { return false }
        context.drawLinearGradient(gradient, start: CGPoint(x: tile.midX, y: tile.maxY), end: CGPoint(x: tile.midX, y: tile.minY), options: [])
        let scale = context.userSpaceToDeviceSpaceTransform.a  // shadows don't follow it by themselves
        context.setShadow(offset: CGSize(width: 0, height: -0.16 * scale), blur: 0.75 * scale, color: CGColor(gray: 0, alpha: 0.1))
        glyph.draw(in: tile)
        return true
    }
}
