import AppKit

// Finder displays a 600 × 316 pt window, with icon centers at (145,150) and (455,150).
let size = NSSize(width: 600, height: 316)
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1200, pixelsHigh: 632,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
bitmap.size = size
let context = NSGraphicsContext(bitmapImageRep: bitmap)!
NSGraphicsContext.current = context
let bounds = NSRect(origin: .zero, size: size)
NSGradient(starting: NSColor(srgbRed: 0.91, green: 0.94, blue: 1, alpha: 1), ending: .white)!
    .draw(in: bounds, angle: 80)

func caption(_ title: NSString, _ font: NSFont, at y: CGFloat) {
    let attributes: [NSAttributedString.Key: Any] = [
        .font: font, .foregroundColor: NSColor(srgbRed: 0.11, green: 0.17, blue: 0.32, alpha: 1)
    ]
    title.draw(at: NSPoint(x: (size.width - title.size(withAttributes: attributes).width) / 2, y: y),
               withAttributes: attributes)
}
caption("Wayline", .systemFont(ofSize: 25, weight: .semibold), at: 248)
caption("将 Wayline 拖入「应用程序」", .systemFont(ofSize: 15, weight: .medium), at: 33)
let arrow = NSBezierPath()
arrow.lineWidth = 5
arrow.lineCapStyle = .round
arrow.lineJoinStyle = .round
arrow.move(to: NSPoint(x: 269, y: 166))
arrow.line(to: NSPoint(x: 331, y: 166))
arrow.move(to: NSPoint(x: 317, y: 180))
arrow.line(to: NSPoint(x: 331, y: 166))
arrow.line(to: NSPoint(x: 317, y: 152))
NSColor(srgbRed: 0.23, green: 0.40, blue: 0.88, alpha: 1).setStroke()
arrow.stroke()
context.flushGraphics()
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
