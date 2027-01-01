import Foundation

/// Where a song's tempo and key change, and what its waveform looks like.
public struct SongSections: Codable, Equatable, Sendable {
    public struct Tempo: Codable, Equatable, Sendable {
        /// In seconds.
        public var start: Double
        public var bpm: Double
        /// The range it wanders over, as when a band plays without a click.
        public var slowest: Double, fastest: Double
        /// What it begins and ends at, where the tempo drifts and that isn't `bpm`.
        public var first: Double?, last: Double?
        public var wanders: Bool { fastest / slowest > 1.02 }
    }
    public struct Key: Codable, Equatable, Sendable {
        public var start: Double
        public var key: MusicalKey
        public var second: SecondKey?

        public init(start: Double, key: MusicalKey, second: SecondKey? = nil) {
            self.start = start
            self.key = key
            self.second = second
        }
    }

    public var duration: Double
    /// Loudness over time, each from 0 to 255.
    public var waveform: [UInt8]
    /// In order, covering the whole song. Empty if there is no beat or key to be found.
    public var tempos: [Tempo]
    public var keys: [Key]

    /// What the song starts with, where that isn't what all of it has.
    var opening: SongEdge? { edge(tempos.first?.first, tempos.first, keys.first) }
    var ending: SongEdge? { edge(tempos.last?.last, tempos.last, keys.last) }
    private func edge(_ bpm: Double?, _ tempo: Tempo?, _ key: Key?) -> SongEdge? {
        SongEdge(bpm: bpm ?? (tempos.count > 1 ? tempo?.bpm : nil), key: keys.count > 1 ? key?.key : nil, second: keys.count > 1 ? key?.second : nil)
    }

    /// The tempo that most of the song has.
    var main: Tempo? {
        let ends = tempos.dropFirst().map(\.start) + [duration]
        return zip(tempos, ends).max { $0.1 - $0.0.start < $1.1 - $1.0.start }?.0
    }

    /// Counts tempos the way the song's known BPM is: in half or double time, or by the beat where it was mistaken for
    /// a dotted rhythm. A song that keeps its tempo has just that BPM.
    public func counted(like bpm: Double?) -> SongSections {
        guard let bpm, let main = main?.bpm else { return self }
        let ratio = [1, TempoDetector.dotted, 1 / TempoDetector.dotted].first { TempoDetector.isSame(main * $0, bpm) } ?? 1
        let factor = ratio * pow(2, log2(bpm / (main * ratio)).rounded())
        var result = self
        for i in tempos.indices {
            result.tempos[i].bpm = tempos.count == 1 ? bpm : TempoDetector.rounded(tempos[i].bpm * factor)
            result.tempos[i].slowest *= factor
            result.tempos[i].fastest *= factor
            result.tempos[i].first = tempos[i].first.map { TempoDetector.rounded($0 * factor) }
            result.tempos[i].last = tempos[i].last.map { TempoDetector.rounded($0 * factor) }
        }
        if tempos.count == 1 { result.tempos[0].bpm = bpm }
        return result
    }
}

/// The tempo and key at one end of a song that changes them on the way. Nil means that one doesn't change.
public struct SongEdge: Codable, Hashable, Sendable {
    public var bpm: Double?
    public var key: MusicalKey?
    public var second: SecondKey?

    public init?(bpm: Double?, key: MusicalKey?, second: SecondKey? = nil) {
        if bpm == nil, key == nil { return nil }
        self.bpm = bpm
        self.key = key
        self.second = second
    }
}

/// Judges overlapping windows, finds the likeliest path through them, then keeps only the changes that
/// hold up when each section is judged as a whole. The limits were tuned on songs with half of each
/// shifted in pitch and speed; see README.
public enum SectionFinder {
    /// Bump when the algorithm changes so stored results are recomputed.
    public static let version = 2
    /// The whole song has to fit in memory.
    public static let longest = 1800.0
    static let rate = AudioAnalyzer.sampleRate
    /// What is judged at a time, how often, and the shortest section worth telling apart.
    static let window = 16.0, step = 4.0, shortest = 16.0
    /// How much of each end is judged for a tempo of its own, and how much better that has to fit than the song's.
    static let edge = 30.0, drift = 0.1

    public static func find(in url: URL) async throws -> SongSections {
        try find(in: try await AudioDecoder.decodeMono(url: url, sampleRate: rate, maxSeconds: longest))
    }

    /// `samples` must be mono at 22,050 Hz.
    static func find(in samples: [Float]) throws -> SongSections {
        guard samples.count > Int(rate * 5) else { throw AnalysisError.tooShort }
        guard let leveled = AudioAnalyzer.leveled(samples) else {
            return SongSections(duration: Double(samples.count) / rate, waveform: waveform(samples), tempos: [], keys: [])
        }
        return find(in: leveled, notes: try KeyDetector.Notes(leveled, sampleRate: rate))
    }

    /// For samples that are level-matched and whose notes are known.
    static func find(in leveled: [Float], notes: KeyDetector.Notes?) -> SongSections {
        SongSections(duration: Double(leveled.count) / rate, waveform: waveform(leveled),
                     tempos: tempos(TempoDetector.onsetEnvelope(leveled, sampleRate: rate)), keys: keys(notes))
    }

    static func waveform(_ samples: [Float], bars: Int = 300) -> [UInt8] {
        let levels = (0..<bars).map { i in Math.rootMeanSquare(samples[samples.count * i / bars..<samples.count * (i + 1) / bars]) }
        guard let loudest = levels.max(), loudest > 1e-5 else { return levels.map { _ in 0 } }
        return levels.map { UInt8($0 / loudest * 255) }
    }

    /// The cheapest way through the windows, where staying put is free and changing costs `change`.
    /// `near` is how many states away counts as drifting instead, at `drift` each.
    static func path(_ scores: [[Double]], change: Double, near: Int = 0, drift: Double = 0) -> [Int] {
        guard var total = scores.first else { return [] }
        var back: [[Int]] = []
        for row in scores.dropFirst() {
            let best = total.indices.max { total[$0] < total[$1] }!
            var next = total, from = Array(total.indices)
            for state in total.indices {
                if total[best] - change > next[state] { next[state] = total[best] - change; from[state] = best }
                for other in max(0, state - near)...min(total.count - 1, state + near) where other != state {
                    let score = total[other] - drift * Double(abs(other - state))
                    if score > next[state] { next[state] = score; from[state] = other }
                }
                next[state] += row[state]
            }
            back.append(from)
            total = next
        }
        var path = [total.indices.max { total[$0] < total[$1] }!]
        for from in back.reversed() { path.append(from[path.last!]) }
        return path.reversed()
    }

    // MARK: Key

    static func keys(_ notes: KeyDetector.Notes?) -> [SongSections.Key] {
        guard let notes, let whole = notes.scores(0..<notes.count) else { return [] }
        let perSecond = rate / Double(KeyDetector.hop)
        let width = Int(window * perSecond), stride = Int(step * perSecond)
        func key(_ scores: [Double], from start: Double) -> SongSections.Key {
            let result = KeyDetector.result(scores)
            return .init(start: start, key: result.key, second: result.second)
        }
        guard notes.count > width * 2 else { return [key(whole, from: 0)] }
        func fit(_ range: Range<Int>) -> [Double] {
            guard let scores = notes.scores(range) else { return [Double](repeating: 0, count: 24) }
            let best = scores.max()!
            return scores.map { max(-12, $0 - best) }
        }
        let count = (notes.count - width) / stride + 1
        let path = path((0..<count).map { fit($0 * stride..<$0 * stride + width) }, change: 14)
        // Each change happens in the middle of the window that first hears it.
        var bounds = [0] + (1..<count).filter { path[$0] != path[$0 - 1] }.map { $0 * stride + width / 2 - stride / 2 } + [notes.count]
        // Then judge each section as a whole, and drop the least convincing change until all convince.
        while true {
            let fits = zip(bounds, bounds.dropFirst()).map { fit($0..<$1) }
            let keys = fits.map { KeyDetector.result($0).key }
            let proof = (0..<fits.count - 1).map { i -> Double in
                if Double(min(bounds[i + 1] - bounds[i], bounds[i + 2] - bounds[i + 1])) < shortest * perSecond { return 0 }
                // Closely related keys share most of their notes, so they are easily taken for each other.
                return min(-fits[i][keys[i + 1].rawValue], -fits[i + 1][keys[i].rawValue]) - (KeyRelation(from: keys[i], to: keys[i + 1]) == nil ? 0 : 1)
            }
            guard let weakest = proof.indices.min(by: { proof[$0] < proof[$1] }), proof[weakest] < 3.5 else {
                return fits.enumerated().map { key($1, from: $0 == 0 ? 0 : Double(bounds[$0]) / perSecond) }
            }
            bounds.remove(at: weakest + 1)
        }
    }

    // MARK: Tempo

    static func tempos(_ onsets: [Float]) -> [SongSections.Tempo] {
        let perSecond = rate / Double(TempoDetector.hop)
        let width = min(onsets.count, Int(window * perSecond)), stride = Int(step * perSecond)
        let rhythms = Swift.stride(from: 0, through: onsets.count - width, by: stride).map { start -> TempoDetector.Rhythm? in
            let part = Array(onsets[start..<start + width]), mean = Math.mean(part)
            return TempoDetector.Rhythm(part.map { $0 - mean }, fps: perSecond)
        }
        // 1% apart.
        let grid = (0..<135).map { 55 * pow(1.01, Double($0)) }
        let path = path(rhythms.map { rhythm in grid.map { rhythm?.score($0) ?? 0 } }, change: 2.5, near: 2, drift: 0.3)
        guard !path.isEmpty else { return [] }
        var bounds = [0] + (1..<path.count).filter { abs(path[$0] - path[$0 - 1]) > 2 } + [path.count]
        /// Double and half time count as the same tempo.
        func fit(_ rhythm: TempoDetector.Rhythm?, _ bpm: Double) -> Double {
            guard let rhythm else { return 0 }
            return [0.5, 1, 2].flatMap { octave in [0.99, 0.995, 1, 1.005, 1.01].map { rhythm.comb(bpm * octave * $0) } }.max()!
        }
        let exact = path.indices.map { rhythms[$0]?.refine(grid[path[$0]]) ?? 0 }
        // Stretches without a steady beat say nothing about the tempo.
        let clear = path.indices.filter { fit(rhythms[$0], exact[$0]) >= 0.8 }
        /// The tempo over the half minute from or up to one of the windows, if it clearly isn't `usual`.
        func drifted(_ window: Int?, atEnd: Bool, from usual: Double) -> Double? {
            guard let window else { return nil }
            let start = window * stride, length = Int(edge * perSecond)
            let range = atEnd ? max(0, start + width - length)..<start + width : start..<min(onsets.count, start + length)
            let part = Array(onsets[range]), mean = Math.mean(part)
            guard let rhythm = TempoDetector.Rhythm(part.map { $0 - mean }, fps: perSecond),
                  let best = (-60...60).map({ usual * (1 + Double($0) / 1000) }).max(by: { rhythm.comb($0) < rhythm.comb($1) }) else { return nil }
            return abs(best / usual - 1) > 0.01 && rhythm.comb(best) >= 0.8 && rhythm.comb(best) - fit(rhythm, usual) > drift ? best : nil
        }
        while true {
            let sections = zip(bounds, bounds.dropFirst()).map { start, end in clear.filter { (start..<end).contains($0) } }
            let speeds = sections.map { $0.map { exact[$0] }.sorted() }
            func mean(_ i: Int, _ j: Int) -> Double { sections[i].reduce(0) { $0 + fit(rhythms[$1], speeds[j][speeds[j].count / 2]) } / Double(sections[i].count) }
            // The first and last windows also cover the song's ends.
            func length(_ i: Int) -> Double { Double(bounds[i + 1] - bounds[i]) * step + (i == 0 ? window / 2 : 0) + (i == sections.count - 1 ? window / 2 : 0) }
            let proof = (0..<sections.count - 1).map { i -> Double in
                if min(sections[i].count, sections[i + 1].count) < 3 || min(length(i), length(i + 1)) < shortest { return 0 }
                return min(mean(i, i) - mean(i, i + 1), mean(i + 1, i + 1) - mean(i + 1, i))
            }
            guard let weakest = proof.indices.min(by: { proof[$0] < proof[$1] }), proof[weakest] < 0.5 else {
                let middles = speeds.map { $0.isEmpty ? 0 : $0[$0.count / 2] }
                let main = middles[speeds.indices.max { speeds[$0].count < speeds[$1].count }!]
                return speeds.indices.compactMap { i in
                    guard middles[i] > 0 else { return nil }
                    // Count half and double time the way the longest section is counted.
                    let octave = pow(2, log2(main / middles[i]).rounded())
                    return .init(start: i == 0 ? 0 : Double(bounds[i]) * step + window / 2 - step / 2, bpm: TempoDetector.rounded(middles[i] * octave),
                                 slowest: speeds[i][speeds[i].count / 10] * octave, fastest: speeds[i][speeds[i].count * 9 / 10] * octave,
                                 first: i == 0 ? drifted(sections[i].first, atEnd: false, from: middles[i]).map { TempoDetector.rounded($0 * octave) } : nil,
                                 last: i == speeds.count - 1 ? drifted(sections[i].last, atEnd: true, from: middles[i]).map { TempoDetector.rounded($0 * octave) } : nil)
                }
            }
            bounds.remove(at: weakest + 1)
        }
    }
}
