import AppKit

@main struct BrowserThemeTests {
    @MainActor static func main() throws {
        checkThemeStartup()
        var dial = GrainDial()
        var grain = 0.0
        func turn(_ degrees: Int) {
            let angle = Double(degrees) * .pi / 180
            let point = CGPoint(x: 27 + 24 * cos(angle), y: 27 + 24 * sin(angle))
            grain = dial.turn(to: point, value: grain)
        }
        for degrees in 0...720 {
            turn(degrees)
            precondition(abs(grain - min(1, Double(degrees) / 270)) < 1e-9)
        }
        for degrees in (0..<720).reversed() {
            turn(degrees)
            precondition(abs(grain - max(0, 1 - Double(720 - degrees) / 270)) < 1e-9)
        }
        grain = dial.turn(to: CGPoint(x: 27, y: 27), value: 0.4)
        turn(180)
        precondition(grain == 0.4)
        turn(0)
        precondition(grain == 0.4)
        var palette = BrowserPalette()
        for points in BrowserPalette.presets {
            palette.points = points
            precondition(palette.valid)
            let data = try JSONEncoder().encode(palette)
            let restored = try JSONDecoder().decode(BrowserPalette.self, from: data)
            precondition(restored == palette)
            for dark in [true, false] {
                let gradient = palette.gradient(dark: dark)
                let bytes = gradient.dataProvider!.data! as Data
                for i in 0..<(gradient.width * gradient.height) {
                    for channel in 0..<3 {
                        let value = bytes[4 * i + channel]
                        precondition(dark ? value <= 108 : value >= 127)
                    }
                }
            }
        }
        let center = BrowserPalette.color(CGPoint(x: 0.5, y: 0.5))
        let outer = BrowserPalette.color(CGPoint(x: 1, y: 0.5))
        precondition(center.brightnessComponent < outer.brightnessComponent && center.saturationComponent == 0)
        palette.points = [CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5)]
        let image = NSBitmapImageRep(cgImage: palette.gradient(dark: false))
        precondition(image.colorAt(x: 0, y: 48)!.redComponent < image.colorAt(x: 95, y: 48)!.redComponent)
        palette.points = Array(repeating: .zero, count: 5)
        precondition(palette.valid)
        palette.points.append(.zero)
        precondition(!palette.valid)
        palette.points = [.zero]
        palette.intensity = 1.01
        precondition(!palette.valid)
        palette.intensity = 0
        palette.grain = -0.01
        precondition(!palette.valid)
        palette.grain = 1
        precondition(palette.valid)
        palette.points = []
        precondition(!palette.valid)
        palette.points = [CGPoint(x: 2, y: 0)]
        precondition(!palette.valid)
        print("✓ Browser theme startup, masks, grain rotation, colors, gradients and saved palettes")
    }
}
