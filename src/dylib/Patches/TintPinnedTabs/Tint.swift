// Colors the selected pinned tab, and the loading bars of pinned tabs, like their icons.
import AppKit

/// The main color of an icon, and how strongly to use it.
private enum TintColor {
  private static let cache: NSCache<AnyObject, NSColor> = {
    let cache = NSCache<AnyObject, NSColor>()
    cache.countLimit = 128
    return cache
  }()
  private static let noColor = NSColor.clear
  static func cgImage(from contents: Any?) -> CGImage? {
    guard let contents else { return nil }
    let obj = contents as AnyObject
    if CFGetTypeID(obj) == CGImage.typeID { return (obj as! CGImage) }
    if let img = obj as? NSImage {
      return img.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
    return nil
  }
  static func dominantColor(of image: CGImage) -> NSColor? {
    if let hit = cache.object(forKey: image) {
      return hit === noColor ? nil : hit
    }
    let size = 16
    guard
      let ctx = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ),
      let ptr = ctx.data?.assumingMemoryBound(to: UInt8.self)
    else { return nil }
    ctx.interpolationQuality = .medium
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))

    let buckets = 12
    var weights = [Double](repeating: 0, count: buckets)
    var rSum = [Double](repeating: 0, count: buckets)
    var gSum = [Double](repeating: 0, count: buckets)
    var bSum = [Double](repeating: 0, count: buckets)
    var totalWeight = 0.0

    for i in 0..<(size * size) {
      let o = i * 4
      let a = Double(ptr[o + 3]) / 255.0
      guard a > 0.25 else { continue }
      let r = min(1, Double(ptr[o]) / 255.0 / a)
      let g = min(1, Double(ptr[o + 1]) / 255.0 / a)
      let b = min(1, Double(ptr[o + 2]) / 255.0 / a)
      let hi = max(r, g, b), lo = min(r, g, b)
      let delta = hi - lo
      let s = hi > 0 ? delta / hi : 0
      let v = hi
      // Skip near-white, near-black, and neutral grayscale pixels.
      guard s > 0.18, v > 0.12 else { continue }
      var h: Double
      if hi == r {
        h = ((g - b) / delta).truncatingRemainder(dividingBy: 6)
        if h < 0 { h += 6 }
      } else if hi == g {
        h = (b - r) / delta + 2
      } else {
        h = (r - g) / delta + 4
      }
      let bucket = min(buckets - 1, max(0, Int((h / 6.0) * Double(buckets))))
      let w = a * (s * s) * (0.4 + 0.6 * min(1, v / 0.85))
      weights[bucket] += w
      rSum[bucket] += r * w
      gSum[bucket] += g * w
      bSum[bucket] += b * w
      totalWeight += w
    }

    guard totalWeight > 0.35,
      let best = weights.indices.max(by: { weights[$0] < weights[$1] }),
      weights[best] > 0
    else {
      cache.setObject(noColor, forKey: image)
      return nil
    }
    let w = weights[best]
    let color = NSColor(
      srgbRed: rSum[best] / w, green: gSum[best] / w, blue: bSum[best] / w, alpha: 1)
    cache.setObject(color, forKey: image)
    return color
  }
  static func chromatic(_ raw: NSColor?) -> NSColor? {
    guard let srgb = raw?.usingColorSpace(.sRGB), srgb.saturationComponent >= 0.12 else {
      return nil
    }
    return srgb
  }
  static func tint(_ base: NSColor, dark: Bool, selected: Bool, glass: Bool) -> NSColor {
    let h = base.hueComponent
    let s = min(0.85, max(0.32, base.saturationComponent))
    let b = dark ? max(0.62, min(0.95, base.brightnessComponent)) : max(0.55, min(0.94, base.brightnessComponent))
    let alpha: CGFloat
    if glass {
      alpha = dark ? (selected ? 0.30 : 0.22) : (selected ? 0.26 : 0.19)
    } else {
      alpha = dark ? (selected ? 0.22 : 0.16) : (selected ? 0.18 : 0.13)
    }
    return NSColor(hue: h, saturation: s, brightness: b, alpha: alpha)
  }
}

private final class TileTint {
  weak var list: NSView?
  weak var row: NSView?
  private weak var glass: NSGlassEffectView?
  private var savedTint: NSColor?
  private var didTintGlass = false
  private let backdrop = CALayer()
  private var observedIDs: [ObjectIdentifier] = []
  private var faviconChanges: [NSKeyValueObservation] = []
  private var appliedGlassTint: NSColor?
  private var appliedBackdropColor: CGColor?

  init(_ row: NSView) {
    self.row = row
    self.glass = child(row, "tileGlass") as? NSGlassEffectView
    backdrop.actions = [
      "bounds": NSNull(), "position": NSNull(), "frame": NSNull(),
      "backgroundColor": NSNull(), "cornerRadius": NSNull(), "hidden": NSNull(),
      "opacity": NSNull(), "sublayers": NSNull(),
    ]
    backdrop.cornerCurve = .continuous
  }

  private func clearGlassTint() {
    guard didTintGlass else { return }
    if let glass, glass.tintColor != savedTint { glass.tintColor = savedTint }
    didTintGlass = false
    savedTint = nil
    appliedGlassTint = nil
  }

  func observeFavicons(_ layers: [CALayer?], onChange: @escaping () -> Void) {
    var seen = Set<ObjectIdentifier>()
    let unique = layers.compactMap { $0 }.filter { seen.insert(ObjectIdentifier($0)).inserted }
    let ids = unique.map(ObjectIdentifier.init)
    guard ids != observedIDs else { return }
    faviconChanges.forEach { $0.invalidate() }
    faviconChanges.removeAll()
    observedIDs = ids
    for layer in unique {
      faviconChanges.append(layer.observe(\.contents, options: []) { _, _ in onChange() })
      faviconChanges.append(layer.observe(\.isHidden, options: []) { _, _ in onChange() })
    }
  }

  func update(color: NSColor?, dark: Bool, selected: Bool) {
    guard let row else { return }
    guard selected else {
      clearGlassTint()
      backdrop.removeFromSuperlayer()
      appliedBackdropColor = nil
      return
    }
    let base = TintColor.chromatic(color)
    let useGlass = glass != nil && glass?.isHidden == false && (glass?.alphaValue ?? 0) > 0.01

    if useGlass, let glass {
      backdrop.removeFromSuperlayer()
      appliedBackdropColor = nil
      guard let base else {
        clearGlassTint()
        return
      }
      if !didTintGlass {
        savedTint = glass.tintColor
        didTintGlass = true
      }
      let targetTint = TintColor.tint(base, dark: dark, selected: selected, glass: true)
      if appliedGlassTint != targetTint || glass.tintColor != targetTint {
        glass.tintColor = targetTint
        appliedGlassTint = targetTint
      }
      return
    }

    clearGlassTint()

    guard let base else {
      backdrop.removeFromSuperlayer()
      appliedBackdropColor = nil
      return
    }

    let surface = child(row, "surface") as? CALayer
    let selectionFill = child(row, "selectionFill") as? CALayer
    let tileBorder = child(row, "tileBorder") as? CALayer
    let reference = [selectionFill, surface, tileBorder].compactMap { $0 }.first {
      !$0.bounds.isEmpty
    }
    guard let host = reference?.superlayer ?? row.layer else { return }
    let frame = reference?.frame ?? row.bounds
    guard !frame.isEmpty else { return }

    if backdrop.superlayer !== host {
      backdrop.removeFromSuperlayer()
      if let reference, reference !== tileBorder {
        host.insertSublayer(backdrop, above: reference)
      } else if let tileBorder, tileBorder.superlayer === host {
        host.insertSublayer(backdrop, below: tileBorder)
      } else {
        host.insertSublayer(backdrop, at: 0)
      }
    }
    let radius = (reference?.cornerRadius ?? 0) > 0 ? reference!.cornerRadius : 12
    backdrop.frame = frame
    backdrop.cornerRadius = radius
    let cg = TintColor.tint(base, dark: dark, selected: selected, glass: false).cgColor
    if appliedBackdropColor != cg {
      backdrop.backgroundColor = cg
      appliedBackdropColor = cg
    }
  }

  func remove() {
    faviconChanges.forEach { $0.invalidate() }
    faviconChanges.removeAll()
    observedIDs.removeAll()
    clearGlassTint()
    appliedBackdropColor = nil
    backdrop.removeFromSuperlayer()
  }
}

private final class LoadingBarStyle {
  weak var list: NSView?
  weak var bar: CALayer?
  private let originalColor: CGColor?
  private let originalShapeColor: CGColor?
  private let originalGradientColors: [Any]?
  private let originalRadius: CGFloat
  private let originalCurve: CALayerCornerCurve
  private let originalMasks: Bool
  private var appliedColor: CGColor?
  private var desiredColor: CGColor?
  private var updating = false
  private var observations: [NSKeyValueObservation] = []

  init(_ bar: CALayer) {
    self.bar = bar
    originalColor = bar.backgroundColor
    originalShapeColor = (bar as? CAShapeLayer)?.fillColor
    originalGradientColors = (bar as? CAGradientLayer)?.colors
    originalRadius = bar.cornerRadius
    originalCurve = bar.cornerCurve
    originalMasks = bar.masksToBounds
    observations.append(bar.observe(\.bounds, options: []) { [weak self] _, _ in self?.reapply() })
    observations.append(
      bar.observe(\.backgroundColor, options: []) { [weak self] _, _ in self?.reapply() })
    if let shape = bar as? CAShapeLayer {
      observations.append(
        shape.observe(\.fillColor, options: []) { [weak self] _, _ in self?.reapply() })
    }
    if let gradient = bar as? CAGradientLayer {
      observations.append(
        gradient.observe(\.colors, options: []) { [weak self] _, _ in self?.reapply() })
    }
  }

  private func reapply() {
    guard !updating, let bar else { return }
    updating = true
    defer { updating = false }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if bar.bounds.height > 0 {
      let radius = bar.bounds.height / 2
      if bar.cornerRadius != radius { bar.cornerRadius = radius }
      if bar.cornerCurve != .circular { bar.cornerCurve = .circular }
      if !bar.masksToBounds { bar.masksToBounds = true }
    }
    if let desiredColor {
      if let gradient = bar as? CAGradientLayer {
        let stops = Array(repeating: desiredColor, count: max(2, gradient.colors?.count ?? 2))
        gradient.colors = stops
      } else if let shape = bar as? CAShapeLayer {
        if shape.fillColor != desiredColor { shape.fillColor = desiredColor }
      } else if bar.backgroundColor != desiredColor {
        bar.backgroundColor = desiredColor
      }
      appliedColor = desiredColor
    } else if appliedColor != nil {
      restoreColor(on: bar)
      appliedColor = nil
    }
    CATransaction.commit()
  }

  private func restoreColor(on bar: CALayer) {
    if let gradient = bar as? CAGradientLayer {
      gradient.colors = originalGradientColors
    } else if let shape = bar as? CAShapeLayer {
      shape.fillColor = originalShapeColor
    } else {
      bar.backgroundColor = originalColor
    }
  }

  func update(color: NSColor?) {
    desiredColor = TintColor.chromatic(color)?.cgColor
    reapply()
  }

  func remove() {
    observations.forEach { $0.invalidate() }
    observations.removeAll()
    guard let bar else { return }
    updating = true
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if appliedColor != nil { restoreColor(on: bar) }
    bar.cornerRadius = originalRadius
    bar.cornerCurve = originalCurve
    bar.masksToBounds = originalMasks
    CATransaction.commit()
    updating = false
    appliedColor = nil
    desiredColor = nil
  }
}

@objc(RTPinnedTint) final class PinnedTint: NSObject {
  private static var on = false
  private static var tiles = [ObjectIdentifier: TileTint]()
  private static var bars = [ObjectIdentifier: LoadingBarStyle]()
  private static let pending = NSHashTable<NSView>.weakObjects()
  private static var scheduled = false
  private static let pinned = NSMapTable<NSView, NSString>.weakToStrongObjects()
  private static var tinting = false

  @objc static func setOn(_ on: Bool) {
    self.on = on
    guard !on else { return }
    pending.removeAllObjects()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    tiles.values.forEach { $0.remove() }
    tiles.removeAll()
    bars.values.forEach { $0.remove() }
    bars.removeAll()
    CATransaction.commit()
  }

  /// A layout pass can touch dozens of rows, so each list is only updated once after it.
  @objc static func update(_ list: NSView) {
    guard on else { return }
    pending.add(list)
    guard !scheduled else { return }
    scheduled = true
    DispatchQueue.main.async {
      scheduled = false
      let lists = pending.allObjects
      pending.removeAllObjects()
      if on { refresh(lists) }
    }
  }

  /// For a pinned tab that was just laid out, so its color doesn't come a frame late.
  @objc static func update(tab row: NSView, in list: NSView) {
    guard on, !tinting, row.window != nil, let id = pinned.object(forKey: row) as String? else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    tint(row, id, in: list)
    CATransaction.commit()
  }

  private static func pinnedTabs(_ list: NSView) -> [(row: NSView, id: String)] {
    pairs(child(list, "tiles")).compactMap { tile in
      let item = Mirror(reflecting: tile.key).children.first?.value
      return (tile.value as? NSView).map { ($0, text(item as? UUID ?? raw(item) as? UUID) ?? "") }
    }
  }

  /// Returns its loading bar.
  @discardableResult private static func tint(_ row: NSView, _ id: String, in list: NSView) -> ObjectIdentifier? {
    tinting = true
    defer { tinting = false }
    let layers = iconLayers(in: row)
    let color = IconPicker.pickedColor(id, in: row) ?? icon(of: row, layers: layers).flatMap { TintColor.dominantColor(of: $0) }
    let key = ObjectIdentifier(row)
    if RTBool(row, "isSelected") {
      let tile = tiles[key] ?? TileTint(row)
      tiles[key] = tile
      tile.list = list
      tile.observeFavicons(layers) { [weak list] in if let list { update(list) } }
      let dark = row.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      tile.update(color: color, dark: dark, selected: true)
    } else {
      tiles.removeValue(forKey: key)?.remove()
    }
    guard let bar = child(child(row, "loading"), "bar") as? CALayer else { return nil }
    let style = bars[ObjectIdentifier(bar)] ?? LoadingBarStyle(bar)
    bars[ObjectIdentifier(bar)] = style
    style.list = list
    style.update(color: color)
    return ObjectIdentifier(bar)
  }

  private static func refresh(_ lists: [NSView]) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    var seenTiles = Set<ObjectIdentifier>()
    var seenBars = Set<ObjectIdentifier>()
    for list in lists where list.window != nil {
      for (row, id) in pinnedTabs(list) {
        pinned.setObject(id as NSString, forKey: row)
        let bar = tint(row, id, in: list)
        if let bar { seenBars.insert(bar) }
        if tiles[ObjectIdentifier(row)] != nil { seenTiles.insert(ObjectIdentifier(row)) }
      }
    }
    let changed = Set(lists.map(ObjectIdentifier.init))
    func stale(_ list: NSView?) -> Bool {
      guard let list, list.window != nil else { return true }
      return changed.contains(ObjectIdentifier(list))
    }
    for key in tiles.keys.filter({ !seenTiles.contains($0) && stale(tiles[$0]?.list) }) { tiles.removeValue(forKey: key)?.remove() }
    for key in bars.keys.filter({ !seenBars.contains($0) && stale(bars[$0]?.list) }) { bars.removeValue(forKey: key)?.remove() }
  }

  /// Radian draws icons and the globe that stands in for them in separate layers.
  private static func iconLayers(in row: NSView) -> [CALayer?] {
    var layers = ["pageFavicon", "savedFavicon", "markFavicon"].map { key -> CALayer? in
      let object = child(row, key)
      return child(object, "image") as? CALayer ?? child(object, "presence") as? CALayer ?? object as? CALayer
    }
    for root in ([row] + row.subviews).compactMap({ $0.layer }) {
      for plane in root.sublayers ?? [] where plane.bounds.width == row.bounds.width {
        guard let glyph = plane.sublayers?.first, glyph.bounds.size == CGSize(width: 16, height: 16),
          abs(glyph.frame.midY - plane.bounds.midY) < 1, glyph.contents != nil || glyph.mask != nil
        else { continue }
        layers.append(glyph.contents == nil ? plane : glyph)
      }
    }
    return layers
  }

  private static func icon(of row: NSView, layers: [CALayer?]) -> CGImage? {
    for case let layer? in layers where !layer.isHidden && layer.opacity > 0.01 {
      if let image = TintColor.cgImage(from: layer.contents) { return image }
    }
    return TintColor.cgImage(from: child(child(row, "pageFavicon"), "shownImage"))
      ?? TintColor.cgImage(from: child(child(child(row, "tab"), "_favicon"), "_image"))
  }
}
