// Draws the app icon (a white cup and saucer on an amber/brown squircle) to a 1024 px PNG.
// Usage: swiftc scripts/make-icon.swift -o /tmp/make-icon && /tmp/make-icon icon.png, then sips + iconutil into Resources/AppIcon.icns (see README).
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.dropFirst().first ?? "icon.png"
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

// macOS icon grid: 824 px rounded square centred in 1024, corner radius ~185.
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
let shape = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow(); shadow.shadowBlurRadius = 24; shadow.shadowOffset = NSSize(width: 0, height: -10)
shadow.shadowColor = NSColor.black.withAlphaComponent(0.35); shadow.set()
NSColor(srgbRed: 0.45, green: 0.24, blue: 0.08, alpha: 1).setFill(); shape.fill()
NSGraphicsContext.restoreGraphicsState()
NSGradient(starting: NSColor(srgbRed: 0.98, green: 0.69, blue: 0.20, alpha: 1),
           ending: NSColor(srgbRed: 0.45, green: 0.24, blue: 0.08, alpha: 1))!.draw(in: shape, angle: -90)

func symbol(_ name: String, points: CGFloat, color: NSColor, weight: NSFont.Weight = .regular) -> NSImage {
    let cfg = NSImage.SymbolConfiguration(pointSize: points, weight: weight).applying(.init(paletteColors: [color]))
    return NSImage(systemSymbolName: name, accessibilityDescription: nil)!.withSymbolConfiguration(cfg)!
}
func draw(_ img: NSImage, centre: NSPoint) {
    let s = img.size
    img.draw(in: NSRect(x: centre.x - s.width / 2, y: centre.y - s.height / 2, width: s.width, height: s.height))
}

draw(symbol("cup.and.saucer.fill", points: 480, color: .white), centre: NSPoint(x: 512, y: 512))

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
