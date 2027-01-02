// The people who helped make RadianTweaks, in the order they joined. The Tweaks page thanks them, like About does for Radian.
import AppKit
import MachO

struct Contributor {
    let name: String     // on GitHub
    let picture: String  // the name of the file in Contributors, at most 11 letters. It's 112 by 112 pixels.
    let work: String     // fits on one line
    var login: String? = nil  // on GitHub, if it isn't the name

    static let all = [
        Contributor(name: "Meenhal", picture: "meenhal", work: "Space swipes, saved tabs bar and Tweaks page."),
        Contributor(name: "Pixelied", picture: "pixelied", work: "Tab previews, liquid swipes and search shortcuts."),
        Contributor(name: "Mehul", picture: "m3hu1", work: "Dimmed closed pinned tabs.", login: "m3hu1"),
        Contributor(name: "thepeacemonk", picture: "peacemonk", work: "Icon Picker and Tint Pinned Tabs."),
        Contributor(name: "manavo-o", picture: "manavo", work: "Ask This Page, Apple Passwords and Search Router."),
    ]

    /// The Makefile puts the pictures into the add-on, so showing them doesn't need the internet.
    var image: NSImage? {
        var size: UInt = 0
        guard let bytes = getsectiondata(#dsohandle.assumingMemoryBound(to: mach_header_64.self), "__TEXT", "__by_" + picture, &size) else { return nil }
        return NSImage(data: Data(bytes: bytes, count: Int(size)))
    }
}
