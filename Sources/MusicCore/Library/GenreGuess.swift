import Foundation

/// Turns the styles that `GenreListener` hears into genres as they're named elsewhere in the app.
public enum GenreGuess {
    /// Below this score, a song is left without a suggestion. On 553 tagged songs, guesses above it named the same or a
    /// closely related genre 85% of the time.
    static let sure = 0.4
    /// From this score, a guess that clearly disagrees with the tag replaces it. In a 360-song library that was 26 songs,
    /// nearly all of them for the better, such as "Disco" for a song tagged "Pop".
    static let surer = 0.6
    static let most = 2

    /// The styles a song clearly has, best first, such as ["Deep House", "House"].
    static func names(_ styles: [StyleGuess]) -> [String] {
        var names: [String] = []
        // Discogs files a few styles, such as Dub, under two genres.
        for guess in styles where guess.score >= sure && !names.contains(name(guess.style)) { names.append(name(guess.style)) }
        return Array(names.prefix(most))
    }

    /// Whether a guess is sure enough to go before a tag, and more than a finer or neighboring name for the same thing.
    /// A tag that isn't on the map can't be compared, so it stays.
    static func overrules(_ tag: String?, _ styles: [StyleGuess]) -> Bool {
        guard let tag, let first = styles.first, first.score >= surer else { return false }
        // Asked as often as the names above. Only the styles that are sure count.
        let key = ([tag] + styles.filter { $0.score >= sure }.prefix(most).map(\.style)).joined(separator: "\n")
        if let known = overruled.withLock({ $0[key] }) { return known }
        let result = GenreMap.closeness(GenreMap.genres(in: tag), genres(styles)).map { $0 >= .related } ?? false
        overruled.withLock { $0[key] = result }
        return result
    }

    private static let overruled = Lock(initialState: [String: Bool]())

    /// The same as `GenreMap` spells them. A style that isn't on the map becomes the genre it belongs to.
    static func genres(_ styles: [StyleGuess]) -> [String] {
        var genres: [String] = []
        for guess in styles.filter({ $0.score >= sure }).prefix(most) {
            for genre in Self.genres(of: guess.style) where !genres.contains(genre) { genres.append(genre) }
        }
        // "House" says more than "electronic".
        let exact = genres.filter { !GenreMap.isBroad($0) }
        return exact.isEmpty ? genres : exact
    }

    /// Styles whose name on its own is unclear, or means something else on the map.
    private static let clearer = [
        "Electronic---Hardcore": "Hardcore Techno", "Electronic---Latin": "Latin House", "Electronic---Tribal": "Tribal House", "Electronic---Ghetto": "Ghetto House",
        "Hip Hop---Instrumental": "Instrumental Hip Hop", "Hip Hop---Conscious": "Conscious Hip Hop", "Hip Hop---Gangsta": "Gangsta Rap", "Hip Hop---Bounce": "Bounce Rap",
        "Hip Hop---Trap": "Trap Rap", "Hip Hop---Screw": "Screwed Hip Hop", "Hip Hop---Hardcore Hip-Hop": "Hardcore Hip Hop", "Hip Hop---RnB/Swing": "R&B",
        "Classical---Contemporary": "Contemporary Classical", "Classical---Modern": "Modern Classical", "Classical---Early": "Early Music",
        "Classical---Post-Modern": "Postmodern Classical", "Classical---Romantic": "Romantic Classical", "Classical---Choral": "Choral Music",
        "Jazz---Modal": "Modal Jazz", "Pop---Vocal": "Vocal Pop", "Pop---Ballad": "Pop Ballad", "Rock---Acoustic": "Acoustic Rock", "Rock---Beat": "Beat Music",
        "Rock---Lounge": "Lounge", "Rock---Mod": "Mod Rock", "Rock---Industrial": "Industrial Rock", "Rock---Twist": "Twist", "Stage & Screen---Theme": "Theme Music",
    ]

    static func name(_ style: String) -> String {
        // Sorting a large library by genre asks for these a million times.
        if let known = known.withLock({ $0[style] }) { return known }
        let name = clearer[style] ?? (style == "Electronic---Drum n Bass" ? "Drum & Bass" : parts(style).name)
        known.withLock { $0[style] = name }
        return name
    }

    private static let known = Lock(initialState: [String: String]())

    /// What the map would get wrong by name, or doesn't have but can place better than by genre alone.
    private static let placed: [String: [String]] = [
        "Electronic---Hardcore": ["techno"], "Electronic---Gabber": ["techno"], "Electronic---Hard Techno": ["techno"], "Electronic---Deep Techno": ["techno"],
        "Electronic---Schranz": ["techno"], "Electronic---Bleep": ["techno"], "Electronic---Latin": ["house"], "Electronic---Tribal": ["house"],
        "Electronic---Garage House": ["house"], "Electronic---Italo House": ["house"], "Electronic---Tribal House": ["house"], "Electronic---Ghetto House": ["house"],
        "Electronic---Ghetto": ["house"], "Electronic---Hard House": ["house"], "Electronic---Hip-House": ["house"], "Electronic---Euro House": ["house"],
        "Electronic---Tropical House": ["house"], "Electronic---Speed Garage": ["UK garage"], "Electronic---Halftime": ["drum & bass"], "Electronic---Breakcore": ["drum & bass", "IDM"],
        "Electronic---Progressive Breaks": ["breaks"], "Electronic---Future Jazz": ["nu jazz"], "Electronic---Jazzdance": ["acid jazz"], "Electronic---Italo-Disco": ["disco"],
        "Electronic---Euro-Disco": ["disco"], "Electronic---Glitch Hop": ["instrumental hip hop"], "Electronic---Tech Trance": ["trance"], "Electronic---Goa Trance": ["trance"],
        "Electronic---Psy-Trance": ["trance"], "Electronic---Hard Trance": ["trance"], "Electronic---Neo Trance": ["trance"], "Electronic---EBM": ["industrial"],
        "Electronic---Berlin-School": ["ambient"], "Electronic---Darkwave": ["post-punk"], "Electronic---Musique Concrète": ["experimental"],
        "Electronic---Electroacoustic": ["experimental"], "Electronic---Sound Collage": ["experimental"], "Electronic---Dance-pop": ["pop"], "Electronic---Vaporwave": ["chillwave"],
        "Hip Hop---Hardcore Hip-Hop": ["hip hop"], "Hip Hop---Jazzy Hip-Hop": ["hip hop"], "Hip Hop---RnB/Swing": ["R&B"], "Hip Hop---Cut-up/DJ": ["instrumental hip hop"],
        "Hip Hop---Bounce": ["hip hop"], "Hip Hop---Instrumental": ["instrumental hip hop"], "Hip Hop---Gangsta": ["hip hop"],
        "Funk / Soul---Contemporary R&B": ["R&B"], "Funk / Soul---Neo Soul": ["soul", "R&B"], "Funk / Soul---New Jack Swing": ["R&B"], "Funk / Soul---Swingbeat": ["R&B"],
        "Funk / Soul---UK Street Soul": ["soul"], "Funk / Soul---Psychedelic": ["soul"], "Funk / Soul---Bayou Funk": ["funk"], "Funk / Soul---P.Funk": ["funk"],
        "Funk / Soul---Free Funk": ["funk"], "Funk / Soul---Minneapolis Sound": ["funk"], "Funk / Soul---Gogo": ["funk"],
        "Jazz---Avant-garde Jazz": ["free jazz"], "Jazz---Free Improvisation": ["free jazz"], "Jazz---Modal": ["cool jazz"], "Jazz---Jazz-Rock": ["fusion"],
        "Jazz---Dixieland": ["swing"], "Jazz---Ragtime": ["swing"], "Jazz---Afro-Cuban Jazz": ["Latin jazz"], "Jazz---Contemporary Jazz": ["jazz"],
        "Rock---Beat": ["rock"], "Rock---Mod": ["rock"], "Rock---Funk Metal": ["alternative rock"], "Rock---Nu Metal": ["metal"], "Rock---Metalcore": ["metal", "hardcore"],
        "Rock---Deathcore": ["metal"], "Rock---Grindcore": ["metal"], "Rock---Melodic Hardcore": ["hardcore"], "Rock---Power Violence": ["hardcore"], "Rock---Crust": ["hardcore", "punk"],
        "Rock---Oi": ["punk"], "Rock---Psychobilly": ["punk"], "Rock---Jangle Pop": ["indie pop"], "Rock---Coldwave": ["post-punk"], "Rock---Goth Rock": ["post-punk"],
        "Rock---Deathrock": ["post-punk"], "Rock---Rockabilly": ["rock & roll"], "Rock---Country Rock": ["folk rock", "country"], "Rock---Acoustic": ["folk rock"],
        "Rock---Folk Metal": ["metal"], "Rock---Lounge": ["pop"],
        "Classical---Contemporary": ["modern classical"], "Classical---Modern": ["modern classical"], "Classical---Neo-Classical": ["modern classical"], "Classical---Post-Modern": ["modern classical"],
        "Folk, World, & Country---African": ["Afrobeat"], "Folk, World, & Country---Gospel": ["gospel"], "Folk, World, & Country---Honky Tonk": ["country"], "Folk, World, & Country---Hillbilly": ["country"],
    ]

    /// The styles named above, to check that the model knows them.
    static var special: [String] { Array(clearer.keys) + placed.keys }

    /// What a style is if nothing closer is known.
    private static let families = [
        "Blues": ["blues"], "Classical": ["classical"], "Electronic": ["electronic"], "Funk / Soul": ["funk", "soul"], "Hip Hop": ["hip hop"], "Jazz": ["jazz"],
        "Latin": ["Latin jazz"], "Pop": ["pop"], "Reggae": ["reggae"], "Rock": ["rock"], "Stage & Screen": ["soundtrack"],
    ]

    static func genres(of style: String) -> [String] {
        if let placed = placed[style] { return placed }
        let (family, name) = parts(style)
        if let genre = GenreMap.genre(named: name) { return [genre] }
        if family == "Rock", name.hasSuffix("Metal") { return ["metal"] }
        return families[family] ?? []
    }

    private static func parts(_ style: String) -> (family: String, name: String) {
        guard let dash = style.range(of: "---") else { return ("", style) }
        return (String(style[..<dash.lowerBound]), String(style[dash.upperBound...]))
    }
}

public extension Track {
    /// Whether the file's genre tag is missing or says too little to go by, such as "Other" or "Electronic".
    var hasVagueGenre: Bool { GenreMap.isVague(genre) }
    var needsGenre: Bool { genreVersion != GenreListener.version }
    /// Whether to go by what the song sounds like, if that's known, because its tag says too little or is clearly off.
    var goesBySound: Bool { styles.map { hasVagueGenre || GenreGuess.overrules(genre, $0) } ?? false }
    /// What the song sounds like, best first, such as ["Deep House", "House"]. Empty if its tag is good enough or
    /// if it isn't clear.
    var suggestedGenres: [String] { styles.map { goesBySound ? GenreGuess.names($0) : [] } ?? [] }
    /// The tag, or if it's too vague or clearly off what the song sounds like instead.
    var bestGenre: String? {
        guard let first = styles?.first, first.score >= GenreGuess.sure, goesBySound else { return genre }
        return GenreGuess.name(first.style)
    }
}
