import AppKit
import CoreImage
import SwiftUI

/// The type behind @State, which is a macro that only comes with Xcode. Apple's Command Line Tools are enough this way.
private typealias Stored = State

private let prefs = RTDefaults()!
private enum Art {
  private static let pages: [Data] = {
    let data = RTIconData()
    return (try? PropertyListDecoder().decode([Data].self, from: data)) ?? []
  }()
  private static func unpack<T: Decodable>(_ index: Int) -> T? {
    guard pages.indices.contains(index),
      let data = try? (pages[index] as NSData).decompressed(using: .zlib)
    else { return nil }
    return try? JSONDecoder().decode(T.self, from: data as Data)
  }
  static let categories: [String: Int] = unpack(0) ?? [:]
  static let names = categories.keys.sorted()
  private static var pageIndex = -1
  private static var page = [String]()
  private static let cache: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.countLimit = 96
    return cache
  }()
  static func trim() {
    cache.removeAllObjects()
    pageIndex = -1
    page = []
  }
  private static func svg(_ key: String) -> String {
    var index = 0
    var end = names.count
    while index < end {
      let mid = (index + end) / 2
      if names[mid] < key { index = mid + 1 } else { end = mid }
    }
    guard index < names.count, names[index] == key else { return "" }
    if pageIndex != index / 64 {
      pageIndex = index / 64
      page = unpack(pageIndex + 1) ?? []
    }
    return page.indices.contains(index % 64) ? page[index % 64] : ""
  }
  static func image(_ name: String) -> NSImage {
    if let hit = cache.object(forKey: name as NSString) { return hit }
    let img =
      NSImage(data: Data(svg(name).utf8)) ?? NSImage(size: NSSize(width: 24, height: 24))
    img.isTemplate = true
    cache.setObject(img, forKey: name as NSString)
    return img
  }
  static let savedStar: NSImage = {
    let svg =
      Art.svg("star").replacingOccurrences(of: "fill=\"none\"", with: "fill=\"#000000\"")
    guard let result = NSImage(data: Data(svg.utf8)) else { return image("star") }
    result.isTemplate = true
    return result
  }()
  static func color(_ hex: String) -> NSColor {
    let v = Int(hex, radix: 16) ?? 0
    return NSColor(
      srgbRed: CGFloat(v >> 16) / 255, green: CGFloat((v >> 8) & 255) / 255,
      blue: CGFloat(v & 255) / 255, alpha: 1)
  }
  static func hsvToRGB(_ h: Double, _ s: Double, _ v: Double) -> (Double, Double, Double) {
    let h6 = (h.truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1) * 6
    let i = Int(h6)
    let f = h6 - Double(i)
    let p = v * (1 - s)
    let q = v * (1 - s * f)
    let t = v * (1 - s * (1 - f))
    switch i % 6 {
    case 0: return (v, t, p)
    case 1: return (q, v, p)
    case 2: return (p, v, t)
    case 3: return (p, q, v)
    case 4: return (t, p, v)
    default: return (v, p, q)
    }
  }
  static func rgbToHSV(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
    let hi = max(r, g, b), lo = min(r, g, b)
    let d = hi - lo
    let s = hi > 0 ? d / hi : 0
    var h = 0.0
    if d > 0 {
      if hi == r {
        h = ((g - b) / d).truncatingRemainder(dividingBy: 6)
        if h < 0 { h += 6 }
      } else if hi == g {
        h = (b - r) / d + 2
      } else {
        h = (r - g) / d + 4
      }
      h /= 6
    }
    return (h, s, hi)
  }
  static func srgbColor(hue: Double, saturation: Double, brightness: Double) -> NSColor {
    let (r, g, b) = hsvToRGB(hue, saturation, brightness)
    return NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
  }
  // Keep the chosen color faithful; only nudge colors that would disappear on the surface.
  static func legible(_ source: String, dark: Bool) -> String {
    let c = color(source)
    let channels = [Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent)]
    func luminance(_ rgb: [Double]) -> Double {
      let linear = rgb.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
      return linear[0] * 0.2126 + linear[1] * 0.7152 + linear[2] * 0.0722
    }
    for i in 0...20 {
      let t = Double(i) / 20
      let rgb = channels.map { $0 * (1 - t) + (dark ? t : 0) }
      if dark ? luminance(rgb) >= 0.06 : luminance(rgb) <= 0.72 {
        return rgb.map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined()
      }
    }
    return source
  }
  static func hex(_ c: Color) -> String {
    let n = NSColor(c).usingColorSpace(.sRGB) ?? .black
    return [n.redComponent, n.greenComponent, n.blueComponent].map {
      String(format: "%02X", Int((max(0, min(1, $0)) * 255).rounded()))
    }.joined()
  }
  static func render(_ value: [String]) -> CGImage? {
    let size = NSSize(width: 72, height: 72)
    let canvas = NSImage(size: size, flipped: false) { rect in
      func draw(_ key: String, _ box: NSRect, _ color: NSColor) {
        image(key).draw(in: box)
        color.setFill()
        box.fill(using: .sourceAtop)
      }
      let tint = color(value[1])
      draw(value[0], rect, tint)
      return true
    }
    return canvas.cgImage(forProposedRect: nil, context: nil, hints: nil)
  }
}

private struct Spectrum: View {
  @Binding var tint: Color
  @Stored private var hue: Double
  @Stored private var saturation: Double
  @Stored private var brightness: Double
  init(tint: Binding<Color>) {
    _tint = tint
    let c = NSColor(tint.wrappedValue).usingColorSpace(.sRGB) ?? .systemBlue
    let (h, s, v) = Art.rgbToHSV(
      Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent))
    _hue = State(initialValue: h)
    _saturation = State(initialValue: s)
    _brightness = State(initialValue: v)
  }
  func update() {
    tint = Color(nsColor: Art.srgbColor(hue: hue, saturation: saturation, brightness: brightness))
  }
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @GestureState private var draggingColor = false
  @GestureState private var draggingHue = false

  private static let srgbSpace = CGColorSpace(name: CGColorSpace.sRGB)!
  private static var cachedHue = -1.0
  private static var cachedSB: CGImage?
  private static let hueImage: CGImage? = {
    let w = 256
    var pixels = [UInt8](repeating: 255, count: w * 4)
    for x in 0..<w {
      let (r, g, b) = Art.hsvToRGB(Double(x) / Double(w - 1), 1, 1)
      let i = x * 4
      pixels[i] = UInt8((r * 255).rounded())
      pixels[i + 1] = UInt8((g * 255).rounded())
      pixels[i + 2] = UInt8((b * 255).rounded())
    }
    guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
    return CGImage(
      width: w, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
      space: srgbSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
      provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
  }()
  private func sbImage(hue: Double) -> CGImage? {
    if abs(hue - Self.cachedHue) < 0.0001, let hit = Self.cachedSB { return hit }
    let size = 96
    var pixels = [UInt8](repeating: 255, count: size * size * 4)
    for y in 0..<size {
      let v = 1 - Double(y) / Double(size - 1)
      for x in 0..<size {
        let s = Double(x) / Double(size - 1)
        let (r, g, b) = Art.hsvToRGB(hue, s, v)
        let i = (y * size + x) * 4
        pixels[i] = UInt8((r * 255).rounded())
        pixels[i + 1] = UInt8((g * 255).rounded())
        pixels[i + 2] = UInt8((b * 255).rounded())
      }
    }
    guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
    let img = CGImage(
      width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
      space: Self.srgbSpace,
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
      provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    Self.cachedHue = hue
    Self.cachedSB = img
    return img
  }

  private func marker(_ fill: Color, _ dragging: Bool) -> some View {
    Circle().fill(fill)
      .overlay(Circle().strokeBorder(.white.opacity(0.95), lineWidth: 2))
      .frame(width: 22, height: 22)
      .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
      .scaleEffect(dragging && !reduceMotion ? 1.22 : 1)
      .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: dragging)
      .allowsHitTesting(false)
  }
  var body: some View {
    let selected = Color(
      nsColor: Art.srgbColor(hue: hue, saturation: saturation, brightness: brightness))
    let pureHue = Color(nsColor: Art.srgbColor(hue: hue, saturation: 1, brightness: 1))
    VStack(spacing: 16) {
      GeometryReader { g in
        Group {
          if let img = sbImage(hue: hue) {
            Image(decorative: img, scale: 1).resizable()
          } else {
            Rectangle().fill(selected)
          }
        }
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 15, style: .continuous)
            .strokeBorder(.white.opacity(0.22), lineWidth: 1)
        )
        .overlay(
          marker(selected, draggingColor).position(
            x: saturation * g.size.width, y: (1 - brightness) * g.size.height)
        )
        .contentShape(Rectangle()).gesture(
          DragGesture(minimumDistance: 0)
            .updating($draggingColor) { _, active, _ in active = true }
            .onChanged { e in
              saturation = min(1, max(0, e.location.x / g.size.width))
              brightness = 1 - min(1, max(0, e.location.y / g.size.height))
              update()
            })
      }
      GeometryReader { g in
        Group {
          if let img = Self.hueImage {
            Image(decorative: img, scale: 1).resizable()
          } else {
            Rectangle().fill(pureHue)
          }
        }
        .clipShape(Capsule())
        .overlay(marker(pureHue, draggingHue).position(x: hue * g.size.width, y: 8))
        .contentShape(Rectangle()).gesture(
          DragGesture(minimumDistance: 0)
            .updating($draggingHue) { _, active, _ in active = true }
            .onChanged { e in
              hue = min(1, max(0, e.location.x / g.size.width))
              update()
            })
      }.frame(height: 16)
    }
  }
}
// Keep Radian's contents, geometry, mask and animations. Only the chromatic
// part of the blue artwork is tinted. Neutral paper and highlights stay intact.
private final class FolderTint {
  static let nativeBlue = "32AFFF"
  weak var list: NSView?
  weak var target: CALayer?
  let value: [String]
  private let filter: CIFilter?
  private let symbol = CALayer()

  private let preview: Bool
  private weak var host: CALayer?
  private let ink: SIMD3<Double>
  private let highlight: SIMD3<Double>
  private let strength: Double
  private var lastOrigin = CGPoint.zero
  private var frameChange: NSKeyValueObservation?
  private var transitionChange: NSKeyValueObservation?
  private weak var transition: CALayer?
  private var transitionFilter: CIFilter?
  private var expanded: Bool
  private var artworkChange: NSKeyValueObservation?
  private var lastBounds = CGRect.null
  private var lastScale: CGFloat = 0

  // Project the SVG onto the front flap before reducing it to display pixels.
  // Sampling the bevel and the stroke together avoids a second resampling by CA.
  private func relief(pixels: Int, side: Double) -> CGImage? {
    guard let mask = Art.render([value[0], "FFFFFF"]),
      let alpha = CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8,
        bytesPerRow: 128, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
      let out = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
        bytesPerRow: pixels * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
      let source = alpha.data?.assumingMemoryBound(to: UInt8.self),
      let dest = out.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
    alpha.interpolationQuality = .high
    alpha.draw(mask, in: CGRect(x: 0, y: 0, width: 128, height: 128))
    let width = side * (expanded ? 0.46 : 0.44)
    let height = side * (expanded ? 0.35 : 0.44)
    let perspective = expanded ? 0.13 : 0.0
    let center = Double(pixels) / 2
    for py in 0..<pixels {
      for px in 0..<pixels {
        var opacity = 0.0, rim = 0.0
        for sy in 0..<8 {
          let y = (Double(py) + (Double(sy) + 0.5) / 8 - center) / height
          let factor = 1 - perspective * y
          let v = Int((0.5 + (y - perspective * 0.25) / factor) * 128)
          guard v >= 0, v < 128 else { continue }
          for sx in 0..<8 {
            let x = (Double(px) + (Double(sx) + 0.5) / 8 - center) / width
            let u = Int((0.5 + x / factor) * 128)
            guard u >= 0, u < 128 else { continue }
            let a = Double(source[v * 128 + u]) / 255
            let above = v >= 7 ? Double(source[(v - 7) * 128 + u]) / 255 : 0
            let edge = max(0, above - a) * 0.42
            let stroke = a * strength
            opacity += stroke + edge * (1 - stroke)
            rim += edge * (1 - stroke)
          }
        }
        let i = (py * pixels + px) * 4
        let rgb = (ink * (opacity - rim) + highlight * rim) * (255.0 / 64.0)
        dest[i] = UInt8(clamping: Int(rgb.x.rounded()))
        dest[i + 1] = UInt8(clamping: Int(rgb.y.rounded()))
        dest[i + 2] = UInt8(clamping: Int(rgb.z.rounded()))
        dest[i + 3] = UInt8((opacity * 255 / 64).rounded())
      }
    }
    return out.makeImage()
  }

  init(_ layer: CALayer, _ selection: [String], expanded: Bool, preview: Bool = false) {
    self.expanded = expanded
    self.preview = preview
    target = layer
    value = selection
    let color = Art.color(selection[1])
    let matrix = selection[1] == Self.nativeBlue ? nil : CIFilter(name: "CIColorMatrix")
    // Map blue minus red to the new hue, retaining variations in the
    // green channel that distinguish the lip, face and lower edge.
    func channel(_ component: CGFloat) -> CIVector {
      CIVector(x: 0.82 - component, y: 0.65, z: component - 0.47, w: 0)
    }
    matrix?.setValue(channel(color.redComponent), forKey: "inputRVector")
    matrix?.setValue(channel(color.greenComponent), forKey: "inputGVector")
    matrix?.setValue(channel(color.blueComponent), forKey: "inputBVector")
    filter = matrix
    if let matrix { layer.filters = (layer.filters ?? []) + [matrix] }
    // Keep the folder hue in both the recessed stroke and its lower lip.
    // Saturated colors need a colored shadow, even on a light background.
    let h = color.hueComponent, s = color.saturationComponent, v = color.brightnessComponent
    func tone(_ saturation: CGFloat, _ brightness: CGFloat) -> SIMD3<Double> {
      let c = NSColor(hue: h, saturation: saturation, brightness: brightness, alpha: 1)
        .usingColorSpace(.sRGB) ?? color
      return SIMD3(c.redComponent, c.greenComponent, c.blueComponent)
    }
    let lift = v < 0.55 || (color.redComponent * 0.21 + color.greenComponent * 0.72
      + color.blueComponent * 0.07 < 0.23)
    ink = lift ? tone(s * 0.65, min(1, v + 0.44)) : tone(min(1, s * 1.3), v * 0.66)
    highlight = tone(s * 0.42, min(1, v + 0.56))
    strength = 0.94
    if preview { attach(to: layer.superlayer) }
  }

  // Keep the symbol outside both the still artwork and the temporary animation.
  // Neither swapping the image nor hiding that layer should hide the symbol.
  private func attach(to parent: CALayer?) {
    guard value[0] != "folder-default", let parent, symbol.superlayer !== parent else { return }
    host = parent
    symbol.zPosition = 1
    symbol.actions = ["contents": NSNull(), "opacity": NSNull(), "position": NSNull()]
    parent.addSublayer(symbol)
  }

  private func detachTransition() {
    if let layer = transition, let effect = transitionFilter {
      let kept = (layer.filters ?? []).filter { ($0 as? CIFilter) !== effect }
      layer.filters = kept.isEmpty ? nil : kept
    }
    transition = nil
    transitionFilter = nil
  }

  private func syncTransition() {
    guard let host, let target, let filter else { return }
    // Tint the animation before its first visible frame, even if inserted hidden.
    if !(target.filters ?? []).contains(where: { ($0 as? CIFilter) === filter }) {
      target.filters = (target.filters ?? []) + [filter]
    }
    let animated = host.sublayers?.last {
      $0 !== target && $0 !== symbol && !target.frame.isEmpty && $0.frame == target.frame
    }
    if animated === transition, let effect = transitionFilter,
      (animated?.filters ?? []).contains(where: { ($0 as? CIFilter) === effect }) { return }
    if animated == nil && transition == nil { return }
    detachTransition()
    if let animated, let copy = filter.copy() as? CIFilter {
      transition = animated
      transitionFilter = copy
      animated.filters = (animated.filters ?? []) + [copy]
    }
  }

  // Radian can swap folder artwork without laying out the row.
  func followArtwork(in row: NSView) {
    host = row.layer
    attach(to: host)
    syncTransition()
    let changed = { [weak self, weak row] in
      guard let self, let row else { return }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      self.attach(to: row.layer)
      self.syncTransition()
      self.update(open: child(row, "expanded") as? Bool, scale: row.window?.backingScaleFactor)
      CATransaction.commit()
    }
    artworkChange = target?.observe(\.contents, options: []) { _, _ in
      changed()
    }
    frameChange = target?.observe(\.position, options: []) { _, _ in changed() }
    transitionChange = row.layer?.observe(\.sublayers, options: []) { _, _ in
      changed()
    }
  }

  func update(open: Bool? = nil, scale: CGFloat? = nil) {
    guard let layer = target, let host, symbol.superlayer != nil else { return }
    let b = layer.bounds
    let origin = layer.superlayer === host ? layer.frame.origin : lastOrigin
    let density = max(1, scale ?? layer.contentsScale)
    let state = open ?? expanded
    let redraw = state != expanded || b != lastBounds || density != lastScale
    guard !b.isEmpty, redraw || origin != lastOrigin else { return }
    let moving = state != expanded && !lastBounds.isNull && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    lastOrigin = origin
    expanded = state
    lastBounds = b
    lastScale = density
    let side = min(b.width, b.height) * density
    let pixels = max(2, Int(ceil(side * 0.28)) * 2)
    let size = CGFloat(pixels) / density
    let offset = b.height * (expanded ? 0.145 : 0.105) * (preview ? -1 : 1)
    let x = ((b.midX - size / 2) * density).rounded() / density
    let y = ((b.midY + offset - size / 2) * density).rounded() / density
    symbol.contentsScale = density
    if redraw, let image = relief(pixels: pixels, side: side) { symbol.contents = image }
    let start = symbol.presentation()?.position ?? symbol.position
    symbol.frame = CGRect(x: origin.x + x, y: origin.y + y, width: size, height: size)
    if moving {
      let slide = CABasicAnimation(keyPath: "position")
      slide.fromValue = NSValue(point: start)
      slide.toValue = NSValue(point: symbol.position)
      slide.duration = 0.16
      slide.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
      symbol.add(slide, forKey: "folderPosition")
    }
  }

  func remove() {
    artworkChange?.invalidate()
    frameChange?.invalidate()
    transitionChange?.invalidate()
    detachTransition()
    host = nil
    symbol.removeFromSuperlayer()
    if let layer = target, let filter, let filters = layer.filters {
      let remaining = filters.filter { ($0 as? CIFilter) !== filter }
      layer.filters = remaining.isEmpty ? nil : remaining
    }
  }
}

private struct FolderPreview: NSViewRepresentable {
  let original: CALayer
  let expanded: Bool
  let value: [String]
  final class PreviewView: NSView {
    var tint: FolderTint?
    let artwork = CALayer()
    override func layout() {
      super.layout()
      artwork.frame = bounds
      tint?.update(scale: window?.backingScaleFactor)
    }
  }
  func makeNSView(context: Context) -> PreviewView {
    let view = PreviewView()
    view.wantsLayer = true
    view.artwork.contents = original.contents
    view.artwork.contentsGravity = original.contentsGravity
    view.artwork.contentsScale = original.contentsScale
    view.layer?.addSublayer(view.artwork)
    return view
  }
  func updateNSView(_ view: PreviewView, context: Context) {
    guard view.tint?.value != value else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    view.tint?.remove()
    view.tint = FolderTint(view.artwork, value, expanded: expanded, preview: true)
    view.tint?.update(scale: view.window?.backingScaleFactor)
    CATransaction.commit()
  }
}

private struct PickerPanel: View {
  let folderLayer: CALayer?
  let expanded: Bool
  let folder: Bool
  let save: ([String]?) -> Void
  @Stored var name: String
  @Stored var tint: Color
  @Stored private var query = ""
  @Stored private var category = 0
  @Stored private var editing = false
  @Stored private var revision = 0
  @FocusState private var focused: Bool
  @FocusState private var focusedIcon: String?
  @Stored private var favorites = prefs.stringArray(forKey: "dooFavorites") ?? []
  @Stored private var recent = prefs.stringArray(forKey: "dooRecent") ?? []
  @Environment(\.colorScheme) private var scheme
  var displayHex: String { Art.legible(hex, dark: scheme == .dark) }
  var ink: Color { Color(nsColor: Art.color(displayHex)) }
  var hex: String { Art.hex(tint) }
  static let groups = [
    ("clock-default", "Recent"), ("grid-01", "All"), ("face-smile", "People and communication"),
    ("folder-default", "Files"), ("camera", "Media and technology"), ("sun", "Everyday"),
    ("arrow-right", "Arrows and navigation"),
  ]
  var matches: [String] {
    if !query.isEmpty {
      let needle = query.replacingOccurrences(of: " ", with: "-")
      return Art.names.filter {
        $0.localizedCaseInsensitiveContains(needle)
      }
    }
    if category == 0 {
      var used = Set<String>()
      return
        (recent + [
          name, "heart", "home-default", "folder-default", "camera", "sun", "face-smile",
          "music-beam-note", "globe", "laptop", "chat-default", "star",
        ] + Art.names).filter { Art.categories[$0] != nil && used.insert($0).inserted }
    }
    return category == 1 ? Art.names : Art.names.filter { Art.categories[$0] == category }
  }
  func apply() {
    prefs.set(Array(([name] + recent.filter { $0 != name }).prefix(48)), forKey: "dooRecent")
    save([name, hex])
  }
  static let panelCorner: CGFloat = 28
  static let panelWidth: CGFloat = 320
  static let panelHeight: CGFloat = 444
  private static let barHeight: CGFloat = 40
  private static let barInset: CGFloat = 8

  var search: some View {
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
      TextField("Search", text: $query).textFieldStyle(.plain).focused($focused)
        .onSubmit {
          if let first = matches.first {
            name = first
            apply()
          }
        }
      if !query.isEmpty {
        Button {
          query = ""
        } label: {
          Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
        }
      }
    }.font(.system(size: 14)).padding(.horizontal, 13).frame(height: Self.barHeight)
      .glassEffect(.regular, in: Capsule())
      .overlay(
        Capsule().strokeBorder(
          focused ? Color.accentColor.opacity(0.65) : .clear,
          lineWidth: 1.5)
      )
      .padding(.horizontal, Self.barInset)
      .padding(.top, Self.barInset)
      .padding(.bottom, 6)
  }
  private struct IconCell: View {
    let key: String
    let selected: Bool
    let ink: Color
    @Stored private var hovered = false
    var body: some View {
      Image(nsImage: Art.image(key)).resizable().renderingMode(.template)
        .frame(width: 27, height: 27).foregroundStyle(selected ? ink : Color.primary)
        .frame(width: 44, height: 40)
        .background(
          selected ? ink.opacity(0.17) : Color.primary.opacity(hovered ? 0.09 : 0),
          in: RoundedRectangle(cornerRadius: 13, style: .continuous)
        )
        .contentShape(Rectangle()).onHover { hovered = $0 }
    }
  }

  var grid: some View {
    let keys = matches
    let selectedColor = ink
    return ScrollView {
      LazyVGrid(columns: Array(repeating: GridItem(.fixed(48), spacing: 3), count: 6), spacing: 2) {
        ForEach(keys, id: \.self) { key in
          Button {
            name = key
            apply()
          } label: {
            IconCell(key: key, selected: name == key, ink: selectedColor)
          }
          .focused($focusedIcon, equals: key)
          .focusEffectDisabled()
          .overlay {
            if focusedIcon == key {
              RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(Color.accentColor, lineWidth: 2)
                .allowsHitTesting(false)
            }
          }
          .help(key).accessibilityLabel(key)
        }
      }.padding(.vertical, 4)
      if keys.isEmpty { Text("No icons found").foregroundStyle(.secondary).padding() }
    }.scrollIndicators(.hidden).id("\(category)-\(query)")
  }
  var palette: some View {
    VStack(spacing: 16) {
      HStack {
        Button {
          editing = false
        } label: {
          Image(systemName: "chevron.left").fontWeight(.medium).frame(width: 32, height: 32)
            .glassEffect(.regular.interactive(), in: Circle())
        }.help("Back to icons")
        HStack(spacing: 7) {
          if let folderLayer {
            FolderPreview(original: folderLayer, expanded: expanded, value: [name, hex]).frame(width: 25, height: 25)
          } else if let cg = Art.render([name, displayHex]) {
            Image(decorative: cg, scale: 2).resizable().frame(width: 21, height: 21)
          }
          Text("#" + hex).monospaced().textSelection(.enabled)
        }.padding(.horizontal, 11).frame(height: 32)
          .glassEffect(.regular.tint(ink.opacity(0.12)), in: Capsule())
        Spacer()
        if folder { Button("Folder only") { name = "folder-default" }.buttonStyle(.glass) }
      }.padding(.horizontal, 12).padding(.top, 12)
      Spectrum(tint: $tint).id(revision).padding(.horizontal, 14)
      VStack(spacing: 10) {
        favoriteStrip.padding(.horizontal, 8)
        HStack(spacing: 10) {
          Button {
            save(nil)
          } label: {
            actionLabel("refresh", "Restore")
          }.buttonStyle(.glass)
          Button(action: apply) {
            actionLabel("check-tick-single", "Apply")
          }.buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
        }.buttonBorderShape(.capsule).controlSize(.large).padding(.horizontal, 12).padding(.bottom, 12)
      }
    }
  }
  private func actionLabel(_ icon: String, _ title: String) -> some View {
    HStack(spacing: 6) {
      Image(nsImage: Art.image(icon)).resizable().renderingMode(.template)
        .frame(width: 15, height: 15)
      Text(title).font(.system(size: 13, weight: .medium))
    }.frame(maxWidth: .infinity)
  }

  private func swatch(_ index: Int) -> some View {
    let saved = index < favorites.count ? favorites[index] : nil
    let selected = saved == hex
    return Button {
      if let saved {
        tint = Color(nsColor: Art.color(saved))
        revision += 1
      } else if !favorites.contains(hex) {
        favorite()
      }
    } label: {
      ZStack {
        if let saved {
          let color = Color(nsColor: Art.color(Art.legible(saved, dark: scheme == .dark)))
          Circle().fill(color).frame(width: selected ? 22 : 26, height: selected ? 22 : 26)
          if selected { Circle().strokeBorder(color, lineWidth: 1.5) }
        } else {
          Circle().fill(Color.primary.opacity(0.065)).frame(width: 26, height: 26)
          Image(nsImage: Art.image("plus-default")).resizable().renderingMode(.template)
            .frame(width: 14, height: 14).foregroundStyle(.secondary)
        }
      }.frame(width: 30, height: 30).contentShape(Circle())
    }.help(saved.map { "Use #" + $0 } ?? "Save current color")
      .accessibilityLabel(saved.map { "Favorite color #" + $0 } ?? "Save current color")
  }

  private var favoriteStrip: some View {
    let saved = favorites.contains(hex)
    let full = !saved && favorites.count >= 5
    let hint =
      saved
      ? "Remove from favorites" : (full ? "Remove a favorite to make room" : "Add to favorites")
    return HStack(spacing: 10) {
      HStack(spacing: 0) {
        ForEach(0..<5, id: \.self) { i in
          swatch(i)
          if i < 4 { Spacer(minLength: 2) }
        }
      }.padding(.horizontal, 6).frame(height: Self.barHeight)
        .glassEffect(.regular, in: Capsule())
      Button(action: favorite) {
        Image(nsImage: saved ? Art.savedStar : Art.image("star"))
          .resizable().renderingMode(.template).frame(width: 20, height: 20)
          .foregroundStyle(saved ? Color(nsColor: .systemOrange) : Color.primary)
          .frame(width: Self.barHeight, height: Self.barHeight).contentShape(Circle())
      }.buttonStyle(.plain).glassEffect(.regular.interactive(), in: Circle())
        .disabled(full).opacity(full ? 0.4 : 1).help(hint).accessibilityLabel(hint)
    }.animation(.snappy(duration: 0.18), value: favorites)
  }

  var footer: some View {
    HStack(spacing: 0) {
      ForEach(Self.groups.indices, id: \.self) { i in
        Button {
          category = i
          query = ""
          focused = false
        } label: {
          Image(nsImage: Art.image(Self.groups[i].0)).resizable().frame(width: 16, height: 16)
            .frame(width: 28, height: 28).background(
              category == i && query.isEmpty ? Color.primary.opacity(0.14) : .clear, in: Circle()
            )
            .contentShape(Circle())
        }.help(Self.groups[i].1).accessibilityLabel(Self.groups[i].1)
        Spacer(minLength: 0)
      }
      Divider().frame(height: 16)
      Spacer(minLength: 0)
      Button {
        focused = false
        editing = true
      } label: {
        Circle().fill(ink).overlay(Circle().strokeBorder(.secondary.opacity(0.4))).frame(
          width: 20, height: 20
        ).frame(width: 28, height: 28)
      }.help("Choose a color or manage favorites").accessibilityLabel("Choose a color")
      Spacer(minLength: 0)
      Button {
        save(nil)
      } label: {
        Image(systemName: "arrow.counterclockwise").frame(width: 28, height: 28)
      }.help("Restore original")
    }.padding(.horizontal, 6).frame(maxWidth: .infinity).frame(height: Self.barHeight)
      .glassEffect(.regular, in: Capsule())
      .padding(.horizontal, Self.barInset)
      .padding(.top, 4)
      .padding(.bottom, Self.barInset)
  }
  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Self.panelCorner, style: .continuous)
    let backing = scheme == .dark ? Color(white: 0.13).opacity(0.86) : Color(white: 0.97).opacity(0.90)
    let border = scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.10)
    Group {
      if editing {
        palette
      } else {
        VStack(spacing: 0) {
          search
          grid
          footer
        }.onAppear { focused = true }
      }
    }
    .buttonStyle(.plain)
    .frame(width: Self.panelWidth, height: Self.panelHeight)
    .background(backing, in: shape)
    .clipShape(shape)
    .glassEffect(.regular, in: shape)
    .overlay(shape.strokeBorder(border, lineWidth: 0.5).allowsHitTesting(false))
  }
  func favorite() {
    if let i = favorites.firstIndex(of: hex) {
      favorites.remove(at: i)
    } else if favorites.count < 5 {
      favorites.append(hex)
    }
    prefs.set(favorites, forKey: "dooFavorites")
  }
}

private final class Decoration {
  weak var list: NSView?
  weak var target: CALayer?
  let original: CALayer?
  let cover = CALayer(), blank = CALayer()
  let value: [String]
  init(_ l: CALayer, _ v: [String]) {
    original = l.mask
    target = l
    value = v
    cover.contents = Art.render(v)
    cover.contentsGravity = .resizeAspect
    l.mask = blank
    l.superlayer?.insertSublayer(cover, above: l)
  }
  func remove() {
    if target?.mask === blank { target?.mask = original }
    cover.removeFromSuperlayer()
  }
}

@objc(RTIconPicker) final class IconPicker: NSObject {
  private static var menuObserver: NSObjectProtocol?
  private static var windowObserver: NSObjectProtocol?
  private static weak var contextRow: NSView?
  private static var contextID: String?
  private static weak var editorPanel: NSView?
  private static weak var editorList: NSView?
  private final class FolderButton: NSButton {
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
  }
  private static weak var editorButton: FolderButton?
  private static var originalName: String?
  private static var editorID: String?
  private static var editorTint: FolderTint?

  private static func clearEditor() {
    editorTint?.remove()
    editorTint = nil
    editorPanel = nil
    editorList = nil
    editorButton?.removeFromSuperview()
    editorButton = nil
    originalName = nil
    editorID = nil
  }

  @objc(editorMoved:) static func editorMoved(_ panel: NSView) {
    if editorPanel === panel { clearEditor() }
    guard panel.window != nil else { return }
    DispatchQueue.main.async { [weak panel] in
      guard monitor != nil, let panel, let window = panel.window,
        let icon = child(panel, "folderIcon") as? CALayer ?? panel.layer?.sublayers?.first(where: {
          $0.frame.size == CGSize(width: 20, height: 20) && $0.frame.minY < 32
        }) else { return }
      let folder = child(panel, "folder")
      func folderID(_ value: Any?) -> String? { text(value as? UUID ?? raw(value) as? UUID) }
      let modelID = folderID(child(folder, "id") ?? folder)
      for list in RTViews(RTRadianTabList) {
        let owner = child(list, "folderEditor")
        let ownsPanel = (child(owner, "view") as? NSView) === panel
        guard ownsPanel || list.window === window.parent || list === editorList,
          let id = (ownsPanel ? folderID(child(owner, "folderID")) : nil)
            ?? modelID ?? (list === editorList ? editorID : nil),
          items(list).contains(where: { $0.2 && $0.1 == id }) else { continue }
        clearEditor()
        editorPanel = panel
        editorList = list
        editorID = id
        originalName = (child(panel, "nameField") as? NSTextField)?.stringValue
        let button = FolderButton(frame: icon.frame.insetBy(dx: -4, dy: -4))
        button.title = ""
        button.isBordered = false
        button.isTransparent = true
        button.toolTip = "Change icon and color"
        button.setAccessibilityLabel(button.toolTip)
        button.target = IconPicker.self
        button.action = #selector(pickFromEditor(_:))
        panel.addSubview(button)
        editorButton = button
        if let value = choices[id], value.count == 2 {
          CATransaction.begin()
          CATransaction.setDisableActions(true)
          let tint = FolderTint(icon, value, expanded: false)
          editorTint = tint
          tint.followArtwork(in: panel)
          tint.update(open: false, scale: window.backingScaleFactor)
          CATransaction.commit()
        }
        return
      }
    }
  }

  @objc private static func pickFromEditor(_ sender: NSButton) {
    guard sender === editorButton, let panel = editorPanel, let window = panel.window,
      let list = editorList, let id = editorID,
      let field = child(panel, "nameField") as? NSTextField else { return }
    if field.currentEditor() == nil { window.makeFirstResponder(field) }
    guard let editor = field.currentEditor() else { return }
    let command = editor.string == originalName ? "cancelOperation:" : "insertNewline:"
    editor.doCommand(by: NSSelectorFromString(command))

    // Return and Escape dismiss asynchronously. Wait for the native panel to leave.
    func present(_ remaining: Int) {
      guard monitor != nil, list.window != nil, editorPanel == nil || editorPanel === panel,
        pop == nil else { return }
      if panel.window === window && window.isVisible {
        if remaining > 0 {
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { present(remaining - 1) }
        }
        return
      }
      guard let row = items(list).first(where: { $0.2 && $0.1 == id })?.0,
        row.window != nil else { return }
      show(row, id, true)
    }
    DispatchQueue.main.async { present(40) }
  }

  private static let iconAction = #selector(changeIcon(_:))

  private static func addMenuItem(_ menu: NSMenu) {
    guard menu.supermenu == nil, let row = contextRow, let id = contextID,
      row.window != nil,
      menu.items.contains(where: { $0.title == "Reload" || $0.title == "Duplicate" })
    else { return }
    contextID = nil
    for old in menu.items where old.action == iconAction { menu.removeItem(old) }
    let item = NSMenuItem(title: "Change Icon…", action: iconAction, keyEquivalent: "")
    item.target = IconPicker.self
    item.representedObject = id
    let pin = menu.items.firstIndex { ["Pin Tab", "Unpin Tab"].contains($0.title) }
    menu.insertItem(item, at: pin.map { $0 + 1 } ?? 0)
  }

  @objc private static func changeIcon(_ sender: NSMenuItem) {
    guard let row = contextRow, let id = sender.representedObject as? String else { return }
    DispatchQueue.main.async { [weak row] in
      guard monitor != nil, let row, row.window != nil else { return }
      show(row, id, false)
    }
  }

  @objc static var refreshLists: (() -> Void)?
  private static var monitor: Any?, pop: PickerWindow?

  private final class PickerWindow: NSPanel {
    private var dismissMonitor: Any?
    private var observers: [NSObjectProtocol] = []
    private weak var hostWindow: NSWindow?
    private var closed = false
    var onClose: (() -> Void)?

    init(rootView: PickerPanel, anchor row: NSView) {
      super.init(
        contentRect: NSRect(x: 0, y: 0, width: PickerPanel.panelWidth, height: PickerPanel.panelHeight),
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: false
      )
      isOpaque = false
      backgroundColor = .clear
      hasShadow = true
      isMovableByWindowBackground = false
      hidesOnDeactivate = true
      animationBehavior = .none
      let host = NSHostingController(rootView: rootView)
      host.view.wantsLayer = true
      host.view.layer?.backgroundColor = NSColor.clear.cgColor
      host.view.layer?.cornerRadius = PickerPanel.panelCorner
      host.view.layer?.cornerCurve = .continuous
      host.view.layer?.masksToBounds = true
      contentViewController = host
      if let parent = row.window {
        hostWindow = parent
        appearance = parent.effectiveAppearance
        position(relativeTo: row, in: parent)
        parent.addChildWindow(self, ordered: .above)
        let nc = NotificationCenter.default
        for name in [
          NSWindow.willCloseNotification,
          NSWindow.didResizeNotification,
          NSWindow.didMoveNotification,
        ] {
          observers.append(nc.addObserver(forName: name, object: parent, queue: .main) { [weak self] _ in
            self?.close()
          })
        }
        observers.append(nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
          self?.close()
        })
      }
      dismissMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
        guard let self else { return event }
        if event.type == .keyDown && event.keyCode == 53 {
          self.close()
          return nil
        }
        if (event.type == .leftMouseDown || event.type == .rightMouseDown) && event.window !== self {
          self.close()
        }
        return event
      }
    }

    private func position(relativeTo row: NSView, in parent: NSWindow) {
      let rowInWindow = row.convert(row.bounds, to: nil)
      let rowOnScreen = parent.convertToScreen(rowInWindow)
      let screen = (parent.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
      let cardW = PickerPanel.panelWidth, cardH = PickerPanel.panelHeight
      let gap: CGFloat = 8, margin: CGFloat = 12
      var cardX = rowOnScreen.maxX + gap
      if cardX + cardW + margin > screen.maxX {
        cardX = rowOnScreen.minX - gap - cardW
      }
      cardX = max(screen.minX + margin, min(cardX, screen.maxX - margin - cardW))
      var cardY = rowOnScreen.midY - cardH / 2
      let bounds = parent.frame.height >= cardH + margin * 2 ? parent.frame.intersection(screen) : screen
      if bounds.height >= cardH + margin * 2 {
        cardY = max(bounds.minY + margin, min(cardY, bounds.maxY - margin - cardH))
      } else {
        cardY = max(screen.minY + margin, min(cardY, screen.maxY - margin - cardH))
      }
      setFrameOrigin(NSPoint(x: cardX.rounded(), y: cardY.rounded()))
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { close() }

    override func close() {
      guard !closed else { return }
      closed = true
      if let dismissMonitor { NSEvent.removeMonitor(dismissMonitor) }
      dismissMonitor = nil
      for obs in observers { NotificationCenter.default.removeObserver(obs) }
      observers.removeAll()
      if let parent = hostWindow {
        parent.removeChildWindow(self)
        if NSApp.isActive { parent.makeKey() }
      }
      super.close()
      onClose?()
      onClose = nil
    }
  }
  private static let pending = NSHashTable<NSView>.weakObjects()
  private static var scheduled = false

  // A layout pass can touch dozens of rows. Reconcile each affected list once.
  @objc static func invalidateList(_ list: NSView) {
    guard monitor != nil, !choices.isEmpty || !decorated.isEmpty || !tintedFolders.isEmpty else {
      return
    }
    pending.add(list)
    guard !scheduled else { return }
    scheduled = true
    DispatchQueue.main.async {
      scheduled = false
      let lists = pending.allObjects
      pending.removeAllObjects()
      guard monitor != nil else { return }
      refresh(lists)
    }
  }
  private static var choices = prefs.dictionary(forKey: "dooItems") as? [String: [String]] ?? [:]
  private static var tintedFolders = [ObjectIdentifier: FolderTint]()
  // The lift lives in another window and is absent from both rows and tiles.
  private static weak var dragList: NSView?
  private static var dragID: String?
  private static var dragging = false
  private static let rowIDs = NSMapTable<NSView, NSString>.weakToStrongObjects()

  private static func faviconLayers(in row: NSView) -> (layers: [CALayer?], placeholders: [ObjectIdentifier: CGRect]) {
    var layers =
      ["pageFavicon", "savedFavicon", "markFavicon"].map { key -> CALayer? in
        let object = child(row, key)
        if let image = child(object, "image") as? CALayer { return image }
        return child(object, "presence") as? CALayer ?? object as? CALayer
      }
    var placeholderFrames = [ObjectIdentifier: CGRect]()
    // Radian draws loaded favicons and fallback globes in separate planes.
    // Pinned tiles nest these planes inside the glass content view.
    let roots = ([row] + row.subviews).compactMap { $0.layer }
    for root in roots {
      for plane in root.sublayers ?? [] where plane.bounds.width == row.bounds.width {
        guard let glyph = plane.sublayers?.first,
          glyph.bounds.width == 16, glyph.bounds.height == 16,
          abs(glyph.frame.midY - plane.bounds.midY) < 1,
          glyph.contents != nil || glyph.mask != nil
            || decorated[ObjectIdentifier(glyph)] != nil
        else { continue }
        // The globe uses its own mask, which Radian updates on selection.
        // Suppress its dedicated plane instead, leaving the symbol untouched.
        if glyph.contents == nil, glyph.mask != nil, plane.sublayers?.count == 1,
          let parent = plane.superlayer
        {
          placeholderFrames[ObjectIdentifier(plane)] = plane.convert(glyph.frame, to: parent)
          layers.append(plane)
        } else {
          layers.append(glyph)
        }
      }
    }
    return (layers, placeholderFrames)
  }
  private static func decorate(
    _ layers: [CALayer?], _ placeholderFrames: [ObjectIdentifier: CGRect],
    _ v: [String], in view: NSView, seen: inout Set<ObjectIdentifier>
  ) {
    for case let l? in layers where l.superlayer != nil && l.bounds.width > 0 {
      let k = ObjectIdentifier(l)
      guard seen.insert(k).inserted else { continue }
      if decorated[k]?.value != v || decorated[k]?.target !== l
        || decorated[k]?.blank !== l.mask || decorated[k]?.cover.superlayer !== l.superlayer
      {
        decorated[k]?.remove()
        decorated[k] = Decoration(l, v)
      }
      if let d = decorated[k] {
        d.list = view
        let frame = placeholderFrames[k] ?? l.frame
        if d.cover.frame != frame { d.cover.frame = frame }
        if d.cover.isHidden != l.isHidden { d.cover.isHidden = l.isHidden }
      }
    }
  }

  // The lift can be laid out and displayed before the queued list refresh runs.
  // Install the mask and replacement together, including while the lift is hidden.
  @objc static func detachedRowChanged(_ row: NSView) {
    guard let list = dragList, row.window == nil || row.window !== list.window,
      let id = dragID, let stored = choices[id], stored.count == 2,
      row === liftRow(in: list, includeHidden: true) else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    let dark = row.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    let (layers, frames) = faviconLayers(in: row)
    var seen = Set<ObjectIdentifier>()
    decorate(layers, frames, [stored[0], Art.legible(stored[1], dark: dark)], in: list, seen: &seen)
  }

  private static func liftRow(in list: NSView, includeHidden: Bool = false) -> NSView? {
    guard let lift = child(list, "lift"),
      includeHidden || child(lift, "isHidden") as? Bool != true,
      let type = RTClass(RTRadianTabRow) else { return nil }
    for key in ["rowView", "row"] {
      guard let view = child(lift, key) as? NSView else { continue }
      if view.isKind(of: type) { return view }
      if let row = view.subviews.first(where: { $0.isKind(of: type) }) { return row }
    }
    return nil
  }

  private static var decorated = [ObjectIdentifier: Decoration]()
  /// The color of the icon someone picked for a tab, for Tint Pinned Tabs.
  static func pickedColor(_ tabID: String, in row: NSView) -> NSColor? {
    let id = storageID(row, fallback: tabID)
    guard monitor != nil, let value = choices[id], value.count == 2 else { return nil }
    return Art.color(value[1])
  }
  @objc static func setActive(_ active: Bool) {
    defer { for list in RTViews(RTRadianTabList) { PinnedTint.update(list) } }
    if let monitor {
      NSEvent.removeMonitor(monitor)
      Self.monitor = nil
    }
    if let menuObserver { NotificationCenter.default.removeObserver(menuObserver) }
    menuObserver = nil
    if let windowObserver { NotificationCenter.default.removeObserver(windowObserver) }
    windowObserver = nil
    clearEditor()
    dragging = false
    dragList = nil
    dragID = nil
    rowIDs.removeAllObjects()
    contextRow = nil
    contextID = nil
    pending.removeAllObjects()
    pop?.close()
    pop = nil
    Art.trim()
    decorated.values.forEach { $0.remove() }
    decorated.removeAll()
    tintedFolders.values.forEach { $0.remove() }
    tintedFolders.removeAll()
    guard active else { return }
    // Session restoration can populate the sidebar after its initial layout.
    windowObserver = NotificationCenter.default.addObserver(
      forName: NSWindow.didBecomeMainNotification, object: nil, queue: .main
    ) { _ in
      if !choices.isEmpty { refreshLists?() }
    }
    menuObserver = NotificationCenter.default.addObserver(
      forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil
    ) { note in
      if let menu = note.object as? NSMenu { addMenuItem(menu) }
    }
    monitor = NSEvent.addLocalMonitorForEvents(matching: [
      .leftMouseDown, .rightMouseDown, .leftMouseDragged, .leftMouseUp
    ]) { e in
      if e.type == .leftMouseDragged {
        if !dragging, let list = dragList, dragID != nil {
          dragging = true
          if let row = liftRow(in: list, includeHidden: true) { detachedRowChanged(row) }
          invalidateList(list)
        }
        return e
      }
      if e.type == .leftMouseUp {
        if dragging {
          dragging = false
          DispatchQueue.main.async { refreshLists?() }
        } else {
          dragList = nil
          dragID = nil
        }
        return e
      }
      if let previous = dragList { invalidateList(previous) }
      dragging = false
      dragID = nil
      dragList = nil
      contextID = nil
      let flags = e.modifierFlags.intersection([.option, .shift, .command, .control])
      if editorPanel == nil {
        editorList = nil
        editorID = nil
      }
      let context = e.type == .rightMouseDown || flags == [.control]
      let tracking = !context && flags != [.option]
      guard !tracking || !decorated.isEmpty,
        let w = e.window, let root = w.contentView
      else { return e }
      var hit = root.hitTest(
        root.superview?.convert(e.locationInWindow, from: nil) ?? e.locationInWindow)
      var candidate: String?
      while let row = hit {
        if tracking, let id = rowIDs.object(forKey: row) { candidate = id as String }
        if NSStringFromClass(type(of: row)) == "Radian.SidebarTabListView" {
          if tracking {
            // Some sidebar hit tests return the list itself.
            if candidate == nil {
              for case let view as NSView in rowIDs.keyEnumerator()
              where view.isDescendant(of: row) && !view.isHiddenOrHasHiddenAncestor
                && view.bounds.contains(view.convert(e.locationInWindow, from: nil)) {
                candidate = rowIDs.object(forKey: view) as String?
                break
              }
            }
            dragID = candidate
            dragList = candidate == nil ? nil : row
            return e
          }
          for (view, id, folder) in items(row)
          where view.bounds.contains(view.convert(e.locationInWindow, from: nil)) {
            if context {
              if folder {
                editorList = row
                editorID = id
              } else {
                contextRow = view
                contextID = id
              }
              return e
            }
            show(view, id, folder)
            return nil
          }
        }
        hit = row.superview
      }
      return e
    }

  }
  // A restored pin has a persistent group ID, even if its live page is replaced.
  // Saved rows can also switch between a live tab and a saved item.
  private static func storageID(_ row: NSView, fallback id: String) -> String {
    guard let tab = child(row, "tab") else { return id }
    let key = child(tab, "_pinnedGroupID") ?? child(tab, "_savedItemID")
    return text(key as? UUID ?? raw(key) as? UUID) ?? id
  }

  private static func items(_ list: NSView) -> [(NSView, String, Bool)] {
    var result = [(NSView, String, Bool)]()
    var migrated = false
    for group in ["folderRows", "rows", "tiles"] {
      for (key, v) in pairs(child(list, group)) {
        let folder = group == "folderRows"
        let item: Any? = folder ? key : Mirror(reflecting: key).children.first?.value
        if let id = text(item as? UUID ?? raw(item) as? UUID), let view = v as? NSView {
          let stable = folder ? id : storageID(view, fallback: id)
          if stable != id, let old = choices[id], choices[stable] == nil {
            choices[stable] = old
            choices.removeValue(forKey: id)
            migrated = true
          }
          result.append((view, stable, folder))
        }
      }
    }
    if migrated { prefs.set(choices, forKey: "dooItems") }
    return result
  }
  private static func show(_ row: NSView, _ id: String, _ folder: Bool) {
    pop?.close()
    let v =
      choices[id].flatMap { $0.count == 2 ? $0 : nil }
      ?? (folder ? ["folder-default", FolderTint.nativeBlue] : ["star", "4285F4"])
    let panel = PickerPanel(
      folderLayer: folder ? child(row, "iconLayer") as? CALayer : nil,
      expanded: folder && (child(row, "expanded") as? Bool ?? false),
      folder: folder,
      save: { [weak row] result in
        choices[id] = result
        prefs.set(choices, forKey: "dooItems")
        pop?.close()
        row?.needsDisplay = true
        refreshLists?()
        for list in RTViews(RTRadianTabList) { PinnedTint.update(list) }
      }, name: v[0], tint: Color(nsColor: Art.color(v[1])))
    let p = PickerWindow(rootView: panel, anchor: row)
    pop = p
    p.onClose = { [weak p] in
      if IconPicker.pop === p { IconPicker.pop = nil }
      Art.trim()
    }
    p.makeKeyAndOrderFront(nil)
    p.invalidateShadow()
  }
  private static func refresh(_ lists: [NSView]) {
    guard !choices.isEmpty || !decorated.isEmpty || !tintedFolders.isEmpty else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    var seen = Set<ObjectIdentifier>()
    let changed = Set(lists.map(ObjectIdentifier.init))
    for view in lists where view.window != nil {
      var rows = items(view)
      if view === dragList, let id = dragID, let lifted = liftRow(in: view, includeHidden: dragging),
        !rows.contains(where: { $0.0 === lifted })
      {
        rows.append((lifted, id, false))
      }
      for (row, id, folder) in rows {
        if !folder {
          if choices[id] != nil { rowIDs.setObject(id as NSString, forKey: row) }
          else { rowIDs.removeObject(forKey: row) }
        }
        guard let stored = choices[id], stored.count == 2 else { continue }
        if folder {
          guard let layer = child(row, "iconLayer") as? CALayer else { continue }
          let open = child(row, "expanded") as? Bool ?? false
          let key = ObjectIdentifier(layer)
          seen.insert(key)
          if tintedFolders[key]?.target !== layer || tintedFolders[key]?.value != stored {
            tintedFolders[key]?.remove()
            tintedFolders[key] = FolderTint(layer, stored, expanded: open)
            tintedFolders[key]?.followArtwork(in: row)
          }
          tintedFolders[key]?.list = view
          tintedFolders[key]?.update(open: open, scale: row.window?.backingScaleFactor)
          continue
        }
        let dark = row.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let v = [stored[0], Art.legible(stored[1], dark: dark)]
        let (layers, placeholderFrames) = faviconLayers(in: row)
        decorate(layers, placeholderFrames, v, in: view, seen: &seen)
      }
    }
    func stale(_ list: NSView?) -> Bool {
      guard let list, list.window != nil else { return true }
      return changed.contains(ObjectIdentifier(list))
    }
    for k in tintedFolders.keys.filter({ !seen.contains($0) && stale(tintedFolders[$0]?.list) }) {
      tintedFolders.removeValue(forKey: k)?.remove()
    }
    for k in decorated.keys.filter({ !seen.contains($0) && stale(decorated[$0]?.list) }) {
      decorated.removeValue(forKey: k)?.remove()
    }
  }
}
