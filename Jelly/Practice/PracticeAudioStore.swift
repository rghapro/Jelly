import Foundation
import JellyChartKit

@MainActor
public final class PracticeAudioStore: ObservableObject {
    public static let shared = PracticeAudioStore()

    @Published public private(set) var availableSetlistIds: Set<UUID> = []
    @Published public private(set) var totalDiskUsageBytes: Int64 = 0

    private let fm = FileManager.default
    private let rootDirectory: URL
    private var manifestCache: [UUID: PracticeSetManifest] = [:]
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    private init() {
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        self.rootDirectory = appSupport
            .appendingPathComponent("Jelly", isDirectory: true)
            .appendingPathComponent("PracticeAudio", isDirectory: true)
        try? fm.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        refreshIndex()
    }

    public func setlistDirectory(for setlistId: UUID) -> URL {
        rootDirectory.appendingPathComponent(setlistId.uuidString, isDirectory: true)
    }

    public func manifestURL(for setlistId: UUID) -> URL {
        setlistDirectory(for: setlistId).appendingPathComponent("manifest.json")
    }

    public func stemFileURL(setlistId: UUID, songId: UUID, stemId: String) -> URL {
        setlistDirectory(for: setlistId)
            .appendingPathComponent("stems", isDirectory: true)
            .appendingPathComponent(songId.uuidString, isDirectory: true)
            .appendingPathComponent("\(stemId).m4a")
    }

    public func hasPracticeAudio(forSetlistId setlistId: UUID) -> Bool {
        availableSetlistIds.contains(setlistId)
    }

    public func manifest(forSetlistId setlistId: UUID) -> PracticeSetManifest? {
        if let cached = manifestCache[setlistId] {
            return cached
        }
        guard let data = try? Data(contentsOf: manifestURL(for: setlistId)),
              let decoded = try? decoder.decode(PracticeSetManifest.self, from: data) else {
            return nil
        }
        manifestCache[setlistId] = decoded
        return decoded
    }

    public func saveManifest(_ manifest: PracticeSetManifest) throws {
        let dir = setlistDirectory(for: manifest.setlistId)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try encoder.encode(manifest)
        try data.write(to: manifestURL(for: manifest.setlistId), options: .atomic)
        manifestCache[manifest.setlistId] = manifest
        refreshIndex()
    }

    public func saveStemData(_ data: Data, setlistId: UUID, songId: UUID, stemId: String) throws {
        let url = stemFileURL(setlistId: setlistId, songId: songId, stemId: stemId)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    public func diskUsageBytes(forSetlistId setlistId: UUID) -> Int64 {
        directorySize(at: setlistDirectory(for: setlistId))
    }

    public func formattedDiskUsage(forSetlistId setlistId: UUID) -> String {
        ByteCountFormatter.string(fromByteCount: diskUsageBytes(forSetlistId: setlistId), countStyle: .file)
    }

    public func deletePracticeAudio(forSetlistId setlistId: UUID) {
        try? fm.removeItem(at: setlistDirectory(for: setlistId))
        manifestCache.removeValue(forKey: setlistId)
        refreshIndex()
    }

    public func deleteAllPracticeAudio() {
        try? fm.removeItem(at: rootDirectory)
        try? fm.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        manifestCache.removeAll()
        refreshIndex()
    }

    // MARK: - Per-Song Mix State

    private func mixStatesURL(for setlistId: UUID) -> URL {
        setlistDirectory(for: setlistId).appendingPathComponent("mix_states.json")
    }

    public func loadMixState(setlistId: UUID, songId: UUID) -> PracticeSongMixState {
        guard let data = try? Data(contentsOf: mixStatesURL(for: setlistId)),
              let dict = try? decoder.decode([String: PracticeSongMixState].self, from: data),
              let state = dict[songId.uuidString] else {
            return PracticeSongMixState()
        }
        return state
    }

    public func saveMixState(_ state: PracticeSongMixState, setlistId: UUID, songId: UUID) {
        let dir = setlistDirectory(for: setlistId)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var dict: [String: PracticeSongMixState] = [:]
        if let data = try? Data(contentsOf: mixStatesURL(for: setlistId)),
           let existing = try? decoder.decode([String: PracticeSongMixState].self, from: data) {
            dict = existing
        }
        dict[songId.uuidString] = state
        if let encoded = try? encoder.encode(dict) {
            try? encoded.write(to: mixStatesURL(for: setlistId), options: .atomic)
        }
    }

    // MARK: - .jellypractice Archive Import

    public func importJellyPracticeArchive(from url: URL) throws -> (JellySetlistBundle, PracticeSetManifest) {
        let archiveData = try Data(contentsOf: url)
        let stagingDir = fm.temporaryDirectory.appendingPathComponent("jellypractice_\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: stagingDir) }

        try PracticeZipExtractor.extract(archiveData: archiveData, to: stagingDir)

        let setlistURL = stagingDir.appendingPathComponent("setlist.jellyset")
        let manifestURL = stagingDir.appendingPathComponent("practice_manifest.json")
        guard fm.fileExists(atPath: setlistURL.path),
              fm.fileExists(atPath: manifestURL.path) else {
            throw NSError(
                domain: "JellyPractice",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Invalid .jellypractice bundle: missing setlist.jellyset or practice_manifest.json."]
            )
        }

        let bundleData = try Data(contentsOf: setlistURL)
        let bundle = try decoder.decode(JellySetlistBundle.self, from: bundleData)
        let manifestData = try Data(contentsOf: manifestURL)
        let manifest = try decoder.decode(PracticeSetManifest.self, from: manifestData)

        let targetDir = setlistDirectory(for: manifest.setlistId)
        try? fm.removeItem(at: targetDir)
        try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)

        try manifestData.write(to: self.manifestURL(for: manifest.setlistId), options: .atomic)
        manifestCache[manifest.setlistId] = manifest

        let stagedStems = stagingDir.appendingPathComponent("stems", isDirectory: true)
        if fm.fileExists(atPath: stagedStems.path) {
            let destStems = targetDir.appendingPathComponent("stems", isDirectory: true)
            try fm.moveItem(at: stagedStems, to: destStems)
        }

        refreshIndex()
        return (bundle, manifest)
    }

    // MARK: - Index

    public func refreshIndex() {
        var ids = Set<UUID>()
        var totalBytes: Int64 = 0
        if let contents = try? fm.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: nil) {
            for dir in contents {
                if let uuid = UUID(uuidString: dir.lastPathComponent),
                   fm.fileExists(atPath: manifestURL(for: uuid).path) {
                    ids.insert(uuid)
                    totalBytes += directorySize(at: dir)
                }
            }
        }
        availableSetlistIds = ids
        totalDiskUsageBytes = totalBytes
    }

    private func directorySize(at url: URL) -> Int64 {
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               values.isRegularFile == true {
                total += Int64(values.fileSize ?? 0)
            }
        }
        return total
    }
}
