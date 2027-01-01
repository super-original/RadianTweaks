// Radian's frame can receive a new page path after layout, without a resize.
import AppKit

private final class TestShell: NSView {}
private final class TestToolbar: NSView {}
private final class TestField: NSView {}
private final class TestOmnibox: NSView {}
private final class TestList: NSView { var tiles: [NSView] = [] }
let RTRadianFieldInput = "field", RTRadianSidebarOmnibox = "omnibox"
private final class TestNavigation: NSView {}
let RTRadianSidebarNavigation = "navigation"
let RTRadianGlassInk = "ink"
let RTRadianShell = "shell", RTRadianFrame = "frame", RTRadianToolbarSurface = "toolbar"
private let frame = NSView(frame: NSRect(x: 0, y: 0, width: 1024, height: 720))
func RTClass(_ name: String) -> AnyClass! {
    if name == RTRadianFieldInput { return TestField.self }
    if name == RTRadianSidebarOmnibox { return TestOmnibox.self }
    if name == RTRadianSidebarNavigation { return TestNavigation.self }
    return name == RTRadianShell ? TestShell.self : TestToolbar.self
}
func RTViews(_ name: String) -> [NSView] { name == RTRadianFrame ? [frame] : [] }
func RTDefaults() -> UserDefaults { UserDefaults(suiteName: "com.radiantweaks.test.browserTheme")! }
func RTPatchOn(_ name: String) -> Bool { true }

@MainActor func checkThemeStartup() {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: frame.bounds, styleMask: [.titled], backing: .buffered, defer: true)
    let shell = TestShell(frame: frame.bounds)
    window.contentView = shell
    shell.addSubview(frame)
    let sidebar = TestToolbar(frame: frame.bounds)
    shell.addSubview(sidebar)
    let ink = NSView(frame: NSRect(x: 0, y: 0, width: 36, height: 36))
    ink.wantsLayer = true
    sidebar.addSubview(ink)
    window.appearance = NSAppearance(named: .aqua)
    RTBrowserTheme.updateInk(ink)
    RTBrowserTheme.updateInk(ink)
    precondition(ink.layer!.filters?.count == 1)
    let context = CIContext()
    func renderedAlpha(_ alpha: CGFloat) -> UInt8 {
        let filter = ink.layer!.filters!.first as! CIFilter
        filter.setValue(CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: alpha)), forKey: kCIInputImageKey)
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(filter.outputImage!, toBitmap: &pixel, rowBytes: 4,
                       bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
        return pixel[3]
    }
    precondition((192...195).contains(renderedAlpha(0.55)))
    let navigation = TestNavigation(frame: sidebar.bounds)
    sidebar.addSubview(navigation)
    navigation.addSubview(ink)
    RTBrowserTheme.updateInk(ink)
    precondition(ink.layer!.filters?.count == 1)
    precondition(renderedAlpha(0) == 0 && renderedAlpha(1) == 255)
    precondition((134...137).contains(renderedAlpha(0.19)))
    precondition((233...237).contains(renderedAlpha(0.55)))
    window.appearance = NSAppearance(named: .darkAqua)
    RTBrowserTheme.updateInk(ink)
    precondition(ink.layer!.filters?.isEmpty != false)
    window.appearance = NSAppearance(named: .aqua)
    shell.addSubview(ink)
    RTBrowserTheme.updateInk(ink)
    precondition(ink.layer!.filters?.isEmpty != false)
    let box = TestOmnibox(frame: sidebar.bounds)
    sidebar.addSubview(box)
    let field = TestField(frame: NSRect(x: 8, y: 0, width: 240, height: 36))
    box.addSubview(field)
    let list = TestList(frame: sidebar.bounds)
    sidebar.addSubview(list)
    let tile = NSView(frame: NSRect(x: 8, y: 0, width: 116, height: 44))
    list.addSubview(tile)
    list.tiles = [tile]
    for (owner, target) in [(field as NSView, field as NSView), (list, tile)] {
        target.wantsLayer = true
        let native = CALayer()
        target.layer!.addSublayer(native)
        RTBrowserTheme.updateSurfaces(owner)
        RTBrowserTheme.updateSurfaces(owner)
        precondition(target.layer!.sublayers!.count == 2 && target.layer!.sublayers!.last === native)
        let fill = target.layer!.sublayers!.first!
        precondition(fill.cornerRadius == (target === field ? 18 : 12))
        target.setFrameSize(NSSize(width: 160, height: target.frame.height))
        precondition(fill.frame == target.bounds)
    }
    list.tiles = []
    RTBrowserTheme.updateSurfaces(list)
    precondition(tile.layer!.sublayers!.count == 1)
    window.appearance = NSAppearance(named: .darkAqua)
    RTBrowserTheme.updateSurfaces(field)
    precondition(field.layer!.sublayers!.count == 1)
    window.appearance = nil
    let section = NSView(frame: frame.bounds)
    frame.addSubview(section)
    frame.wantsLayer = true
    section.wantsLayer = true
    let shape = CAShapeLayer()
    shape.frame = frame.bounds
    shape.fillRule = .evenOdd
    section.layer!.addSublayer(shape)
    func cutout(_ left: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.addRect(frame.bounds)
        path.addRect(CGRect(x: left, y: 8, width: frame.bounds.width - left - 8, height: 704))
        return path
    }
    shape.path = cutout(8)
    let defaults = RTDefaults()
    defer { defaults.removePersistentDomain(forName: "com.radiantweaks.test.browserTheme") }
    defaults.removePersistentDomain(forName: "com.radiantweaks.test.browserTheme")
    var first = BrowserPalette()
    first.intensity = 0.72
    defaults.set(try! JSONEncoder().encode(first), forKey: "browserThemePalette")
    RTBrowserTheme.enable(true)
    let layers = frame.layer!.sublayers!.filter { $0.mask is CAShapeLayer }
    precondition(layers.count == 2)
    for left: CGFloat in [256, 8, 256] {
        shape.path = cutout(left)
        for layer in layers {
            let path = (layer.mask as! CAShapeLayer).path!
            precondition(path.contains(CGPoint(x: 80, y: 200), using: .evenOdd) == (left == 256))
            precondition(!path.contains(CGPoint(x: 500, y: 200), using: .evenOdd))
        }
    }
    let tint = layers.first { $0.contents != nil }!
    precondition(tint.opacity == 0.72)
    first.intensity = 0.35
    RTBrowserTheme.save(first, in: 1)
    precondition(tint.opacity == 0.35)
    Spaces.active = 2
    RTBrowserTheme.refresh(window)
    precondition(tint.opacity == 0.72)
    var second = BrowserPalette()
    second.points = BrowserPalette.presets[3]
    second.intensity = 0.91
    RTBrowserTheme.save(second, in: 2)
    precondition(tint.opacity == 0.91)
    Spaces.active = 1
    RTBrowserTheme.refresh(window)
    precondition(tint.opacity == 0.35)
    for (id, expected) in [(1, first), (2, second)] {
        let data = defaults.data(forKey: "browserThemePalette.\(id)")!
        let saved = try! JSONDecoder().decode(BrowserPalette.self, from: data)
        precondition(saved == expected)
    }
    window.appearance = NSAppearance(named: .aqua)
    RTBrowserTheme.updateSurfaces(field)
    precondition(field.layer!.sublayers!.count == 2)
    RTBrowserTheme.enable(false)
    precondition(field.layer!.sublayers!.count == 1)
    precondition(layers.allSatisfy { $0.superlayer == nil })
}

let RTRadianSidebar = "sidebar", RTRadianTabListContent = "document", RTRadianTabList = "list"
enum Spaces {
    static var active = 1
    static func shown(in window: NSWindow, state: Any) -> NSNumber? { NSNumber(value: active) }
}
func child(_ object: Any?, _ name: String) -> Any? { (object as? TestList)?.tiles }
func pairs(_ dictionary: Any?) -> [(key: Any, value: Any)] {
    (dictionary as? [NSView] ?? []).enumerated().map { ($0.offset, $0.element) }
}
func RTBool(_ view: NSView, _ key: String) -> Bool { false }
func RTSetBool(_ view: NSView, _ key: String, _ flag: Bool) {}
