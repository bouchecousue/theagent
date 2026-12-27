import AppKit
import Foundation

let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let icon = NSImage(contentsOfFile: CommandLine.arguments[2])!
let version = CommandLine.arguments[3]
let centerX: CGFloat = 88
for dark in [false, true] {
  let box = NSRect(x: 0, y: 0, width: 178, height: 199)
  let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: Int(box.width * 2), pixelsHigh: Int(box.height * 2),
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  bitmap.size = box.size
  NSGraphicsContext.saveGraphicsState()
  let context = NSGraphicsContext(bitmapImageRep: bitmap)!
  NSGraphicsContext.current = context
  let tint =
    dark
    ? NSColor(srgbRed: 0.29, green: 0.87, blue: 1.0, alpha: 1)
    : NSColor(srgbRed: 0.02, green: 0.42, blue: 0.64, alpha: 1)
  let center = NSPoint(x: centerX, y: 121)
  for r in [48, 61, 74] {
    let q = CGFloat(r)
    let ring = NSBezierPath(
      ovalIn: NSRect(x: center.x - q, y: center.y - q, width: 2 * q, height: 2 * q))
    ring.lineWidth = 0.8
    tint.withAlphaComponent(0.47 - q * 0.005).setStroke()
    ring.stroke()
  }
  for (r, angle) in [(48.0, 55.0), (61, 142.0), (74, 23.0), (61, -42.0), (48, 223.0)] {
    let d = NSPoint(
      x: center.x + r * cos(angle * Double.pi / 180), y: center.y + r * sin(angle * Double.pi / 180)
    )
    tint.withAlphaComponent(0.12).setFill()
    NSBezierPath(ovalIn: NSRect(x: d.x - 5, y: d.y - 5, width: 10, height: 10)).fill()
    tint.withAlphaComponent(0.75).setFill()
    NSBezierPath(ovalIn: NSRect(x: d.x - 1.75, y: d.y - 1.75, width: 3.5, height: 3.5)).fill()
  }
  context.imageInterpolation = .high
  icon.draw(in: NSRect(x: centerX - 39, y: center.y - 39, width: 78, height: 78))
  func label(_ text: String, _ y: CGFloat, _ font: NSFont, _ color: NSColor) {
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
    let n = text as NSString
    n.draw(
      at: NSPoint(x: centerX - n.size(withAttributes: attributes).width / 2, y: y),
      withAttributes: attributes)
  }
  label(
    "TheAgent", 25, NSFont.systemFont(ofSize: 16, weight: .bold),
    dark ? .white : NSColor(srgbRed: 0.05, green: 0.13, blue: 0.22, alpha: 1))
  label("BoucheCousue   ·   " + version, 8, NSFont.systemFont(ofSize: 10, weight: .medium), tint)
  context.flushGraphics()
  NSGraphicsContext.restoreGraphicsState()
  try bitmap.representation(using: .png, properties: [:])!.write(
    to: out.appendingPathComponent(dark ? "BrandDark.png" : "Brand.png"))
}
