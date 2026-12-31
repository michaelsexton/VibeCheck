import MusicCore
import SwiftUI

/// Drafts a set from one song, to be saved as a vibe.
struct SetSheet: View {
    @Environment(LibraryModel.self) private var library
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    let start: Track
    /// Given a name and the songs.
    let save: (String, [Track.ID]) -> Void

    @AppStorage("setMinutes") private var minutes = 60
    @AppStorage("setShape") private var shapeName = SetDraft.Shape.build.rawValue
    @State private var name = ""
    @State private var draft: SetDraft?
    /// Songs shown before the user asked for others.
    @State private var skipped: Set<Track.ID> = []
    @State private var isWorking = true

    private struct Request: Equatable { let minutes: Int, shape: String, skipped: Set<Track.ID> }
    private var shape: SetDraft.Shape { SetDraft.Shape(rawValue: shapeName) ?? .build }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Set from “\(start.title)”").font(.title2.bold()).lineLimit(1)
            HStack(spacing: 16) {
                Picker("Length", selection: $minutes) {
                    ForEach([30, 45, 60, 90, 120, 180], id: \.self) { Text(Self.length(Double($0) * 60)).tag($0) }
                }
                .fixedSize()
                Picker("Shape", selection: $shapeName) {
                    ForEach(SetDraft.Shape.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
                }
                .fixedSize().help("How intense the set is from start to end")
                Spacer()
                if isWorking { ProgressView().controlSize(.small) }
                Button("Try Other Songs", systemImage: "shuffle") { skipped.formUnion(draft?.steps.map(\.id) ?? []) }
                    .disabled(isWorking || draft?.steps.isEmpty != false)
            }
            if let draft {
                IntensityChart(draft: draft, shape: shape, seconds: Double(minutes) * 60, vibes: library.vibes).frame(height: 56)
                Text(summary(draft)).foregroundStyle(.secondary)
                List {
                    row(draft.start, nil)
                    ForEach(Array(draft.steps.enumerated()), id: \.element.id) { i, step in row(step.track, step, after: draft.songs[i]) }
                }
                .opacity(isWorking ? 0.5 : 1)
            } else {
                Spacer()
                if !isWorking { Text("This song needs a BPM and key first. Vibe check it on its page.").foregroundStyle(.secondary).frame(maxWidth: .infinity) }
                Spacer()
            }
            HStack {
                TextField("Name", text: $name, prompt: Text("Name")).textFieldStyle(.roundedBorder).labelsHidden().frame(width: 260)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save as Vibe") {
                    guard let draft else { return }
                    let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    save(typed.isEmpty ? defaultName : typed, draft.songs.map(\.id))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction).disabled(isWorking || draft?.steps.isEmpty != false)
                .help("Saves the songs as a vibe in the sidebar, where you can reorder, swap and export them")
            }
        }
        .padding(20).frame(width: 820, height: 640)
        .onAppear { name = defaultName }
        .task(id: Request(minutes: minutes, shape: shapeName, skipped: skipped)) {
            isWorking = true
            let made = await library.draftSet(from: start, seconds: Double(minutes) * 60, shape: shape, skipping: skipped)
            guard !Task.isCancelled else { return }
            (draft, isWorking) = (made, false)
        }
    }

    private var defaultName: String { "Set from \(start.title)" }

    private func summary(_ draft: SetDraft) -> String {
        let count = "\(draft.songs.count) songs, \(Self.length(draft.duration))"
        return draft.isComplete ? count + ". Each starts within ±6% of the tempo the last one ends at, in a key that mixes."
            : count + ". Nothing else in your library mixes on from here."
    }

    private static func length(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }

    private func row(_ track: Track, _ step: VibeMix.Step?, after before: Track? = nil) -> some View {
        HStack(spacing: 12) {
            SongRow(track: track, preferTags: library.preferTags, playing: player.track?.id == track.id && player.isPlaying,
                    note: step?.match.relation.label ?? "Your song", vibe: before.flatMap { library.vibes.comparison(of: track.id, with: $0.id) },
                    genre: step?.genre, tempo: step?.match.tempoLabel, play: { player.toggle(track, in: draft?.songs ?? [track]) })
            TransitionButton(from: before, to: track, preferTags: library.preferTags, player: player)
        }
    }
}

extension SetDraft.Shape {
    var title: String {
        switch self {
        case .steady: "Steady"
        case .build: "Build to intense"
        case .windDown: "Wind down to calm"
        case .peak: "Build, then ease off"
        }
    }
}

/// Each song's intensity as a bar as wide as the song is long, with the shape asked for as a line.
private struct IntensityChart: View {
    let draft: SetDraft
    let shape: SetDraft.Shape
    let seconds: Double
    let vibes: VibeIndex

    var body: some View {
        Canvas { context, size in
            let total = max(draft.duration, 1)
            var x = 0.0
            for song in draft.songs {
                let width = song.duration / total * size.width
                if let place = vibes.place(of: song.id, on: .intense) {
                    let height = max(2, place * size.height)
                    context.fill(Path(roundedRect: CGRect(x: x + 1, y: size.height - height, width: max(1, width - 2), height: height), cornerRadius: 2),
                                 with: .color(.accentColor.opacity(0.55)))
                }
                x += width
            }
            let start = vibes.place(of: draft.start.id, on: .intense) ?? 0.5
            var line = Path()
            for i in 0...60 {
                let along = Double(i) / 60
                let point = CGPoint(x: along * size.width, y: size.height * (1 - shape.intensity(at: min(1, along * total / seconds), from: start)))
                if i == 0 { line.move(to: point) } else { line.addLine(to: point) }
            }
            context.stroke(line, with: .color(.primary.opacity(0.6)), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
        }
        .help("How intense each song is, and the shape you asked for as a dashed line")
        .accessibilityLabel("Intensity of each song")
    }
}
