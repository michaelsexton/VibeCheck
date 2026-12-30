import MusicCore
import SwiftUI

/// The strip above the Songs table that narrows it down.
struct FilterBar: View {
    @Environment(LibraryModel.self) private var library

    var body: some View {
        @Bindable var library = library
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                Text("BPM").foregroundStyle(.secondary)
                BPMField(prompt: "from", value: $library.filter.lowestBPM)
                Text("–").foregroundStyle(.secondary)
                BPMField(prompt: "to", value: $library.filter.highestBPM)
            }
            .fixedSize()
            .help("Show only songs in this BPM range")
            FilterButton(title: keyTitle, isOn: library.filter.key != nil, help: "Show only songs in a key, or in keys that mix with it") {
                KeyChoice(key: $library.filter.key, includesMixing: $library.filter.includesMixingKeys)
            }
            FilterButton(title: genreTitle, isOn: !library.filter.genres.isEmpty, help: "Show only songs in any of the genres you choose") {
                GenreChoice(genres: library.genres, chosen: $library.filter.genres)
            }
            FilterButton(title: instrumentTitle, isOn: !library.filter.instruments.isEmpty, help: "Show only songs with or without certain instruments") {
                InstrumentChoice(chosen: $library.filter.instruments)
            }
            FilterButton(title: vibeTitle, isOn: !library.filter.vibe.isEmpty, help: "Show only songs with a certain vibe") {
                VibeChoice(chosen: $library.filter.vibe)
            }
            Spacer(minLength: 0)
            // Always there, so that nothing moves while a number is being typed.
            Button("Clear") { library.filter = SongFilter() }.disabled(library.filter.isEmpty).fixedSize().help("Show all songs")
        }
        .controlSize(.small).padding(.horizontal, 12).padding(.vertical, 7)
    }

    private var keyTitle: String {
        library.filter.key.map { $0.camelot + (library.filter.includesMixingKeys ? " and mixes" : "") } ?? "Key"
    }

    private var genreTitle: String { Self.short(library.filter.genres.sorted().map(GenreName.title)) ?? "Genre" }

    private var instrumentTitle: String {
        let chosen = library.filter.instruments
        return Self.short(Instrument.allCases.compactMap { one in chosen[one].map { $0 ? one.title : "No \(one.name)" } }) ?? "Instruments"
    }

    private var vibeTitle: String {
        let chosen = library.filter.vibe
        return Self.short(VibeScale.allCases.compactMap { scale in chosen[scale].map { $0 ? scale.high : scale.lowChoice } }) ?? "Vibe"
    }

    /// Such as "House +2".
    private static func short(_ names: [String]) -> String? {
        names.first.map { names.count == 1 ? $0 : "\($0) +\(names.count - 1)" }
    }
}

private extension Instrument {
    var title: String { name.prefix(1).uppercased() + name.dropFirst() }
}

/// Opens its choices below it, which stay open while several are made.
private struct FilterButton<Choices: View>: View {
    let title: String
    let isOn: Bool
    let help: String
    @ViewBuilder let choices: () -> Choices
    @State private var isOpen = false

    var body: some View {
        Button { isOpen.toggle() } label: {
            HStack(spacing: 4) {
                Text(title).lineLimit(1).fontWeight(isOn ? .semibold : .regular)
                Image(systemName: "chevron.down").imageScale(.small).foregroundStyle(.secondary)
            }
            .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        }
        .help(help)
        .popover(isPresented: $isOpen, arrowEdge: .bottom) { choices().controlSize(.regular).padding(14) }
    }
}

/// Filters while it's being typed in.
private struct BPMField: View {
    let prompt: String
    @Binding var value: Double?
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(prompt, text: $text).textFieldStyle(.roundedBorder).multilineTextAlignment(.center).frame(width: 48)
            .focused($isFocused)
            .onAppear { text = Self.text(value) }
            .onChange(of: text) { value = Self.number(text) }
            .onChange(of: value) { if value != Self.number(text) { text = Self.text(value) } }
            .onChange(of: isFocused) { if !isFocused { text = Self.text(value) } }
            .accessibilityLabel(prompt == "from" ? "Lowest BPM" : "Highest BPM")
    }

    /// Nothing is this slow, so a lower number is one that isn't finished.
    private static func number(_ text: String) -> Double? {
        Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")).flatMap { $0 >= 30 && $0 < 1000 ? $0 : nil }
    }

    private static func text(_ value: Double?) -> String { value?.formatted(.number.precision(.fractionLength(0...1)).grouping(.never)) ?? "" }
}

private struct KeyChoice: View {
    @Binding var key: MusicalKey?
    @Binding var includesMixing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                ForEach([true, false], id: \.self) { isMinor in
                    GridRow {
                        ForEach(1...12, id: \.self) { number in
                            if let one = Self.keys.first(where: { $0.camelotNumber == number && $0.isMinor == isMinor }) { button(one) }
                        }
                    }
                }
            }
            HStack {
                Toggle("Include keys that mix with it", isOn: $includesMixing).disabled(key == nil)
                Spacer()
                Button("Any Key") { key = nil }.disabled(key == nil)
            }
        }
    }

    private func button(_ one: MusicalKey) -> some View {
        let color = Color(nsColor: .camelot[one.camelotNumber - 1])
        let mixes = includesMixing && key.map { KeyRelation(from: $0, to: one) != nil } == true
        return Button { key = key == one ? nil : one } label: {
            Text(one.camelot).font(.callout.weight(.semibold)).frame(width: 36, height: 26)
                .foregroundStyle(key == one ? AnyShapeStyle(.white) : AnyShapeStyle(color))
                .background(color.opacity(key == one ? 1 : mixes ? 0.3 : 0.08), in: .rect(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(one.name).accessibilityLabel("\(one.camelot), \(one.name)").accessibilityAddTraits(key == one ? .isSelected : [])
    }

    private static let keys = (0..<24).compactMap(MusicalKey.init(rawValue:))
}

private struct GenreChoice: View {
    let genres: [GenreEntry]
    @Binding var chosen: Set<String>
    @State private var search = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Find a genre", text: $search).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(genres.filter { search.isEmpty || $0.name.localizedStandardContains(search) }) { genre in
                        HStack {
                            Toggle(genre.name, isOn: Binding(get: { chosen.contains(genre.id) }, set: { isOn in
                                if isOn { chosen.insert(genre.id) } else { chosen.remove(genre.id) }
                            }))
                            .lineLimit(1)
                            Spacer()
                            Text(genre.songs.count.formatted()).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.trailing, 12)
            }
            .frame(height: 300)
            Button("Any Genre") { chosen = [] }.disabled(chosen.isEmpty)
        }
        .frame(width: 250)
    }
}

private struct InstrumentChoice: View {
    @Binding var chosen: [Instrument: Bool]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, verticalSpacing: 6) {
                ForEach(Instrument.allCases, id: \.self) { one in
                    GridRow {
                        Text(one.title)
                        Picker(one.title, selection: $chosen[one]) {
                            Text("Any").tag(Bool?.none)
                            Text("With").tag(Bool?.some(true))
                            Text("Without").tag(Bool?.some(false))
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                }
            }
            Button("Any Instruments") { chosen = [:] }.disabled(chosen.isEmpty)
        }
    }
}

private extension VibeScale {
    var lowChoice: String { low ?? "Not \(high)" }
}

private struct VibeChoice: View {
    @Binding var chosen: [VibeScale: Bool]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(VibeScale.allCases, id: \.self) { scale in
                Picker("\(scale.lowChoice) or \(scale.high.lowercased())", selection: $chosen[scale]) {
                    Text("Any").tag(Bool?.none)
                    Text(scale.lowChoice).tag(Bool?.some(false))
                    Text(scale.high).tag(Bool?.some(true))
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            Button("Any Vibe") { chosen = [:] }.disabled(chosen.isEmpty)
        }
        .frame(width: 310)
    }
}
