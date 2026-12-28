// Draws the app icon, a record wearing headphones: swift scripts/make-icon.swift
// Writes Resources/AppIcon.icns, or a single PNG if given a path ending in .png and a size.
import AppKit

func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func gradient(_ colors: [CGColor]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)!
}

/// Drawn on a 1024-point canvas with the margins macOS icons have.
func draw(_ c: CGContext, small: Bool) {
    let center = CGPoint(x: 512, y: 476)
    func circle(_ p: CGPoint, _ r: CGFloat) -> CGRect { CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r) }
    func shadow(_ y: CGFloat, _ blur: CGFloat, _ alpha: CGFloat) {
        let scale = c.ctm.a
        c.setShadow(offset: CGSize(width: 0, height: y * scale), blur: blur * scale, color: color(0x3B1F4A, alpha))
    }

    // Background
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
    c.saveGState(); shadow(-10, 22, 0.35); c.addPath(tile); c.setFillColor(color(0xFFB8C6)); c.fillPath(); c.restoreGState()
    c.saveGState(); c.addPath(tile); c.clip()
    c.drawLinearGradient(gradient([color(0xFFD9A8), color(0xFFAFC5), color(0xB9A5F5)]), start: CGPoint(x: 200, y: 924), end: CGPoint(x: 824, y: 100), options: [])
    c.restoreGState()

    // Headband, behind the record
    c.setLineCap(.round)
    c.setStrokeColor(color(0xFFFDF8)); c.setLineWidth(small ? 62 : 48)
    c.saveGState(); shadow(-6, 14, 0.25)
    c.addArc(center: center, radius: 322, startAngle: .pi * 0.03, endAngle: .pi * 0.97, clockwise: false); c.strokePath(); c.restoreGState()

    // Record
    c.saveGState(); shadow(-14, 28, 0.4); c.setFillColor(color(0x3A2A52)); c.fillEllipse(in: circle(center, 282)); c.restoreGState()
    if !small {
        c.setStrokeColor(color(0x6A5690, 0.55)); c.setLineWidth(5)
        for r in [262, 240, 218] as [CGFloat] { c.strokeEllipse(in: circle(center, r)) }
    }
    // Light catching the grooves
    c.setLineCap(.round); c.setStrokeColor(color(0xFFFFFF, 0.3)); c.setLineWidth(20)
    for start in [0.30, 1.30] as [CGFloat] {
        c.addArc(center: center, radius: 240, startAngle: .pi * start, endAngle: .pi * (start + 0.14), clockwise: false); c.strokePath()
    }

    // Label, which is the face
    let face: CGFloat = small ? 212 : 196
    c.saveGState(); c.addEllipse(in: circle(center, face)); c.clip()
    c.drawLinearGradient(gradient([color(0xFFF6DC), color(0xFFE0B0)]), start: CGPoint(x: 512, y: center.y + face), end: CGPoint(x: 512, y: center.y - face), options: [])
    c.restoreGState()
    c.setFillColor(color(0xFF8FA3, 0.75))
    for x in [-118, 118] as [CGFloat] { c.fillEllipse(in: CGRect(x: center.x + x - 36, y: center.y - 56, width: 72, height: 46)) }
    for x in [-72, 72] as [CGFloat] {
        let eye: CGFloat = small ? 34 : 28
        c.setFillColor(color(0x3A2A52)); c.fillEllipse(in: CGRect(x: center.x + x - eye, y: center.y + 2, width: 2 * eye, height: 2.4 * eye))
        if !small { c.setFillColor(color(0xFFFFFF)); c.fillEllipse(in: circle(CGPoint(x: center.x + x + 9, y: center.y + 48), 10)) }
    }
    c.setStrokeColor(color(0x3A2A52)); c.setLineWidth(small ? 24 : 16)
    c.addArc(center: CGPoint(x: center.x, y: center.y - 18), radius: 42, startAngle: .pi * 1.12, endAngle: .pi * 1.88, clockwise: false); c.strokePath()

    // Ear cups
    for side in [-1, 1] as [CGFloat] {
        let cup = CGRect(x: center.x + side * 312 - 50, y: center.y - 104, width: 100, height: 208)
        let path = CGPath(roundedRect: cup, cornerWidth: 48, cornerHeight: 48, transform: nil)
        c.saveGState(); shadow(-8, 18, 0.35); c.addPath(path); c.setFillColor(color(0xFF6F91)); c.fillPath(); c.restoreGState()
        c.saveGState(); c.addPath(path); c.clip()
        c.drawLinearGradient(gradient([color(0xFF8FA8), color(0xF2557F)]), start: CGPoint(x: 0, y: cup.maxY), end: CGPoint(x: 0, y: cup.minY), options: [])
        c.restoreGState()
        if !small {
            c.setFillColor(color(0xFFFFFF, 0.45))
            c.addPath(CGPath(roundedRect: CGRect(x: cup.minX + 22, y: cup.midY + 6, width: 16, height: 66), cornerWidth: 8, cornerHeight: 8, transform: nil)); c.fillPath()
        }
    }
}

func png(_ pixels: Int) -> Data {
    let c = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.interpolationQuality = .high
    c.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    // Small sizes lose the fine lines and get a bigger face.
    draw(c, small: pixels <= 64)
    return NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
}

let arguments = CommandLine.arguments
if arguments.count == 3, let pixels = Int(arguments[2]) {
    try png(pixels).write(to: URL(fileURLWithPath: arguments[1]))
} else {
    let root = URL(fileURLWithPath: arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
    let set = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).iconset")
    try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: set) }
    for points in [16, 32, 128, 256, 512] {
        try png(points).write(to: set.appending(path: "icon_\(points)x\(points).png"))
        try png(points * 2).write(to: set.appending(path: "icon_\(points)x\(points)@2x.png"))
    }
    let tool = try Process.run(URL(fileURLWithPath: "/usr/bin/iconutil"),
                               arguments: ["-c", "icns", set.path, "-o", root.appending(path: "Resources/AppIcon.icns").path])
    tool.waitUntilExit()
    print(tool.terminationStatus == 0 ? "Wrote Resources/AppIcon.icns" : "iconutil failed")
}
