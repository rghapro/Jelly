import Foundation
import JellyChartKit

/// Visual stage appearance preset.
public enum StageTheme: String, Codable, Sendable, CaseIterable, Hashable {
    case studio
    case oledBlack
    case light

    public var isDark: Bool { self != .light }

    public var displayName: String {
        switch self {
        case .studio: return "Dark"
        case .oledBlack: return "Black"
        case .light: return "Light"
        }
    }
}

/// Color style for the live section progress fill inside section card bodies.
public enum SectionProgressColorStyle: String, Codable, Sendable, CaseIterable, Hashable {
    case neutral
    case sectionColor

    public var displayName: String {
        switch self {
        case .neutral: return "Neutral"
        case .sectionColor: return "Section Color"
        }
    }
}

/// Page navigation direction for PDF charts.
public enum PdfScrollDirection: String, Codable, Sendable, CaseIterable, Hashable {
    case vertical
    case horizontal

    public var displayName: String {
        switch self {
        case .vertical: return "Up / Down"
        case .horizontal: return "Left / Right"
        }
    }
}

/// Per-musician stage display preferences persisted locally on the tablet.
public struct MusicianViewSettings: Codable, Equatable, Sendable {
    public var capo: Int = 0
    public var notationMode: ChordNotationMode = .chords
    public var displayMode: ChartDisplayMode = .chordsAndLyrics
    public var accidentalPreference: AccidentalPreference = .auto
    public var fontSize: Double = 18.0
    public var twoColumnLayout: Bool = false
    public var splitLongSectionsInSingleColumn: Bool = true
    public var darkStageTheme: Bool = true
    public var stageTheme: StageTheme = .studio
    public var showAnnotations: Bool = true
    public var skipSongsWithoutCharts: Bool = true
    public var locallySkippedSongIds: Set<UUID> = []
    public var autoLinkLookaheadBeats: Int = 0
    public var autoSaveSyncedChartsToLibrary: Bool = true
    public var preferredInstrumentRole: ChartInstrumentRole? = nil
    public var preferredPartName: String? = nil
    public var columnOverridesBySongId: [UUID: [UUID: Int]] = [:]
    public var notationModeOverridesBySongId: [UUID: ChordNotationMode] = [:]
    public var capoBySongId: [UUID: Int] = [:]
    public var invertedPdfSongIds: Set<UUID> = []
    public var showSectionProgressFill: Bool = true
    public var sectionProgressFillIntensity: Double = 8.0
    public var sectionProgressColorStyle: SectionProgressColorStyle = .neutral
    public var showBarBeatPill: Bool = true
    public var showSectionBarPill: Bool = true
    public var pdfScrollDirection: PdfScrollDirection = .vertical

    private enum CodingKeys: String, CodingKey {
        case capo
        case notationMode
        case displayMode
        case accidentalPreference
        case fontSize
        case twoColumnLayout
        case splitLongSectionsInSingleColumn
        case darkStageTheme
        case stageTheme
        case showAnnotations
        case skipSongsWithoutCharts
        case locallySkippedSongIds
        case autoLinkLookaheadBeats
        case autoSaveSyncedChartsToLibrary
        case preferredInstrumentRole
        case preferredPartName
        case columnOverridesBySongId
        case notationModeOverridesBySongId
        case capoBySongId
        case invertedPdfSongIds
        case showSectionProgressFill
        case sectionProgressFillIntensity
        case sectionProgressColorStyle
        case showBarBeatPill
        case showSectionBarPill
        case pdfScrollDirection
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.capo = try c.decodeIfPresent(Int.self, forKey: .capo) ?? 0
        self.notationMode = try c.decodeIfPresent(ChordNotationMode.self, forKey: .notationMode) ?? .chords
        self.displayMode = try c.decodeIfPresent(ChartDisplayMode.self, forKey: .displayMode) ?? .chordsAndLyrics
        self.accidentalPreference = try c.decodeIfPresent(AccidentalPreference.self, forKey: .accidentalPreference) ?? .auto
        self.fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? 18.0
        self.twoColumnLayout = try c.decodeIfPresent(Bool.self, forKey: .twoColumnLayout) ?? false
        self.splitLongSectionsInSingleColumn = try c.decodeIfPresent(Bool.self, forKey: .splitLongSectionsInSingleColumn) ?? true
        let legacyDark = try c.decodeIfPresent(Bool.self, forKey: .darkStageTheme) ?? true
        let decodedTheme = try c.decodeIfPresent(StageTheme.self, forKey: .stageTheme) ?? (legacyDark ? .studio : .light)
        self.stageTheme = decodedTheme
        self.darkStageTheme = decodedTheme.isDark
        self.showAnnotations = try c.decodeIfPresent(Bool.self, forKey: .showAnnotations) ?? true
        self.skipSongsWithoutCharts = try c.decodeIfPresent(Bool.self, forKey: .skipSongsWithoutCharts) ?? true
        self.locallySkippedSongIds = try c.decodeIfPresent(Set<UUID>.self, forKey: .locallySkippedSongIds) ?? []
        self.autoLinkLookaheadBeats = try c.decodeIfPresent(Int.self, forKey: .autoLinkLookaheadBeats) ?? 0
        self.autoSaveSyncedChartsToLibrary = try c.decodeIfPresent(Bool.self, forKey: .autoSaveSyncedChartsToLibrary) ?? true
        let decodedPartName = try c.decodeIfPresent(String.self, forKey: .preferredPartName)
        self.preferredInstrumentRole = try c.decodeIfPresent(ChartInstrumentRole.self, forKey: .preferredInstrumentRole)
        if let decodedPartName, !decodedPartName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self.preferredPartName = decodedPartName
        } else if let legacyRole = self.preferredInstrumentRole {
            self.preferredPartName = legacyRole.displayName
        } else {
            self.preferredPartName = nil
        }
        self.columnOverridesBySongId = try c.decodeIfPresent([UUID: [UUID: Int]].self, forKey: .columnOverridesBySongId) ?? [:]
        self.notationModeOverridesBySongId = try c.decodeIfPresent([UUID: ChordNotationMode].self, forKey: .notationModeOverridesBySongId) ?? [:]
        self.capoBySongId = try c.decodeIfPresent([UUID: Int].self, forKey: .capoBySongId) ?? [:]
        self.invertedPdfSongIds = try c.decodeIfPresent(Set<UUID>.self, forKey: .invertedPdfSongIds) ?? []
        self.showSectionProgressFill = try c.decodeIfPresent(Bool.self, forKey: .showSectionProgressFill) ?? true
        self.sectionProgressFillIntensity = max(2.0, min(25.0, try c.decodeIfPresent(Double.self, forKey: .sectionProgressFillIntensity) ?? 8.0))
        self.sectionProgressColorStyle = try c.decodeIfPresent(SectionProgressColorStyle.self, forKey: .sectionProgressColorStyle) ?? .neutral
        self.showBarBeatPill = try c.decodeIfPresent(Bool.self, forKey: .showBarBeatPill) ?? true
        self.showSectionBarPill = try c.decodeIfPresent(Bool.self, forKey: .showSectionBarPill) ?? true
        self.pdfScrollDirection = try c.decodeIfPresent(PdfScrollDirection.self, forKey: .pdfScrollDirection) ?? .vertical
    }

    public func isPdfInverted(for songId: UUID?) -> Bool {
        guard let songId else { return false }
        return invertedPdfSongIds.contains(songId)
    }

    public mutating func setPdfInverted(_ inverted: Bool, for songId: UUID) {
        if inverted {
            invertedPdfSongIds.insert(songId)
        } else {
            invertedPdfSongIds.remove(songId)
        }
    }

    public func effectiveCapo(for songId: UUID?) -> Int {
        guard let songId else { return 0 }
        return max(0, min(7, capoBySongId[songId] ?? 0))
    }

    public mutating func setCapo(_ fret: Int, for songId: UUID) {
        let clamped = max(0, min(7, fret))
        if clamped == 0 {
            capoBySongId.removeValue(forKey: songId)
        } else {
            capoBySongId[songId] = clamped
        }
    }

    public func effectiveNotationMode(for songId: UUID?) -> ChordNotationMode {
        guard let songId, let override = notationModeOverridesBySongId[songId] else {
            return notationMode
        }
        return override
    }

    public mutating func setNotationMode(_ mode: ChordNotationMode, for songId: UUID) {
        if mode == notationMode {
            notationModeOverridesBySongId.removeValue(forKey: songId)
        } else {
            notationModeOverridesBySongId[songId] = mode
        }
    }
}

/// Manages local caching of synced setlists, charts, PDFs, PencilKit drawings, and musician preferences.
@MainActor
public final class OfflineChartStore {
    public static let shared = OfflineChartStore()

    private let fileManager = FileManager.default
    private let settingsKey = "Jelly_MusicianViewSettings"
    private let lastHostKey = "Jelly_LastManualHost"
    private let lastPortKey = "Jelly_LastManualPort"

    private var rootDirectory: URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        let dir = base.appendingPathComponent("JellyCache", isDirectory: true)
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

    private var drawingsDirectory: URL {
        let dir = rootDirectory.appendingPathComponent("Drawings", isDirectory: true)
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private init() {}

    // MARK: - Musician Settings & Last Host

    public func loadSettings() -> MusicianViewSettings {
        guard let data = UserDefaults.standard.data(forKey: settingsKey),
              let decoded = try? JSONDecoder().decode(MusicianViewSettings.self, from: data) else {
            return MusicianViewSettings()
        }
        return decoded
    }

    public func saveSettings(_ settings: MusicianViewSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: settingsKey)
        }
    }

    public func loadLastManualConnection() -> (host: String, port: UInt16) {
        let host = UserDefaults.standard.string(forKey: lastHostKey) ?? ""
        let rawPort = UserDefaults.standard.integer(forKey: lastPortKey)
        let port: UInt16 = (rawPort > 0 && rawPort <= 65535) ? UInt16(rawPort) : 8085
        return (host, port)
    }

    public func saveLastManualConnection(host: String, port: UInt16) {
        UserDefaults.standard.set(host, forKey: lastHostKey)
        UserDefaults.standard.set(Int(port), forKey: lastPortKey)
    }

    // MARK: - Setlist & Chart Cache

    public func saveCachedSetlist(_ response: ChartSetlistResponse) {
        let url = rootDirectory.appendingPathComponent("last_setlist.json")
        if let data = try? JSONEncoder().encode(response) {
            try? data.write(to: url, options: .atomic)
        }
    }

    public func loadCachedSetlist() -> ChartSetlistResponse? {
        let url = rootDirectory.appendingPathComponent("last_setlist.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ChartSetlistResponse.self, from: data)
    }

    public func saveCachedChart(_ chart: SongChart, forSongId songId: UUID) {
        let url = chartsDirectory.appendingPathComponent("\(songId.uuidString).jellychart")
        if let data = try? JSONEncoder().encode(chart) {
            try? data.write(to: url, options: .atomic)
        }
    }

    public func loadCachedChart(forSongId songId: UUID, expectedRevisionHash: String? = nil) -> SongChart? {
        let url = chartsDirectory.appendingPathComponent("\(songId.uuidString).jellychart")
        guard let data = try? Data(contentsOf: url),
              let chart = try? JSONDecoder().decode(SongChart.self, from: data) else {
            return nil
        }
        if let expected = expectedRevisionHash, !expected.isEmpty, chart.revisionHash != expected {
            return nil
        }
        return chart
    }

    public func saveCachedPDF(_ data: Data, forSongId songId: UUID) {
        let url = chartsDirectory.appendingPathComponent("\(songId.uuidString).pdf")
        try? data.write(to: url, options: .atomic)
    }

    public func loadCachedPDF(forSongId songId: UUID) -> Data? {
        let url = chartsDirectory.appendingPathComponent("\(songId.uuidString).pdf")
        return try? Data(contentsOf: url)
    }

    public func saveCachedMusicXml(_ data: Data, forId id: UUID) {
        let url = chartsDirectory.appendingPathComponent("\(id.uuidString).musicxml")
        try? data.write(to: url, options: .atomic)
    }

    public func loadCachedMusicXml(forId id: UUID) -> Data? {
        let url = chartsDirectory.appendingPathComponent("\(id.uuidString).musicxml")
        return try? Data(contentsOf: url)
    }

    public func clearCachedSetlistAndCharts() {
        let setlistURL = rootDirectory.appendingPathComponent("last_setlist.json")
        try? fileManager.removeItem(at: setlistURL)
        if let items = try? fileManager.contentsOfDirectory(at: chartsDirectory, includingPropertiesForKeys: nil) {
            for item in items {
                try? fileManager.removeItem(at: item)
            }
        }
    }

    // MARK: - PencilKit Drawings (per song)

    public func saveDrawingData(_ data: Data, forSongId songId: UUID) {
        let url = drawingsDirectory.appendingPathComponent("\(songId.uuidString).pkdrawing")
        try? data.write(to: url, options: .atomic)
    }

    public func loadDrawingData(forSongId songId: UUID) -> Data? {
        let url = drawingsDirectory.appendingPathComponent("\(songId.uuidString).pkdrawing")
        return try? Data(contentsOf: url)
    }

    public func saveDrawingData(_ data: Data, forDrawingKey key: String) {
        let url = drawingsDirectory.appendingPathComponent("\(key).pkdrawing")
        try? data.write(to: url, options: .atomic)
    }

    public func loadDrawingData(forDrawingKey key: String, legacyFallbackSongId: UUID? = nil) -> Data? {
        let url = drawingsDirectory.appendingPathComponent("\(key).pkdrawing")
        if let data = try? Data(contentsOf: url) {
            return data
        }
        if let legacyFallbackSongId, key != legacyFallbackSongId.uuidString {
            return loadDrawingData(forSongId: legacyFallbackSongId)
        }
        return nil
    }
}
