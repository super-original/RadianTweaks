import AppKit

struct BrowserPalette: Codable, Equatable {
    enum Mode: Int, Codable { case system, light, dark }
    var mode = Mode.system
    var points = presets[6]
    var intensity = 0.5
    var grain = 0.12

    static let presets: [[CGPoint]] = [
        [(50,50)], [(94,56),(86,31)], [(72,46),(60,28)], [(92,43),(86,76)],
        [(78,94),(98,62)], [(43,93),(83,87)], [(12,58),(32,87),(55,94)],
        [(9,31),(48,8)], [(50,23),(34,31)]
    ].map { pair in pair.map { CGPoint(x: Double($0.0)/100, y: Double($0.1)/100) } }

    var valid: Bool {
        (1...5).contains(points.count) && (0...1).contains(intensity) && (0...1).contains(grain)
            && points.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) }
    }

    static func color(_ point: CGPoint) -> NSColor {
        let x = point.x - 0.5, y = point.y - 0.5
        let radius = min(1, 2 * hypot(x, y))
        let hue = (1 + atan2(y, x) / (2 * .pi)).truncatingRemainder(dividingBy: 1)
        return NSColor(hue: hue, saturation: radius * 0.68, brightness: 0.22 + radius * 0.78, alpha: 1)
    }

    // The color field is smooth enough to interpolate a small texture at any window size.
    func gradient(dark: Bool) -> CGImage {
        let size = 96
        let stops = points.map { point -> (CGPoint, SIMD3<Double>) in
            let c = Self.color(point).usingColorSpace(.sRGB)!
            // Keep full-strength tints compatible with native light or dark labels.
            // Mix each stop toward its material base before spatial interpolation.
            let rgb = SIMD3<Double>(c.redComponent, c.greenComponent, c.blueComponent)
            let base = SIMD3<Double>(repeating: dark ? 0 : 1)
            return (point, base + (rgb - base) * (dark ? 0.42 : 0.50))
        }
        var bytes = [UInt8](repeating: 255, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                var sum = SIMD3<Double>.zero, total = 0.0
                for (p, rgb) in stops {
                    let dx = Double(x)/Double(size-1) - p.x, dy = Double(y)/Double(size-1) - p.y
                    let weight = 1 / (0.008 + dx*dx + dy*dy)
                    sum += rgb * weight
                    total += weight
                }
                let rgb = sum * (255 / total)
                let offset = (y * size + x) * 4
                bytes[offset] = UInt8(rgb.x)
                bytes[offset + 1] = UInt8(rgb.y)
                bytes[offset + 2] = UInt8(rgb.z)
            }
        }
        return CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size*4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    }
}
