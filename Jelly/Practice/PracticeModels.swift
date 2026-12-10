import Foundation

public struct PracticeKeyChangePoint: Codable, Sendable, Equatable, Hashable {
    public let time: TimeInterval
    public let effectiveKey: String
}

public struct PracticeTimeSigPoint: Codable, Sendable, Equatable, Hashable {
    public let time: TimeInterval
    public let numerator: Int
    public let denominator: Int
}

public struct PracticeStemDescriptor: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let category: String?
    public let isClick: Bool
    public let isGuide: Bool
    public let defaultVolume: Float
    public let defaultPan: Float
    public let fileSizeBytes: Int64?

    public init(
        id: String,
        name: String,
        category: String? = nil,
        isClick: Bool = false,
        isGuide: Bool = false,
        defaultVolume: Float = 0.80,
        defaultPan: Float = 0.0,
        fileSizeBytes: Int64? = nil
    ) {
        self.id = id
        self.name = name
        self.category = category
        self.isClick = isClick
        self.isGuide = isGuide
        self.defaultVolume = defaultVolume
        self.defaultPan = defaultPan
        self.fileSizeBytes = fileSizeBytes
    }

    public var displayName: String {
        PracticeStemNaming.abbreviatedName(for: name, isClick: isClick, isGuide: isGuide)
    }
}

public enum PracticeStemNaming {
    private static let table: [String: String] = [
        "click track": "Click",
        "click": "Click",
        "pad": "Pad",
        "subclick accent": "Accent",
        "subclick quarter": "1/4",
        "subclick 8th": "1/8",
        "subclick 16th": "1/16",
        "md": "MD",
        "cowbell": "Cowbell",
        "md custom": "MD Custom",
        "guide (non-dynamic)": "Guide C",
        "md my voice": "My Voice",
        "guide (dynamic)": "Guide",
        "guide": "Guide",
        "sections": "Sections",
        "name your track": "NYT",
        "drums": "Drums",
        "drums 1": "Drums 1",
        "drums 2": "Drums 2",
        "aux drums": "AuxDrums",
        "drums (live)": "Drums",
        "aux drums (live)": "AxDrm(Lv)",
        "percussion": "Perc",
        "percussion 1": "Perc 1",
        "percussion 2": "Perc 2",
        "percussion 3": "Perc 3",
        "percussion 4": "Perc 4",
        "perc (live)": "Perc",
        "perc (live) 1": "Perc (L1)",
        "perc (live) 2": "Perc (L2)",
        "loop": "Loop",
        "loop 1": "Loop 1",
        "loop 2": "Loop 2",
        "loop 3": "Loop 3",
        "loop 4": "Loop 4",
        "synth loop": "SynLoop",
        "synth loop 1": "SynLoop 1",
        "synth loop 2": "SynLoop 2",
        "fx": "FX",
        "fx 1": "FX 1",
        "fx 2": "FX 2",
        "synth fx": "SFX",
        "tambourine": "Tamb",
        "tambourine 1": "Tamb 1",
        "tambourine 2": "Tamb 2",
        "suspended cymbals": "Cymbals",
        "crash cymbals": "Crsh Cym",
        "shaker": "Shaker",
        "stomps": "Stomps",
        "claps": "Claps",
        "toms": "Toms",
        "congas": "Congas",
        "bongo": "Bongo",
        "djembe": "Djembe",
        "cajon": "Cajon",
        "steel drums": "SD",
        "timbales": "Timbale",
        "chimes": "Chimes",
        "bar chimes": "Bar Chime",
        "beatbox": "Beatbox",
        "timpani": "Timp",
        "turntables": "TT",
        "snaps": "Snaps",
        "brushes": "Brushes",
        "sleigh bells": "SleighBel",
        "bass": "Bass",
        "bass 1": "Bass 1",
        "bass 2": "Bass 2",
        "synth bass": "SBass",
        "synth bass 1": "SBass 1",
        "synth bass 2": "SBass 2",
        "upright bass": "Upright",
        "acoustic guitar": "AG",
        "acoustic guitar 1": "AG 1",
        "acoustic guitar 2": "AG 2",
        "acoustic guitar 3": "AG 3",
        "acoustic guitar group": "AG Group",
        "12 strings": "12 String",
        "mandolin 1": "Mando 1",
        "mandolin": "Mando",
        "mandolin 2": "Mando 2",
        "electric guitar 1": "EG 1",
        "electric guitar 2": "EG 2",
        "electric guitar 3": "EG 3",
        "electric guitar 4": "EG 4",
        "electric guitar 5": "EG 5",
        "electric guitar 6": "EG 6",
        "electric guitar 7": "EG 7",
        "electric guitar 8": "EG 8",
        "electric guitar 9": "EG 9",
        "electric guitar 10": "EG 10",
        "electric guitar 11": "EG 11",
        "electric guitar 12": "EG 12",
        "electric guitar group": "EGs",
        "electric guitar group 1": "EGs 1",
        "electric guitar group 2": "EGs 2",
        "electric guitar": "EG",
        "slide guitar": "Slide Gtr",
        "lap steel": "Lap St",
        "lap steel 1": "Lap St 1",
        "lap steel 2": "Lap St 2",
        "ebow": "EBow",
        "tremolo": "Tremolo",
        "guitars": "Guitars",
        "piano": "Piano",
        "piano 1": "Piano 1",
        "piano 2": "Piano 2",
        "piano 3": "Piano 3",
        "electric piano": "EP",
        "piano fx": "Piano FX",
        "cp 70": "CP 70",
        "clav": "Clav",
        "rhodes": "Rhodes",
        "mellotron": "Mellotr",
        "wurli": "Wurli",
        "organ": "Organ",
        "organ 1": "Organ 1",
        "organ 2": "Organ 2",
        "keys": "Keys",
        "keys 1": "Keys 1",
        "keys 2": "Keys 2",
        "keys 3": "Keys 3",
        "keys 4": "Keys 4",
        "keys 5": "Keys 5",
        "keys 6": "Keys 6",
        "keys 7": "Keys 7",
        "keys 8": "Keys 8",
        "keys 9": "Keys 9",
        "keys 10": "Keys 10",
        "keys group": "Keys Grp",
        "arps": "Arps",
        "arps 1": "Arps 1",
        "arps 2": "Arps 2",
        "synth lead": "Synth Ld",
        "synth strings": "Synth Str",
        "synth pad": "Synth Pad",
        "synth horns": "Synth Hrn",
        "synth bells": "Synth Bel",
        "synth group": "Synth Grp",
        "vocoder": "Vocoder",
        "vibes": "Vibes",
        "marimba": "Marimba",
        "glockenspiel": "Glock",
        "bells": "Bells",
        "harp": "Harp",
        "orchestra": "Orch",
        "strings": "Strings",
        "strings 1": "String1",
        "strings 2": "String2",
        "strings 3": "String3",
        "strings 4": "String4",
        "violin": "Violin",
        "violin 1": "Violin 1",
        "violin 2": "Violin 2",
        "violin 3": "Violin 3",
        "viola": "Viola",
        "viola 1": "Viola 1",
        "viola 2": "Viola 2",
        "viola 3": "Viola 3",
        "cello": "Cello",
        "cello 1": "Cello 1",
        "cello 2": "Cello 2",
        "cello 3": "Cello 3",
        "double bass": "Dbl Bass",
        "fiddle": "Fiddle",
        "horns": "Horns",
        "horns 1": "Horns 1",
        "horns 2": "Horns 2",
        "brass": "Brass",
        "trumpet": "Trumpet",
        "trumpet 1": "Trumpet 1",
        "trumpet 2": "Trumpet 2",
        "saxophone": "Sax",
        "saxophone 1": "Sax 1",
        "saxophone 2": "Sax 2",
        "french horn": "Fr Hrn",
        "trombone": "Trmb",
        "tuba": "Tuba",
        "woodwinds": "Woodwinds",
        "flute": "Flute",
        "oboe": "Oboe",
        "clarinet": "Clarinet",
        "accordion": "Acord",
        "banjo": "Banjo",
        "harmonica": "Harmnic",
        "vocals": "Vocals",
        "soprano": "Soprano",
        "alto": "Alto",
        "tenor": "Tenor",
        "baritone": "Barit",
        "background vocals": "BGVS",
        "background vocals 1": "BGVS 1",
        "background vocals 2": "BGVS 2",
        "background vocals 3": "BGVS 3",
        "background vocals 4": "BGVS 4",
        "background vocals 5": "BGVS 5",
        "background vocals 6": "BGVS 6",
        "choir": "Choir",
        "choir 1": "Choir 1",
        "choir 2": "Choir 2",
        "choir 3": "Choir 3",
        "oohs": "Oohs",
        "background vocals fx": "BGVS FX",
        "background vocals fx 1": "BgvsFx1",
        "background vocals fx 2": "BgvsFx2",
        "vocal loop": "VoxLoop",
        "vocal fx": "Vox FX",
        "voxchop": "VoxChop",
        "lead vocal": "LV",
        "lead vocal 1": "LV 1",
        "lead vocal 2": "LV 2",
        "lead vocal 3": "LV 3",
        "band": "Bnd",
        "master": "Master",
        "tracks": "Tracks",
        "original song": "Original",
        "rhythm": "Rhythm",
        "whistle": "Whistle",
        "bagpipes": "Pipes",
        "harmonium": "HM",
        "sitar": "Sitar"
    ]

    private static let orderTable: [String: Int] = [
        "click track": 1, "click": 1, "pad": 2, "subclick accent": 3,
        "subclick quarter": 4, "subclick 8th": 5, "subclick 16th": 6, "md": 7,
        "cowbell": 8, "md custom": 9, "guide (non-dynamic)": 10, "md my voice": 11,
        "guide (dynamic)": 12, "guide": 12, "sections": 13, "name your track": 14,
        "drums": 15, "drums 1": 16, "drums 2": 17, "aux drums": 18,
        "drums (live)": 19, "aux drums (live)": 20, "percussion": 21,
        "percussion 1": 22, "percussion 2": 23, "percussion 3": 24, "percussion 4": 25,
        "perc (live)": 26, "perc (live) 1": 27, "perc (live) 2": 28,
        "loop": 29, "loop 1": 30, "loop 2": 31, "loop 3": 32, "loop 4": 33,
        "synth loop": 34, "synth loop 1": 35, "synth loop 2": 36,
        "fx": 37, "fx 1": 38, "fx 2": 39, "synth fx": 40,
        "tambourine": 41, "tambourine 1": 42, "tambourine 2": 43,
        "suspended cymbals": 44, "crash cymbals": 45, "shaker": 46, "stomps": 47,
        "claps": 48, "toms": 49, "congas": 50, "bongo": 51, "djembe": 52,
        "cajon": 53, "steel drums": 54, "timbales": 55, "chimes": 56,
        "bar chimes": 57, "beatbox": 58, "timpani": 59, "turntables": 60,
        "snaps": 61, "brushes": 62, "sleigh bells": 63, "janggu": 64, "gayageum": 65,
        "bass": 66, "bass 1": 67, "bass 2": 68,
        "synth bass": 69, "synth bass 1": 70, "synth bass 2": 71, "upright bass": 72,
        "acoustic guitar": 73, "acoustic guitar 1": 74, "acoustic guitar 2": 75, "acoustic guitar 3": 76,
        "acoustic guitar group": 77, "acoustic guitars": 77, "acoustic guitars group": 77,
        "12 strings": 78, "cuatro": 79,
        "mandolin 1": 80, "mandolin": 81, "mandolin 2": 82,
        "bouzouki": 83, "bouzouk 1": 84, "bouzouki 2": 85,
        "dobro 1": 86, "dobro 2": 87, "dobro 3": 88,
        "dulcimer": 89, "dulcimer 1": 90, "dulcimer 2": 91,
        "ukulele": 92, "ukulele 1": 93, "ukulele 2": 94,
        "electric guitar 1": 95, "electric guitar 2": 96, "electric guitar 3": 97, "electric guitar 4": 98,
        "electric guitar 5": 99, "electric guitar 6": 100, "electric guitar 7": 101, "electric guitar 8": 102,
        "electric guitar 9": 103, "electric guitar 10": 104, "electric guitar 11": 105, "electric guitar 12": 106,
        "electric guitar group": 107, "electric guitars group": 107, "electric guitars": 107,
        "electric guitar group 1": 108, "electric guitar group 2": 109, "electric guitar": 110,
        "slide guitar": 111, "lap steel": 112, "lap steel 1": 113, "lap steel 2": 114,
        "ebow": 115, "tremolo": 116, "guitars": 117,
        "piano": 118, "piano 1": 119, "piano 2": 120, "piano 3": 121,
        "electric piano": 122, "electric piano 1": 122, "electric piano 2": 122,
        "piano fx": 123, "cp 70": 124, "clav": 125, "rhodes": 126,
        "mellotron": 127, "wurli": 128,
        "organ": 129, "organ 1": 130, "organ 2": 131, "b3": 129, "theremin": 132,
        "keys": 133, "keys 1": 134, "keys 2": 135, "keys 3": 136, "keys 4": 137,
        "keys 5": 138, "keys 6": 139, "keys 7": 140, "keys 8": 141, "keys 9": 142,
        "keys 10": 143, "keys group": 144,
        "arps": 145, "arps 1": 146, "arps 2": 147,
        "synth lead": 148, "synth": 148, "synth 1": 148, "synth 2": 148, "synth 3": 148,
        "synth strings": 149, "synth pad": 150, "synth horns": 151,
        "synth bells": 152, "synth group": 153, "vocoder": 154,
        "vibes": 155, "marimba": 156, "glockenspiel": 157, "bells": 158, "harp": 159,
        "orchestra": 160, "strings": 161, "strings 1": 162, "strings 2": 163,
        "strings 3": 164, "strings 4": 165,
        "violin": 166, "violin 1": 167, "violin 2": 168, "violin 3": 169,
        "viola": 170, "viola 1": 171, "viola 2": 172, "viola 3": 173,
        "cello": 174, "cello 1": 175, "cello 2": 176, "cello 3": 177,
        "double bass": 178, "double bass 1": 179, "double bass 2": 180, "double bass 3": 181,
        "fiddle": 182, "horns": 183, "horns 1": 184, "horns 2": 185, "brass": 186,
        "trumpet": 187, "trumpet 1": 188, "trumpet 2": 189, "trumpet 3": 190,
        "saxophone": 191, "sax": 191, "saxophone 1": 192, "saxophone 2": 193, "saxophone 3": 194,
        "french horn": 195, "french horn 1": 196, "french horn 2": 197, "french horn 3": 198,
        "trombone": 199, "trombone 1": 200, "trombone 2": 201, "trombone 3": 202,
        "tuba": 203, "tuba 1": 204, "tuba 2": 205, "tuba 3": 206,
        "woodwinds": 207, "flute": 208, "flute 1": 209, "flute 2": 210, "flute 3": 211,
        "daegeum": 212, "piri": 213, "oboe": 214,
        "clarinet": 215, "clarinet 1": 216, "clarinet 2": 217, "clarinet 3": 218,
        "accordion": 219, "accordion 1": 220, "accordion 2": 221,
        "banjo": 222, "banjo 1": 223, "banjo 2": 224,
        "guiro": 225, "harmonium": 226, "sitar": 227,
        "guzheng": 228, "guzheng 1": 229, "guzheng 2": 230,
        "rubab": 231, "lyre": 232, "whistle": 233, "bagpipes": 234, "harmonica": 235,
        "vocals": 236, "soprano": 237, "soprano 1": 238, "soprano 2": 239,
        "alto": 240, "alto 1": 241, "alto 2": 242,
        "tenor": 243, "tenor 1": 244, "tenor 2": 245, "tenor 3": 246, "baritone": 247,
        "background vocals": 248, "bgvs": 248, "bgv": 248,
        "background vocals 1": 249, "background vocals 2": 250, "background vocals 3": 251,
        "background vocals 4": 252, "background vocals 5": 253, "background vocals 6": 254,
        "choir": 255, "choir 1": 256, "choir 2": 257, "choir 3": 258,
        "kids": 259, "oohs": 260, "oohs 1": 261, "oohs 2": 262, "oohs 3": 263,
        "background vocals fx": 264, "background vocals fx 1": 265,
        "background vocals fx 2": 266, "background vocals fx 3": 267, "background vocals fx 4": 268,
        "vocal loop": 269, "vocal fx": 270, "voxchop": 271, "spoken word": 272,
        "lead vocal": 273, "lead vocals": 273, "lead vocal 1": 274, "lead vocal 2": 275, "lead vocal 3": 276,
        "band": 277, "master": 278, "stereo click + tracks": 279,
        "left": 280, "right": 281, "tracks": 282, "original song": 283,
        "midi out": 284, "lead sheet": 286, "full score": 287, "rhythm": 288
    ]

    public static func playbackOrder(for name: String, isClick: Bool, isGuide: Bool, category: String?) -> Int {
        if isClick { return 1 }
        if isGuide { return 12 }
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        if let ord = orderTable[key] { return ord }
        let catRank: Int = {
            switch category?.lowercased() {
            case "click": return 0
            case "guide": return 1
            case "drums": return 2
            case "percussion": return 3
            case "loops": return 4
            case "fx": return 5
            case "bass": return 6
            case "synth_bass": return 7
            case "acoustic_guitars": return 8
            case "electric_guitars": return 9
            case "piano": return 10
            case "organs": return 11
            case "keys": return 12
            case "arps": return 13
            case "synths": return 14
            case "orchestral": return 15
            case "vocals": return 16
            default: return 17
            }
        }()
        return catRank * 1000
    }

    public static func sortStems(_ stems: [PracticeStemDescriptor]) -> [PracticeStemDescriptor] {
        stems.sorted { a, b in
            let roleA = a.isClick ? 0 : (a.isGuide ? 1 : 2)
            let roleB = b.isClick ? 0 : (b.isGuide ? 1 : 2)
            if roleA != roleB { return roleA < roleB }
            let ordA = playbackOrder(for: a.name, isClick: a.isClick, isGuide: a.isGuide, category: a.category)
            let ordB = playbackOrder(for: b.name, isClick: b.isClick, isGuide: b.isGuide, category: b.category)
            if ordA != ordB { return ordA < ordB }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    public static func abbreviatedName(for trackName: String, isClick: Bool, isGuide: Bool) -> String {
        if isClick { return "Click" }
        if isGuide { return "Guide" }
        let trimmed = trackName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trackName }

        let key = trimmed
            .lowercased()
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")

        if let abbr = table[key] {
            return abbr
        }

        let replacements: [(pattern: String, template: String)] = [
            (#"(?i)^electric\s+guitars?\s+group(\s*\d+)?$"#, "EGs$1"),
            (#"(?i)^electric\s+guitars?(\s*\d+)?$"#, "EG$1"),
            (#"(?i)^elec\.?\s+guitars?(\s*\d+)?$"#, "EG$1"),
            (#"(?i)^acoustic\s+guitars?\s+group$"#, "AG Group"),
            (#"(?i)^acoustic\s+guitars?(\s*\d+)?$"#, "AG$1"),
            (#"(?i)^ac\.?\s+guitars?(\s*\d+)?$"#, "AG$1"),
            (#"(?i)^background\s+vocals?\s+fx(\s*\d+)?$"#, "BGVS FX$1"),
            (#"(?i)^background\s+vocals?(\s*\d+)?$"#, "BGVS$1"),
            (#"(?i)^lead\s+vocals?(\s*\d+)?$"#, "LV$1"),
            (#"(?i)^synth\s+bass(\s*\d+)?$"#, "SBass$1"),
            (#"(?i)^electric\s+piano(\s*\d+)?$"#, "EP$1"),
            (#"(?i)^percussion(\s*\d+)?$"#, "Perc$1"),
            (#"(?i)^tambourine(\s*\d+)?$"#, "Tamb$1"),
            (#"(?i)^saxophone(\s*\d+)?$"#, "Sax$1"),
            (#"(?i)^trombone(\s*\d+)?$"#, "Trmb$1"),
            (#"(?i)^french\s+horn(\s*\d+)?$"#, "Fr Hrn$1"),
            (#"(?i)^mandolin(\s*\d+)?$"#, "Mando$1"),
            (#"(?i)^double\s+bass(\s*\d+)?$"#, "Dbl Bass$1"),
            (#"(?i)^synth\s+strings(\s*\d+)?$"#, "Synth Str$1"),
            (#"(?i)^synth\s+lead(\s*\d+)?$"#, "Synth Ld$1"),
            (#"(?i)^synth\s+horns?(\s*\d+)?$"#, "Synth Hrn$1"),
            (#"(?i)^synth\s+bells?(\s*\d+)?$"#, "Synth Bel$1"),
            (#"(?i)^synth\s+loop(\s*\d+)?$"#, "SynLoop$1"),
            (#"(?i)^glockenspiel(\s*\d+)?$"#, "Glock$1")
        ]

        for rule in replacements {
            if let regex = try? NSRegularExpression(pattern: rule.pattern),
               let match = regex.firstMatch(in: key, range: NSRange(key.startIndex..., in: key)),
               match.range.location == 0 {
                return regex.stringByReplacingMatches(in: key, range: NSRange(key.startIndex..., in: key), withTemplate: rule.template)
                    .trimmingCharacters(in: .whitespaces)
            }
        }

        return trimmed
    }
}

public struct PracticeSongManifest: Identifiable, Codable, Sendable, Equatable {
    public var id: UUID { songId }
    public let songId: UUID
    public let title: String
    public let duration: TimeInterval
    public let bpm: Double
    public let originalKey: String
    public let effectiveKey: String
    public let timeSignatureNumerator: Int
    public let timeSignatureDenominator: Int
    public let revisionHash: String?
    public let keyChanges: [PracticeKeyChangePoint]
    public let timeSignatureChanges: [PracticeTimeSigPoint]
    public let stems: [PracticeStemDescriptor]

    public init(
        songId: UUID,
        title: String,
        duration: TimeInterval,
        bpm: Double,
        originalKey: String,
        effectiveKey: String,
        timeSignatureNumerator: Int = 4,
        timeSignatureDenominator: Int = 4,
        revisionHash: String? = nil,
        keyChanges: [PracticeKeyChangePoint] = [],
        timeSignatureChanges: [PracticeTimeSigPoint] = [],
        stems: [PracticeStemDescriptor]
    ) {
        self.songId = songId
        self.title = title
        self.duration = duration
        self.bpm = bpm
        self.originalKey = originalKey
        self.effectiveKey = effectiveKey
        self.timeSignatureNumerator = timeSignatureNumerator
        self.timeSignatureDenominator = timeSignatureDenominator
        self.revisionHash = revisionHash
        self.keyChanges = keyChanges
        self.timeSignatureChanges = timeSignatureChanges
        self.stems = stems
    }
}

public struct PracticeSetManifest: Codable, Sendable, Equatable {
    public let schemaVersion: Int
    public let setlistId: UUID
    public let setlistName: String
    public let generatedAt: Date?
    public let songs: [PracticeSongManifest]

    public func songManifest(for songId: UUID) -> PracticeSongManifest? {
        songs.first(where: { $0.songId == songId })
    }
}

public struct PracticePrepareStatus: Codable, Sendable, Equatable {
    public let status: String // "preparing", "ready", "error"
    public let completedSongs: Int
    public let totalSongs: Int
    public let currentSongTitle: String?
    public let errorMessage: String?
}

public enum PracticeAutoMixPreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case full
    case drums
    case bass
    case piano
    case acousticGuitar
    case electricGuitar
    case custom

    public var id: String { rawValue }

    public static var selectablePresets: [PracticeAutoMixPreset] {
        [.full, .drums, .bass, .piano, .acousticGuitar, .electricGuitar]
    }

    public var displayName: String {
        switch self {
        case .full: return "Full Mix"
        case .drums: return "Drums"
        case .bass: return "Bass"
        case .piano: return "Piano"
        case .acousticGuitar: return "Acoustic Guitar"
        case .electricGuitar: return "Electric Guitar"
        case .custom: return "Custom"
        }
    }

    /// Returns true if the given stem should be muted when this preset is applied.
    public func shouldMuteStem(_ stem: PracticeStemDescriptor) -> Bool {
        if stem.isClick || stem.isGuide { return false }
        let n = stem.name.lowercased()
        let cat = (stem.category ?? "").lowercased()

        switch self {
        case .full, .custom:
            return false
        case .drums:
            return Self.containsAny(n, ["drum", "kick", "snare", "tom", "hat", "cymb", "oh", "perc", "shaker", "tamb", "loop"]) || cat == "drums" || cat == "percussion"
        case .bass:
            return Self.containsAny(n, ["bass", "sub"]) || cat == "bass"
        case .piano:
            // Mute only Piano tracks; leave Keys, Synth, Pad, Organ, Rhodes, EP unmuted.
            if Self.containsAny(n, ["keys", "synth", "pad", "organ", "rhodes", "ep", "wurli", "clav"]) {
                return false
            }
            return Self.containsAny(n, ["piano", "grand", "upright"]) || cat == "piano"
        case .acousticGuitar:
            return Self.containsAny(n, ["acoustic", "ac gtr", "ac guitar", "ag ", "ag1", "ag2", "ag3"]) || n == "ag" || cat == "acoustic"
        case .electricGuitar:
            if Self.containsAny(n, ["acoustic", "ac gtr", "ac guitar", "ag ", "ag1", "ag2"]) || n == "ag" {
                return false
            }
            return Self.containsAny(n, ["electric", "elec", "eg ", "eg1", "eg2", "eg3", "eg4", "gtr", "guitar"]) || n == "eg" || cat == "electric"
        }
    }

    private static func containsAny(_ haystack: String, _ needles: [String]) -> Bool {
        needles.contains { haystack.contains($0) }
    }
}

public struct PracticeStemMixState: Codable, Sendable, Equatable {
    public var volume: Float
    public var pan: Float
    public var isMuted: Bool
    public var isSoloed: Bool

    public init(volume: Float = 0.80, pan: Float = 0.0, isMuted: Bool = false, isSoloed: Bool = false) {
        self.volume = volume
        self.pan = pan
        self.isMuted = isMuted
        self.isSoloed = isSoloed
    }
}

public struct PracticeSongMixState: Codable, Sendable, Equatable {
    public var masterVolume: Float
    public var playbackSpeed: Double
    public var autoMixPreset: PracticeAutoMixPreset
    public var stemsById: [String: PracticeStemMixState]

    public init(
        masterVolume: Float = 0.80,
        playbackSpeed: Double = 1.0,
        autoMixPreset: PracticeAutoMixPreset = .full,
        stemsById: [String: PracticeStemMixState] = [:]
    ) {
        self.masterVolume = masterVolume
        self.playbackSpeed = playbackSpeed
        self.autoMixPreset = autoMixPreset
        self.stemsById = stemsById
    }
}

public enum PracticeDownloadState: Equatable, Sendable {
    case idle
    case preparing(String)
    case downloading(progress: Double, detail: String)
    case completed(String)
    case failed(String)

    public var isActive: Bool {
        switch self {
        case .preparing, .downloading: return true
        default: return false
        }
    }
}
