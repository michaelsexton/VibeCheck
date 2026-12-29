// Draws the app icon, a bashful record wearing headphones: swift scripts/make-icon.swift
// Writes Resources/AppIcon.icns and the README's docs/icon.png, or a single PNG if given a path ending in .png and a size.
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
        let scale = hypot(c.ctm.a, c.ctm.b)
        c.setShadow(offset: CGSize(width: 0, height: y * scale), blur: blur * scale, color: color(0x3B1F4A, alpha))
    }

    // Background
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186, cornerHeight: 186, transform: nil)
    c.saveGState(); shadow(-10, 22, 0.35); c.addPath(tile); c.setFillColor(color(0xFFB8C6)); c.fillPath(); c.restoreGState()
    c.saveGState(); c.addPath(tile); c.clip()
    c.drawLinearGradient(gradient([color(0xFFD9A8), color(0xFFAFC5), color(0xB9A5F5)]), start: CGPoint(x: 200, y: 924), end: CGPoint(x: 824, y: 100), options: [])
    c.restoreGState()

    // Head tilted
    c.saveGState(); defer { c.restoreGState() }
    c.translateBy(x: center.x, y: center.y); c.rotate(by: .pi * 0.05); c.translateBy(x: -center.x, y: -center.y)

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
    // Bashful: everything sits a little low, as if looking down.
    let middle = CGPoint(x: center.x, y: center.y - 14)
    // Blush, with the little strokes cartoons use
    for x in [-112, 112] as [CGFloat] {
        let cheek = CGPoint(x: middle.x + x, y: middle.y - 34)
        c.saveGState(); c.addEllipse(in: circle(center, face)); c.clip()
        c.translateBy(x: cheek.x, y: cheek.y); c.scaleBy(x: 1, y: 0.68)
        c.drawRadialGradient(gradient([color(0xFF6B8A, 0.95), color(0xFF7C97, 0.75), color(0xFF8FA3, 0)]), startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: small ? 76 : 70, options: [])
        c.restoreGState()
        if !small {
            c.setStrokeColor(color(0xE8446C, 0.8)); c.setLineWidth(7)
            for i in [-1, 0, 1] as [CGFloat] { c.move(to: CGPoint(x: cheek.x + i * 20 - 5, y: cheek.y - 11)); c.addLine(to: CGPoint(x: cheek.x + i * 20 + 5, y: cheek.y + 11)) }
            c.strokePath()
        }
    }
    for side in [-1, 1] as [CGFloat] {
        let eye = CGPoint(x: middle.x + side * 70, y: middle.y + 40)
        c.setStrokeColor(color(0x3A2A52)); c.setLineWidth(small ? 22 : 15)
        c.addArc(center: eye, radius: 32, startAngle: .pi * 1.1, endAngle: .pi * 1.9, clockwise: false); c.strokePath()
        c.setLineWidth(small ? 14 : 10)
        c.move(to: CGPoint(x: eye.x + side * 30, y: eye.y + 40)); c.addQuadCurve(to: CGPoint(x: eye.x - side * 16, y: eye.y + 60), control: CGPoint(x: eye.x + side * 8, y: eye.y + 60)); c.strokePath()
    }
    // A tiny, unsure smile
    c.setStrokeColor(color(0x3A2A52)); c.setLineWidth(small ? 20 : 13)
    c.move(to: CGPoint(x: middle.x - 23, y: middle.y - 45))
    c.addQuadCurve(to: CGPoint(x: middle.x + 23, y: middle.y - 41), control: CGPoint(x: middle.x - 3, y: middle.y - 72)); c.strokePath()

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
    try png(256).write(to: root.appending(path: "docs/icon.png"))
    let tool = try Process.run(URL(fileURLWithPath: "/usr/bin/iconutil"),
                               arguments: ["-c", "icns", set.path, "-o", root.appending(path: "Resources/AppIcon.icns").path])
    tool.waitUntilExit()
    print(tool.terminationStatus == 0 ? "Wrote Resources/AppIcon.icns and docs/icon.png" : "iconutil failed")
}
