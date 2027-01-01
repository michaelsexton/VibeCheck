import Foundation

/// The next most likely key of a song.
public struct SecondKey: Hashable, Sendable, Codable {
    public let key: MusicalKey
    /// How likely it is to be this one, if it's either this or the first: up to a half.
    public let chance: Double
}

/// A major or minor key. `rawValue` 0–11 are C…B major, 12–23 are C…B minor.
public struct MusicalKey: RawRepresentable, Hashable, Sendable, Codable {
    public let rawValue: Int

    public init?(rawValue: Int) {
        guard (0..<24).contains(rawValue) else { return nil }
        self.rawValue = rawValue
    }

    public init(tonic: Int, minor: Bool) {
        rawValue = ((tonic % 12) + 12) % 12 + (minor ? 12 : 0)
    }

    public var tonic: Int { rawValue % 12 }
    public var isMinor: Bool { rawValue >= 12 }

    private static let majorNames = ["C", "D♭", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
    private static let minorNames = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "G♯", "A", "B♭", "B"]

    public var name: String {
        isMinor ? Self.minorNames[tonic] + " minor" : Self.majorNames[tonic] + " major"
    }

    /// As DJ tools write it, such as "F#m" or "Bb".
    public var short: String {
        (isMinor ? Self.minorNames : Self.majorNames)[tonic].replacingOccurrences(of: "♯", with: "#").replacingOccurrences(of: "♭", with: "b") + (isMinor ? "m" : "")
    }

    /// Position on the Camelot wheel, 1–12. Neighbouring numbers are a fifth apart.
    public var camelotNumber: Int {
        let relativeMajor = isMinor ? (tonic + 3) % 12 : tonic
        return (relativeMajor * 7 + 7) % 12 + 1
    }

    public var camelot: String { "\(camelotNumber)\(isMinor ? "A" : "B")" }

    /// Orders keys around the Camelot wheel, minor before major.
    public var camelotOrder: Int { camelotNumber * 2 + (isMinor ? 0 : 1) }

    /// Parses key tags as written by common DJ tools: `Am`, `F#m`, `Db`, `C minor`, `8A`.
    public init?(parsing text: String) {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "♯", with: "#")
            .replacingOccurrences(of: "♭", with: "b")
        guard let first = s.first else { return nil }

        if first.isNumber {
            guard let last = s.uppercased().last, last == "A" || last == "B",
                  let number = Int(s.dropLast()), (1...12).contains(number) else { return nil }
            let match = (0..<24).compactMap(MusicalKey.init(rawValue:))
                .first { $0.camelotNumber == number && $0.isMinor == (last == "A") }
            guard let match else { return nil }
            self = match
            return
        }

        let naturals: [Character: Int] = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11]
        guard var pitch = naturals[Character(first.uppercased())] else { return nil }
        var rest = s.dropFirst()
        if rest.first == "#" { pitch += 1; rest = rest.dropFirst() }
        else if rest.first == "b" { pitch -= 1; rest = rest.dropFirst() }
        let mode = rest.trimmingCharacters(in: .whitespaces)
        if mode == "m" || mode.lowercased().hasPrefix("min") {
            self.init(tonic: pitch, minor: true)
        } else if mode.isEmpty || mode == "M" || mode.lowercased().hasPrefix("maj") {
            self.init(tonic: pitch, minor: false)
        } else {
            return nil
        }
    }
}
