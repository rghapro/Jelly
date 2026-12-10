import Foundation
import JellyChartKit

public enum LibrarySongSource: String, Codable, Sendable {
    case peanutButterSync
    case imported
    case demo
    case cloudSync
}

public struct LibrarySongEntry: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var sourceSongId: UUID?
    public var title: String
    public var artist: String
    public var baseKey: String
    public var bpm: Double
    public var timeSignatureNumerator: Int
    public var timeSignatureDenominator: Int
    public var sections: [ArrangementSectionRef]
    public var hasPdf: Bool
    public var revisionHash: String?
    public var source: LibrarySongSource
    public var dateAdded: Date
    public var lastOpenedAt: Date?

    public init(
        id: UUID = UUID(),
        sourceSongId: UUID? = nil,
        title: String,
        artist: String = "",
        baseKey: String = "C",
        bpm: Double = 120,
        timeSignatureNumerator: Int = 4,
        timeSignatureDenominator: Int = 4,
        sections: [ArrangementSectionRef] = [],
        hasPdf: Bool = false,
        revisionHash: String? = nil,
        source: LibrarySongSource = .imported,
        dateAdded: Date = Date(),
        lastOpenedAt: Date? = nil
    ) {
        self.id = id
        self.sourceSongId = sourceSongId
        self.title = title
        self.artist = artist
        self.baseKey = baseKey
        self.bpm = bpm
        self.timeSignatureNumerator = timeSignatureNumerator
        self.timeSignatureDenominator = timeSignatureDenominator
        self.sections = sections
        self.hasPdf = hasPdf
        self.revisionHash = revisionHash
        self.source = source
        self.dateAdded = dateAdded
        self.lastOpenedAt = lastOpenedAt
    }
}

public struct LocalSetlistItem: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var librarySongId: UUID
    public var overrideKey: String?
    public var overrideBpm: Double?

    public init(
        id: UUID = UUID(),
        librarySongId: UUID,
        overrideKey: String? = nil,
        overrideBpm: Double? = nil
    ) {
        self.id = id
        self.librarySongId = librarySongId
        self.overrideKey = overrideKey
        self.overrideBpm = overrideBpm
    }
}

public struct LocalSetlist: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var createdAt: Date
    public var updatedAt: Date
    public var items: [LocalSetlistItem]

    public init(
        id: UUID = UUID(),
        name: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        items: [LocalSetlistItem] = []
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.items = items
    }
}

@MainActor
public final class LibraryStore: ObservableObject {
    public static let shared = LibraryStore()

    @Published public private(set) var songs: [LibrarySongEntry] = []
    @Published public private(set) var setlists: [LocalSetlist] = []

    private let fileManager = FileManager.default

    private var rootDirectory: URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        let dir = base.appendingPathComponent("JellyLibrary", isDirectory: true)
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private var chartsDirectory: URL {
        let dir = rootDirectory.appendingPathComponent("Charts", isDirectory: true)
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private var indexURL: URL {
        rootDirectory.appendingPathComponent("library_index.json")
    }

    private var setlistsURL: URL {
        rootDirectory.appendingPathComponent("custom_sets.json")
    }

    private init() {
        loadFromDisk()
    }

    // MARK: - Persistence

    private func loadFromDisk() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        if let data = try? Data(contentsOf: indexURL),
           let decoded = try? decoder.decode([LibrarySongEntry].self, from: data) {
            self.songs = decoded
        }
        if let data = try? Data(contentsOf: setlistsURL),
           let decoded = try? decoder.decode([LocalSetlist].self, from: data) {
            self.setlists = decoded
        }
    }

    private func saveSongsIndex() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(songs) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    private func saveSetlists() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(setlists) {
            try? data.write(to: setlistsURL, options: .atomic)
        }
    }

    // MARK: - Songs

    public func song(withId id: UUID) -> LibrarySongEntry? {
        songs.first { $0.id == id }
    }

    @discardableResult
    public func upsertSong(
        from summary: ChartSetlistSongSummary,
        chart: SongChart,
        pdfData: Data? = nil,
        musicXmlData: Data? = nil,
        source: LibrarySongSource
    ) -> LibrarySongEntry {
        let now = Date()
        let normTitle = (summary.title.isEmpty ? chart.title : summary.title)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let normArtist = (summary.artist.isEmpty ? chart.artist : summary.artist)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedBaseKey = chart.baseKey.isEmpty ? summary.originalKey : chart.baseKey
        let resolvedSections: [ArrangementSectionRef] = summary.sections.isEmpty
            ? chart.sections.map { ArrangementSectionRef(id: $0.id, name: $0.name, abbreviation: $0.abbreviation) }
            : summary.sections
        let isPdf = (chart.sourceFormat == .pdf) || (pdfData != nil) || summary.hasPdf
        let revHash = chart.revisionHash.isEmpty ? summary.chartRevisionHash : chart.revisionHash

        let existingIndex = songs.firstIndex { existing in
            if existing.id == summary.songId { return true }
            if let sId = summary.sourceSongId, existing.sourceSongId == sId { return true }
            if let revHash, !revHash.isEmpty,
               existing.revisionHash == revHash,
               existing.title.caseInsensitiveCompare(normTitle) == .orderedSame,
               existing.artist.caseInsensitiveCompare(normArtist) == .orderedSame {
                return true
            }
            return false
        }

        let entryId = existingIndex.map { songs[$0].id } ?? summary.songId
        let entry = LibrarySongEntry(
            id: entryId,
            sourceSongId: summary.sourceSongId ?? existingIndex.flatMap { songs[$0].sourceSongId },
            title: normTitle.isEmpty ? "Untitled" : normTitle,
            artist: normArtist,
            baseKey: resolvedBaseKey.isEmpty ? "C" : resolvedBaseKey,
            bpm: summary.bpm > 0 ? summary.bpm : 120,
            timeSignatureNumerator: max(1, summary.timeSignatureNumerator),
            timeSignatureDenominator: max(1, summary.timeSignatureDenominator),
            sections: resolvedSections,
            hasPdf: isPdf,
            revisionHash: revHash,
            source: existingIndex.map { songs[$0].source } ?? source,
            dateAdded: existingIndex.map { songs[$0].dateAdded } ?? now,
            lastOpenedAt: existingIndex.flatMap { songs[$0].lastOpenedAt }
        )

        if let idx = existingIndex {
            songs[idx] = entry
        } else {
            songs.append(entry)
        }

        saveChartData(chart, for: entry.id)
        if let pdfData {
            savePDFData(pdfData, for: entry.id)
        }
        if let musicXmlData {
            saveMusicXmlData(musicXmlData, for: entry.id)
        }
        saveSongsIndex()
        return entry
    }

    @discardableResult
    public func importFile(from url: URL) throws -> (songs: [LibrarySongEntry], setlist: LocalSetlist?) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }

        let ext = url.pathExtension.lowercased()
        if ext == "jellyset" {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let bundle = try decoder.decode(JellySetlistBundle.self, from: data)
            var importedEntries: [LibrarySongEntry] = []
            var items: [LocalSetlistItem] = []
            for summary in bundle.songs {
                if let chart = bundle.charts[summary.songId.uuidString] {
                    let entry = upsertSong(from: summary, chart: chart, pdfData: nil, source: .imported)
                    importedEntries.append(entry)
                    let trimmedKey = summary.effectiveKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    items.append(LocalSetlistItem(
                        librarySongId: entry.id,
                        overrideKey: trimmedKey.isEmpty ? nil : trimmedKey,
                        overrideBpm: summary.bpm > 0 ? summary.bpm : nil
                    ))
                }
            }
            if let vCharts = bundle.variantCharts {
                for (key, vChart) in vCharts {
                    if let vid = UUID(uuidString: key) {
                        saveVariantChart(vChart, forVariantId: vid)
                    }
                }
            }
            if let vXmls = bundle.variantMusicXml {
                for (key, xmlText) in vXmls {
                    if let vid = UUID(uuidString: key),
                       let xmlData = xmlText.data(using: .utf8) {
                        saveVariantMusicXml(xmlData, forVariantId: vid)
                    }
                }
            }
            let now = Date()
            if let idx = setlists.firstIndex(where: { $0.id == bundle.setlistId }) {
                setlists[idx].name = bundle.setlistName
                setlists[idx].items = items
                setlists[idx].updatedAt = now
                saveSetlists()
                return (importedEntries, setlists[idx])
            } else {
                let setlist = LocalSetlist(
                    id: bundle.setlistId,
                    name: bundle.setlistName,
                    createdAt: now,
                    updatedAt: now,
                    items: items
                )
                setlists.insert(setlist, at: 0)
                saveSetlists()
                return (importedEntries, setlist)
            }
        }

        if ext == "pdf" {
            let pdfData = try Data(contentsOf: url)
            let title = url.deletingPathExtension().lastPathComponent
            let chart = SongChart(
                title: title,
                artist: "",
                baseKey: "C",
                sourceFormat: .pdf,
                sections: [],
                pdfFilename: url.lastPathComponent
            )
            let summary = ChartSetlistSongSummary(
                songId: chart.id,
                title: title,
                artist: "",
                bpm: 120,
                originalKey: "C",
                effectiveKey: "C",
                transposeSemitones: 0,
                sections: [],
                chartRevisionHash: chart.revisionHash,
                hasPdf: true
            )
            let entry = upsertSong(from: summary, chart: chart, pdfData: pdfData, source: .imported)
            return ([entry], nil)
        }

        if ext == "musicxml" || ext == "xml" {
            let xmlData = try Data(contentsOf: url)
            let title = url.deletingPathExtension().lastPathComponent
            let chart = SongChart(
                title: title,
                artist: "",
                baseKey: "C",
                sourceFormat: .musicXml,
                sections: [],
                musicXmlFilename: url.lastPathComponent
            )
            let summary = ChartSetlistSongSummary(
                songId: chart.id,
                title: title,
                artist: "",
                bpm: 120,
                originalKey: "C",
                effectiveKey: "C",
                transposeSemitones: 0,
                sections: [],
                chartRevisionHash: chart.revisionHash,
                hasPdf: false
            )
            let entry = upsertSong(from: summary, chart: chart, pdfData: nil, musicXmlData: xmlData, source: .imported)
            return ([entry], nil)
        }

        let chart: SongChart
        if ext == "jellychart" {
            let data = try Data(contentsOf: url)
            chart = try JSONDecoder().decode(SongChart.self, from: data)
        } else {
            let text = try String(contentsOf: url, encoding: .utf8)
            let fallbackTitle = url.deletingPathExtension().lastPathComponent
            let isChordPro = text.contains("{") || text.range(of: #"\[[A-G][#b♯♭]?[^\]]*\]"#, options: .regularExpression) != nil
            chart = isChordPro
                ? ChordProParser.parse(text, defaultTitle: fallbackTitle, defaultKey: "C")
                : PlainTextChartParser.parse(text, defaultTitle: fallbackTitle, defaultKey: "C")
        }

        let sections = chart.sections.map {
            ArrangementSectionRef(id: $0.id, name: $0.name, abbreviation: $0.abbreviation)
        }
        let summary = ChartSetlistSongSummary(
            songId: chart.id,
            title: chart.title.isEmpty ? url.deletingPathExtension().lastPathComponent : chart.title,
            artist: chart.artist,
            bpm: 120,
            originalKey: chart.baseKey,
            effectiveKey: chart.baseKey,
            transposeSemitones: 0,
            sections: sections,
            chartRevisionHash: chart.revisionHash,
            hasPdf: false
        )
        let entry = upsertSong(from: summary, chart: chart, pdfData: nil, source: .imported)
        return ([entry], nil)
    }

    public func loadChart(for entryId: UUID) -> SongChart? {
        let url = chartsDirectory.appendingPathComponent("\(entryId.uuidString).jellychart")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SongChart.self, from: data)
    }

    public func loadPDF(for entryId: UUID) -> Data? {
        let url = chartsDirectory.appendingPathComponent("\(entryId.uuidString).pdf")
        return try? Data(contentsOf: url)
    }

    public func loadMusicXml(for entryId: UUID) -> Data? {
        let url = chartsDirectory.appendingPathComponent("\(entryId.uuidString).musicxml")
        return try? Data(contentsOf: url)
    }

    public func saveVariantChart(_ chart: SongChart, forVariantId id: UUID) {
        saveChartData(chart, for: id)
    }

    public func loadVariantChart(forVariantId id: UUID) -> SongChart? {
        loadChart(for: id)
    }

    public func saveVariantPDF(_ data: Data, forVariantId id: UUID) {
        let url = chartsDirectory.appendingPathComponent("\(id.uuidString).pdf")
        try? data.write(to: url, options: .atomic)
    }

    public func loadVariantPDF(forVariantId id: UUID) -> Data? {
        loadPDF(for: id)
    }

    public func saveVariantMusicXml(_ data: Data, forVariantId id: UUID) {
        saveMusicXmlData(data, for: id)
    }

    public func loadVariantMusicXml(forVariantId id: UUID) -> Data? {
        loadMusicXml(for: id)
    }

    private func saveMusicXmlData(_ data: Data, for entryId: UUID) {
        let url = chartsDirectory.appendingPathComponent("\(entryId.uuidString).musicxml")
        try? data.write(to: url, options: .atomic)
    }

    private func saveChartData(_ chart: SongChart, for entryId: UUID) {
        let url = chartsDirectory.appendingPathComponent("\(entryId.uuidString).jellychart")
        if let data = try? JSONEncoder().encode(chart) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func savePDFData(_ data: Data, for entryId: UUID) {
        let url = chartsDirectory.appendingPathComponent("\(entryId.uuidString).pdf")
        try? data.write(to: url, options: .atomic)
    }

    public func markOpened(_ entryId: UUID) {
        guard let idx = songs.firstIndex(where: { $0.id == entryId }) else { return }
        songs[idx].lastOpenedAt = Date()
        saveSongsIndex()
    }

    public func deleteSong(_ entryId: UUID) {
        songs.removeAll { $0.id == entryId }
        try? fileManager.removeItem(at: chartsDirectory.appendingPathComponent("\(entryId.uuidString).jellychart"))
        try? fileManager.removeItem(at: chartsDirectory.appendingPathComponent("\(entryId.uuidString).pdf"))
        saveSongsIndex()

        var changedSets = false
        for i in setlists.indices {
            let beforeCount = setlists[i].items.count
            setlists[i].items.removeAll { $0.librarySongId == entryId }
            if setlists[i].items.count != beforeCount {
                setlists[i].updatedAt = Date()
                changedSets = true
            }
        }
        if changedSets {
            saveSetlists()
        }
    }

    // MARK: - Custom Sets

    @discardableResult
    public func createSetlist(id: UUID = UUID(), name: String, songIds: [UUID] = []) -> LocalSetlist {
        createSetlist(
            id: id,
            name: name,
            items: songIds.map { LocalSetlistItem(librarySongId: $0) }
        )
    }

    @discardableResult
    public func createSetlist(id: UUID = UUID(), name: String, items: [LocalSetlistItem]) -> LocalSetlist {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = Date()
        let setlist = LocalSetlist(
            id: id,
            name: trimmed.isEmpty ? "Untitled Set" : trimmed,
            createdAt: now,
            updatedAt: now,
            items: items
        )
        setlists.removeAll { $0.id == id }
        setlists.insert(setlist, at: 0)
        saveSetlists()
        return setlist
    }

    public func updateSetlist(_ updated: LocalSetlist) {
        var copy = updated
        copy.updatedAt = Date()
        if let idx = setlists.firstIndex(where: { $0.id == copy.id }) {
            setlists[idx] = copy
        } else {
            setlists.insert(copy, at: 0)
        }
        saveSetlists()
    }

    public func deleteSetlist(_ setlistId: UUID) {
        setlists.removeAll { $0.id == setlistId }
        saveSetlists()
    }

    public func addSong(_ librarySongId: UUID, to setlistId: UUID) {
        guard let idx = setlists.firstIndex(where: { $0.id == setlistId }) else { return }
        setlists[idx].items.append(LocalSetlistItem(librarySongId: librarySongId))
        setlists[idx].updatedAt = Date()
        saveSetlists()
    }

    // MARK: - Stage Response Builders & Export

    public func makeSetlistResponse(
        for setlist: LocalSetlist,
        practiceManifest: PracticeSetManifest? = nil
    ) -> (response: ChartSetlistResponse, charts: [UUID: SongChart], pdfs: [UUID: Data], musicXmls: [UUID: Data]) {
        var summaries: [ChartSetlistSongSummary] = []
        var charts: [UUID: SongChart] = [:]
        var pdfs: [UUID: Data] = [:]
        var musicXmls: [UUID: Data] = [:]

        for item in setlist.items {
            guard let entry = song(withId: item.librarySongId) else { continue }
            let chart = loadChart(for: entry.id)
            if let chart {
                charts[entry.id] = chart
                if chart.sourceFormat == .musicXml, let xml = loadMusicXml(for: entry.id) {
                    musicXmls[entry.id] = xml
                }
            }
            if entry.hasPdf, let pdf = loadPDF(for: entry.id) {
                pdfs[entry.id] = pdf
            }

            let practiceSong = practiceManifest?.songManifest(for: entry.id)
                ?? practiceManifest?.songs.first(where: { $0.title.caseInsensitiveCompare(entry.title) == .orderedSame })
            let itemKey = item.overrideKey?.trimmingCharacters(in: .whitespacesAndNewlines)
            let manifestKey = practiceSong?.effectiveKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveKey: String = {
                if let itemKey, !itemKey.isEmpty { return itemKey }
                if let manifestKey, !manifestKey.isEmpty { return manifestKey }
                return entry.baseKey
            }()
            let effectiveBpm: Double = {
                if let overrideBpm = item.overrideBpm, overrideBpm > 0 { return overrideBpm }
                if let manifestBpm = practiceSong?.bpm, manifestBpm > 0 { return manifestBpm }
                return entry.bpm
            }()
            let semitones: Int = {
                guard let fromKey = MusicalKey(parsing: entry.baseKey),
                      let toKey = MusicalKey(parsing: effectiveKey) else {
                    return 0
                }
                return fromKey.semitones(to: toKey)
            }()

            let sections = entry.sections.isEmpty
                ? (chart?.sections.map { ArrangementSectionRef(id: $0.id, name: $0.name, abbreviation: $0.abbreviation) } ?? [])
                : entry.sections

            let summary = ChartSetlistSongSummary(
                songId: entry.id,
                sourceSongId: entry.sourceSongId,
                title: entry.title,
                artist: entry.artist,
                bpm: effectiveBpm,
                originalKey: entry.baseKey,
                effectiveKey: effectiveKey,
                transposeSemitones: semitones,
                timeSignatureNumerator: entry.timeSignatureNumerator,
                timeSignatureDenominator: entry.timeSignatureDenominator,
                sections: sections,
                chartRevisionHash: entry.revisionHash ?? chart?.revisionHash,
                hasPdf: entry.hasPdf
            )
            summaries.append(summary)
        }

        let response = ChartSetlistResponse(
            setlistId: setlist.id,
            setlistName: setlist.name,
            activeSongIndex: 0,
            songs: summaries
        )
        return (response, charts, pdfs, musicXmls)
    }

    public func makeSingleSongResponse(
        for entry: LibrarySongEntry
    ) -> (response: ChartSetlistResponse, charts: [UUID: SongChart], pdfs: [UUID: Data], musicXmls: [UUID: Data]) {
        let synthetic = LocalSetlist(
            id: entry.id,
            name: entry.title,
            items: [LocalSetlistItem(librarySongId: entry.id)]
        )
        return makeSetlistResponse(for: synthetic)
    }

    public func exportJellySetFileURL(for setlist: LocalSetlist) throws -> URL {
        let built = makeSetlistResponse(for: setlist)
        var chartsByString: [String: SongChart] = [:]
        for (id, chart) in built.charts {
            chartsByString[id.uuidString] = chart
        }
        let bundle = JellySetlistBundle(
            setlistId: setlist.id,
            setlistName: setlist.name,
            songs: built.response.songs,
            charts: chartsByString
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(bundle)

        let safeName = setlist.name
            .components(separatedBy: CharacterSet(charactersIn: "/:\\?%*|\"<>"))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName = (safeName.isEmpty ? "Setlist" : safeName) + ".jellyset"
        let url = fileManager.temporaryDirectory.appendingPathComponent(fileName)
        try data.write(to: url, options: .atomic)
        return url
    }
}
