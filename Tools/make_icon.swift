import AppKit

let output = CommandLine.arguments.dropFirst().first ?? "G3MProControl-1024.png"
let image = NSImage(size: NSSize(width: 1024, height: 1024))
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024,
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                           isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
image.addRepresentation(rep)
image.lockFocus()

let tile = NSBezierPath(roundedRect: NSRect(x: 64, y: 64, width: 896, height: 896), xRadius: 210, yRadius: 210)
NSGradient(colors: [NSColor(calibratedRed: 0.12, green: 0.13, blue: 0.16, alpha: 1),
                    NSColor(calibratedRed: 0.055, green: 0.06, blue: 0.075, alpha: 1)])!.draw(in: tile, angle: -90)

let body = NSBezierPath(roundedRect: NSRect(x: 335, y: 188, width: 354, height: 648), xRadius: 177, yRadius: 177)
body.lineWidth = 22
NSColor(calibratedWhite: 0.96, alpha: 0.96).setStroke(); body.stroke()

let split = NSBezierPath(); split.move(to: NSPoint(x: 512, y: 828)); split.line(to: NSPoint(x: 512, y: 645))
split.lineWidth = 18; split.lineCapStyle = .round; NSColor(calibratedWhite: 0.96, alpha: 0.96).setStroke(); split.stroke()

let wheel = NSBezierPath(roundedRect: NSRect(x: 493, y: 682, width: 38, height: 88), xRadius: 19, yRadius: 19)
NSColor(calibratedRed: 0.27, green: 0.82, blue: 0.84, alpha: 1).setFill(); wheel.fill()

let status = NSBezierPath(ovalIn: NSRect(x: 642, y: 250, width: 46, height: 46))
NSColor(calibratedRed: 0.27, green: 0.82, blue: 0.84, alpha: 1).setFill(); status.fill()

image.unlockFocus()
guard let tiff = image.tiffRepresentation,
      let bitmap = NSBitmapImageRep(data: tiff),
      let png = bitmap.representation(using: .png, properties: [:]) else { exit(1) }
try png.write(to: URL(fileURLWithPath: output))
