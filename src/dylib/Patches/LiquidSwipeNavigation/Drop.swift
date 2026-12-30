import Foundation
import CoreGraphics

/// Local coordinates start on the edge of the page and point inwards for either direction.
/// The open contour doubles as the glass rim. Filling it closes it along the page edge.
struct Drop {
    let contour = CGMutablePath()
    let glass = CGMutablePath()
    private(set) var shoulder: CGFloat = 0
    let center: CGFloat
    let radius: CGFloat
    let ink: CGFloat
    let glassOpacity: CGFloat
    let glassInset: CGFloat

    init(progress: CGFloat, separation: CGFloat, exit: CGFloat = 0) {
        let p = min(1, max(0, progress))
        let split = min(1, max(0, separation))
        let stretch = max(0, progress - 1)
        let pull = p * (73 - 12 * p) // less travel near the end
        center = pull - 22 + 10 * separation + 12 * stretch / (1 + stretch) + 5 * exit
        radius = 22 * (1 - exit) * (1 + 0.045 * sin(.pi * split))
        // At a tight neck, the two opposing glass rims refract into each other.
        // Keep the frame material there and reveal the glass from the round tip's
        // inner tangent. Return to the normal inset as the bubble pulls free.
        let inset: CGFloat = 6
        glassInset = inset + max(0, pull - 44 - inset) * (1 - split)
        let edge = min(1, p * 5)
        glassOpacity = edge * edge * (3 - 2 * edge) * (1 - exit)
        let reveal = min(1, max(0, (p - 0.28) / 0.52))
        ink = reveal * reveal * (3 - 2 * reveal) * (1 - exit)
        guard radius > 0, p > 0 else { return }

        if split > 0 {
            // A small wave follows the neck back to the edge as the last part rounds off.
            let wave = 9 * pow(1 - split, 3)
            if wave > 0.01 {
                shoulder = 32
                contour.move(to: CGPoint(x: 0, y: -32))
                contour.addCurve(to: CGPoint(x: wave, y: 0), control1: CGPoint(x: 0, y: -8), control2: CGPoint(x: wave, y: -10))
                contour.addCurve(to: CGPoint(x: 0, y: 32), control1: CGPoint(x: wave, y: 10), control2: CGPoint(x: 0, y: 8))
            }
            extendGlass()
            let circle = CGRect(x: center - radius, y: -radius, width: 2 * radius, height: 2 * radius)
            contour.addEllipse(in: circle)
            glass.addEllipse(in: circle)
            return
        }

        // Meet the circular tip on its tangent. As the contact angle goes past a right angle
        // that tangent turns back towards the edge, pinching the neck without a cusp.
        let angle = 2.72 * p
        let x = center + radius * cos(angle), y = radius * sin(angle)
        let handle = min(x * 0.72 / sin(angle), 13, y * 0.9 / max(0.01, -cos(angle)))
        shoulder = 36 + 15 * sin(.pi * p)
        let root = shoulder * (0.64 - 0.60 * p * p)
        let a = x - handle * sin(angle), b = y + handle * cos(angle)
        contour.move(to: CGPoint(x: 0, y: -shoulder))
        contour.addCurve(to: CGPoint(x: x, y: -y), control1: CGPoint(x: 0, y: -root), control2: CGPoint(x: a, y: -b))
        contour.addArc(center: CGPoint(x: center, y: 0), radius: radius, startAngle: -angle, endAngle: angle, clockwise: false)
        contour.addCurve(to: CGPoint(x: 0, y: shoulder), control1: CGPoint(x: a, y: b), control2: CGPoint(x: 0, y: root))

        extendGlass()
    }

    // Close the native material beyond the pane. A straight line between the
    // shoulders would draw a second refracting edge across the neck.
    private func extendGlass() {
        guard shoulder > 0 else { return }
        glass.addPath(contour)
        glass.addQuadCurve(to: CGPoint(x: -22, y: shoulder + 12), control: CGPoint(x: 0, y: shoulder + 12))
        glass.addLine(to: CGPoint(x: -22, y: -shoulder - 12))
        glass.addQuadCurve(to: CGPoint(x: 0, y: -shoulder), control: CGPoint(x: 0, y: -shoulder - 12))
        glass.closeSubpath()
    }
}
