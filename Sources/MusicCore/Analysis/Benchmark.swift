import Foundation

/// Measures detection accuracy on mixes whose key and tempo are known.
public enum Benchmark {
    struct Mix: Decodable { let name: String; let bpm: Double; let key: String; let paths: [String] }

    public static func run(manifest: URL) async throws {
        let mixes = try JSONDecoder().decode([Mix].self, from: Data(contentsOf: manifest))
        var tally: [String: [Int]] = ["tune": [0, 0, 0, 0, 0, 0], "held-out": [0, 0, 0, 0, 0, 0]]
        for (index, mix) in mixes.enumerated() {
            guard let truth = MusicalKey(parsing: mix.key) else { continue }
            var samples = [Float](repeating: 0, count: Int(AudioAnalyzer.sampleRate * 60))
            for path in mix.paths {
                let loop = try await AudioDecoder.decodeMono(url: URL(fileURLWithPath: path),
                                                            sampleRate: AudioAnalyzer.sampleRate, maxSeconds: 60)
                // Tile on the musical length, not the decoded length, so layers stay in time.
                let beat = AudioAnalyzer.sampleRate * 60 / mix.bpm
                let period = (Double(loop.count) / beat).rounded() * beat
                guard period > 0 else { continue }
                var start = 0.0
                while Int(start) < samples.count {
                    for i in 0..<min(loop.count, Int(period), samples.count - Int(start)) {
                        samples[Int(start) + i] += loop[i]
                    }
                    start += period
                }
            }
            let result = try AudioAnalyzer.analyze(samples: samples)
            let bpm = result.bpm ?? 0
            let exact = abs(bpm / mix.bpm - 1) < 0.01
            let octave = exact || abs(bpm / mix.bpm - 2) < 0.02 || abs(bpm / mix.bpm - 0.5) < 0.005
            let keyOK = result.key == truth
            let near = keyOK || result.key.map { isCompatible($0, truth) } ?? false
            let set = index % 2 == 0 ? "tune" : "held-out"
            for (slot, hit) in [true, exact, octave, keyOK, near].enumerated() where hit { tally[set]![slot] += 1 }
            if !(exact && keyOK) {
                print("\(set) \(mix.name): BPM \(mix.bpm) → \(bpm), key \(truth.name) → \(result.key?.name ?? "–") (\(String(format: "%.2f", result.keyConfidence)))")
            }
        }
        for (set, t) in tally.sorted(by: { $0.key > $1.key }) where t[0] > 0 {
            func pct(_ n: Int) -> String { "\(n)/\(t[0]) (\(100 * n / t[0])%)" }
            print("\(set): BPM exact \(pct(t[1])), incl. half/double \(pct(t[2])); key exact \(pct(t[3])), incl. mix-compatible \(pct(t[4]))")
        }
    }

    private static func isCompatible(_ a: MusicalKey, _ b: MusicalKey) -> Bool {
        if a.camelotNumber == b.camelotNumber { return true }
        let distance = abs(a.camelotNumber - b.camelotNumber)
        return a.isMinor == b.isMinor && min(distance, 12 - distance) == 1
    }
}
