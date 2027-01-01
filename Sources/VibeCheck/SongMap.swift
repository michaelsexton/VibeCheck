import MusicCore
import SwiftUI

/// A song described in a few sentences, above its waveform, which shows where its tempo and key change.
struct SongMap: View {
    @Environment(LibraryModel.self) private var library
    let track: Track
    let preferTags: Bool
    /// Sentences to go before and after the one about tempo and key.
    let vibe: String
    let instruments: String?
    @State private var found: SongSections?
    @State private var failure: String?
    /// Where its beats are, and the mix points that were found. Nil until then.
    @State private var guide: MixGuide?

    var body: some View {
        let sections = found?.counted(like: track.bpm(preferTags: preferTags)?.value)
        let points = track.adjustedMix ?? guide?.points
        VStack(alignment: .leading, spacing: 8) {
            Text([vibe, sections.map(summary) ?? failure ?? "Listening for changes…", points.map { "\(track.adjustedMix == nil ? "Mix" : "You mix") in from \(time($0.mixIn)) and out from \(time($0.mixOut))." }, instruments].compactMap { $0 }.joined(separator: " "))
                .foregroundStyle(.secondary).textSelection(.enabled)
                .help("The vibe is compared with the rest of your library. Instruments are recognized from the sound: synths and samples can pass for real ones, and quiet ones can be missed.")
            if failure == nil { graph(sections, points) }
            if points == nil, guide != nil, let sections, let start = MixGuide.initial(duration: sections.duration) {
                HStack(spacing: 6) {
                    Text("No clear beat to find mix points by.").foregroundStyle(.secondary)
                    Button("Set Your Own") { library.setMixPoints(start, of: track.id) }.buttonStyle(TintedLink()).help("Adds In and Out flags to the waveform, for you to move")
                }
            }
        }
        .task(id: "\(track.id) \(track.modified) \(track.correctedBPM ?? 0)") {
            guide = nil
            let new = await library.mixGuide(of: track)
            if !Task.isCancelled { guide = new }
        }
        .task(id: "\(track.id) \(track.modified)") {
            found = nil
            failure = nil
            do {
                let sections = try await library.sections(of: track)
                if !Task.isCancelled { found = sections }
            } catch {
                let reason = error.localizedDescription
                if !Task.isCancelled { failure = reason.hasSuffix(".") ? reason : reason + "." }
            }
        }
    }

    private func graph(_ sections: SongSections?, _ points: MixPoints?) -> some View {
        let duration = sections?.duration ?? 1
        let keys = sections?.keys ?? [], tempos = sections?.tempos ?? []
        // A song that stays in one key is in the one shown at the top, which may come from its tags.
        let main = track.key(preferTags: preferTags).map { [SongSections.Key(start: 0, key: $0.value)] }
        let shown = keys.count > 1 ? keys : main ?? keys
        return VStack(spacing: 4) {
            Labels(starts: tempos.map(\.start), duration: duration) { i in
                let bpm = tempos[i].bpm.formatted(.number.precision(.fractionLength(0...1)))
                SectionLabel(long: "\(bpm) BPM", short: bpm, color: .primary, help: "\(bpm) BPM from \(time(tempos[i].start))")
            }
            Canvas { context, size in
                guard let sections else { return }
                let width = size.width / CGFloat(sections.waveform.count)
                for (i, level) in sections.waveform.enumerated() {
                    let place = (Double(i) + 0.5) / Double(sections.waveform.count) * duration
                    let key = shown.last { $0.start <= place } ?? shown.first
                    let height = max(2, size.height * CGFloat(level) / 255)
                    let bar = CGRect(x: CGFloat(i) * width, y: (size.height - height) / 2, width: max(1, width * 0.7), height: height)
                    context.fill(Path(roundedRect: bar, cornerRadius: width * 0.35), with: .color(key.map { Color($0.key) } ?? .secondary))
                }
                for start in tempos.dropFirst().map(\.start) + shown.dropFirst().map(\.start) {
                    context.fill(Path(CGRect(x: size.width * start / duration, y: 0, width: 1, height: size.height)), with: .style(.primary.opacity(0.6)))
                }
            }
            .frame(height: 64).accessibilityHidden(true)
            .overlay {
                if let points, sections != nil {
                    MixMarks(points: points, guide: guide ?? MixGuide(), track: track, duration: duration) { library.setMixPoints($0, of: track.id) }
                }
            }
            .overlay { Playhead(id: track.id, duration: duration).allowsHitTesting(false).accessibilityHidden(true) }
            Labels(starts: shown.map(\.start), duration: duration) { i in
                let key = shown[i].key
                SectionLabel(long: "\(key.camelot) \(key.name)", short: key.camelot, color: Color(key), help: "\(key.camelot), \(key.name), from \(time(shown[i].start))")
            }
        }
    }

    private func summary(_ sections: SongSections) -> String {
        func times(_ starts: some Sequence<Double>) -> String { starts.map(time).formatted(.list(type: .and)) }
        func number(_ bpm: Double) -> String { bpm.formatted(.number.precision(.fractionLength(0...1))) }
        let tempos = sections.tempos, keys = sections.keys
        let tempo = switch tempos.count {
        case 0: "No steady beat."
        case 1 where tempos[0].wanders: "Tempo wanders between \(number(tempos[0].slowest.rounded())) and \(number(tempos[0].fastest.rounded())) BPM."
        case 1: "Steady tempo."
        default: "Tempo changes at \(times(tempos.dropFirst().map(\.start)))."
        }
        let key = switch keys.count {
        case 0: "No clear key."
        case 1: "No key changes found."
        default: "Key changes at \(times(keys.dropFirst().map(\.start)))."
        }
        return "\(tempo) \(key)"
    }
}

/// Flags on the waveform where to mix the song in and out, which can be dragged, or clicked to move them by a beat.
private struct MixMarks: View {
    let points: MixPoints
    let guide: MixGuide
    let track: Track
    let duration: Double
    /// Nil goes back to what was found.
    let save: (MixPoints?) -> Void
    /// While one is dragged.
    @State private var dragged: MixPoints?
    @State private var opened: MixGuide.Point?

    var body: some View {
        GeometryReader { area in
            let shown = dragged ?? points
            ForEach([MixGuide.Point.mixIn, .mixOut], id: \.self) { point in
                let place = point == .mixIn ? shown.mixIn : shown.mixOut
                MixFlag(name: point.name)
                    .onTapGesture { opened = point }
                    .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named("waveform")).onChanged { drag in
                        // From where it was, rather than to where it's held.
                        let start = point == .mixIn ? points.mixIn : points.mixOut
                        dragged = guide.moving(point, of: points, to: start + drag.translation.width / area.size.width * duration, duration: duration)
                    }.onEnded { _ in
                        if let dragged, dragged != points { save(dragged) }
                        dragged = nil
                    })
                    .popover(isPresented: Binding(get: { opened == point }, set: { if !$0, opened == point { opened = nil } }), arrowEdge: .bottom) {
                        MixPointEditor(point: point, points: points, guide: guide, track: track, duration: duration, save: save)
                    }
                    .help("\(point.title) from \(exactTime(place)). Drag to move it, or click to move it by a beat.")
                    .accessibilityElement().accessibilityLabel("\(point.title) from \(time(place))").accessibilityAddTraits(.isButton)
                    .accessibilityAction { opened = point }
                    .accessibilityAdjustableAction { change in
                        save(guide.moving(point, of: points, by: change == .increment ? 1 : -1, length: track.beatLength, duration: duration))
                    }
                    .offset(x: area.size.width * place / duration)
            }
        }
        .coordinateSpace(.named("waveform"))
    }
}

private struct MixFlag: View {
    let name: String

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Rectangle().fill(.primary).frame(width: 1.5)
            Text(name).font(.caption2.weight(.semibold)).foregroundStyle(.background).padding(.horizontal, 4).padding(.vertical, 1)
                .background(.primary, in: UnevenRoundedRectangle(bottomTrailingRadius: 3, topTrailingRadius: 3))
        }
        .fixedSize(horizontal: true, vertical: false).contentShape(Rectangle())
        .onHover { ($0 ? NSCursor.openHand : .arrow).set() }
    }
}

/// Moves a mix point by beats and bars, which are too small to drag by, and plays the song from there.
private struct MixPointEditor: View {
    @Environment(Player.self) private var player
    let point: MixGuide.Point
    let points: MixPoints
    let guide: MixGuide
    let track: Track
    let duration: Double
    let save: (MixPoints?) -> Void

    var body: some View {
        let place = point == .mixIn ? points.mixIn : points.mixOut
        VStack(spacing: 12) {
            Text("\(point.title) from \(exactTime(place))").font(.headline).monospacedDigit()
            HStack(spacing: 6) {
                step("backward.end.fill", "Back a bar", -4)
                step("chevron.left", "Back a beat", -1)
                Button("Play from Here", systemImage: "play.fill") { player.play(track, from: place) }
                step("chevron.right", "Forward a beat", 1)
                step("forward.end.fill", "Forward a bar", 4)
            }
            if guide.beats.isEmpty {
                Text("This song’s beat isn’t clear, so moves go by its BPM.").font(.caption).foregroundStyle(.secondary)
            }
            if track.adjustedMix != nil {
                Button(guide.points == nil ? "Remove Mix Points" : "Use the Points That Were Found") { save(nil) }.buttonStyle(.link)
                    .help("For both mix in and mix out")
            }
        }
        .padding(16)
    }

    private func step(_ symbol: String, _ label: String, _ beats: Int) -> some View {
        Button { save(guide.moving(point, of: points, by: beats, length: track.beatLength, duration: duration)) } label: { Image(systemName: symbol).frame(width: 14) }
            .help(label).accessibilityLabel(label)
    }
}

private extension MixGuide.Point {
    var name: String { self == .mixIn ? "In" : "Out" }
    var title: String { self == .mixIn ? "Mix in" : "Mix out" }
}

private extension Track {
    /// In seconds.
    var beatLength: Double { 60 / (bpm(preferTags: false)?.value ?? 120) }
}

/// To a tenth of a second.
private func exactTime(_ seconds: Double) -> String {
    let tenths = Int((seconds * 10).rounded())
    return "\(time(Double(tenths / 10))).\(tenths % 10)"
}

/// Its own view, so that only this is redrawn as the song plays.
private struct Playhead: View {
    @Environment(Player.self) private var player
    let id: Track.ID
    let duration: Double

    var body: some View {
        if player.track?.id == id {
            GeometryReader { area in
                Capsule().fill(.primary).frame(width: 2)
                    .offset(x: area.size.width * min(1, player.position / duration) - 1)
            }
        }
    }
}

/// Labels that each start where their section does.
private struct Labels<Content: View>: View {
    let starts: [Double]
    let duration: Double
    @ViewBuilder let label: (Int) -> Content

    var body: some View {
        GeometryReader { area in
            ForEach(starts.indices, id: \.self) { i in
                let end = i + 1 < starts.count ? starts[i + 1] : duration
                label(i).frame(width: max(0, area.size.width * (end - starts[i]) / duration - 6), alignment: .leading)
                    .offset(x: area.size.width * starts[i] / duration)
            }
        }
        .frame(height: 16)
        // The sentence above says the same.
        .accessibilityHidden(true)
    }
}

private struct SectionLabel: View {
    let long: String, short: String
    let color: Color
    let help: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text(long).fixedSize()
            Text(short).fixedSize()
            Color.clear
        }
        .font(.callout.weight(.medium)).monospacedDigit().foregroundStyle(color).help(help)
    }
}

private extension Color {
    init(_ key: MusicalKey) { self.init(nsColor: .camelot[key.camelotNumber - 1]) }
}
