import Accelerate

/// A small convolutional network that hears the key. `hear` looks at one moment, and what it returns can be
/// averaged over any stretch of a recording before `scores` turns it into keys. Each key gets its score
/// from the same weights, counted from its own tonic.
struct KeyNetwork: Sendable {
    /// Thirds of a semitone from A1 to C7.
    static let bands = 192, lowestPitch = 33
    private static let pitches = 64, channels = 16, registers = 4, patterns = 48
    /// How many numbers describe a moment.
    static let heard = channels * pitches

    static let all: [KeyNetwork] = {
        let half = Data(base64Encoded: weights)!
        var numbers = [Float](repeating: 0, count: half.count / 2)
        half.withUnsafeBytes { from in
            numbers.withUnsafeMutableBytes { to in
                let count = vImagePixelCount(half.count / 2)
                var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: from.baseAddress!), height: 1, width: count, rowBytes: half.count)
                var target = vImage_Buffer(data: to.baseAddress!, height: 1, width: count, rowBytes: half.count * 2)
                vImageConvert_Planar16FtoPlanarF(&source, &target, 0)
            }
        }
        var rest = numbers[...]
        var networks: [KeyNetwork] = []
        while !rest.isEmpty { networks.append(KeyNetwork(&rest)) }
        return networks
    }()

    /// Three layers of filters and what is added to each result. A filter covers every channel and a few
    /// neighboring bands: 5 bands by 3 moments, then the 3 bands of a semitone, then 13 semitones.
    private let notes, notesBias, semitones, semitonesBias, chords, chordsBias: [Float]
    /// How much each pitch counts toward its note in each register, by register, channel and pitch.
    private let register: [Float]
    /// Patterns over the 12 notes counted from the tonic, then how much each speaks for major and minor.
    private let pattern, patternBias, mode, modeBias: [Float]

    private init(_ numbers: inout ArraySlice<Float>) {
        func take(_ count: Int) -> [Float] {
            defer { numbers.removeFirst(count) }
            return Array(numbers.prefix(count))
        }
        let c = Self.channels
        (notes, notesBias) = (take(c * 5 * 3), take(c))
        (semitones, semitonesBias) = (take(c * c * 3), take(c))
        (chords, chordsBias) = (take(c * c * 13), take(c))
        register = take(Self.registers * Self.heard)
        (pattern, patternBias) = (take(Self.patterns * c * Self.registers * 12), take(Self.patterns))
        (mode, modeBias) = (take(2 * Self.patterns), take(2))
    }

    /// `around` is the moment before, the moment itself and the one after.
    func hear(_ around: [[Float]]) -> [Float] {
        let c = Self.channels, padded = around.map { [0, 0] + $0 + [0, 0] }
        // Each row of `input` is what one weight of a filter sees at every place.
        var input: [Float] = []
        input.reserveCapacity(15 * Self.bands)
        for band in 0..<5 { for moment in 0..<3 { input += padded[moment][band..<band + Self.bands] } }
        let fine = Self.layer(notes, notesBias, input, width: Self.bands)

        input = [Float](repeating: 0, count: c * 3 * Self.pitches)
        for channel in 0..<c { for third in 0..<3 { for pitch in 0..<Self.pitches {
            input[(channel * 3 + third) * Self.pitches + pitch] = fine[channel * Self.bands + pitch * 3 + third]
        } } }
        let coarse = Self.layer(semitones, semitonesBias, input, width: Self.pitches)

        input.removeAll(keepingCapacity: true)
        let edge = [Float](repeating: 0, count: 6)
        for channel in 0..<c {
            let row = edge + coarse[channel * Self.pitches..<(channel + 1) * Self.pitches] + edge
            for step in 0..<13 { input += row[step..<step + Self.pitches] }
        }
        return Self.layer(chords, chordsBias, input, width: Self.pitches)
    }

    private static func layer(_ filters: [Float], _ bias: [Float], _ input: [Float], width: Int) -> [Float] {
        var output = [Float](repeating: 0, count: bias.count * width)
        vDSP_mmul(filters, 1, input, 1, &output, 1, vDSP_Length(bias.count), vDSP_Length(width), vDSP_Length(input.count / width))
        for (channel, bias) in bias.enumerated() { for i in channel * width..<(channel + 1) * width { output[i] = max(0, output[i] + bias) } }
        return output
    }

    /// The logarithm of each key's probability, from the average of what was heard.
    func scores(_ heard: ArraySlice<Float>) -> [Double] {
        // Fold the octaves of each register together.
        var folded = [Float](repeating: 0, count: Self.registers * Self.channels * 12)
        for row in 0..<Self.registers * Self.channels { for pitch in 0..<Self.pitches {
            folded[row * 12 + (pitch + Self.lowestPitch) % 12] += register[row * Self.pitches + pitch]
                * heard[heard.startIndex + row % Self.channels * Self.pitches + pitch]
        } }
        // One column for each tonic, with the notes counted from it.
        var input = [Float](repeating: 0, count: folded.count * 12)
        for row in 0..<Self.registers * Self.channels { for degree in 0..<12 { for tonic in 0..<12 {
            input[(row * 12 + degree) * 12 + tonic] = folded[row * 12 + (tonic + degree) % 12]
        } } }
        let found = Self.layer(pattern, patternBias, input, width: 12)
        var scores = [Double](repeating: 0, count: 24)
        for isMinor in 0..<2 { for tonic in 0..<12 {
            scores[isMinor * 12 + tonic] = Double((0..<Self.patterns).reduce(modeBias[isMinor]) {
                $0 + mode[isMinor * Self.patterns + $1] * found[$1 * 12 + tonic]
            })
        } }
        let best = scores.max()!, total = log(scores.reduce(0) { $0 + exp($1 - best) }) + best
        return scores.map { $0 - total }
    }
}
