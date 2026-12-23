import AppKit

let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
for size in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let n = size * scale
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.current = ctx
    ctx.cgContext.scaleBy(x: CGFloat(n) / 128, y: CGFloat(n) / 128)
    func rounded(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ r: CGFloat) -> NSBezierPath {
      NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
    }
    let base = rounded(9, 9, 110, 110, 26)
    NSGradient(
      starting: NSColor(srgbRed: 0.05, green: 0.20, blue: 0.32, alpha: 1),
      ending: NSColor(srgbRed: 0, green: 0.58, blue: 0.59, alpha: 1))!.draw(in: base, angle: 60)
    NSColor.white.setFill()
    rounded(22, 36, 84, 46, 8).fill()
    NSColor(srgbRed: 0.04, green: 0.31, blue: 0.4, alpha: 1).setFill()
    for j in 0...1 { for k in 0...5 { rounded(30 + k * 12, 56 + j * 12, 8, 7, 1.5).fill() } }
    rounded(42, 45, 44, 6, 2).fill()
    NSColor(srgbRed: 0.5, green: 1, blue: 0.77, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: 88, y: 87, width: 12, height: 12)).fill()
    NSGraphicsContext.restoreGraphicsState()
    let suffix = scale == 2 ? "@2x" : ""
    try bitmap.representation(using: .png, properties: [:])!.write(
      to: destination.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
  }
}
