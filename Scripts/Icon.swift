import AppKit

// 绘制等比例的矢量图形，分别栅格化，保证 Finder 小图标的线条清晰。
func makeIcon(_ pixels: Int, at url: URL) throws {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw CocoaError(.fileWriteUnknown) }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    let scale = CGFloat(pixels) / 1024
    context.cgContext.scaleBy(x: scale, y: scale)
    let tile = NSBezierPath(roundedRect: NSRect(x: 104, y: 104, width: 816, height: 816), xRadius: 187, yRadius: 187)
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
    shadow.shadowBlurRadius = 23 * scale
    shadow.shadowOffset = NSSize(width: 0, height: -13 * scale)
    shadow.set()
    NSColor.systemIndigo.setFill()
    tile.fill()
    NSShadow().set()
    let gradient = NSGradient(colors: [
        NSColor(srgbRed: 0.23, green: 0.72, blue: 1, alpha: 1),
        NSColor(srgbRed: 0.13, green: 0.39, blue: 0.98, alpha: 1),
        NSColor(srgbRed: 0.29, green: 0.17, blue: 0.82, alpha: 1),
    ])
    gradient?.draw(in: tile, angle: -66)
    tile.lineWidth = 5
    NSColor.white.withAlphaComponent(0.22).setStroke()
    tile.stroke()
    let rear = NSBezierPath(roundedRect: NSRect(x: 375, y: 307, width: 422, height: 350), xRadius: 108, yRadius: 108)
    rear.move(to: NSPoint(x: 600, y: 314))
    rear.line(to: NSPoint(x: 736, y: 228))
    rear.line(to: NSPoint(x: 726, y: 380))
    rear.close()
    NSColor(srgbRed: 0.43, green: 0.89, blue: 1, alpha: 1).setFill()
    rear.fill()
    let bubble = NSBezierPath(roundedRect: NSRect(x: 226, y: 393, width: 488, height: 368), xRadius: 113, yRadius: 113)
    bubble.move(to: NSPoint(x: 299, y: 444))
    bubble.line(to: NSPoint(x: 284, y: 308))
    bubble.line(to: NSPoint(x: 439, y: 406))
    bubble.close()
    shadow.shadowColor = NSColor.systemIndigo.withAlphaComponent(0.3)
    shadow.shadowOffset = NSSize(width: 0, height: -14 * scale)
    shadow.shadowBlurRadius = 16 * scale
    shadow.set()
    NSColor.white.setFill()
    bubble.fill()
    NSShadow().set()
    NSColor(srgbRed: 0.16, green: 0.43, blue: 0.97, alpha: 1).setFill()
    for (y, width) in [(603, 279), (496, 181)] {
        NSBezierPath(roundedRect: NSRect(x: 328, y: CGFloat(y), width: CGFloat(width), height: 43),
                     xRadius: 22, yRadius: 22).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    try png.write(to: url)
}

let target = URL(filePath: CommandLine.arguments[1])
for base in [16, 32, 128, 256, 512] {
    let name = "icon_\(base)x\(base)"
    try makeIcon(base, at: target.appending(path: name + ".png"))
    try makeIcon(base * 2, at: target.appending(path: name + "@2x.png"))
}
