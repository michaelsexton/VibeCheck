import Foundation

// What MusicCore needs from the system it runs on. `Platform.swift` picks who provides each of these when building, so
// calls go straight to the provider and cost nothing extra.

/// Arithmetic on many numbers at once.
protocol VectorMath {
    static func mean(_ values: [Float]) -> Float
    static func mean(_ values: [Double]) -> Double
    static func rootMeanSquare(_ values: ArraySlice<Float>) -> Float
    static func rootMeanSquare(_ values: [Double]) -> Double
    static func maximum(_ values: ArraySlice<Float>) -> Float
    static func dot(_ a: [Float], _ b: [Float]) -> Float

    static func add(_ a: [Float], _ b: [Float]) -> [Float]
    static func add(_ values: [Float], to total: inout [Float])
    static func add(_ offset: Double, _ values: [Double]) -> [Double]
    /// `a - b`.
    static func subtract(_ a: ArraySlice<Float>, _ b: ArraySlice<Float>) -> [Float]
    static func multiply(_ factor: Float, _ values: [Float]) -> [Float]
    static func divide(_ values: [Float], _ divisor: Float) -> [Float]

    /// The sum of each run of `length` neighbors.
    static func slidingSum(_ values: [Float], length: Int) -> [Float]
    /// The sum of the rows of a matrix, `width` numbers each.
    static func sumOfRows(_ matrix: [Float], width: Int) -> [Float]
    /// The matrix product of `a` and `b`, all stored row by row. `shared` is the width of `a` and the height of `b`.
    static func product(_ a: [Float], _ b: [Float], rows: Int, columns: Int, shared: Int) -> [Float]

    static func doubles(_ values: [Float]) -> [Double]
    /// Reads half-precision numbers in the machine's byte order.
    static func floats(halves: Data) -> [Float]
}

/// A real-input Fourier transform that owns its buffers. Not thread-safe; create one per analysis.
protocol FourierTransform: AnyObject {
    /// `size` must be a power of two.
    init(size: Int)
    /// Hann-windowed magnitude spectrum of `size` samples from `offset`, into `size / 2` bins. These are twice the
    /// textbook values, which the detectors' thresholds count on.
    func magnitudes(of samples: [Float], at offset: Int, into output: inout [Float])
    /// Linear autocorrelation for lags `0..<size / 2`, on any scale. `signal` must fit in half the size.
    func autocorrelation(of signal: [Float]) -> [Float]
}

/// Turns audio files into samples. The decoding functions stop early when their task is cancelled.
protocol AudioDecoding {
    /// Decodes up to `maxSeconds` from the middle of the file to mono floats.
    /// The middle avoids sparse intros and fade-outs.
    static func decodeMono(url: URL, sampleRate: Double, maxSeconds: Double) async throws -> [Float]
    /// Decodes `count` mono excerpts spread through the file, or the whole file if it's shorter than one.
    /// `margin` is how much of it to leave out at either end, from 0 to 0.5. Mono is the average of the channels.
    static func decodeExcerpts(url: URL, sampleRate: Double, count: Int, seconds: Double, margin: Double) async throws -> [[Float]]
    /// Decodes the first or last `seconds` to mono, with where they start in the file.
    static func decodeEdge(url: URL, sampleRate: Double, seconds: Double, atEnd: Bool) async throws -> (start: Double, samples: [Float])
    /// Decodes up to `seconds` from a place in the file to mono.
    static func decodePart(url: URL, sampleRate: Double, from start: Double, seconds: Double) async throws -> [Float]
    /// How long the file says it is, and how much of it can be decoded from the start, in seconds.
    static func playableSeconds(in url: URL) throws -> (declared: Double, playable: Double)
    /// Whether an error from the system's decoder means that the file is probably damaged.
    static func meansDamage(_ error: any Error) -> Bool
}

extension AudioDecoding {
    static func decodeExcerpts(url: URL, sampleRate: Double, count: Int, seconds: Double) async throws -> [[Float]] {
        try await decodeExcerpts(url: url, sampleRate: sampleRate, count: count, seconds: seconds, margin: 0.08)
    }

    /// Where excerpt `i` of `count` starts, in seconds.
    static func excerptStart(_ i: Int, of count: Int, seconds: Double, margin: Double, duration: Double) -> Double {
        (duration - seconds) * (margin + (1 - 2 * margin) * Double(i) / Double(max(1, count - 1)))
    }
}

/// Plays one song into another.
protocol TransitionMixing {
    /// Writes it to a file, as it would sound.
    @MainActor static func write(_ transition: Transition, to url: URL) async throws
}

/// Reads what an audio file says about itself. FLAC tags are read by `FLACComments` instead.
protocol TagSource {
    init(_ url: URL)
    /// In seconds; 0 if it can't be told.
    func duration() async -> Double
    func tags() async -> Tags
    func artwork() async -> Data?
    /// Nil if it can't be told. Not needed for MP3 and FLAC, which `FileInspector` reads itself.
    func format() async -> AudioFormat?
}

/// A trained model that takes a stretch of audio and gives back a list of numbers.
protocol SoundModel: Sendable {
    /// What the file of a model with this name is called.
    static func fileName(_ name: String) -> String
    /// `samples` is how much audio it takes.
    init(_ name: String, in folder: URL, samples: Int, output: String, runsOn: ModelProcessor) throws
    /// Can be called again before it returns. Missing audio is left silent.
    func predict(_ audio: [Float]) async throws -> [Float]
    /// The same, keeping the calling thread busy.
    func predictNow(_ audio: [Float]) throws -> [Float]
}

/// Where a model runs best, if the machine has it.
enum ModelProcessor { case neuralEngine, gpu }

/// Tells instruments apart by ear.
protocol InstrumentClassifying {
    /// How sure it is of each instrument, from 0 to 1, for each moment of the whole file.
    static func moments(in url: URL) async throws -> [[Instrument: Double]]
    /// What is heard in each part of some sound, one channel of it, as long as `seconds`.
    static func moments(in samples: [Float], sampleRate: Double, seconds: Double) throws -> [IntroFinder.Moment]
    /// How sure it must be, which differs from one classifier to another.
    static func threshold(for instrument: Instrument) -> Double
}

/// Keeps secrets where other apps can't read them.
protocol SecretStoring {
    /// Nil if nothing was saved for this service.
    static func load(_ service: String) throws -> Data?
    static func save(_ data: Data, for service: String) throws
}

/// Answers web requests from this computer only.
protocol LoopbackListening: Sendable {
    /// Starts listening. `answer` turns the start of each request into a response and, for the one that was waited for, its
    /// values, which are passed on in `callbacks`. That fails if listening does.
    init(port: UInt16, onReady: @escaping @Sendable () -> Void,
         answer: @escaping @Sendable (Data?) -> (response: Data, callback: [String: String]?)) throws
    var callbacks: AsyncThrowingStream<[String: String], any Error> { get }
    func stop()
}

protocol Hashing {
    static func md5(_ data: Data) -> Data
    static func sha256(_ data: Data) -> Data
}

/// A value that only one thread at a time can use.
protocol Locking: Sendable {
    associatedtype State: Sendable
    init(initialState: State)
    func withLock<R: Sendable>(_ body: @Sendable (inout State) throws -> R) rethrows -> R
}

protocol Zipping {
    /// Writes a zip of what's in a folder, without compressing it. Links in the folder become the files they lead to.
    static func zip(contentsOf folder: URL, to url: URL) throws
}

protocol DriveFinding {
    /// The name of the drive that a file should be on, if that drive isn't connected.
    static func missingDrive(for url: URL) -> String?
}
