import Foundation

public enum GenreName {
    static let meaningless: Set<String> = ["other", "unknown", "misc", "miscellaneous", "none", "genre"]
    private static let needingMusic: Set<String> = ["electronic", "alternative", "classical", "experimental", "instrumental", "acoustic", "dance"]
    private static let properNames: Set<String> = ["french", "latin", "british", "african", "brazilian", "detroit", "chicago", "jersey", "baltimore"]

    /// As a heading: "deep house" becomes "Deep house", and "IDM" stays as it is.
    public static func title(_ name: String) -> String { name.prefix(1).uppercased() + name.dropFirst() }

    /// A genre tag as it would read after an adjective: "Trip Hop" becomes "trip hop", and "Electronic"
    /// "electronic music". Only the first of several genres is used. Nil if the tag says nothing.
    static func inSentence(_ tag: String) -> String? {
        let first = tag.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        guard !first.isEmpty, !meaningless.contains(first.lowercased()) else { return nil }
        if needingMusic.contains(first.lowercased()) { return first.lowercased() + " music" }
        return first.split(separator: " ").map { word in
            if properNames.contains(word.lowercased()) { return word.capitalized }
            // Abbreviations such as UK, IDM and R&B stay as they are.
            return word.count <= 3 && word == word.uppercased() ? String(word) : word.lowercased()
        }
        .joined(separator: " ")
    }
}
