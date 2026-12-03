import Foundation
import JellyChartKit

// MARK: - <BYOC>/Jelly/index.json Models

public struct JellyCloudIndex: Codable, Sendable, Equatable {
    public var schemaVersion: Int
    public var updatedAt: Date
    public var setlists: [JellyCloudSetlistIndexEntry]
    public var charts: [JellyCloudChartIndexEntry]

    public init(
        schemaVersion: Int = 1,
        updatedAt: Date = Date(),
        setlists: [JellyCloudSetlistIndexEntry] = [],
        charts: [JellyCloudChartIndexEntry] = []
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.setlists = setlists
        self.charts = charts
    }
}

public struct JellyCloudSetlistIndexEntry: Identifiable, Codable, Sendable, Equatable {
    public var id: UUID { setlistId }
    public var setlistId: UUID
    public var setlistName: String
    public var songCount: Int
    public var chartedSongCount: Int
    public var updatedAt: Date
    public var fileName: String

    public init(
        setlistId: UUID,
        setlistName: String,
        songCount: Int,
        chartedSongCount: Int,
        updatedAt: Date,
        fileName: String
    ) {
        self.setlistId = setlistId
        self.setlistName = setlistName
        self.songCount = songCount
        self.chartedSongCount = chartedSongCount
        self.updatedAt = updatedAt
        self.fileName = fileName
    }
}

public struct JellyCloudChartIndexEntry: Identifiable, Codable, Sendable, Equatable {
    public var id: UUID { songId }
    public var songId: UUID
    public var sourceSongId: UUID?
    public var title: String
    public var artist: String
    public var baseKey: String
    public var bpm: Double
    public var timeSignatureNumerator: Int
    public var timeSignatureDenominator: Int
    public var hasPdf: Bool
    public var revisionHash: String
    public var updatedAt: Date

    public init(
        songId: UUID,
        sourceSongId: UUID? = nil,
        title: String,
        artist: String,
        baseKey: String,
        bpm: Double,
        timeSignatureNumerator: Int,
        timeSignatureDenominator: Int,
        hasPdf: Bool,
        revisionHash: String,
        updatedAt: Date
    ) {
        self.songId = songId
        self.sourceSongId = sourceSongId
        self.title = title
        self.artist = artist
        self.baseKey = baseKey
        self.bpm = bpm
        self.timeSignatureNumerator = timeSignatureNumerator
        self.timeSignatureDenominator = timeSignatureDenominator
        self.hasPdf = hasPdf
        self.revisionHash = revisionHash
        self.updatedAt = updatedAt
    }
}

public enum CloudFolderSyncError: LocalizedError {
    case notLinked
    case bookmarkInvalid
    case setlistNotFound(String)

    public var errorDescription: String? {
        switch self {
        case .notLinked:
            return "No cloud folder is linked."
        case .bookmarkInvalid:
            return "Could not access the linked cloud folder. Try linking it again."
        case .setlistNotFound(let name):
            return "Could not find \(name) in the linked cloud folder."
        }
    }
}

// MARK: - CloudFolderSyncManager

@MainActor
public final class CloudFolderSyncManager: ObservableObject {
    public static let shared = CloudFolderSyncManager()

    @Published public private(set) var linkedFolderName: String? = nil
    @Published public private(set) var isLinked: Bool = false
    @Published public private(set) var isSyncing: Bool = false
    @Published public private(set) var lastSyncedAt: Date? = nil
    @Published public private(set) var cloudSetlists: [JellyCloudSetlistIndexEntry] = []
    @Published public private(set) var lastError: String? = nil

    private let bookmarkKey = "Jelly_CloudFolderBookmark"
    private let folderNameKey = "Jelly_CloudFolderName"

    private init() {
        // Clear any legacy keys from prior Google Drive link tests
        let legacyMode = UserDefaults.standard.string(forKey: "Jelly_CloudLinkMode")
        UserDefaults.standard.removeObject(forKey: "Jelly_CloudLinkMode")
        UserDefaults.standard.removeObject(forKey: "Jelly_GDriveFolderId")
        UserDefaults.standard.removeObject(forKey: "Jelly_GDriveApiKey")
        if legacyMode == "googleDriveLink" {
            UserDefaults.standard.removeObject(forKey: folderNameKey)
        }

        if UserDefaults.standard.data(forKey: bookmarkKey) != nil {
            self.linkedFolderName = UserDefaults.standard.string(forKey: folderNameKey) ?? "Cloud Folder"
            self.isLinked = true
        }
    }

    public func linkFolder(url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let data = try url.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            UserDefaults.standard.set(data, forKey: bookmarkKey)
            UserDefaults.standard.set(url.lastPathComponent, forKey: folderNameKey)
            self.isLinked = true
            self.linkedFolderName = url.lastPathComponent
            self.lastError = nil
            Task {
                await syncNow()
            }
        } catch {
            self.lastError = error.localizedDescription
        }
    }

    public func unlinkFolder() {
        UserDefaults.standard.removeObject(forKey: bookmarkKey)
        UserDefaults.standard.removeObject(forKey: folderNameKey)
        self.isLinked = false
        self.linkedFolderName = nil
        self.cloudSetlists = []
        self.lastSyncedAt = nil
        self.lastError = nil
    }

    public func syncNow() async {
        guard isLinked, !isSyncing else { return }
        guard let bookmarkData = UserDefaults.standard.data(forKey: bookmarkKey) else {
            unlinkFolder()
            return
        }

        isSyncing = true
        lastError = nil
        defer { isSyncing = false }

        let existingRevisions: [UUID: String] = Dictionary(
            uniqueKeysWithValues: LibraryStore.shared.songs.compactMap { entry in
                guard let rev = entry.revisionHash, !rev.isEmpty else { return nil }
                return (entry.id, rev)
            }
        )

        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try Self.performBackgroundSync(
                    bookmarkData: bookmarkData,
                    existingRevisions: existingRevisions
                )
            }.value

            if let refreshed = result.refreshedBookmarkData {
                UserDefaults.standard.set(refreshed, forKey: bookmarkKey)
            }

            for fetched in result.fetchedCharts {
                let summary = ChartSetlistSongSummary(
                    songId: fetched.entry.songId,
                    sourceSongId: fetched.entry.sourceSongId,
                    title: fetched.entry.title,
                    artist: fetched.entry.artist,
                    bpm: fetched.entry.bpm,
                    originalKey: fetched.entry.baseKey,
                    effectiveKey: fetched.entry.baseKey,
                    transposeSemitones: 0,
                    timeSignatureNumerator: fetched.entry.timeSignatureNumerator,
                    timeSignatureDenominator: fetched.entry.timeSignatureDenominator,
                    sections: fetched.chart.sections.map {
                        ArrangementSectionRef(id: $0.id, name: $0.name, abbreviation: $0.abbreviation)
                    },
                    chartRevisionHash: fetched.entry.revisionHash,
                    hasPdf: fetched.entry.hasPdf
                )
                LibraryStore.shared.upsertSong(
                    from: summary,
                    chart: fetched.chart,
                    pdfData: fetched.pdfData,
                    source: .cloudSync
                )
            }

            self.cloudSetlists = result.setlists.sorted { $0.updatedAt > $1.updatedAt }
            self.lastSyncedAt = Date()
        } catch {
            self.lastError = error.localizedDescription
        }
    }

    public func loadCloudSetlistBundle(
        _ entry: JellyCloudSetlistIndexEntry
    ) async throws -> (
        bundle: JellySetlistBundle,
        pdfsBySongId: [UUID: Data],
        variantPdfsById: [UUID: Data],
        variantMusicXmlById: [UUID: Data]
    ) {
        guard let bookmarkData = UserDefaults.standard.data(forKey: bookmarkKey) else {
            throw CloudFolderSyncError.notLinked
        }

        let loaded = try await Task.detached(priority: .userInitiated) {
            try Self.performLoadSetlistBundle(bookmarkData: bookmarkData, entry: entry)
        }.value

        if let refreshed = loaded.refreshedBookmarkData {
            UserDefaults.standard.set(refreshed, forKey: bookmarkKey)
        }

        for summary in loaded.bundle.songs {
            if let chart = loaded.bundle.charts[summary.songId.uuidString] {
                LibraryStore.shared.upsertSong(
                    from: summary,
                    chart: chart,
                    pdfData: loaded.pdfsBySongId[summary.songId],
                    source: .cloudSync
                )
            }
        }

        return (loaded.bundle, loaded.pdfsBySongId, loaded.variantPdfsById, loaded.variantMusicXmlById)
    }

    // MARK: - Background Coordinated Files I/O

    private struct FetchedCloudChart: Sendable {
        let entry: JellyCloudChartIndexEntry
        let chart: SongChart
        let pdfData: Data?
    }

    private struct BackgroundSyncResult: Sendable {
        let setlists: [JellyCloudSetlistIndexEntry]
        let fetchedCharts: [FetchedCloudChart]
        let refreshedBookmarkData: Data?
    }

    private struct LoadedSetlistResult: Sendable {
        let bundle: JellySetlistBundle
        let pdfsBySongId: [UUID: Data]
        let variantPdfsById: [UUID: Data]
        let variantMusicXmlById: [UUID: Data]
        let refreshedBookmarkData: Data?
    }

    private nonisolated static func resolveBookmarkedFolder(
        bookmarkData: Data
    ) throws -> (url: URL, refreshedBookmarkData: Data?) {
        var isStale = false
        let url = try URL(
            resolvingBookmarkData: bookmarkData,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
        let accessed = url.startAccessingSecurityScopedResource()
        if !accessed && !FileManager.default.fileExists(atPath: url.path) {
            throw CloudFolderSyncError.bookmarkInvalid
        }
        var refreshed: Data? = nil
        if isStale {
            refreshed = try? url.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        }
        return (url, refreshed)
    }

    private nonisolated static func resolveJellyRoot(from pickedFolder: URL) -> URL {
        let fm = FileManager.default
        let subJelly = pickedFolder.appendingPathComponent("Jelly", isDirectory: true)
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: subJelly.path, isDirectory: &isDir), isDir.boolValue {
            return subJelly
        }
        let directIndex = pickedFolder.appendingPathComponent("index.json")
        let directSetlists = pickedFolder.appendingPathComponent("Setlists", isDirectory: true)
        if fm.fileExists(atPath: directIndex.path) || fm.fileExists(atPath: directSetlists.path) {
            return pickedFolder
        }
        return subJelly
    }

    private nonisolated static func readDataCoordinated(at url: URL) throws -> Data {
        let fm = FileManager.default
        if let values = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]),
           values.ubiquitousItemDownloadingStatus == .notDownloaded {
            try? fm.startDownloadingUbiquitousItem(at: url)
            for _ in 0..<26 {
                Thread.sleep(forTimeInterval: 0.15)
                if let updated = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]),
                   updated.ubiquitousItemDownloadingStatus != .notDownloaded {
                    break
                }
            }
        }

        var coordinatorError: NSError?
        var readResult: Result<Data, Error>?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinatorError) { readURL in
            readResult = Result { try Data(contentsOf: readURL) }
        }
        if let coordinatorError {
            throw coordinatorError
        }
        return try readResult!.get()
    }

    private nonisolated static func performBackgroundSync(
        bookmarkData: Data,
        existingRevisions: [UUID: String]
    ) throws -> BackgroundSyncResult {
        let resolved = try resolveBookmarkedFolder(bookmarkData: bookmarkData)
        let folderURL = resolved.url
        defer { folderURL.stopAccessingSecurityScopedResource() }

        let jellyRoot = resolveJellyRoot(from: folderURL)
        let fm = FileManager.default
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let indexURL = jellyRoot.appendingPathComponent("index.json")
        if fm.fileExists(atPath: indexURL.path),
           let indexData = try? readDataCoordinated(at: indexURL),
           let index = try? decoder.decode(JellyCloudIndex.self, from: indexData) {
            let chartsDir = jellyRoot.appendingPathComponent("Charts", isDirectory: true)
            var fetchedCharts: [FetchedCloudChart] = []

            for chartEntry in index.charts {
                if !chartEntry.revisionHash.isEmpty,
                   existingRevisions[chartEntry.songId] == chartEntry.revisionHash {
                    continue
                }
                let chartURL = chartsDir.appendingPathComponent("\(chartEntry.songId.uuidString).jellychart")
                guard fm.fileExists(atPath: chartURL.path),
                      let chartData = try? readDataCoordinated(at: chartURL),
                      let chart = try? JSONDecoder().decode(SongChart.self, from: chartData) else {
                    continue
                }
                var pdfData: Data? = nil
                if chartEntry.hasPdf {
                    let pdfURL = chartsDir.appendingPathComponent("\(chartEntry.songId.uuidString).pdf")
                    if fm.fileExists(atPath: pdfURL.path) {
                        pdfData = try? readDataCoordinated(at: pdfURL)
                    }
                }
                fetchedCharts.append(FetchedCloudChart(entry: chartEntry, chart: chart, pdfData: pdfData))
            }

            return BackgroundSyncResult(
                setlists: index.setlists,
                fetchedCharts: fetchedCharts,
                refreshedBookmarkData: resolved.refreshedBookmarkData
            )
        }

        let setlistsDir = jellyRoot.appendingPathComponent("Setlists", isDirectory: true)
        guard let files = try? fm.contentsOfDirectory(
            at: setlistsDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return BackgroundSyncResult(
                setlists: [],
                fetchedCharts: [],
                refreshedBookmarkData: resolved.refreshedBookmarkData
            )
        }

        var entries: [JellyCloudSetlistIndexEntry] = []
        for fileURL in files where fileURL.pathExtension.lowercased() == "jellyset" {
            guard let data = try? readDataCoordinated(at: fileURL),
                  let bundle = try? decoder.decode(JellySetlistBundle.self, from: data) else {
                continue
            }
            let modDate = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
            entries.append(
                JellyCloudSetlistIndexEntry(
                    setlistId: bundle.setlistId,
                    setlistName: bundle.setlistName,
                    songCount: bundle.songs.count,
                    chartedSongCount: bundle.charts.count,
                    updatedAt: modDate,
                    fileName: fileURL.lastPathComponent
                )
            )
        }

        return BackgroundSyncResult(
            setlists: entries,
            fetchedCharts: [],
            refreshedBookmarkData: resolved.refreshedBookmarkData
        )
    }

    private nonisolated static func performLoadSetlistBundle(
        bookmarkData: Data,
        entry: JellyCloudSetlistIndexEntry
    ) throws -> LoadedSetlistResult {
        let resolved = try resolveBookmarkedFolder(bookmarkData: bookmarkData)
        let folderURL = resolved.url
        defer { folderURL.stopAccessingSecurityScopedResource() }

        let jellyRoot = resolveJellyRoot(from: folderURL)
        let setlistURL = jellyRoot
            .appendingPathComponent("Setlists", isDirectory: true)
            .appendingPathComponent(entry.fileName)

        guard FileManager.default.fileExists(atPath: setlistURL.path) else {
            throw CloudFolderSyncError.setlistNotFound(entry.setlistName)
        }

        let data = try readDataCoordinated(at: setlistURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let bundle = try decoder.decode(JellySetlistBundle.self, from: data)

        let chartsDir = jellyRoot.appendingPathComponent("Charts", isDirectory: true)
        var pdfs: [UUID: Data] = [:]
        var variantPdfs: [UUID: Data] = [:]
        var variantMusicXml: [UUID: Data] = [:]

        for summary in bundle.songs {
            if summary.hasPdf {
                let pdfURL = chartsDir.appendingPathComponent("\(summary.songId.uuidString).pdf")
                if FileManager.default.fileExists(atPath: pdfURL.path),
                   let pdfData = try? readDataCoordinated(at: pdfURL) {
                    pdfs[summary.songId] = pdfData
                }
            }
            for variant in summary.chartVariants {
                if variant.hasPdf {
                    let vPdfURL = chartsDir.appendingPathComponent("\(variant.id.uuidString).pdf")
                    if FileManager.default.fileExists(atPath: vPdfURL.path),
                       let pdfData = try? readDataCoordinated(at: vPdfURL) {
                        variantPdfs[variant.id] = pdfData
                    }
                }
                if variant.hasMusicXml && bundle.variantMusicXml?[variant.id.uuidString] == nil {
                    let vXmlURL = chartsDir.appendingPathComponent("\(variant.id.uuidString).musicxml")
                    if FileManager.default.fileExists(atPath: vXmlURL.path),
                       let xmlData = try? readDataCoordinated(at: vXmlURL) {
                        variantMusicXml[variant.id] = xmlData
                    }
                }
            }
        }

        return LoadedSetlistResult(
            bundle: bundle,
            pdfsBySongId: pdfs,
            variantPdfsById: variantPdfs,
            variantMusicXmlById: variantMusicXml,
            refreshedBookmarkData: resolved.refreshedBookmarkData
        )
    }
}
