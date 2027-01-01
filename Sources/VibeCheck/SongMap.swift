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
    @State private var points: MixPoints?

    var body: some View {
        let sections = found?.counted(like: track.bpm(preferTags: preferTags)?.value)
        VStack(alignment: .leading, spacing: 8) {
            Text([vibe, sections.map(summary) ?? failure ?? "Listening for changes…", points.map { "Mix in from \(time($0.mixIn)) and out from \(time($0.mixOut))." }, instruments].compactMap { $0 }.joined(separator: " "))
                .foregroundStyle(.secondary).textSelection(.enabled)
                .help("The vibe is compared with the rest of your library. Instruments are recognized from the sound: synths and samples can pass for real ones, and quiet ones can be missed.")
            if failure == nil { graph(sections) }
        }
        .task(id: "\(track.id) \(track.modified) \(track.correctedBPM ?? 0)") {
            points = nil
            let new = await library.mixPoints(of: track)
            if !Task.isCancelled { points = new }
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

    private func graph(_ sections: SongSections?) -> some View {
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
            .frame(height: 64)
            .overlay {
                if let points, sections != nil { MixMarks(points: points, duration: duration) }
            }
            .overlay { Playhead(id: track.id, duration: duration) }
            Labels(starts: shown.map(\.start), duration: duration) { i in
                let key = shown[i].key
                SectionLabel(long: "\(key.camelot) \(key.name)", short: key.camelot, color: Color(key), help: "\(key.camelot), \(key.name), from \(time(shown[i].start))")
            }
        }
        // The sentence above says the same.
        .accessibilityHidden(true)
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

/// Flags on the waveform where to mix the song in and out.
private struct MixMarks: View {
    let points: MixPoints
    let duration: Double

    var body: some View {
        GeometryReader { area in
            let start = area.size.width * points.mixIn / duration, end = area.size.width * points.mixOut / duration
            mark("In", "Mix in from \(time(points.mixIn)), where its beat starts").offset(x: start)
            mark("Out", "Mix out from \(time(points.mixOut)), where the sound changes with time left for a mix").offset(x: end)
        }
    }

    private func mark(_ name: String, _ help: String) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Rectangle().fill(.primary).frame(width: 1.5)
            Text(name).font(.caption2.weight(.semibold)).foregroundStyle(.background).padding(.horizontal, 4).padding(.vertical, 1)
                .background(.primary, in: UnevenRoundedRectangle(bottomTrailingRadius: 3, topTrailingRadius: 3))
        }
        .fixedSize(horizontal: true, vertical: false).help(help)
    }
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
