import AppKit

enum DevMotion {
    static var enabled: Bool { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static func appear(_ view: NSView, lift: CGFloat = 0) {
        guard enabled, let layer = view.layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.16
        layer.add(fade, forKey: "reveal")
        if lift != 0 {
            let slide = CABasicAnimation(keyPath: "transform.translation.y")
            slide.fromValue = lift
            slide.toValue = 0
            slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
            slide.duration = 0.2
            layer.add(slide, forKey: "rise")
        }
    }
}
