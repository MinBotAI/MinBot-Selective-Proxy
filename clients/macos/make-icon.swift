import AppKit

// Keep the original MinBot ribbon and draw the routing badge as a separate layer.
let destination = URL(fileURLWithPath: CommandLine.arguments[1])
let mark = NSImage(contentsOfFile: CommandLine.arguments[2])!
let badge = NSImage(systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: nil)!
    .withSymbolConfiguration(.init(pointSize: 112, weight: .bold))!
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024,
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let tile = NSBezierPath(roundedRect: NSRect(x: 70, y: 70, width: 884, height: 884), xRadius: 198, yRadius: 198)
NSGradient(starting: .white, ending: NSColor(srgbRed: 0.91, green: 0.95, blue: 1, alpha: 1))!.draw(in: tile, angle: -65)
mark.draw(in: NSRect(x: 135, y: 184, width: 720, height: 720))
let circle = NSBezierPath(ovalIn: NSRect(x: 649, y: 114, width: 266, height: 266))
NSColor(srgbRed: 0.075, green: 0.15, blue: 0.35, alpha: 1).setFill()
circle.fill()
NSColor.white.setStroke()
circle.lineWidth = 16
circle.stroke()
let whiteBadge = badge.copy() as! NSImage
whiteBadge.lockFocus()
NSColor.white.setFill()
NSRect(origin: .zero, size: whiteBadge.size).fill(using: .sourceAtop)
whiteBadge.unlockFocus()
let w: CGFloat = 160
let h = w * whiteBadge.size.height / whiteBadge.size.width
whiteBadge.draw(in: NSRect(x: 782-w/2, y: 247-h/2, width: w, height: h))
NSGraphicsContext.restoreGraphicsState()
try rep.representation(using: .png, properties: [:])!.write(to: destination)
