import Foundation

public enum AnalysisError: LocalizedError {
    case noAudio, tooShort, silent, decodeFailed(String)
    public var errorDescription: String? {
        switch self {
        case .noAudio: "No audio track found"
        case .tooShort: "Too short to analyze"
        case .silent: "Nothing but silence"
        case .decodeFailed(let why): "Could not decode: \(why)"
        }
    }
}
