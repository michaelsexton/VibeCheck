import MusicCore
import SwiftUI

/// Drafts a set through one or more songs, to be saved as a vibe.
struct SetSheet: View {
    @Environment(LibraryModel.self) private var library
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    let seeds: [Track]
    /// Given a name and the songs.
    let save: (String, [Track.ID]) -> Void

    @AppStorage("setMinutes") private var minutes = 60
    @AppStorage("setShape") private var shapeName = "build"
    /// The shape the user drew last, as numbers from 0 to 1.
    @AppStorage("setDrawnShape") private var drawn = ""
    @AppStorage("setPlacement") private var placementName = SetDraft.Placement.best.rawValue
    @State private var name = ""
    @State private var draft: SetDraft?
    /// Songs shown before the user asked for others.
    @State private var skipped: Set<Track.ID> = []
    /// Intros shown before the user asked for others, for this draft.
    @State private var skippedIntros: Set<Track.ID> = []
    @State private var isWorking = true

    private struct Request: Equatable { let minutes: Int, shape: SetDraft.Shape, placement: String, skipped: Set<Track.ID> }
    private var shape: SetDraft.Shape {
        if shapeName == "drawn", let points = Self.points(drawn) { return .drawn(points) }
        return SetDraft.Shape.presets.first { $0.name == shapeName } ?? .build
    }
    private var placement: SetDraft.Placement { SetDraft.Placement(rawValue: placementName) ?? .best }
    private var request: Request { Request(minutes: minutes, shape: shape, placement: placementName, skipped: skipped) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(seeds.count == 1 ? "Set from “\(seeds[0].title)”" : "Set through \(seeds.count) songs").font(.title2.bold()).lineLimit(1)
                .help(seeds.map(\.title).formatted(.list(type: .and)))
            HStack(spacing: 16) {
                Picker("Length", selection: $minutes) {
                    ForEach([30, 45, 60, 90, 120, 180], id: \.self) { Text(Self.length(Double($0) * 60)).tag($0) }
                }
                .fixedSize()
                Picker("Shape", selection: Binding(get: { shape.name }, set: choose)) {
                    ForEach(SetDraft.Shape.presets, id: \.self) { Text($0.title).tag($0.name) }
                    Divider()
                    Text("Draw your own").tag("drawn")
                }
                .fixedSize().help("How intense the set is from start to end")
                Picker(seeds.count == 1 ? "Your song" : "Your songs", selection: $placementName) {
                    ForEach(SetDraft.Placement.allCases, id: \.self) { Text($0.title(seeds.count)).tag($0.rawValue) }
                }
                .fixedSize().help("Where it fits best goes by how intense each song is, and opens with one that has a good intro")
                Spacer()
                if isWorking { ProgressView().controlSize(.small) }
                Button("Try Other Songs", systemImage: "shuffle") { skipped.formUnion(draft?.songs.map(\.id).filter { id in !seeds.contains { $0.id == id } } ?? []) }
                    .disabled(isWorking || draft?.steps.isEmpty != false)
            }
            if let draft {
                IntensityChart(draft: draft, shape: shape, seconds: Double(minutes) * 60, vibes: library.vibes, draw: draw).frame(height: 100)
                Text(summary(draft)).foregroundStyle(.secondary)
                List {
                    ForEach(Array(draft.songs.enumerated()), id: \.element.id) { i, song in
                        row(song, i > 0 ? draft.steps.first { $0.id == song.id } : nil, after: i > 0 ? draft.songs[i - 1] : nil)
                    }
                }
                .opacity(isWorking ? 0.5 : 1)
            } else {
                Spacer()
                if !isWorking { Text(seeds.count == 1 ? "This song needs a BPM and key first. Vibe check it on its page." : "These songs need a BPM and key first. Vibe check them on their pages.").foregroundStyle(.secondary).frame(maxWidth: .infinity) }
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
        .padding(20).frame(width: 900, height: 660)
        .onAppear { name = defaultName }
        .task(id: request) {
            isWorking = true
            let made = await library.draftSet(through: seeds, seconds: Double(minutes) * 60, shape: shape, placement: placement, skipping: skipped)
            guard !Task.isCancelled else { return }
            (draft, skippedIntros, isWorking) = (made, [], false)
        }
    }

    private var defaultName: String { "Set from \(seeds[0].title)" + (seeds.count > 1 ? " and \(seeds.count - 1) more" : "") }

    /// Nil if none was drawn yet.
    private static func points(_ text: String) -> [Double]? {
        let points = text.split(separator: " ").compactMap { Double($0) }
        return points.count == IntensityChart.points && points.allSatisfy((0...1).contains) ? points : nil
    }

    private func draw(_ points: [Double]) {
        drawn = points.map { String(($0 * 1000).rounded() / 1000) }.joined(separator: " ")
        shapeName = "drawn"
    }

    private func choose(_ name: String) {
        // The first one starts out like the shape that was shown, to be drawn over.
        if name == "drawn", Self.points(drawn) == nil { draw(IntensityChart.line(shape, from: draft?.base ?? 0.2)) } else { shapeName = name }
    }

    private func swapIntro() {
        guard let draft, let intro = draft.songs.first else { return }
        let asked = request, shown = skippedIntros.union([intro.id])
        isWorking = true
        Task {
            let swapped = await library.swapIntro(of: draft, shape: shape, skipping: shown)
            // Another set may have been asked for meanwhile, which is then being made.
            guard asked == request else { return }
            isWorking = false
            guard let swapped else { return }
            (self.draft, skippedIntros) = (swapped.draft, swapped.startedOver ? [intro.id] : shown)
        }
    }

    private func summary(_ draft: SetDraft) -> String {
        let count = "\(draft.songs.count) songs, \(Self.length(draft.duration))"
            + (seeds.count == 1 && draft.hasIntro ? ". Yours comes in after \(Self.length(draft.seconds(before: seeds[0])))" : "")
        if !draft.stranded.isEmpty {
            return count + ". Nothing in your library leads to \(draft.stranded.map { "“\($0.title)”" }.formatted(.list(type: .and))), so the song before won’t mix into it. A longer set may help."
        }
        return draft.isComplete ? count + ". Each starts within ±6% of the tempo the last one ends at, in a key that mixes."
            : count + ". Nothing else in your library mixes on from here."
    }

    private static func length(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }

    private func row(_ track: Track, _ step: VibeMix.Step?, after before: Track? = nil) -> some View {
        HStack(spacing: 12) {
            SongRow(track: track, preferTags: library.preferTags, playing: player.track?.id == track.id && player.isPlaying,
                    note: note(track, step), vibe: before.flatMap { library.vibes.comparison(of: track.id, with: $0.id) },
                    genre: step?.genre, tempo: step?.match.tempoLabel, mix: before.map { SongMix(from: $0.id, to: track.id) }, play: { player.toggle(track, in: draft?.songs ?? [track]) })
            if before == nil, draft?.hasIntro == true {
                Button("Swap Intro", systemImage: "arrow.triangle.2.circlepath", action: swapIntro)
                    .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(isWorking).help("Open with another song")
            }
            TransitionButton(from: before, to: track, preferTags: library.preferTags, player: player)
        }
    }

    private func note(_ track: Track, _ step: VibeMix.Step?) -> String {
        if seeds.contains(where: { $0.id == track.id }) { return "Your song" }
        if let step { return step.match.relation.label }
        guard let intro = track.intro, intro.isBeatless else { return "Intro" }
        return intro.beat.map { "Intro, beat at about \(Duration.seconds($0).formatted(.time(pattern: .minuteSecond)))" } ?? "Intro without a beat"
    }
}

extension SetDraft.Placement {
    func title(_ songs: Int) -> String {
        switch self {
        case .best: songs == 1 ? "Where it fits best" : "Where they fit best"
        case .first: songs == 1 ? "First" : "In the order listed"
        }
    }
}

extension SetDraft.Shape {
    /// What it's saved as.
    var name: String {
        switch self {
        case .steady: "steady"
        case .build: "build"
        case .windDown: "windDown"
        case .peak: "peak"
        case .drawn: "drawn"
        }
    }
    var title: String {
        switch self {
        case .steady: "Steady"
        case .build: "Build to intense"
        case .windDown: "Wind down to calm"
        case .peak: "Build, then ease off"
        case .drawn: "Your own"
        }
    }
}

/// Each song's intensity as a bar as wide as the song is long, with the shape asked for as a line that can be drawn over.
private struct IntensityChart: View {
    let draft: SetDraft
    let shape: SetDraft.Shape
    let seconds: Double
    let vibes: VibeIndex
    /// Given the new shape once the user lets go.
    let draw: ([Double]) -> Void
    /// What is being drawn, and the point it was last at.
    @State private var drawing: (points: [Double], last: Int)?

    static let points = 13
    static func line(_ shape: SetDraft.Shape, from base: Double) -> [Double] {
        (0..<points).map { min(1, max(0, shape.intensity(at: Double($0) / Double(points - 1), from: base))) }
    }

    var body: some View {
        // The shape takes up the length asked for, and the songs as much as they fill of that.
        let total = max(draft.duration, seconds)
        let shown = drawing.map { SetDraft.Shape.drawn($0.points) } ?? shape
        GeometryReader { space in
            Canvas { context, size in
                var x = 0.0
                for song in draft.songs {
                    let width = song.duration / total * size.width
                    if let place = vibes.place(of: song.id, on: .intense) {
                        let height = max(2, place * size.height), isSeed = draft.seeds.contains { $0.id == song.id }
                        context.fill(Path(roundedRect: CGRect(x: x + 1, y: size.height - height, width: max(1, width - 2), height: height), cornerRadius: 2),
                                     with: .color(.accentColor.opacity(isSeed ? 1 : 0.5)))
                    }
                    x += width
                }
                func point(_ place: Double) -> CGPoint {
                    CGPoint(x: place * seconds / total * size.width, y: size.height * (1 - shown.intensity(at: place, from: draft.base)))
                }
                var line = Path()
                line.addLines((0...120).map { point(Double($0) / 120) })
                context.stroke(line, with: .color(.primary.opacity(0.6)), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                if case .drawn = shown {
                    for i in 0..<Self.points {
                        let center = point(Double(i) / Double(Self.points - 1))
                        context.fill(Path(ellipseIn: CGRect(x: center.x - 3.5, y: center.y - 3.5, width: 7, height: 7)), with: .color(.primary))
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let place = min(1, max(0, drag.location.x / space.size.width * total / seconds)), height = min(1, max(0, 1 - drag.location.y / space.size.height))
                let at = Int((place * Double(Self.points - 1)).rounded())
                var points = drawing?.points ?? Self.line(shape, from: draft.base)
                // A quick drag passes over some.
                let last = drawing?.last ?? at, from = points[last]
                for i in min(last, at)...max(last, at) where i != last || at == last {
                    points[i] = from + (height - from) * (at == last ? 1 : Double(abs(i - last)) / Double(abs(at - last)))
                }
                drawing = (points, at)
            }.onEnded { _ in
                if let drawing { draw(drawing.points) }
                drawing = nil
            })
        }
        .help("How intense each song is, and the shape you asked for as a dashed line. Yours are the darkest. Drag across it to draw your own shape.")
        .accessibilityLabel("Intensity of each song")
    }
}
