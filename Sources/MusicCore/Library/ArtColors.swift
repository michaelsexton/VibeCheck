import CoreGraphics
import Foundation

/// A color in sRGB, with components from 0 to 1.
public struct RGB: Hashable, Sendable {
    public var red, green, blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public init(hue: Double, saturation: Double, brightness: Double) {
        func component(_ n: Double) -> Double {
            let k = (n + hue * 6).truncatingRemainder(dividingBy: 6)
            return brightness * (1 - saturation * max(0, min(k, 4 - k, 1)))
        }
        self.init(red: component(5), green: component(3), blue: component(1))
    }

    public static let white = RGB(red: 1, green: 1, blue: 1)
    public static let black = RGB(red: 0, green: 0, blue: 0)
    /// The app's background in light or dark mode, near enough.
    public static func background(dark: Bool) -> RGB { dark ? RGB(red: 0.12, green: 0.12, blue: 0.12) : .white }

    public func mixed(with other: RGB, _ amount: Double) -> RGB {
        RGB(red: red + (other.red - red) * amount, green: green + (other.green - green) * amount, blue: blue + (other.blue - blue) * amount)
    }

    /// The contrast ratio defined by WCAG, from 1 to 21.
    public func contrast(with other: RGB) -> Double {
        let (a, b) = (luminance, other.luminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// This color, darkened or lightened just enough to read as text on all of these.
    public func readable(on backgrounds: [RGB]) -> RGB {
        let isLight = backgrounds.allSatisfy { $0.luminance > 0.18 }
        return stride(from: 0, through: 1, by: 0.05).lazy.map { self.mixed(with: isLight ? .black : .white, $0) }
            .first { color in backgrounds.allSatisfy { color.contrast(with: $0) >= 4.5 } } ?? (isLight ? .black : .white)
    }

    private var luminance: Double {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    fileprivate var chroma: Double { max(red, green, blue) - min(red, green, blue) }

    fileprivate var hue: Double {
        let top = max(red, green, blue)
        guard chroma > 0 else { return 0 }
        let sector = top == red ? (green - blue) / chroma : top == green ? (blue - red) / chroma + 2 : (red - green) / chroma + 4
        return (sector < 0 ? sector + 6 : sector) / 6
    }

    /// The same hue at full brightness, so that dark covers don't turn the page gray.
    fileprivate var bright: RGB {
        let scale = 0.95 / max(red, green, blue, 0.01)
        return RGB(red: red * scale, green: green * scale, blue: blue * scale)
    }
}

/// The colors that stand out in a cover.
public struct ArtColors: Hashable, Sendable {
    public let main: RGB
    /// A clearly different color that's also prominent, or the main one again.
    public let second: RGB

    /// How much of the colors goes into the page's background.
    public static let wash = 0.3

    /// Nil for covers that are black and white, or close to it.
    public init?(_ image: CGImage) {
        let side = 48, bins = 24
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }

        // Adds up how colorful each hue is over the whole cover, so a big muted area and a small vivid one both count.
        var sums = [(weight: Double, color: RGB)](repeating: (0, .black), count: bins)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            let color = RGB(red: Double(bytes[i]) / 255, green: Double(bytes[i + 1]) / 255, blue: Double(bytes[i + 2]) / 255)
            let weight = color.chroma
            guard weight > 0.12 else { continue }
            let bin = Int(color.hue * Double(bins)) % bins
            sums[bin].weight += weight
            sums[bin].color.red += color.red * weight
            sums[bin].color.green += color.green * weight
            sums[bin].color.blue += color.blue * weight
        }
        // Neighbors are counted together, since one color often straddles two hues.
        func group(_ bin: Int) -> [(weight: Double, color: RGB)] { (-1...1).map { sums[(bin + $0 + bins) % bins] } }
        func weight(_ bin: Int) -> Double { group(bin).map(\.weight).reduce(0, +) }
        func color(_ bin: Int) -> RGB {
            let parts = group(bin), total = weight(bin)
            return RGB(red: parts.map(\.color.red).reduce(0, +) / total, green: parts.map(\.color.green).reduce(0, +) / total,
                       blue: parts.map(\.color.blue).reduce(0, +) / total).bright
        }
        let best = (0..<bins).max { weight($0) < weight($1) }!
        guard weight(best) > Double(side * side) * 0.01 else { return nil }
        main = color(best)
        let others = (0..<bins).filter { let gap = abs($0 - best); return min(gap, bins - gap) >= 4 }
        let next = others.max { weight($0) < weight($1) }!
        second = weight(next) > weight(best) * 0.12 ? color(next) : main
    }

    /// The color that stays more vivid once it's readable as text on the washed background. Yellow, for one, turns brown.
    public func accent(dark: Bool) -> RGB {
        let background = RGB.background(dark: dark)
        let backgrounds = [background, background.mixed(with: main, Self.wash), background.mixed(with: second, Self.wash)]
        let (first, other) = (main.readable(on: backgrounds), second.readable(on: backgrounds))
        return other.chroma > first.chroma + 0.1 ? other : first
    }
}
