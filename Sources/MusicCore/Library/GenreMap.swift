import Foundation

/// How far apart two songs' genres are, closest first.
public enum GenreCloseness: Int, Comparable, Sendable {
    case same, close, related, distant

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    public var label: String {
        switch self {
        case .same: "Same genre"
        case .close: "Close genre"
        case .related: "Related genre"
        case .distant: "Different genre"
        }
    }
}

/// A map of which genres border on each other, drawn by hand, for comparing songs by their genre tags.
public enum GenreMap {
    /// Each line is a genre, its other spellings, and after ">" the genres next to it, which works both ways.
    /// The headings are the broad genres that the ones below belong to.
    private static let map = """
    [broad]
    electronic, electronica, electronique, electroniques, electronic music, musica electronica > dance
    dance, dance music, electronic dance music, edm
    rock, general rock, pop rock, classic rock > alternative, indie
    alternative, alternativa, alt > indie
    indie
    pop, pop music > indie
    [electronic dance]
    house, house music > deep house, tech house, disco, acid house, progressive house, French house, electro house, UK garage
    deep house > tech house, dub techno, microhouse
    tech house > techno, minimal techno
    progressive house > trance
    acid house, acid > techno
    electro house > electro, big beat, electroclash
    French house, french touch > disco
    microhouse > minimal techno
    techno > minimal techno, dub techno, electro, industrial
    minimal techno, minimal, minimalist techno, minimal tech, minimal dancefloor
    dub techno > dub, ambient
    trance, progressive trance
    electro > electroclash, breaks
    electroclash > synthpop, dance-punk
    breaks, breakbeat, breakbeats, breakz, nu skool breaks, beat break > big beat, drum & bass
    big beat > trip hop
    UK garage, garage, 2 step, 2 step garage, 4 4 garage, uk funky > grime, dubstep, broken beat
    dubstep > grime, bass music, dub, drum & bass
    grime > hip hop
    bass music, bass, bassline, wonky > UK garage, instrumental hip hop
    drum & bass, drum bass, drum n bass, drum and bass, dnb, d b, jungle, liquid funk, neurofunk
    [electronic]
    IDM, glitch, braindance > ambient, downtempo, experimental, breaks
    ambient, dark ambient, drone > downtempo, experimental, modern classical, new age, post-rock
    downtempo, chillout, chill out, chill, lounge, leftfield > trip hop, nu jazz, instrumental hip hop, dub
    trip hop, illbient > instrumental hip hop, acid jazz
    broken beat > nu jazz, deep house
    [electronic indie]
    chillwave, glo fi, hypnagogic pop > dream pop, synthpop, downtempo, indie pop, lo-fi, synthwave, neo-psychedelia, witch house
    synthwave > synthpop
    witch house > ambient
    indie electronic, indietronica, electropop, indie dance, nu disco > chillwave, synthpop, dance-punk, disco, indie pop
    [electronic pop]
    synthpop, synth pop, new romantic > new wave
    [dance]
    disco, boogie, re edits > funk
    [indie pop]
    dream pop > shoegaze, indie pop, neo-psychedelia, lo-fi
    indie pop, chamber pop > indie rock, lo-fi, folk
    [indie rock alternative]
    shoegaze, shoegazer > neo-psychedelia, noise rock, post-rock, indie rock
    indie rock > alternative rock, lo-fi, garage rock, post-punk, britpop, math rock
    lo-fi, lo fi, lofi
    neo-psychedelia, psychedelic, psychadelic, psychedelia, psychedelic pop > psychedelic rock
    alternative rock, alt rock, alternrock, adult alternative rock > grunge, britpop, post-punk
    britpop
    post-rock, post rock > math rock, post-metal, experimental
    math rock, mathcore > post-hardcore
    dance-punk, dance punk, dance rock > post-punk
    post-punk, post punk, no wave, goth > new wave, punk, industrial, noise rock
    noise rock > noise, punk
    grunge > hard rock, punk
    garage rock > psychedelic rock, punk, blues rock
    [rock pop]
    new wave > punk
    [rock]
    punk, punk rock, pop punk, indie punk, proto punk, alternative punk > hardcore, ska
    hardcore, hardcore punk > post-hardcore, metal
    post-hardcore, post hardcore, emo
    psychedelic rock, psychadelic rock, space rock > stoner rock, progressive rock, krautrock
    progressive rock, prog rock, prog > fusion, metal
    krautrock > experimental, ambient, post-rock
    hard rock > metal, blues rock, stoner rock
    stoner rock, sludge > metal, post-metal
    metal, heavy metal, thrash, thrash metal, death metal, doom metal, tech metal, progressive metal, alternative metal
    post-metal, post metal
    industrial, industrial rock > noise, experimental
    blues rock > blues
    rock & roll, rock roll, rock n roll, oldies > blues
    folk rock, folk rock music > folk, country
    [other]
    experimental, avantgarde, avant garde, abstract > noise, modern classical, free jazz
    noise
    hip hop, hiphop, rap, hip hop rap, rap hip hop, conscious hip hop, uk hip hop, alternative hip hop > instrumental hip hop, R&B
    instrumental hip hop, abstract hip hop, instumental abstract hip hop, beats, beat, turntablism > nu jazz
    R&B, r b, rnb, rhythm and blues, slow jam > soul
    soul, motown, rhythmic soul, soul music > funk, gospel, blues, soul jazz
    funk, funky > fusion, acid jazz, soul jazz, Afrobeat
    acid jazz > nu jazz, soul jazz
    nu jazz > fusion
    jazz, general jazz, mainstream jazz, contemporary jazz, vocal jazz, jazz vocal > bebop, cool jazz, fusion, swing, soul jazz, Latin jazz, free jazz, nu jazz
    bebop, bop, post bop, hard bop > cool jazz, free jazz, soul jazz
    cool jazz, modal jazz
    fusion, jazz fusion, jazz funk
    soul jazz
    free jazz, avant jazz, free avant
    swing, big band, stride, post swing, new orleans
    Latin jazz, bossa, bossa nova, samba, brazilian music, latin
    blues, general blues > country
    gospel
    country, bluegrass, western > folk
    folk, traditional folk, acoustic, singer songwriter
    Afrobeat > Latin jazz
    reggae, dancehall, rocksteady, roots reggae > dub, ska
    dub
    ska
    classical, classical piano, minimalism > modern classical, soundtrack
    modern classical > soundtrack
    soundtrack, score, films games
    new age, meditative
    """

    private static let broad = "broad"

    private struct Genre {
        var parents: Set<String> = []
        var neighbours: Set<String> = []
    }

    private static let parsed: (genres: [String: Genre], names: [String: String], longest: Int) = {
        func list(_ text: some StringProtocol) -> [String] { text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
        var genres: [String: Genre] = [:], names: [String: String] = [:], longest = 1, parents: Set<String> = []
        for line in map.split(separator: "\n") {
            if line.hasPrefix("[") {
                parents = Set(line.dropFirst().dropLast().split(separator: " ").map(String.init))
                continue
            }
            let sides = line.split(separator: ">")
            let spellings = list(sides[0]), genre = spellings[0]
            genres[genre, default: Genre()].parents = parents
            for spelling in spellings {
                names[words(spelling).joined()] = genre
                longest = max(longest, words(spelling).count)
            }
            for neighbour in sides.count > 1 ? list(sides[1]) : [] {
                genres[genre]!.neighbours.insert(neighbour)
                genres[neighbour, default: Genre()].neighbours.insert(genre)
            }
        }
        return (genres, names, longest)
    }()

    /// Neighbours that have no line of their own, which would be a typing mistake in the map.
    static var strays: [String] { parsed.genres.filter { $0.value.parents.isEmpty }.keys.sorted() }

    private static func words(_ text: some StringProtocol) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// The genres a tag names, however it is spelled or separated: "Hip-Hop/Trip Hop" is hip hop and trip hop.
    /// Broad ones such as "Electronic" are left out if there are others. Empty if none are known.
    public static func genres(in tag: String?) -> [String] {
        guard let tag else { return [] }
        let words = words(tag)
        var found: [String] = [], i = 0
        while i < words.count {
            // The longest name that starts here, so that "deep house" isn't also house.
            let match = (1...min(parsed.longest, words.count - i)).reversed().lazy
                .compactMap { count in parsed.names[words[i..<i + count].joined()].map { ($0, count) } }.first
            if let match, !found.contains(match.0) { found.append(match.0) }
            i += match?.1 ?? 1
        }
        let exact = found.filter { !isBroad($0) }
        return exact.isEmpty ? found : exact
    }

    /// The genre with exactly this name or spelling.
    static func genre(named name: String) -> String? { parsed.names[words(name).joined()] }

    /// Whether a tag is missing or says too little about how a song sounds.
    static func isVague(_ tag: String?) -> Bool {
        guard let tag else { return true }
        // Asked about every song again and again, but there are far fewer different tags.
        if let known = vague.withLock({ $0[tag] }) { return known }
        let result = saysTooLittle(tag)
        vague.withLock { $0[tag] = result }
        return result
    }

    private static let vague = Lock(initialState: [String: Bool]())

    private static func saysTooLittle(_ tag: String) -> Bool {
        let tag = tag.trimmingCharacters(in: .whitespaces)
        guard tag.contains(where: \.isLetter), !GenreName.meaningless.contains(tag.lowercased()) else { return true }
        let named = genres(in: tag)
        return !named.isEmpty && Set(named).isSubset(of: ["electronic", "dance", "alternative"])
    }

    /// Genres next to this one, and for a broad one those that belong to it, by name.
    public static func neighbours(of genre: String) -> [String] {
        guard let entry = parsed.genres[genre] else { return [] }
        let members = isBroad(genre) ? parsed.genres.filter { $0.value.parents.contains(genre) }.map(\.key) : []
        return entry.neighbours.union(members).sorted()
    }

    /// Whether a genre is a kind of electronic music.
    static func isElectronic(_ genre: String) -> Bool {
        ["electronic", "dance"].contains(genre) || parsed.genres[genre]?.parents.contains("electronic") == true
    }

    /// Whether an electronic genre is often built on real players, live or sampled.
    static func isOftenPlayed(_ genre: String) -> Bool { ["downtempo", "trip hop"].contains(genre) }

    /// Whether a genre is a kind of rock, including new wave, which is also pop.
    static func isRock(_ genre: String) -> Bool { genre == "rock" || parsed.genres[genre]?.parents.contains("rock") == true }

    static func isBroad(_ genre: String) -> Bool { parsed.genres[genre]?.parents.contains(broad) == true }

    /// Nil if either list is empty. Songs with several genres are as close as those are on average,
    /// so that a long list of genres isn't close to everything.
    public static func closeness(_ a: [String], _ b: [String]) -> GenreCloseness? {
        guard !a.isEmpty, !b.isEmpty else { return nil }
        func average(_ from: [String], _ to: [String]) -> Double {
            Double(from.map { genre in to.map { distance(genre, $0).rawValue }.min()! }.reduce(0, +)) / Double(from.count)
        }
        return GenreCloseness(rawValue: Int(((average(a, b) + average(b, a)) / 2).rounded()))
    }

    private static func distance(_ a: String, _ b: String) -> GenreCloseness {
        guard let first = parsed.genres[a], let second = parsed.genres[b] else { return .distant }
        // Two songs that are both just "Electronic" may still have little in common.
        if a == b { return isBroad(a) ? .close : .same }
        if first.neighbours.contains(b) { return .close }
        if first.parents.contains(b) || second.parents.contains(a) { return .related }
        if isBroad(a) || isBroad(b) { return .distant }
        return first.neighbours.isDisjoint(with: second.neighbours) ? .distant : .related
    }
}

/// Where a song's genre comes from. The last two are for songs without a tag that is useful and fits.
public enum GenreSource: Sendable {
    case tag
    /// How the song sounds.
    case sound
    /// What the artist's other songs are most often tagged.
    case artist

    /// Why the song's own tag isn't used, to go after the genres.
    public var explanation: String? {
        switch self {
        case .tag: nil
        case .sound: "going by how it sounds because its genre tag is missing, vague or doesn’t fit"
        case .artist: "going by the artist’s other songs because this one has no genre tag"
        }
    }
}

/// How a song's genre compares with another's.
public struct GenreMatch: Sendable, Equatable {
    public let closeness: GenreCloseness
    public let genres: [String]
    public let source: GenreSource

    public init(closeness: GenreCloseness, genres: [String], source: GenreSource) {
        self.closeness = closeness
        self.genres = genres
        self.source = source
    }
}

/// Looks up songs' genres. Without a useful tag, that's what a song sounds like, or else what the artist's other
/// songs are most often tagged.
public struct GenreFinder {
    private let songsByArtist: (Track) -> [Track]
    private var known: [String: [String]] = [:]

    public init(songsByArtist: @escaping (Track) -> [Track]) { self.songsByArtist = songsByArtist }

    public mutating func genres(of track: Track) -> (names: [String], source: GenreSource) {
        if let heard = Self.heard(track) { return (heard, .sound) }
        let own = GenreMap.genres(in: track.genre)
        if !own.isEmpty { return (own, .tag) }
        let artist = ArtistName.normalize(track.primaryArtist)
        if let names = known[artist] { return (names, .artist) }
        var counts: [[String]: Int] = [:]
        for song in songsByArtist(track) { counts[GenreMap.genres(in: song.genre), default: 0] += 1 }
        counts[[]] = nil
        let names = counts.max { ($0.value, $1.key.joined()) < ($1.value, $0.key.joined()) }?.key ?? []
        known[artist] = names
        return (names, .artist)
    }

    private static func heard(_ track: Track) -> [String]? {
        guard let styles = track.styles, track.goesBySound else { return nil }
        let genres = GenreGuess.genres(styles)
        return genres.isEmpty ? nil : genres
    }

    /// What to list a song under: its genres, or its tag as it is if that names none on the map. A song with a vague
    /// tag is listed under that and what it sounds like, but one whose tag is clearly off only under the latter.
    mutating func headings(of track: Track) -> [String] {
        let own = GenreMap.genres(in: track.genre)
        if let heard = Self.heard(track) { return (track.hasVagueGenre ? own : []) + heard.filter { !own.contains($0) } }
        if !own.isEmpty { return own }
        let tag = track.genre?.trimmingCharacters(in: .whitespaces) ?? ""
        if tag.contains(where: \.isLetter), !GenreName.meaningless.contains(tag.lowercased()) { return [tag.lowercased()] }
        return genres(of: track).names
    }

    /// Nil unless both songs' genres are known.
    public mutating func compare(_ other: Track, with track: Track) -> GenreMatch? {
        let mine = genres(of: track), theirs = genres(of: other)
        return GenreMap.closeness(mine.names, theirs.names).map { GenreMatch(closeness: $0, genres: theirs.names, source: theirs.source) }
    }
}
