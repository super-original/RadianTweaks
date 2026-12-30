import SwiftUI

/// How things a tweak adds move. Everything uses the same spring, so it moves as one.
enum Motion {
    static let spring = Spring(response: 0.33, dampingRatio: 0.86)
    static var isReduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static var animation: Animation { isReduced ? .easeOut(duration: 0.15) : .spring(spring) }
}
