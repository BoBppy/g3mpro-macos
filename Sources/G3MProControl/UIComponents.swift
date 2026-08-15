import AppKit

final class CardView: NSVisualEffectView {
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    material = .contentBackground
    blendingMode = .withinWindow
    state = .active
    wantsLayer = true
    layer?.cornerRadius = 15
    layer?.cornerCurve = .continuous
    layer?.borderWidth = 1
    layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.28).cgColor
  }
  required init?(coder: NSCoder) { fatalError() }
}

final class ColorDot: NSView {
  var color: NSColor = .systemBlue { didSet { layer?.backgroundColor = color.cgColor } }
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.cornerRadius = 5
    widthAnchor.constraint(equalToConstant: 10).isActive = true
    heightAnchor.constraint(equalToConstant: 10).isActive = true
  }
  required init?(coder: NSCoder) { fatalError() }
}
