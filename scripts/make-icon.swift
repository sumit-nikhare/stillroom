// Draws the app icon: a glass bottle on a stillroom shelf.
// Usage: swift scripts/make-icon.swift App/Resources/AppIcon.icns
import AppKit

func color(_ hex: UInt32, _ alpha: Double = 1) -> NSColor {
    NSColor(srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: alpha)
}

/// Drawn on Apple's 1024-point grid, where the icon body is 824 points wide.
func draw() {
    let body = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGraphicsContext.saveGraphicsState()
    let drop = NSShadow()
    drop.shadowColor = color(0x000000, 0.3); drop.shadowBlurRadius = 24; drop.shadowOffset = NSSize(width: 0, height: -12)
    drop.set()
    color(0x14342B).setFill(); body.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.saveGraphicsState()
    body.addClip()
    NSGradient(colors: [color(0x0C231D), color(0x1E5142)])!.draw(in: body, angle: 90)
    // Light from a window behind the bottle.
    NSGradient(colors: [color(0xF6D79A, 0.55), color(0xF6D79A, 0)])!.draw(fromCenter: NSPoint(x: 512, y: 520), radius: 0, toCenter: NSPoint(x: 512, y: 520), radius: 430, options: [])
    // Shelf.
    color(0x091B16, 0.75).setFill(); NSRect(x: 100, y: 100, width: 824, height: 142).fill()
    color(0xF6D79A, 0.35).setFill(); NSRect(x: 100, y: 238, width: 824, height: 5).fill()

    let bottle = NSBezierPath()
    bottle.move(to: NSPoint(x: 372, y: 242))
    bottle.curve(to: NSPoint(x: 332, y: 282), controlPoint1: NSPoint(x: 350, y: 242), controlPoint2: NSPoint(x: 332, y: 260))
    bottle.line(to: NSPoint(x: 332, y: 520))
    bottle.curve(to: NSPoint(x: 452, y: 664), controlPoint1: NSPoint(x: 332, y: 606), controlPoint2: NSPoint(x: 452, y: 596))
    bottle.line(to: NSPoint(x: 452, y: 716)); bottle.line(to: NSPoint(x: 572, y: 716)); bottle.line(to: NSPoint(x: 572, y: 664))
    bottle.curve(to: NSPoint(x: 692, y: 520), controlPoint1: NSPoint(x: 572, y: 596), controlPoint2: NSPoint(x: 692, y: 606))
    bottle.line(to: NSPoint(x: 692, y: 282))
    bottle.curve(to: NSPoint(x: 652, y: 242), controlPoint1: NSPoint(x: 692, y: 260), controlPoint2: NSPoint(x: 674, y: 242))
    bottle.close()
    NSGradient(colors: [color(0xEAF4EC, 0.34), color(0xFFFFFF, 0.62)])!.draw(in: bottle, angle: 90)

    NSGraphicsContext.saveGraphicsState()
    bottle.addClip()
    // What is in the bottle: a picture's worth of evening light.
    NSGradient(colors: [color(0xC8552F), color(0xF0A24B), color(0xFBD98A)])!.draw(in: NSRect(x: 332, y: 242, width: 360, height: 246), angle: 90)
    color(0xFFF1C9, 0.9).setFill(); NSBezierPath(ovalIn: NSRect(x: 332, y: 474, width: 360, height: 28)).fill()
    color(0xFFFFFF, 0.42).setFill(); NSBezierPath(roundedRect: NSRect(x: 366, y: 290, width: 24, height: 236), xRadius: 12, yRadius: 12).fill()
    NSGraphicsContext.restoreGraphicsState()

    color(0xFFFFFF, 0.75).setStroke(); bottle.lineWidth = 9; bottle.stroke()
    color(0xEAF4EC).setFill(); NSBezierPath(roundedRect: NSRect(x: 430, y: 704, width: 164, height: 34), xRadius: 17, yRadius: 17).fill()
    NSGradient(colors: [color(0x9A6A3F), color(0xC99763)])!.draw(in: NSBezierPath(roundedRect: NSRect(x: 460, y: 738, width: 104, height: 64), xRadius: 16, yRadius: 16), angle: 90)
    NSGraphicsContext.restoreGraphicsState()
}

let output = URL(filePath: CommandLine.arguments[1])
let set = FileManager.default.temporaryDirectory.appending(path: "AppIcon-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for (points, scale) in [16, 32, 128, 256, 512].flatMap({ [($0, 1), ($0, 2)] }) {
    let pixels = points * scale
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let zoom = NSAffineTransform(); zoom.scale(by: Double(pixels) / 1024); zoom.concat()
    draw()
    try bitmap.representation(using: .png, properties: [:])!.write(to: set.appending(path: "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"))
}
let tool = try Process.run(URL(filePath: "/usr/bin/iconutil"), arguments: ["-c", "icns", set.path, "-o", output.path])
tool.waitUntilExit()
try FileManager.default.removeItem(at: set)
exit(tool.terminationStatus)
