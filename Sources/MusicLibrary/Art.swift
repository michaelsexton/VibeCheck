import ImageIO
import MusicCore
import SwiftUI

/// A cover or photo, and the colors to take from it.
final class Art: Sendable {
    let image: CGImage
    let colors: ArtColors?

    init(image: CGImage) {
        self.image = image
        colors = ArtColors(image)
    }
}

/// Where to find a picture: in songs' own files, or on the web.
struct ArtSource: Hashable {
    fileprivate let urls: [URL]
    /// Includes the files' dates so that an edited cover is picked up.
    fileprivate let key: String

    init(_ tracks: [Track]) {
        urls = tracks.map(\.url)
        key = "\(tracks.first?.path ?? "")\n\(tracks.map { "\($0.path)\($0.modified.timeIntervalSince1970)" }.hashValue)"
    }

    init?(_ url: URL?) {
        guard let url else { return nil }
        urls = [url]
        key = url.absoluteString
    }
}

/// Reads pictures, keeping small copies of recent ones in memory.
@MainActor final class ArtLoader {
    static let shared = ArtLoader()
    private let cache = NSCache<NSString, Art>()

    init() { cache.countLimit = 500 }

    func art(for source: ArtSource) async -> Art? {
        if let art = cache.object(forKey: source.key as NSString) { return art }
        // A miss isn't kept: the file may only be out of reach for now.
        guard let art = await Self.load(source.urls) else { return nil }
        cache.setObject(art, forKey: source.key as NSString)
        return art
    }

    private nonisolated static func load(_ urls: [URL]) async -> Art? {
        for url in urls {
            if Task.isCancelled { return nil }
            let data = url.isFileURL ? await TagReader.artwork(for: url) : try? await URLSession.shared.data(from: url).0
            if let data, let image = thumbnail(data) { return Art(image: image) }
        }
        return nil
    }

    private nonisolated static func thumbnail(_ data: Data) -> CGImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 440,
                                        kCGImageSourceCreateThumbnailWithTransform: true]
        return CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options as CFDictionary) }
    }
}

struct Cover: View {
    let source: ArtSource?
    var symbol = "music.note"
    var corners: CGFloat = 6
    @State private var image: CGImage?

    var body: some View {
        Rectangle().fill(.quaternary)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                } else {
                    GeometryReader { area in
                        Image(systemName: symbol).font(.system(size: area.size.width * 0.25)).foregroundStyle(.tertiary)
                            .frame(width: area.size.width, height: area.size.height)
                    }
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: corners))
            .task(id: source) {
                let art = if let source { await ArtLoader.shared.art(for: source) } else { Art?.none }
                if !Task.isCancelled { image = art?.image }
            }
            .accessibilityHidden(true)
    }
}

extension View {
    /// Colors a page or bar after a picture; without a colorful one, it looks as it always did.
    func colored(by source: ArtSource?, fades: Bool = true) -> some View { modifier(ColoredByArt(source: source, fades: fades)) }

    /// For filled buttons, whose white text needs a dark color in dark mode too.
    func filledArtTint() -> some View { modifier(FilledArtTint()) }
}

/// A link in the page's color; the system's own links are always blue.
struct TintedLink: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button(role: configuration.role, action: configuration.trigger) { configuration.label.foregroundStyle(.tint) }
            .buttonStyle(.plain)
            .onHover { ($0 ? NSCursor.pointingHand : .arrow).set() }
            // Clicking can replace the page before the pointer leaves the link.
            .onDisappear { NSCursor.arrow.set() }
    }
}

private struct ColoredByArt: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let source: ArtSource?
    /// Whether the color gets fainter toward the bottom, where the lists are.
    let fades: Bool
    @State private var colors: ArtColors?

    func body(content: Content) -> some View {
        content
            .tint(colors.map { Color($0.accent(dark: scheme == .dark)) })
            .environment(\.artColors, colors)
            .background {
                if let colors {
                    LinearGradient(colors: [Color(colors.main), Color(colors.second)], startPoint: .leading, endPoint: .trailing)
                        .opacity(ArtColors.wash)
                        .mask(LinearGradient(colors: [.black, .black.opacity(fades ? 0.2 : 1)], startPoint: .top, endPoint: .bottom))
                        .ignoresSafeArea()
                }
            }
            .task(id: source) {
                let art = if let source { await ArtLoader.shared.art(for: source) } else { Art?.none }
                if !Task.isCancelled { withAnimation(.easeInOut(duration: 0.3)) { colors = art?.colors } }
            }
    }
}

private struct FilledArtTint: ViewModifier {
    @Environment(\.artColors) private var colors

    func body(content: Content) -> some View { content.tint(colors.map { Color($0.accent(dark: false)) }) }
}

private struct ArtColorsKey: EnvironmentKey { static let defaultValue: ArtColors? = nil }

extension EnvironmentValues {
    fileprivate var artColors: ArtColors? {
        get { self[ArtColorsKey.self] }
        set { self[ArtColorsKey.self] = newValue }
    }
}

extension Color {
    init(_ color: RGB) { self.init(.sRGB, red: color.red, green: color.green, blue: color.blue) }
}

extension NSColor {
    /// One color per number on the Camelot wheel, so keys that mix well have similar colors.
    static let camelot: [NSColor] = (0..<12).map { place in
        let color = RGB(hue: Double(place) / 12, saturation: 0.85, brightness: 0.8)
        return NSColor(name: nil) { appearance in
            let shown = color.readable(on: [.background(dark: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)])
            return NSColor(srgbRed: shown.red, green: shown.green, blue: shown.blue, alpha: 1)
        }
    }
}
