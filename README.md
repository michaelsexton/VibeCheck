<img src="docs/icon.png" width="128" alt="VibeCheck icon: a blushing record wearing headphones">

# VibeCheck

A native Mac app that builds a library from folders you choose, detects the key and BPM of each
song, and finds similar artists. It never changes your music files.

![A song's page in VibeCheck, with its waveform, key, vibe, instruments and songs that mix well](docs/screenshot.webp)

    scripts/build-app.sh     # builds "build/VibeCheck.app"
    scripts/get-models.sh    # only downloads and converts the models
    scripts/test.sh          # runs the tests
    swift scripts/make-icon.swift   # redraws the app icon after editing that script

Needs macOS 14 and the Xcode Command Line Tools; full Xcode is not required.

The two models that hear vibes and genres are not in version control. The first build downloads them from Hugging Face (1.1 GB)
and converts them to Core ML, which needs an Apple silicon Mac and about 5 GB free while it runs; what is left is 310 MB in `Models`.
Later builds reuse them. `scripts/build-app.sh --without-models` skips this, and the app then does without vibes and suggested genres.
MAEST, the one for genres, is for non-commercial use only.

## Services

| Service      | Used for                          | Setup                                             |
|--------------|-----------------------------------|---------------------------------------------------|
| ListenBrainz | Similar artists                   | None                                              |
| Deezer       | Similar artists, pictures         | None                                              |
| MusicBrainz  | Genres, band members, collections | None; sign in only for your collections           |
| Last.fm      | Similar artists, your play counts | API key; sign in only for play counts             |

Keys go in Settings > Accounts and are stored in the Keychain, which is only read when you open that page;
Last.fm and MusicBrainz collections stay disconnected until then. When registering a MusicBrainz
application, use the callback URL `http://localhost:43117/musicbrainz`.

## Song page

Double-click a song to see it. "Mixes well" lists songs to play after it: those that start within ±6% of the
BPM it ends at, in the same key, the relative major/minor, or one step either way on the Camelot wheel. For
most songs that is simply their BPM and key; where a song changes on the way, the page says how it ends or a match
"Starts at 101 BPM" or "Starts in 7A". Similar songs combine
how songs sound to CLAP (below) with ListenBrainz, Deezer and Last.fm suggestions.

While a song is loaded, a player stays at the bottom of every view. Hide or show it with the toolbar
button or ⌥⌘P; the music keeps playing. ⌘L opens the page of the current song.
Next and previous step through the list the song was played from.
Space plays and pauses; ⌘→ and ⌘← go to the next and previous song.
Once a song has played, the media keys and Now Playing in Control Center control the player too.

Pages for songs and albums take their colors from the cover. Keys are colored by their place on the
Camelot wheel, so keys that mix well have similar colors.

## Mix points

The waveform on a song's page has two flags, both at the start of a bar. "In" is where the beat comes in, to line up with the song before. "Out" is where to bring in the next song: where the sound changes
most with 6 to 20 bars to go, and best about eight. They're worked out when the page opens, and kept. Songs whose beat isn't clear have none, but you can set your own.

Drag a flag to move it; it goes to the nearest beat. Click it to move it by a beat or a bar, play the song from there, or go back to the points that were found. Yours are kept in the library, also when the file's tags change, and always win.
They are used for previews and as cues in rekordbox. They don't change which songs are suggested.

"Export Vibe to rekordbox XML" has a checkbox to add them as memory cues, which leaves hot cues free. For songs already in rekordbox they only arrive with Import To Collection, which may replace cue points.
M4A files get no cues, as it isn't known where rekordbox starts counting in them.

They are a place to start, not a rule. On 94 songs that rekordbox had analyzed, 67 got mix points, and about three in four of their mix-out points were within 40 ms of a beat in rekordbox's grid. rekordbox marked an
outro in 56 of them: the mix-out point was within a bar of its start for 16, and within eight bars for 40. It was about five bars earlier on average (the median), and a little over half were at the start of one of rekordbox's bars.
`music-analyze --mix-points <file> <BPM>` prints them.

## Vocal clashes

"Vocals may clash" under a song in Mixes well, VibeMix, a vibe's examples or a set means that both songs have vocals for at least four seconds while one is mixed into the other, going by the same places as
the preview. It doesn't change which songs are picked; moving a mix point, or swapping the song, can avoid it. macOS's sound classifier listens to the 22 seconds from each mix point (`MixVocals`), when a list first
shows the song. In 77 songs it heard vocals around the mix-out point in 1 of the 33 where the instrument check,
which uses the same classifier on the whole song, found none, and in 21 of the other 44. Of 234 pairs that mix, 9 were marked. Voices through a vocoder, and quiet ones, can be missed.

## Idle work

BPM, key, instruments, vibe, suggested genres and intros are worked out only while the app is open, the Mac is plugged in and nobody has used
it for five minutes (or its display is asleep). Work stops within a couple of seconds when someone
returns. Examples in My Vibes come first, then songs you've played, then songs done before whose files
have changed. Next are songs by artists you've played, then the rest in a fixed shuffle; Settings can leave out the
vibes and genres of those last two groups. Each song gets everything it still needs in one go (`SongChecker`). Hearing genres
is the slowest part, at a little over one song a second (360 songs took under five minutes). While songs are waiting and the Mac is plugged in, the app keeps it from going to
sleep by itself, though not its display.

Suggested songs and artists you don't have open a page of their own, tagged "Not in library", with details from
MusicBrainz and Deezer and links to hear or buy them. "Open in" leads to the exact page;
"Search" to a search. Only names and the services' own IDs are sent.
Add to Wanted keeps them on a list in the sidebar.

## Tempo and key through a song

The song page draws the waveform, colored by key, with the BPM above it and the key below it wherever
they change. This is worked out when you first open a song's page, usually in under a second, and then
kept. It isn't done for songs over 30 minutes. How each song starts and ends, for "Mixes well", is worked out along
with its BPM and key, except for songs over 15 minutes. That takes about a third of a second a song, most of it decoding.

It was checked by raising or lowering the pitch and speed of the second half of 180 songs by one to three
semitones: 89% of the tempo changes were found, usually within four seconds, and 70% of the key changes
within eight. Untouched, about 7% of those songs were said to change key and one tempo ("Welcome to the Jungle",
which does). It would rather miss a change than invent one, and sections under 16 seconds are left out.

Bands without a click drift, so a song may start or end at a tempo that isn't the one it has as a whole: "Rasputin" is 126.6 BPM, but starts at 123.
The half minute where its beat starts, and the one where it stops, are judged on their own within 6% of that tempo. If another fits clearly better and is over
1% away, that is what the song starts or ends at for "Mixes well", VibeMix, sets and transition previews; its BPM stays as it is.
Of 467 songs picked at random, 41 (9%) got a tempo of their own at one end or both. Lined up with eight steady songs, 38 of those 50 ends were more in time than before, 12 about the same and none less:
the fit went from 0.19 to 0.36 on average, where under 0.2 is no clear beat. Of 205 house, techno and drum and bass songs, none did.

A song's BPM comes from its middle as a whole, and is checked against the graph, which judges 16 seconds at a time. They used to disagree in
about one song in eight, mostly by 4:3, because rhythms that repeat every three quarters of a beat pass for the beat. Of 27 such songs
with a tempo on AcousticBrainz, the one without the 4:3 was right for 24, so that is now used for both. In other cases the graph's is. On 450
other songs this changed 8% of BPMs; of the 16 where AcousticBrainz agrees with only one, it was the new one for 12.

## Instruments

The song page lists the instruments that stand out: vocals, guitar, piano, electric piano, organ, synth,
saxophone, horns, strings, flute, and mallets or bells. The search box in Songs finds them too, also by
"singing", "keys", "sax" or "brass". They come from the sound classifier built into macOS, which listens to the whole
song on this Mac, at about four songs a second using five cores.

Take it as a good guess. Thresholds were set by hand on a 360-song library, without a labelled test
set. Synths and samples can pass for horns, strings or organ, and quiet parts can be missed. Bass guitar is
left out because synth bass is mistaken for it, and drums because nearly every song has them.

## Vibe

Each song is placed on six scales: bright to dark, melancholic to euphoric, calm to intense, airy to groovy, minimal to
epic, and synthetic (sequenced on machines) to organic (played by people). Places
are relative to your library, so they shift as it grows, and need at least 20 songs. The Vibe filter
in Songs uses them; a song counts as dark, say, if it is in the darkest third.

They come from CLAP, a model that matches music with descriptions of it. It runs on this Mac and
averages eight ten-second excerpts per song. The model (140 MB) is not in version control. Without
it the app still builds, minus these features; `scripts/get-models.sh` makes it.
Converted and original agree closely on a 360-song library (median similarity 0.999).

The scales are pairs of descriptions in that script, chosen on a 360-song library, mostly electronic, by how little they repeat
each other and whether another wording gives similar results; retro to futuristic, for one, failed that. They haven't been through a listening test,
so take the words as a good guess. `--only-scales` changes them without listening to any song again.

The song page describes a song in words, with its genre ("Dark, airy trip hop"), using the two that stand out most. Words that say much the same, such as euphoric and bright, aren't
used together, "menacing" stands for dark and intense, and electronic genres aren't also called synthetic or organic, nor rock genres (or new wave) organic. Downtempo and trip hop can be organic, as they often use real players or samples of them. Mixes well
says how each match compares: "Darker, calmer" where they are at least a third of the
library apart on a scale, naming the two biggest differences, or "Same vibe" if they are on at most one of the six. Tempo and key only decide which songs are listed. Their order is by how much they sound like this one to CLAP and how close their genre is, so a song in the relative key and 3% faster comes before one in the same key and tempo that sounds different or is in another genre. Other copies of the song are left out.

Genres are compared with a hand-drawn map of which ones border on each other (`GenreMap`): chillwave is close to dream pop
and synthpop, related to shoegaze, and far from death metal. It copes with different spellings and with several genres in one tag. A
song whose genre tag is missing, vague or clearly off gets what it sounds like (see Genres), or else the one the artist's other songs most often have. "Related genres only" hides the rest.

"Vibe Check this Song" (or Album, or Artist) on a page finds the BPM, key, instruments, vibe and genre right away, again if that has
been done before, without waiting for the Mac to be idle or plugged in. If a song can't be fully checked, a message says which one, what
is missing and why: for instance that it's silent, that its file is damaged or that its drive isn't connected.

Under My Vibes you can name a vibe and give it example songs; the app lists the songs closest to what
the examples share. Adding good matches as examples sharpens it.

"Not this", the thumbs down on a suggestion, stops a song and any other copies of it from being suggested for that vibe. Songs that sound
more like one turned down than like any example then go further down the list. In VibeMix another song takes its place, but the rest aren't
ranked differently. "Turned down" above the list shows those songs, to allow them again; adding one as an example does that too. With 270
made-up users of a real library, who each wanted a genre, some also with or without vocals or calm or intense, and turned down up to four
wrong songs at a time, 70% of the suggestions fitted after four rounds, against 67% if songs were only hidden and 58% at the start.

Drag the example songs into any order; double-click a song to open its page.

VibeMix, a switch on a vibe's page, picks the songs under "More like these" to fill the gaps between the examples, in the order
they're in. Each song starts within ±6% of the tempo the last one ended at and in a key that mixes with it. Those are limits: among the songs within them, only vibe
and genre count, which should lie between the two examples, and different artists are preferred. From 90 BPM in B major to 110 in A minor takes five
songs. Before the first example come some that would lead into it, and after the last some that would mix well next; neither are part of the mix
until you add them as examples. A pick that is added goes where it is in the mix. Of the ten before and
after, at least two are in each of the four keys that mix (for 10A: 10A, 10B, 9A and 11A), as far as there are songs with a close enough vibe and genre. The picks stay until the examples or their order change.

"Start at" and "Finish at" set the BPM that the whole mix begins and ends at. Songs are then added before the first example and after the last, each within ±6% of the one
next to it, until they get within 2% of that BPM. They replace the single suggestions at that end.

Keys can be mistaken, so VibeMix also looks at the second most likely key of each song. Between songs that are about equally close in vibe and genre, it picks
one that would still mix if that key turned out to be right, for either song. Even a certain clash would weigh only half as much as a distant genre.
Of 379 songs with key tags from other software, pairs thought to be safest clash 34% of the time going by those tags, and the riskiest 72%.
In mixes around 43 sets of songs, this lowered the predicted risk by 22% before and after the examples and 41% in the gaps (from about 55% to an estimated 52% and 48% clashing by such tags), and
the picks sounded nearly as close: 0.374 and 0.345 away on average rather than 0.366 and 0.333, where a close genre instead of the same one counts for 0.05. The other songs' second keys were simulated from
those 379 for this. Keys from tags aren't doubted, and songs whose second key hasn't been found yet count as average. Sets and "Mixes well" don't use this.

"Try other songs" replaces them with the next best that haven't been shown yet, starting over when they run out. The swap
button on a pick does that for just that song, choosing one that mixes with both its neighbors. Refresh goes back to the best, counting songs
analyzed since.

Export, on a vibe's page or by right-clicking it, saves its example songs in their order; what is listed under them isn't included.
Export Vibe to Playlist writes an M3U that points to the files where they are now; in rekordbox, open it with File > Import > Import
Playlist. Export Vibe as a Package writes a zip with a copy of each song and an M3U that finds them wherever the folder is put. In there,
files are numbered and named in plain letters, so that any system can read them; their tags stay as they are.

Export Vibe to rekordbox XML writes the examples as a playlist that can also say where the beats are. rekordbox lays one even grid over a song, which
bands without a click soon leave. So every beat of each song is followed, and those that get more than 30 ms from an even grid get a grid
with a tempo for each bar, and are listed again in a second playlist, "(drifting tempo)". The others have none, so that rekordbox's own is used. Choose
the file in rekordbox under Preferences > Advanced > Database > rekordbox xml, then drag in the playlist. For the songs in the second one, choose Import To
Collection; this may replace their cue points. Of 98 songs with a grid in rekordbox, four got a new one, and so did about half of 40 that start or end at a tempo of
their own. Songs are left alone if the beat isn't clear, or if an even grid hits the drums 60% as well. Which beat starts the bar
was the same as in rekordbox for about two in three songs, so it may have to be moved there. rekordbox keeps the silence at the start of MP3s, 12 to 51 ms depending on
what made them, which is added. What it does with M4A files isn't known, so those don't get a grid.

Suggestions on a vibe's page say if a song is on a DJ mix or compilation, where it may have been cut from what is around it. A mix is an album filed under
one name with at least six artists, most of them others, or one that says so in its title. The note also says if the file stops at full volume: on such albums
about two in three songs do, on other compilations one in six and on other albums one in twenty. This doesn't change which songs are picked.

CLAP isn't used for naming genres; MAEST is better at it (see Genres). It is LAION's
`larger_clap_music_and_speech`, under the Apache 2.0 licence in `Models/LICENSE`.

## Sets

"Build a Set…", on a song's page or by right-clicking it, drafts 30 minutes to three hours of music around that song. Every song mixes with the next as in
VibeMix, and the intensity follows a shape: steady, building up, winding down, building and then easing off, or one you draw by dragging across the chart. The chart shows each song's
intensity against the shape. It keeps close to your song's vibe and genre and uses each artist once where it can; the tempo is kept within
6% of one that rises and falls by up to 12% with the intensity. "Try Other Songs" makes another one without those shown. Saving it makes a vibe with the songs in order, to change
and export like any other. The length is that of the songs in full, without the time they overlap.

"Where it fits best" puts your song where the shape is as intense as it is, so a calm one comes early in a set that builds and a busy one late. The set is worked out
backwards from there to its first song, then on to the end. "First" starts with your song, and the shape starts from its intensity.

To build a set through several songs, select two to eight of them in a table or among a vibe's examples and choose "Build a Set Through These…". They go "Where they fit best", in any order, or
"In the order listed". If there is no way to mix from one to the next in the time, the sheet says which songs were left out. Sets of 60 to 180 minutes through two to eight songs took one to three seconds to draft.

The first song is picked for how it begins: best is 15 to 60 seconds of melody or vocals before the beat comes in, and a quiet beginning or opening an album helps a little. It also has to be close
in vibe and genre, and no more intense than the start of the shape. Songs on DJ mixes aren't used for this, as they begin in the middle of another song, but can come later. The arrows
beside it swap it for the next best. A song of yours that belongs at the start and opens well stays first.

`IntroFinder` listens to the first two and a half minutes of every song of 90 seconds to 15 minutes, as part of the idle work. It takes the beat to start where kicks, hats and snares are first
about as strong as is usual for the song, or where macOS's sound classifier hears drums, whichever is earlier, to within about two seconds. On 22 well-known songs it was about right for all but a few: a deep electric piano
passes for a beat ("Roads"), as does a plucked guitar ("Stairway to Heaven"). About one song in six has a good intro. 300 songs on an internal drive took 23 seconds. Until a song has been checked, it's only picked to
open a set if no better one is known.

An hour takes about a second to draft from 61,000 songs (`SetDraft`). On four quite different starting songs, songs were on average 0.01 to 0.04 of the
scale away from the intensity asked for. Damaged files are left out of sets and VibeMix.

## Hearing a transition

The headphones button plays the end of one song into the start of the next. It's beside each song in Mixes well, VibeMix and a set's draft,
and beside a vibe's examples where the one before mixes into it. You hear about ten seconds of the first song, both for 32 beats (8 to 20
seconds), then the second. The first is mixed out from its mix-out point and the second comes in at its mix-in point (see Mix points); the player says where
those are. Without them, it's the last part of the first song and the first of the second, without fades and silence. The second is sped up or slowed down to match, without changing its pitch. The space bar
stops it, and it doesn't count as a play. The files aren't changed.

Beats are lined up by the notes heard in both songs (`Transition`), which also corrects a BPM that is up to 1.5% off. In 150 random pairs from
a real library, 80 had a beat clear enough in both to do so; for the rest the player says so. With the tempo deliberately wrong, 3% passed as
clear. It takes about a quarter of a second to prepare, and a second or two more the first time, to find the mix points. In 40 pairs of songs with mix points the beat was
clear in 25, against 24 when lined up without them. `music-analyze --transition <first> <second> <output.wav>` saves one to a file.

## Albums

Songs are grouped by album and album artist, with covers read from the files' tags. When the album
artist is missing, three or more artists on one album in the same folder count as a compilation.
Songs without an album tag appear only under Songs and Artists.

An artist's page shows their albums, oldest first, then compilations and other artists' albums they have songs on.

## Health

Health, in the sidebar, lists files that could be better: damaged, under 192 kbps, duplicates, without an artist, album, genre or year, and those
that sound clearly unlike their genre tag. It only reports; no file is changed. The song page has the same
as tags, such as "Low bitrate: 128 kbps MP3", "Lossless: FLAC" or "Damaged", and says how much is missing.
"Find a New Copy" opens a page with places to buy or hear the song. A damaged song can go on the Wanted list, and is marked as in the library once there is a good copy.

Files are read through once, while the Mac is plugged in but not only when it's idle: 45,000 songs on an internal drive took about two minutes. An MP3
is followed from frame to frame (`FileInspector`), which gives its true average bitrate and shows where frames are missing. A file counts as
damaged if more than a second inside it is broken or it ends over three seconds before it says it does. Other formats are decoded
from start to end instead. In 45,000 songs this found 72, of which only three had failed to be analyzed. MP3s that never say how long they are can be cut short without it
showing, and so can sound that was damaged before it was encoded.

Duplicates have the same artist and title, leaving out notes such as "Remastered", and are within two seconds of the same length. The best copy comes first.

## Filters

The strip above the Songs table filters by BPM range, key, genre, instruments and vibe, all at once and together with the
search field: 118 to 124 BPM, mixes with 8A, house, without vocals. Several genres show songs in any of them. Choosing a key also shows
the relative key and one step either way, unless you turn that off. A song that hasn't been checked for something you filter by is left out, and the title bar
says how many of those there are.

## Genres

Songs are grouped by the genres in their tags, however those are spelled, using the same map as "Mixes well". A song with several
genres is under each of them, and one whose tag is missing, vague or clearly off is under what it sounds like, or else those of the artist's other songs. Tags that aren't on the map
are listed as they are. Each genre shows the ones close to it.

Every song is also listened to for up to two genres of its own. They are used if the tag is missing or vague, such as "Electronic",
"Alternative" or "Other", or if they clearly disagree with it and the first scores at least 0.60 of 1: "Sounds like
Disco, Soul" on the page of a song tagged "Pop", and a gray "Disco ?" in the Songs table. They then count for searching, filtering,
Mixes well and VibeMix, but are never written to the file or exported, and the song page still shows the tag. A guess that is only finer than the tag or
next to it, such as Deep House for House, changes nothing. In a 360-song library, 26 of 253 specific tags were replaced.

They come from MAEST, a model trained on 519 Discogs styles, which averages three half-minute excerpts per song on the GPU. On 553
songs from 26 genres, its first guess matched the tag 57% of the time against 43% for a classifier trained on CLAP and this library's
tags. Songs it isn't sure about get no suggestion. `GenreGuess` places its styles on the genre map.

The model (170 MB) is not in version control; `scripts/get-models.sh` makes it. The Music Technology Group in Barcelona
licenses its models for non-commercial use only (CC BY-NC-SA 4.0), so leave it out of any copy you sell.

## Models for other systems

The conversion scripts can also save both models as ONNX, which runs without Core ML: 290 MB for CLAP and 350 MB for MAEST, in full
precision. The app doesn't use these. Keep them out of `Models`, since all of that goes into the Mac app.

    uv pip install --python build/models/venv/bin/python onnx==1.24.0 onnxruntime==1.32.0
    build/models/venv/bin/python scripts/convert-clap.py build/models/clap build/onnx --onnx
    build/models/venv/bin/python scripts/convert-maest.py build/models/maest build/onnx --onnx

`build/models` comes from `scripts/get-models.sh --keep`, which only makes it while a model is missing from `Models`. On 65 songs and loops,
ONNX and Core ML gave the same suggested genres, vibe words and closest songs, and vectors with a similarity of at least 0.9999.

## Large libraries

Tested with 100,000 files. Grouping, sorting, searching and matching run off the main thread
(`Refresher` in `Idle.swift` spaces them out), vibe vectors have their own database table and one block
of memory (2 KB a song), and the song list is an `NSTableView`, because SwiftUI's `Table` compares
every row on each change.

## Layout

- `Sources/MusicCore`: analysis, scanning, storage and service clients. What it needs from Apple's frameworks is behind the
  interfaces in `Platform/Interfaces.swift`, provided by `Platform/Apple`
- `Sources/VibeCheck`: the SwiftUI app
- `Models`: the converted CLAP and MAEST models, the directions of the vibe scales and the names of MAEST's styles
- `Sources/music-analyze`: command-line tool for single files, similarity lookups and benchmarks

## Detection accuracy

The benchmark layers GarageBand's labelled Apple Loops into mixes. On the held-out half (118):
BPM exact 91% (100% allowing half/double time); key exact 81%, exact or mix-compatible 88%.
Loops repeat perfectly, so expect lower BPM accuracy on live recordings.

The tempo is the one whose beats, and groups of two, four and eight of them, repeat most strongly, leaning toward 112 BPM
to choose between half and double time. A tempo a third or a quarter away wins if it fits at least 10% better.

The key comes from two small convolutional networks (`KeyNetwork`, 45,000 weights each) that look at a spectrum
with three bands to the semitone and score every key with the same weights. They were trained in PyTorch on random
mixes of the other half's loops (55%) and 500 generated chord progressions (45%), all transposed at random, with
random equalization, noise and drums. Loops are weighted to 60% minor; the progressions are half major,
which the loops have few of. On 100 more progressions 96% are exact. Of 57 songs with key tags, nearly
all of them minor house, 44 match the tag exactly and 50 are mix-compatible.

    python3 scripts/benchmark-manifest.py build/benchmark.json
    swift run -c release music-analyze --benchmark build/benchmark.json
