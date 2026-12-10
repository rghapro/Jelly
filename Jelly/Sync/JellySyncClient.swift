import Foundation
import UIKit
import JellyChartKit

/// Live connection status between Jelly and a PeanutButter host.
public enum JellyConnectionState: Equatable, Sendable {
    case disconnected
    case connecting(String)
    case authRequired(host: String, port: UInt16, name: String)
    case connected(hostName: String)
    case error(String)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    public var isConnecting: Bool {
        if case .connecting = self { return true }
        return false
    }

    public var statusLabel: String {
        switch self {
        case .disconnected: return "Offline"
        case .connecting(let name): return "Connecting to \(name)..."
        case .authRequired(_, _, let name): return "Passcode required for \(name)"
        case .connected(let name): return "Live: \(name)"
        case .error(let msg): return "Error: \(msg)"
        }
    }
}

public enum StageSource: Equatable, Sendable {
    case live
    case localSet(UUID)
    case librarySong(UUID)
    case cloudSet(UUID)
}

/// Isolated observable clock state so bar/beat updates only redraw the header pill.
@MainActor
public final class JellyTransportClock: ObservableObject {
    @Published public var isPlaying: Bool = false
    @Published public var bar: Int = 1
    @Published public var beat: Int = 1
    @Published public var sectionBar: Int = 0
    @Published public var sectionTotalBars: Int = 0

    public var activeSectionStartTime: TimeInterval? = nil
    public var activeSectionDuration: TimeInterval? = nil
    public var songTimeAnchor: TimeInterval = 0
    public var songTimeAnchorDate: Date = .distantPast
    public var playbackRate: Double = 1.0
    public var bpm: Double = 120
    public var timeSignatureNumerator: Int = 4
    public var timeSignatureDenominator: Int = 4
    public var lastBeatDate: Date = .distantPast

    public init() {}

    public func currentEstimatedSongTime(at date: Date) -> TimeInterval {
        guard songTimeAnchorDate != .distantPast else { return songTimeAnchor }
        let elapsed = max(0.0, date.timeIntervalSince(songTimeAnchorDate))
        return songTimeAnchor + elapsed * playbackRate
    }

    public func syncTransportTime(_ hostTime: TimeInterval, at now: Date) {
        guard songTimeAnchorDate != .distantPast else {
            songTimeAnchor = hostTime
            songTimeAnchorDate = now
            playbackRate = 1.0
            return
        }
        let currentEstimate = currentEstimatedSongTime(at: now)
        let drift = hostTime - currentEstimate
        if abs(drift) > 0.40 {
            songTimeAnchor = hostTime
            songTimeAnchorDate = now
            playbackRate = 1.0
        } else {
            songTimeAnchor = currentEstimate
            songTimeAnchorDate = now
            playbackRate = abs(drift) < 0.06 ? 1.0 : max(0.90, min(1.10, 1.0 + drift * 0.5))
        }
    }

    public func resetTimeAnchor() {
        songTimeAnchorDate = .distantPast
        playbackRate = 1.0
    }
}

/// Manages WebSocket + HTTP sync with PeanutButter and offline `.jellyset`/`.jellychart` loading.
@MainActor
public final class JellySyncClient: ObservableObject {
    public let libraryStore = LibraryStore.shared
    public let cloudSync = CloudFolderSyncManager.shared

    private var loadedCloudBundles: [UUID: (
        bundle: JellySetlistBundle,
        pdfsBySongId: [UUID: Data],
        variantPdfsById: [UUID: Data],
        variantMusicXmlById: [UUID: Data]
    )] = [:]

    @Published public private(set) var connectionState: JellyConnectionState = .disconnected
    @Published public private(set) var setlist: ChartSetlistResponse? = nil
    @Published public private(set) var liveSessionSetlist: ChartSetlistResponse? = nil
    @Published public private(set) var stageSource: StageSource = .live
    @Published public private(set) var chartsBySongId: [UUID: SongChart] = [:]
    @Published public private(set) var pdfsBySongId: [UUID: Data] = [:]
    @Published public private(set) var musicXmlBySongId: [UUID: Data] = [:]
    @Published public private(set) var variantChartsById: [UUID: SongChart] = [:]
    @Published public private(set) var variantPdfsById: [UUID: Data] = [:]
    @Published public private(set) var variantMusicXmlById: [UUID: Data] = [:]
    @Published public private(set) var selectedVariantIdBySongId: [UUID: UUID] = [:]

    @Published public private(set) var liveSongIndex: Int = 0
    @Published public var viewedSongIndex: Int = 0
    @Published public var isFollowingLive: Bool = true

    @Published public private(set) var activeSectionId: UUID? = nil
    @Published public private(set) var nextSectionId: UUID? = nil
    @Published public private(set) var enqueuedSectionId: UUID? = nil
    @Published public private(set) var enqueuedSectionName: String? = nil

    @Published public private(set) var isLoopActive: Bool = false
    @Published public private(set) var loopMode: String = "none"
    @Published public private(set) var loopedSectionId: UUID? = nil

    public let transportClock = JellyTransportClock()
    public let practiceStore = PracticeAudioStore.shared
    public let practiceEngine = PracticeAudioEngine()
    @Published public var isPracticeMixerOpen: Bool = false
    @Published public private(set) var practiceDownloadState: PracticeDownloadState = .idle
    @Published public private(set) var activePracticeSetlistId: UUID? = nil
    @Published public private(set) var liveKey: String = ""
    @Published public private(set) var liveBPM: Double = 0
    @Published public private(set) var liveTimeSignature: String = "4/4"
    @Published public private(set) var activeDirectionalCue: String? = nil

    @Published public var settings: MusicianViewSettings {
        didSet {
            store.saveSettings(settings)
            syncViewedSongToLiveIfNeeded()
        }
    }

    private struct ClockAnchor {
        let songId: UUID
        let currentTime: TimeInterval
        let bar: Int
        let beat: Int
        let bpm: Double
        let timeSigNumerator: Int
        let timeSigDenominator: Int
        let receivedAt: ContinuousClock.Instant
    }

    private static let beatFallbackGraceSeconds: TimeInterval = 0.08
    private static let silentReconnectGraceSeconds: TimeInterval = 2.0
    private static let reconnectTimeoutSeconds: TimeInterval = 60
    private static let reconnectBackoffSeconds: [Double] = [0.2, 0.6, 1.5, 2.5, 4, 6, 8]

    private let store = OfflineChartStore.shared
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 10
        return URLSession(configuration: config)
    }()
    private let wsSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 300
        config.timeoutIntervalForResource = 0
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()
    private let practiceSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        config.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: config)
    }()

    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var resolveTask: Task<Void, Never>?
    private var wsHandshakeTimeoutTask: Task<Void, Never>?
    private var cueDismissTask: Task<Void, Never>?
    private var clockTask: Task<Void, Never>?
    private var clockAnchor: ClockAnchor?
    private var liveTimeSignatureNumerator: Int = 4
    private var liveTimeSignatureDenominator: Int = 4
    private var predictiveNextSongId: UUID? = nil

    private var targetHost: String?
    private var targetPort: UInt16 = 8085
    private var targetDisplayName: String = "PeanutButter"
    private var activePasscode: String?
    private var shouldAutoReconnect: Bool = false
    private var isSilentReconnecting: Bool = false
    private var reconnectStartedAt: Date?
    private var reconnectAttempt: Int = 0

    public init() {
        self.settings = OfflineChartStore.shared.loadSettings()
        if let cached = store.loadCachedSetlist() {
            self.setlist = cached
            self.liveSessionSetlist = cached
            self.viewedSongIndex = max(0, min(cached.activeSongIndex, max(0, cached.songs.count - 1)))
            for song in cached.songs {
                if let chart = store.loadCachedChart(forSongId: song.songId, expectedRevisionHash: song.chartRevisionHash) {
                    chartsBySongId[song.songId] = chart
                }
                if song.hasPdf, let pdf = store.loadCachedPDF(forSongId: song.songId) {
                    pdfsBySongId[song.songId] = pdf
                }
                if let xml = store.loadCachedMusicXml(forId: song.songId) {
                    musicXmlBySongId[song.songId] = xml
                }
                for variant in song.chartVariants {
                    if let vChart = store.loadCachedChart(forSongId: variant.id, expectedRevisionHash: variant.revisionHash) {
                        variantChartsById[variant.id] = vChart
                    }
                    if variant.hasPdf, let vPdf = store.loadCachedPDF(forSongId: variant.id) {
                        variantPdfsById[variant.id] = vPdf
                    }
                    if variant.hasMusicXml, let vXml = store.loadCachedMusicXml(forId: variant.id) {
                        variantMusicXmlById[variant.id] = vXml
                    }
                }
            }
            applySongMetadataDefaults()
        }
        setupPracticeEngineCallbacks()
    }

    public var isPracticeModeActive: Bool {
        guard stageSource != .live, let setlistId = activePracticeSetlistId else { return false }
        return practiceStore.hasPracticeAudio(forSetlistId: setlistId)
    }

    private func setupPracticeEngineCallbacks() {
        practiceEngine.onPlaybackUpdate = { [weak self] time, playing in
            self?.handlePracticePlaybackUpdate(time: time, isPlaying: playing)
        }
    }

    private func handlePracticePlaybackUpdate(time: TimeInterval, isPlaying: Bool) {
        guard isPracticeModeActive, let song = currentViewedSong else { return }

        if transportClock.isPlaying != isPlaying {
            transportClock.isPlaying = isPlaying
        }

        let speed = practiceEngine.mixState.playbackSpeed
        let baseBPM = (practiceEngine.loadedSongManifest?.bpm ?? song.bpm) > 20
            ? (practiceEngine.loadedSongManifest?.bpm ?? song.bpm)
            : song.bpm
        let effectiveBPM = max(20, baseBPM * speed)
        if abs(liveBPM - effectiveBPM) > 0.01 { liveBPM = effectiveBPM }
        transportClock.bpm = effectiveBPM
        transportClock.playbackRate = speed

        if let manifest = practiceEngine.loadedSongManifest {
            if let activeKeyPoint = manifest.keyChanges.last(where: { time + 0.02 >= $0.time }) {
                if liveKey != activeKeyPoint.effectiveKey {
                    liveKey = activeKeyPoint.effectiveKey
                }
            } else if liveKey != manifest.effectiveKey {
                liveKey = manifest.effectiveKey
            }

            let nextTSNum: Int
            let nextTSDen: Int
            if let activeTS = manifest.timeSignatureChanges.last(where: { time + 0.02 >= $0.time }) {
                nextTSNum = max(1, activeTS.numerator)
                nextTSDen = max(1, activeTS.denominator)
            } else {
                nextTSNum = max(1, manifest.timeSignatureNumerator)
                nextTSDen = max(1, manifest.timeSignatureDenominator)
            }
            liveTimeSignatureNumerator = nextTSNum
            liveTimeSignatureDenominator = nextTSDen
            let nextTSString = "\(nextTSNum)/\(nextTSDen)"
            if liveTimeSignature != nextTSString { liveTimeSignature = nextTSString }
            transportClock.timeSignatureNumerator = nextTSNum
            transportClock.timeSignatureDenominator = nextTSDen
        }

        let nextLooping = practiceEngine.isLoopingSection
        if isLoopActive != nextLooping { isLoopActive = nextLooping }
        let nextLoopMode = nextLooping ? "infinite" : "none"
        if loopMode != nextLoopMode { loopMode = nextLoopMode }
        let nextLoopedId = practiceEngine.activeLoopSection?.id
        if loopedSectionId != nextLoopedId { loopedSectionId = nextLoopedId }

        let sections = song.sections
        let activeIdx = sections.firstIndex { sec in
            guard let start = sec.startTime, let end = sec.endTime else { return false }
            return time >= start && time < end
        }
        if let activeIdx {
            let newActiveId = sections[activeIdx].id
            let newNextId = (activeIdx + 1 < sections.count) ? sections[activeIdx + 1].id : nil
            if activeSectionId != newActiveId { activeSectionId = newActiveId }
            if nextSectionId != newNextId { nextSectionId = newNextId }
        } else if let first = sections.first, time < (first.startTime ?? 0) {
            if activeSectionId != nil { activeSectionId = nil }
            if nextSectionId != first.id { nextSectionId = first.id }
        }

        let activeSection = activeIdx.map { sections[$0] }
        let (newBar, newBeat) = computePracticeBarBeat(
            at: time,
            baseBPM: baseBPM,
            manifest: practiceEngine.loadedSongManifest,
            activeSection: activeSection
        )
        if transportClock.bar != newBar { transportClock.bar = newBar }
        if transportClock.beat != newBeat {
            transportClock.beat = newBeat
            transportClock.lastBeatDate = Date()
        }
        let now = Date()
        if !isPlaying
            || transportClock.songTimeAnchorDate == .distantPast
            || abs(time - transportClock.currentEstimatedSongTime(at: now)) > 0.15 {
            transportClock.syncTransportTime(time, at: now)
        }
        updateSectionBarProgress()
    }

    private func computePracticeBarBeat(
        at time: TimeInterval,
        baseBPM: Double,
        manifest: PracticeSongManifest?,
        activeSection: ArrangementSectionRef?
    ) -> (bar: Int, beat: Int) {
        let safeBPM = max(20.0, baseBPM)
        let initNum = max(1, manifest?.timeSignatureNumerator ?? liveTimeSignatureNumerator)
        let initDen = max(1, manifest?.timeSignatureDenominator ?? liveTimeSignatureDenominator)
        let sortedChanges = (manifest?.timeSignatureChanges ?? []).sorted { $0.time < $1.time }

        var segStart: TimeInterval = 0.0
        var accumulatedBars: Int = 0
        var segNum = initNum
        var segDen = initDen

        if let sec = activeSection,
           let startBar = sec.startBar, startBar > 0,
           let startTime = sec.startTime, startTime >= 0 {
            segStart = startTime
            accumulatedBars = startBar - 1
            if let activeAtStart = sortedChanges.last(where: { $0.time <= startTime + 0.02 }) {
                segNum = max(1, activeAtStart.numerator)
                segDen = max(1, activeAtStart.denominator)
            }
        }

        for change in sortedChanges where change.time > segStart + 0.02 && change.time <= time + 0.02 {
            let beatDur = (60.0 / safeBPM) * (4.0 / Double(max(1, segDen)))
            let barDur = beatDur * Double(max(1, segNum))
            if barDur > 0 {
                accumulatedBars += max(0, Int(((change.time - segStart) / barDur).rounded()))
            }
            segStart = change.time
            segNum = max(1, change.numerator)
            segDen = max(1, change.denominator)
        }

        let beatDur = (60.0 / safeBPM) * (4.0 / Double(max(1, segDen)))
        let elapsedInSeg = max(0.0, time - segStart)
        let beatsInSeg = beatDur > 0 ? max(0, Int(((elapsedInSeg + 0.01) / beatDur).rounded(.down))) : 0
        let bar = accumulatedBars + (beatsInSeg / max(1, segNum)) + 1
        let beat = (beatsInSeg % max(1, segNum)) + 1
        return (bar, beat)
    }

    private func loadPracticeAudioForCurrentSongIfAvailable() {
        guard stageSource != .live,
              let setlistId = activePracticeSetlistId,
              let song = currentViewedSong,
              let manifest = practiceStore.manifest(forSetlistId: setlistId),
              let songManifest = manifest.songManifest(for: song.songId) else {
            practiceEngine.stopAndUnload()
            return
        }
        practiceEngine.loadSong(setlistId: setlistId, manifest: songManifest, sections: song.sections)
    }

    public var currentViewedSong: ChartSetlistSongSummary? {
        guard let songs = setlist?.songs, viewedSongIndex >= 0, viewedSongIndex < songs.count else {
            return nil
        }
        return songs[viewedSongIndex]
    }

    public var availableSetlistPartNames: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for song in setlist?.songs ?? [] {
            for variant in song.chartVariants where !variant.isDefault {
                let trimmed = variant.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let lower = trimmed.lowercased()
                guard !trimmed.isEmpty, lower != "chord chart", !seen.contains(lower) else { continue }
                seen.insert(lower)
                result.append(trimmed)
            }
        }
        return result.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    public func setPreferredPart(_ partName: String?) {
        let cleaned = partName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (cleaned?.isEmpty == false) ? cleaned : nil
        settings.preferredPartName = normalized
        settings.preferredInstrumentRole = nil
        selectedVariantIdBySongId.removeAll()
        if connectionState.isConnected,
           let song = currentViewedSong,
           let activeVar = activeVariant(for: song),
           (!activeVar.isDefault || activeVar.hasMusicXml) {
            Task {
                await ensureVariantLoaded(songId: song.songId, variant: activeVar)
            }
        }
    }

    private static func inferredRole(forPartNameLower lower: String) -> ChartInstrumentRole? {
        if let exact = ChartInstrumentRole.allCases.first(where: { $0.displayName.lowercased() == lower }) {
            return exact
        }
        if lower.contains("violin") || lower.contains("viola") || lower.contains("cello") || lower.contains("strings") {
            return .strings
        }
        if lower.contains("trumpet") || lower.contains("trombone") || lower.contains("horn") || lower.contains("tuba") || lower.contains("brass") {
            return .brass
        }
        if lower.contains("piano") { return .piano }
        if lower.contains("key") || lower.contains("synth") { return .keys }
        if lower.contains("vocal") || lower.contains("choir") { return .vocals }
        if lower.contains("acoustic") { return .acousticGuitar }
        if lower.contains("electric") { return .electricGuitar }
        if lower.contains("bass") { return .bass }
        if lower.contains("drum") || lower.contains("percussion") { return .drums }
        if lower.contains("lead") { return .leadSheet }
        if lower.contains("chord") { return .chordChart }
        return nil
    }

    public func activeVariant(for song: ChartSetlistSongSummary) -> ChartVariantSummary? {
        if let chosen = selectedVariantIdBySongId[song.songId],
           let found = song.chartVariants.first(where: { $0.id == chosen }) {
            return found
        }
        if let rawPref = settings.preferredPartName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawPref.isEmpty {
            let prefLower = rawPref.lowercased()
            if let exact = song.chartVariants.first(where: {
                $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == prefLower
            }) {
                return exact
            }
            if let partial = song.chartVariants.first(where: {
                let vName = $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return !vName.isEmpty && (vName.hasPrefix(prefLower) || vName.contains(prefLower) || prefLower.contains(vName))
            }) {
                return partial
            }
            if let mappedRole = Self.inferredRole(forPartNameLower: prefLower),
               let roleMatch = song.chartVariants.first(where: { $0.instrumentRole == mappedRole }) {
                return roleMatch
            }
        } else if let pref = settings.preferredInstrumentRole,
                  let matched = song.chartVariants.first(where: { $0.instrumentRole == pref }) {
            return matched
        }
        return song.chartVariants.first(where: \.isDefault) ?? song.chartVariants.first
    }

    public var currentViewedVariant: ChartVariantSummary? {
        currentViewedSong.flatMap { activeVariant(for: $0) }
    }

    public var currentViewedChart: SongChart? {
        guard let song = currentViewedSong else { return nil }
        return chart(for: song)
    }

    public var currentViewedPDF: Data? {
        guard let song = currentViewedSong else { return nil }
        return pdfData(for: song)
    }

    public func chart(for song: ChartSetlistSongSummary) -> SongChart? {
        if let v = activeVariant(for: song), let vc = variantChartsById[v.id] {
            return vc
        }
        return chartsBySongId[song.songId]
    }

    public func pdfData(for song: ChartSetlistSongSummary) -> Data? {
        if let v = activeVariant(for: song), let vp = variantPdfsById[v.id] {
            return vp
        }
        return pdfsBySongId[song.songId]
    }

    public var currentViewedMusicXml: Data? {
        guard let song = currentViewedSong else { return nil }
        return musicXmlData(for: song)
    }

    public var currentDrawingKey: String {
        guard let song = currentViewedSong else { return "" }
        return drawingKey(for: song)
    }

    public func musicXmlData(for song: ChartSetlistSongSummary) -> Data? {
        if let v = activeVariant(for: song), let vm = variantMusicXmlById[v.id] {
            return vm
        }
        return musicXmlBySongId[song.songId]
    }

    public func drawingKey(for song: ChartSetlistSongSummary) -> String {
        if let v = activeVariant(for: song), !v.isDefault {
            return "\(song.songId.uuidString)_\(v.id.uuidString)"
        }
        return song.songId.uuidString
    }

    public func selectVariant(_ variant: ChartVariantSummary, forSongId songId: UUID) {
        selectedVariantIdBySongId[songId] = variant.id
        if connectionState.isConnected {
            Task {
                await ensureVariantLoaded(songId: songId, variant: variant)
            }
        }
    }

    public static func formatBPM(_ bpm: Double) -> String {
        let rounded = (bpm * 100.0).rounded() / 100.0
        if abs(rounded - rounded.rounded()) < 0.005 {
            return "\(Int(rounded.rounded()))"
        }
        if abs(rounded * 10.0 - (rounded * 10.0).rounded()) < 0.05 {
            return String(format: "%.1f", rounded)
        }
        return String(format: "%.2f", rounded)
    }

    public var liveSongSummary: ChartSetlistSongSummary? {
        guard let songs = setlist?.songs, liveSongIndex >= 0, liveSongIndex < songs.count else {
            return nil
        }
        return songs[liveSongIndex]
    }

    public var isShowingLookaheadForSkippedSong: Bool {
        connectionState.isConnected && isFollowingLive && predictiveNextSongId == nil && viewedSongIndex != liveSongIndex
    }

    public func songHasChart(_ song: ChartSetlistSongSummary) -> Bool {
        chartsBySongId[song.songId] != nil
            || musicXmlBySongId[song.songId] != nil
            || song.chartRevisionHash != nil
            || song.hasPdf
            || !song.chartVariants.isEmpty
    }

    public func isSongSkipped(_ song: ChartSetlistSongSummary) -> Bool {
        song.skipInCharts
            || settings.locallySkippedSongIds.contains(song.songId)
            || (settings.skipSongsWithoutCharts && !songHasChart(song))
    }

    public func toggleLocalSkip(for songId: UUID) {
        if settings.locallySkippedSongIds.contains(songId) {
            settings.locallySkippedSongIds.remove(songId)
        } else {
            settings.locallySkippedSongIds.insert(songId)
        }
    }

    private func resolveFollowedSongIndex(for liveIdx: Int) -> Int {
        guard let songs = setlist?.songs, !songs.isEmpty else { return 0 }
        let clamped = max(0, min(liveIdx, songs.count - 1))
        if !isSongSkipped(songs[clamped]) {
            return clamped
        }
        if clamped + 1 < songs.count {
            for idx in (clamped + 1)..<songs.count where !isSongSkipped(songs[idx]) {
                return idx
            }
        }
        if clamped > 0 {
            for idx in (0..<clamped).reversed() where !isSongSkipped(songs[idx]) {
                return idx
            }
        }
        return clamped
    }

    private func syncViewedSongToLiveIfNeeded() {
        guard stageSource == .live, isFollowingLive, let songs = setlist?.songs, !songs.isEmpty else { return }
        let targetIdx = resolveFollowedSongIndex(for: liveSongIndex)
        if viewedSongIndex != targetIdx {
            viewedSongIndex = targetIdx
            if targetIdx != liveSongIndex {
                activeSectionId = nil
                nextSectionId = nil
                enqueuedSectionId = nil
                enqueuedSectionName = nil
                stopLocalClock()
            }
            applySongMetadataDefaults()
        }
        setupPracticeEngineCallbacks()
    }

    public var canReconnectLastHost: Bool {
        !(targetHost ?? "").isEmpty || !store.loadLastManualConnection().host.isEmpty
    }

    public var lastKnownHostLabel: String {
        if let host = targetHost, !host.isEmpty {
            return targetDisplayName
        }
        return store.loadLastManualConnection().host
    }

    public func reconnectLastHost() {
        if let host = targetHost, !host.isEmpty {
            connect(host: host, port: targetPort, displayName: targetDisplayName, passcode: activePasscode)
            return
        }
        let last = store.loadLastManualConnection()
        if !last.host.isEmpty {
            connect(host: last.host, port: last.port, displayName: last.host, passcode: activePasscode)
        }
    }

    public func connect(toDiscovered host: DiscoveredPeanutButterHost, passcode: String? = nil) {
        if let resolvedHost = host.resolvedHost, let resolvedPort = host.resolvedPort {
            print("[JellySync] Using pre-resolved '\(host.name)' -> \(resolvedHost):\(resolvedPort)")
            connect(host: resolvedHost, port: resolvedPort, displayName: host.name, passcode: passcode)
            return
        }

        disconnect(clearReconnect: true)
        connectionState = .connecting(host.name)
        print("[JellySync] Resolving Bonjour host '\(host.name)'...")
        resolveTask = Task { [weak self] in
            do {
                let resolved = try await BonjourHostBrowser.resolveHostAndPort(for: host.endpoint)
                guard !Task.isCancelled, let self else { return }
                print("[JellySync] Resolved '\(host.name)' -> \(resolved.host):\(resolved.port)")
                self.connect(host: resolved.host, port: resolved.port, displayName: host.name, passcode: passcode)
            } catch {
                guard !Task.isCancelled, let self else { return }
                print("[JellySync] Failed to resolve '\(host.name)': \(error.localizedDescription)")
                self.connectionState = .error("Could not resolve \(host.name): \(error.localizedDescription)")
            }
        }
    }

    public func connect(host: String, port: UInt16, displayName: String? = nil, passcode: String? = nil) {
        practiceEngine.stopAndUnload()
        isPracticeMixerOpen = false
        activePracticeSetlistId = nil
        disconnect(clearReconnect: true)
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanHost.isEmpty else {
            connectionState = .error("Host address is empty")
            return
        }

        targetHost = cleanHost
        targetPort = port
        targetDisplayName = displayName ?? cleanHost
        activePasscode = passcode
        shouldAutoReconnect = true
        reconnectStartedAt = nil
        reconnectAttempt = 0
        store.saveLastManualConnection(host: cleanHost, port: port)

        openWebSocket(host: cleanHost, port: port, passcode: passcode)
    }

    public func submitPasscode(_ passcode: String) {
        guard let host = targetHost else { return }
        connect(host: host, port: targetPort, displayName: targetDisplayName, passcode: passcode)
    }

    public func disconnect(clearReconnect: Bool = true) {
        predictiveNextSongId = nil
        stopLocalClock()
        if clearReconnect {
            shouldAutoReconnect = false
            isSilentReconnecting = false
            resolveTask?.cancel()
            resolveTask = nil
            reconnectTask?.cancel()
            reconnectTask = nil
            reconnectStartedAt = nil
            reconnectAttempt = 0
        }
        receiveTask?.cancel()
        receiveTask = nil
        pingTask?.cancel()
        pingTask = nil
        wsHandshakeTimeoutTask?.cancel()
        wsHandshakeTimeoutTask = nil
        webSocketTask?.cancel(with: .normalClosure, reason: nil)
        webSocketTask = nil
        if clearReconnect {
            connectionState = .disconnected
        }
    }

    public func selectSong(at index: Int) {
        guard let songs = setlist?.songs, index >= 0, index < songs.count else { return }
        predictiveNextSongId = nil
        viewedSongIndex = index
        let followedIdx = resolveFollowedSongIndex(for: liveSongIndex)
        isFollowingLive = (index == followedIdx) && connectionState.isConnected
        if !isFollowingLive || index != liveSongIndex {
            activeSectionId = nil
            nextSectionId = nil
            enqueuedSectionId = nil
            enqueuedSectionName = nil
            stopLocalClock()
        }
        applySongMetadataDefaults()
        if isPracticeModeActive {
            loadPracticeAudioForCurrentSongIfAvailable()
        }
    }

    public func returnToLive() {
        practiceEngine.stopAndUnload()
        transportClock.playbackRate = 1.0
        isPracticeMixerOpen = false
        activePracticeSetlistId = nil
        predictiveNextSongId = nil
        if stageSource != .live {
            stageSource = .live
            if let live = liveSessionSetlist {
                self.setlist = live
            }
        }
        isFollowingLive = true
        viewedSongIndex = resolveFollowedSongIndex(for: liveSongIndex)
        if viewedSongIndex != liveSongIndex {
            activeSectionId = nil
            nextSectionId = nil
            enqueuedSectionId = nil
            enqueuedSectionName = nil
            stopLocalClock()
        }
        applySongMetadataDefaults()
    }

    // MARK: - Library & Custom Sets

    public func openLibrarySong(_ entry: LibrarySongEntry) {
        predictiveNextSongId = nil
        stopLocalClock()
        isFollowingLive = false
        stageSource = .librarySong(entry.id)
        let built = libraryStore.makeSingleSongResponse(for: entry)
        self.setlist = built.response
        for (id, chart) in built.charts { self.chartsBySongId[id] = chart }
        for (id, pdf) in built.pdfs { self.pdfsBySongId[id] = pdf }
        for (id, xml) in built.musicXmls { self.musicXmlBySongId[id] = xml }
        self.viewedSongIndex = 0
        self.activeSectionId = nil
        self.nextSectionId = nil
        self.enqueuedSectionId = nil
        self.enqueuedSectionName = nil
        libraryStore.markOpened(entry.id)
        applySongMetadataDefaults()
    }

    public func openLocalSetlist(_ localSetlist: LocalSetlist, initialIndex: Int = 0) {
        predictiveNextSongId = nil
        stopLocalClock()
        isFollowingLive = false
        stageSource = .localSet(localSetlist.id)
        let hasPracticeAudio = practiceStore.hasPracticeAudio(forSetlistId: localSetlist.id)
        let practiceManifest = hasPracticeAudio ? practiceStore.manifest(forSetlistId: localSetlist.id) : nil
        let built = libraryStore.makeSetlistResponse(for: localSetlist, practiceManifest: practiceManifest)
        self.setlist = built.response
        for (id, chart) in built.charts { self.chartsBySongId[id] = chart }
        for (id, pdf) in built.pdfs { self.pdfsBySongId[id] = pdf }
        for (id, xml) in built.musicXmls { self.musicXmlBySongId[id] = xml }
        let maxIdx = max(0, built.response.songs.count - 1)
        self.viewedSongIndex = max(0, min(initialIndex, maxIdx))
        self.activeSectionId = nil
        self.nextSectionId = nil
        self.enqueuedSectionId = nil
        self.enqueuedSectionName = nil
        applySongMetadataDefaults()
        if hasPracticeAudio {
            self.activePracticeSetlistId = localSetlist.id
            loadPracticeAudioForCurrentSongIfAvailable()
        } else {
            self.activePracticeSetlistId = nil
            practiceEngine.stopAndUnload()
            isPracticeMixerOpen = false
        }
    }

    public func openCloudSetlist(_ entry: JellyCloudSetlistIndexEntry, initialIndex: Int = 0) async throws {
        let loaded: (
            bundle: JellySetlistBundle,
            pdfsBySongId: [UUID: Data],
            variantPdfsById: [UUID: Data],
            variantMusicXmlById: [UUID: Data]
        )
        if initialIndex > 0, let cached = loadedCloudBundles[entry.setlistId] {
            loaded = cached
        } else {
            loaded = try await cloudSync.loadCloudSetlistBundle(entry)
            loadedCloudBundles[entry.setlistId] = loaded
        }

        predictiveNextSongId = nil
        stopLocalClock()
        isFollowingLive = false
        stageSource = .cloudSet(entry.setlistId)

        let response = ChartSetlistResponse(
            setlistId: loaded.bundle.setlistId,
            setlistName: loaded.bundle.setlistName,
            activeSongIndex: 0,
            songs: loaded.bundle.songs
        )
        self.setlist = response
        for (key, chart) in loaded.bundle.charts {
            if let uuid = UUID(uuidString: key) {
                self.chartsBySongId[uuid] = chart
            }
        }
        for (id, pdf) in loaded.pdfsBySongId {
            self.pdfsBySongId[id] = pdf
        }
        if let vCharts = loaded.bundle.variantCharts {
            for (key, chart) in vCharts {
                if let uuid = UUID(uuidString: key) {
                    self.variantChartsById[uuid] = chart
                }
            }
        }
        if let vXmls = loaded.bundle.variantMusicXml {
            for (key, xmlStr) in vXmls {
                if let uuid = UUID(uuidString: key),
                   let data = xmlStr.data(using: .utf8) {
                    self.variantMusicXmlById[uuid] = data
                }
            }
        }
        for (id, pdf) in loaded.variantPdfsById {
            self.variantPdfsById[id] = pdf
        }
        for (id, xml) in loaded.variantMusicXmlById {
            self.variantMusicXmlById[id] = xml
        }
        let maxIdx = max(0, response.songs.count - 1)
        self.viewedSongIndex = max(0, min(initialIndex, maxIdx))
        self.activeSectionId = nil
        self.nextSectionId = nil
        self.enqueuedSectionId = nil
        self.enqueuedSectionName = nil
        applySongMetadataDefaults()
    }

    public func selectCloudSetSong(setlistId: UUID, at index: Int) {
        guard case .cloudSet(let openId) = stageSource, openId == setlistId else { return }
        selectSong(at: index)
    }

    @discardableResult
    public func saveCloudSetCopyToMySets(_ entry: JellyCloudSetlistIndexEntry) async throws -> LocalSetlist {
        let loaded = try await cloudSync.loadCloudSetlistBundle(entry)
        loadedCloudBundles[entry.setlistId] = loaded
        var items: [LocalSetlistItem] = []
        for summary in loaded.bundle.songs {
            if let chart = loaded.bundle.charts[summary.songId.uuidString] {
                let saved = libraryStore.upsertSong(
                    from: summary,
                    chart: chart,
                    pdfData: loaded.pdfsBySongId[summary.songId],
                    source: .cloudSync
                )
                let trimmedKey = summary.effectiveKey.trimmingCharacters(in: .whitespacesAndNewlines)
                items.append(LocalSetlistItem(
                    librarySongId: saved.id,
                    overrideKey: trimmedKey.isEmpty ? nil : trimmedKey,
                    overrideBpm: summary.bpm > 0 ? summary.bpm : nil
                ))
            }
        }
        return libraryStore.createSetlist(name: entry.setlistName, items: items)
    }

    @discardableResult
    public func saveLiveSongToLibrary(_ summary: ChartSetlistSongSummary) -> LibrarySongEntry? {
        guard let chart = chartsBySongId[summary.songId] else { return nil }
        return libraryStore.upsertSong(
            from: summary,
            chart: chart,
            pdfData: pdfsBySongId[summary.songId],
            source: .peanutButterSync
        )
    }

    @discardableResult
    public func saveLiveSetToLibrary() -> LocalSetlist? {
        guard let sourceSet = liveSessionSetlist ?? setlist else { return nil }
        var items: [LocalSetlistItem] = []
        for summary in sourceSet.songs {
            if let entry = saveLiveSongToLibrary(summary) {
                let trimmedKey = summary.effectiveKey.trimmingCharacters(in: .whitespacesAndNewlines)
                items.append(LocalSetlistItem(
                    librarySongId: entry.id,
                    overrideKey: trimmedKey.isEmpty ? nil : trimmedKey,
                    overrideBpm: summary.bpm > 0 ? summary.bpm : nil
                ))
            }
        }
        guard !items.isEmpty else { return nil }
        return libraryStore.createSetlist(name: sourceSet.setlistName, items: items)
    }

    public func importFilesToLibrary(from urls: [URL]) throws {
        var lastSetlist: LocalSetlist?
        var lastSong: LibrarySongEntry?
        for url in urls {
            let ext = url.pathExtension.lowercased()
            if ext == "jellypractice" {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                let (bundle, manifest) = try practiceStore.importJellyPracticeArchive(from: url)
                let savedSet = saveBundleToLibrary(
                    bundle,
                    preservingSetlistId: manifest.setlistId,
                    practiceManifest: manifest
                )
                lastSetlist = savedSet
                continue
            }
            let result = try libraryStore.importFile(from: url)
            if let s = result.setlist { lastSetlist = s }
            if let song = result.songs.last { lastSong = song }
        }
        if let lastSetlist {
            openLocalSetlist(lastSetlist)
        } else if let lastSong {
            openLibrarySong(lastSong)
        }
    }

    @discardableResult
    public func saveBundleToLibrary(
        _ bundle: JellySetlistBundle,
        preservingSetlistId setlistId: UUID? = nil,
        practiceManifest: PracticeSetManifest? = nil
    ) -> LocalSetlist {
        var items: [LocalSetlistItem] = []
        for summary in bundle.songs {
            if let chart = bundle.charts[summary.songId.uuidString] {
                let saved = libraryStore.upsertSong(
                    from: summary,
                    chart: chart,
                    pdfData: nil,
                    source: .imported
                )
                let manifestSong = practiceManifest?.songManifest(for: summary.songId)
                    ?? practiceManifest?.songs.first(where: { $0.title.caseInsensitiveCompare(summary.title) == .orderedSame })
                let manifestKey = manifestSong?.effectiveKey.trimmingCharacters(in: .whitespacesAndNewlines)
                let summaryKey = summary.effectiveKey.trimmingCharacters(in: .whitespacesAndNewlines)
                let resolvedKey = (manifestKey?.isEmpty == false) ? manifestKey! : (summaryKey.isEmpty ? nil : summaryKey)
                let resolvedBpm: Double? = {
                    if let mb = manifestSong?.bpm, mb > 0 { return mb }
                    if summary.bpm > 0 { return summary.bpm }
                    return nil
                }()
                items.append(LocalSetlistItem(
                    librarySongId: saved.id,
                    overrideKey: resolvedKey,
                    overrideBpm: resolvedBpm
                ))
            }
        }
        return libraryStore.createSetlist(
            id: setlistId ?? bundle.setlistId,
            name: bundle.setlistName,
            items: items
        )
    }

    public func downloadCurrentLiveSetForPractice() async {
        guard connectionState.isConnected,
              let sourceSet = liveSessionSetlist ?? setlist else {
            practiceDownloadState = .failed("Connect to PeanutButter first.")
            return
        }

        practiceDownloadState = .preparing("Preparing stems on PeanutButter…")
        do {
            guard var prepReq = makeHTTPRequest(path: "/api/charts/practice/prepare") else {
                practiceDownloadState = .failed("Invalid host configuration.")
                return
            }
            prepReq.httpMethod = "POST"
            let (prepData, prepResp) = try await session.data(for: prepReq)
            guard let http = prepResp as? HTTPURLResponse, http.statusCode == 200 else {
                practiceDownloadState = .failed("PeanutButter does not support Practice export yet.")
                return
            }

            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            var status = try decoder.decode(PracticePrepareStatus.self, from: prepData)

            var prepPollCount = 0
            while (status.status == "preparing" || status.status == "idle") && prepPollCount < 600 {
                prepPollCount += 1
                if status.status == "idle" || status.totalSongs == 0 {
                    practiceDownloadState = .preparing("Preparing stems on PeanutButter…")
                } else {
                    let songLabel = status.currentSongTitle ?? "song \(status.completedSongs + 1)/\(max(1, status.totalSongs))"
                    practiceDownloadState = .preparing("Baking \(songLabel) (\(status.completedSongs)/\(max(1, status.totalSongs)))…")
                }
                try await Task.sleep(nanoseconds: 750_000_000)
                guard var pollReq = makeHTTPRequest(path: "/api/charts/practice/prepare") else { break }
                pollReq.httpMethod = "POST"
                let (pData, _) = try await session.data(for: pollReq)
                status = try decoder.decode(PracticePrepareStatus.self, from: pData)
            }

            if status.status == "error" {
                practiceDownloadState = .failed(status.errorMessage ?? "Failed to bake stems.")
                return
            }

            guard let manReq = makeHTTPRequest(path: "/api/charts/practice/manifest") else { return }
            var manifest: PracticeSetManifest?
            for _ in 0..<600 {
                let (manData, manResp) = try await session.data(for: manReq)
                guard let manHttp = manResp as? HTTPURLResponse else {
                    practiceDownloadState = .failed("Could not fetch practice manifest.")
                    return
                }
                if manHttp.statusCode == 200 {
                    manifest = try decoder.decode(PracticeSetManifest.self, from: manData)
                    break
                } else if manHttp.statusCode == 202 {
                    if let acceptedStatus = try? decoder.decode(PracticePrepareStatus.self, from: manData) {
                        if acceptedStatus.status == "error" {
                            practiceDownloadState = .failed(acceptedStatus.errorMessage ?? "Failed to bake stems.")
                            return
                        }
                        if acceptedStatus.totalSongs > 0 {
                            let songLabel = acceptedStatus.currentSongTitle ?? "song \(acceptedStatus.completedSongs + 1)/\(max(1, acceptedStatus.totalSongs))"
                            practiceDownloadState = .preparing("Baking \(songLabel) (\(acceptedStatus.completedSongs)/\(max(1, acceptedStatus.totalSongs)))…")
                        } else {
                            practiceDownloadState = .preparing("Preparing stems on PeanutButter…")
                        }
                    }
                    try await Task.sleep(nanoseconds: 750_000_000)
                } else {
                    practiceDownloadState = .failed("Could not fetch practice manifest (HTTP \(manHttp.statusCode)).")
                    return
                }
            }
            guard let manifest else {
                practiceDownloadState = .failed("Timed out waiting for practice manifest.")
                return
            }

            struct StemDownloadSpec: Sendable {
                let songTitle: String
                let stemName: String
                let request: URLRequest
                let destURL: URL
                let expectedSize: Int64?
            }

            var downloadSpecs: [StemDownloadSpec] = []
            for song in manifest.songs {
                for stem in song.stems {
                    guard let stemReq = makeHTTPRequest(path: "/api/charts/practice/song/\(song.songId.uuidString)/stem/\(stem.id)") else {
                        continue
                    }
                    let destURL = practiceStore.stemFileURL(
                        setlistId: manifest.setlistId,
                        songId: song.songId,
                        stemId: stem.id
                    )
                    downloadSpecs.append(StemDownloadSpec(
                        songTitle: song.title,
                        stemName: stem.name,
                        request: stemReq,
                        destURL: destURL,
                        expectedSize: stem.fileSizeBytes
                    ))
                }
            }

            let totalStems = max(1, downloadSpecs.count)
            var completedStems = 0
            practiceDownloadState = .downloading(
                progress: 0,
                detail: "Downloading \(downloadSpecs.count) stems…"
            )

            let downloadSession = self.practiceSession
            let downloadOne: @Sendable (StemDownloadSpec) async throws -> (String, String) = { spec in
                let fm = FileManager.default
                if let expected = spec.expectedSize, expected > 0,
                   let attrs = try? fm.attributesOfItem(atPath: spec.destURL.path),
                   let existingSize = (attrs[.size] as? NSNumber)?.int64Value,
                   existingSize == expected {
                    return (spec.songTitle, spec.stemName)
                }
                let (tmpURL, stemResp) = try await downloadSession.download(for: spec.request)
                if let sHttp = stemResp as? HTTPURLResponse, sHttp.statusCode == 200 {
                    try fm.createDirectory(at: spec.destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if fm.fileExists(atPath: spec.destURL.path) {
                        try? fm.removeItem(at: spec.destURL)
                    }
                    try fm.moveItem(at: tmpURL, to: spec.destURL)
                } else {
                    try? fm.removeItem(at: tmpURL)
                }
                return (spec.songTitle, spec.stemName)
            }

            try await withThrowingTaskGroup(of: (String, String).self) { group in
                var nextIndex = 0
                let initialLimit = min(4, downloadSpecs.count)
                while nextIndex < initialLimit {
                    let spec = downloadSpecs[nextIndex]
                    nextIndex += 1
                    group.addTask { try await downloadOne(spec) }
                }

                for try await (songTitle, stemName) in group {
                    completedStems += 1
                    let progress = Double(completedStems) / Double(totalStems)
                    practiceDownloadState = .downloading(
                        progress: progress,
                        detail: "Downloading \(songTitle) — \(stemName) (\(completedStems)/\(totalStems))"
                    )
                    if nextIndex < downloadSpecs.count {
                        let spec = downloadSpecs[nextIndex]
                        nextIndex += 1
                        group.addTask { try await downloadOne(spec) }
                    }
                }
            }

            try practiceStore.saveManifest(manifest)

            var items: [LocalSetlistItem] = []
            for summary in sourceSet.songs {
                if let entry = saveLiveSongToLibrary(summary) {
                    let manifestSong = manifest.songManifest(for: summary.songId)
                        ?? manifest.songs.first(where: { $0.title.caseInsensitiveCompare(summary.title) == .orderedSame })
                    let manifestKey = manifestSong?.effectiveKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    let summaryKey = summary.effectiveKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    let resolvedKey = (manifestKey?.isEmpty == false) ? manifestKey! : (summaryKey.isEmpty ? nil : summaryKey)
                    let resolvedBpm: Double? = {
                        if let mb = manifestSong?.bpm, mb > 0 { return mb }
                        if summary.bpm > 0 { return summary.bpm }
                        return nil
                    }()
                    items.append(LocalSetlistItem(
                        librarySongId: entry.id,
                        overrideKey: resolvedKey,
                        overrideBpm: resolvedBpm
                    ))
                }
            }
            if !items.isEmpty {
                _ = libraryStore.createSetlist(id: manifest.setlistId, name: manifest.setlistName, items: items)
            }

            practiceDownloadState = .completed("Saved \"\(manifest.setlistName)\" for Practice!")
        } catch {
            practiceDownloadState = .failed(error.localizedDescription)
        }
    }

    public func clearLiveCache() {
        guard !connectionState.isConnected else { return }
        predictiveNextSongId = nil
        stopLocalClock()
        store.clearCachedSetlistAndCharts()
        liveSessionSetlist = nil
        if stageSource == .live {
            setlist = nil
            chartsBySongId = [:]
            pdfsBySongId = [:]
            liveSongIndex = 0
            viewedSongIndex = 0
            activeSectionId = nil
            nextSectionId = nil
            enqueuedSectionId = nil
            enqueuedSectionName = nil
            liveKey = ""
            liveBPM = 0
            liveTimeSignature = "4/4"
        }
    }

    public func loadDemoChart() {
        let demoChordPro = """
        {title: Amazing Grace (Demo)}
        {artist: Public Domain}
        {key: G}

        [Intro]
        [G]   [G7]   [C]   [G]

        [Verse 1]
        A[G]mazing [G7]grace how [C]sweet the [G]sound
        That saved a [Em]wretch like [D]me
        I [G]once was [G7]lost but [C]now am [G]found
        Was blind but [D]now I [G]see

        [Verse 2]
        'Twas [G]grace that [G7]taught my [C]heart to [G]fear
        And grace my [Em]fears re[D]lieved
        How [G]precious [G7]did that [C]grace ap[G]pear
        The hour I [D]first be[G]lieved

        [Verse 3]
        Through [G]many [G7]dangers, [C]toils and [G]snares
        I have al[Em]ready [D]come
        'Tis [G]grace hath [G7]brought me [C]safe thus [G]far
        And grace will [D]lead me [G]home

        [Outro]
        [G]   [C]   [D]   [G]
        """
        disconnect(clearReconnect: true)
        let chart = ChordProParser.parse(demoChordPro, defaultTitle: "Amazing Grace (Demo)", defaultKey: "G")
        let songId = chart.id
        let sections = chart.sections.map {
            ArrangementSectionRef(id: $0.id, name: $0.name, abbreviation: $0.abbreviation)
        }
        let summary = ChartSetlistSongSummary(
            songId: songId,
            title: chart.title,
            artist: chart.artist,
            bpm: 72,
            originalKey: chart.baseKey,
            effectiveKey: chart.baseKey,
            transposeSemitones: 0,
            timeSignatureNumerator: 3,
            timeSignatureDenominator: 4,
            sections: sections,
            chartRevisionHash: chart.revisionHash,
            hasPdf: false
        )
        let response = ChartSetlistResponse(
            setlistId: UUID(),
            setlistName: "Demo Setlist",
            activeSongIndex: 0,
            songs: [summary]
        )
        self.setlist = response
        self.chartsBySongId[songId] = chart
        self.liveSongIndex = 0
        self.viewedSongIndex = 0
        self.isFollowingLive = false
        self.activeSectionId = sections.first?.id
        self.nextSectionId = sections.dropFirst().first?.id
        self.enqueuedSectionId = nil
        self.enqueuedSectionName = nil
        applySongMetadataDefaults()
    }

    // MARK: - Offline Import

    public func importOfflineFile(from url: URL) throws {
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
            disconnect(clearReconnect: true)
            let response = ChartSetlistResponse(
                protocolVersion: ChartSyncProtocolVersion,
                setlistId: bundle.setlistId,
                setlistName: bundle.setlistName,
                activeSongIndex: 0,
                songs: bundle.songs
            )
            self.setlist = response
            self.liveSongIndex = 0
            self.viewedSongIndex = 0
            self.isFollowingLive = false
            for (key, chart) in bundle.charts {
                if let uuid = UUID(uuidString: key) {
                    chartsBySongId[uuid] = chart
                    store.saveCachedChart(chart, forSongId: uuid)
                }
            }
            store.saveCachedSetlist(response)
            applySongMetadataDefaults()
            return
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

        disconnect(clearReconnect: true)
        let songId = chart.id
        let sections = chart.sections.map {
            ArrangementSectionRef(id: $0.id, name: $0.name, abbreviation: $0.abbreviation)
        }
        let summary = ChartSetlistSongSummary(
            songId: songId,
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
        let response = ChartSetlistResponse(
            setlistId: UUID(),
            setlistName: "Offline Import",
            activeSongIndex: 0,
            songs: [summary]
        )
        self.setlist = response
        self.chartsBySongId[songId] = chart
        self.liveSongIndex = 0
        self.viewedSongIndex = 0
        self.isFollowingLive = false
        store.saveCachedChart(chart, forSongId: songId)
        store.saveCachedSetlist(response)
        applySongMetadataDefaults()
    }

    // MARK: - WebSocket & HTTP Internals

    private func openWebSocket(host: String, port: UInt16, passcode: String?, silent: Bool = false) {
        guard let wsURL = URL(string: "ws://\(host):\(port)/ws") else {
            print("[JellySync] Invalid WebSocket URL for host='\(host)' port=\(port)")
            isSilentReconnecting = false
            connectionState = .error("Invalid host URL")
            return
        }

        print("[JellySync] Opening WebSocket \(wsURL.absoluteString)\(silent ? " (silent)" : "")")
        if !silent {
            connectionState = .connecting(targetDisplayName)
        }
        let task = wsSession.webSocketTask(with: wsURL)
        task.maximumMessageSize = 8 * 1024 * 1024
        self.webSocketTask = task
        task.resume()

        wsHandshakeTimeoutTask?.cancel()
        wsHandshakeTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled, let self, self.webSocketTask === task else { return }
            if !self.connectionState.isConnected {
                print("[JellySync] WebSocket handshake timed out for \(wsURL.absoluteString)")
                self.handleSocketFailure(URLError(.timedOut))
            }
        }

        let hello = ChartClientHello(
            role: .charts,
            deviceName: UIDevice.current.name,
            protocolVersion: ChartSyncProtocolVersion,
            passcode: passcode
        )
        if let data = try? JSONEncoder().encode(hello),
           let text = String(data: data, encoding: .utf8) {
            task.send(.string(text)) { [weak self] error in
                if let error {
                    Task { @MainActor [weak self] in
                        guard let self, self.webSocketTask === task else { return }
                        self.handleSocketFailure(error)
                    }
                }
            }
        }

        receiveTask = Task.detached(priority: .userInitiated) { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await task.receive()
                    await MainActor.run { [weak self] in
                        self?.handleReceivedMessage(message, from: task)
                    }
                } catch {
                    if !Task.isCancelled {
                        await MainActor.run { [weak self] in
                            guard let self, self.webSocketTask === task else { return }
                            self.handleSocketFailure(error)
                        }
                    }
                    return
                }
            }
        }
    }

    private func handleReceivedMessage(_ message: URLSessionWebSocketTask.Message, from task: URLSessionWebSocketTask) {
        guard self.webSocketTask === task else { return }
        switch message {
        case .string(let text):
            handleIncomingText(text)
        case .data(let data):
            if let text = String(data: data, encoding: .utf8) {
                handleIncomingText(text)
            }
        @unknown default:
            break
        }
    }

    private func startPingLoop(for task: URLSessionWebSocketTask) {
        pingTask?.cancel()
        pingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard !Task.isCancelled, let self, self.webSocketTask === task else { return }
                task.sendPing { [weak self] error in
                    if let error {
                        Task { @MainActor [weak self] in
                            guard let self, self.webSocketTask === task else { return }
                            self.handleSocketFailure(error)
                        }
                    }
                }
            }
        }
    }

    private func handleIncomingText(_ text: String) {
        guard let data = text.data(using: .utf8) else { return }

        if let welcome = try? JSONDecoder().decode(ChartServerWelcome.self, from: data),
           welcome.type == "welcome" {
            print("[JellySync] Connected! Welcome from '\(welcome.hostName)'")
            wsHandshakeTimeoutTask?.cancel()
            wsHandshakeTimeoutTask = nil
            isSilentReconnecting = false
            reconnectStartedAt = nil
            reconnectAttempt = 0
            connectionState = .connected(hostName: welcome.hostName)
            isFollowingLive = true
            if let activeTask = webSocketTask {
                startPingLoop(for: activeTask)
            }
            Task {
                await fetchSetlistAndCharts()
            }
            return
        }

        guard let event = try? JSONDecoder().decode(ChartSyncEvent.self, from: data) else {
            return
        }

        switch event {
        case .authRequired:
            shouldAutoReconnect = false
            disconnect(clearReconnect: false)
            if let host = targetHost {
                connectionState = .authRequired(host: host, port: targetPort, name: targetDisplayName)
            }
        case .authFailed(let locked):
            shouldAutoReconnect = false
            disconnect(clearReconnect: false)
            connectionState = .error(locked ? "Too many attempts. Wait 30s." : "Incorrect passcode")
        case .setlistUpdated(_, _, let activeIdx):
            predictiveNextSongId = nil
            liveSongIndex = activeIdx
            syncViewedSongToLiveIfNeeded()
            Task {
                await fetchSetlistAndCharts()
            }
        case .songChanged(let songIndex, let songId, _, _, let effectiveKey, _, _, let bpm, let tsNum, let tsDen, let revHash):
            predictiveNextSongId = nil
            liveSongIndex = songIndex
            activeSectionId = nil
            nextSectionId = nil
            enqueuedSectionId = nil
            enqueuedSectionName = nil
            stopLocalClock()
            syncViewedSongToLiveIfNeeded()
            if isFollowingLive, currentViewedSong?.songId == songId {
                liveKey = effectiveKey
                liveBPM = bpm
                liveTimeSignatureNumerator = max(1, tsNum)
                liveTimeSignatureDenominator = max(1, tsDen)
                liveTimeSignature = "\(tsNum)/\(tsDen)"
            }
            Task {
                await ensureChartLoaded(songId: songId, revisionHash: revHash, hasPdfHint: nil)
                if let song = (liveSessionSetlist?.songs ?? setlist?.songs)?.first(where: { $0.songId == songId }),
                   let activeVar = activeVariant(for: song),
                   (!activeVar.isDefault || activeVar.hasMusicXml) {
                    await ensureVariantLoaded(songId: songId, variant: activeVar)
                }
                syncViewedSongToLiveIfNeeded()
            }
        case .sectionStarted(let songId, let sectionId, _, _, _):
            if isFollowingLive, currentViewedSong?.songId == songId {
                activeSectionId = sectionId
                if enqueuedSectionId == sectionId {
                    enqueuedSectionId = nil
                    enqueuedSectionName = nil
                }
                updateSectionBarProgress()
            }
        case .sectionNext(let songId, let sectionId, _, _):
            if isFollowingLive, currentViewedSong?.songId == songId {
                nextSectionId = sectionId
            }
        case .sectionEnqueued(let songId, let sectionId, _, let sectionName):
            if isFollowingLive, currentViewedSong?.songId == songId {
                enqueuedSectionId = sectionId
                enqueuedSectionName = sectionName
            }
        case .loopChanged(let songId, let active, let mode, let loopedId):
            if isFollowingLive, currentViewedSong?.songId == songId {
                isLoopActive = active
                loopMode = mode
                loopedSectionId = loopedId
            } else if isFollowingLive, active, predictiveNextSongId != nil {
                predictiveNextSongId = nil
                isLoopActive = active
                loopMode = mode
                loopedSectionId = loopedId
                syncViewedSongToLiveIfNeeded()
            }
        case .keyChanged(let songId, _, let effectiveKey, _):
            if isFollowingLive, currentViewedSong?.songId == songId {
                liveKey = effectiveKey
            }
        case .tempoChanged(let songId, let bpm, let tsNum, let tsDen):
            if isFollowingLive, currentViewedSong?.songId == songId {
                liveBPM = bpm
                liveTimeSignatureNumerator = max(1, tsNum)
                liveTimeSignatureDenominator = max(1, tsDen)
                liveTimeSignature = "\(tsNum)/\(tsDen)"
                if let existing = clockAnchor, existing.songId == songId {
                    let d = existing.receivedAt.duration(to: .now)
                    let elapsed = max(0.0, Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18)
                    clockAnchor = ClockAnchor(
                        songId: songId,
                        currentTime: existing.currentTime + elapsed,
                        bar: transportClock.bar,
                        beat: transportClock.beat,
                        bpm: bpm > 20 ? bpm : existing.bpm,
                        timeSigNumerator: max(1, tsNum),
                        timeSigDenominator: max(1, tsDen),
                        receivedAt: .now
                    )
                }
                updateSectionBarProgress()
            }
        case .directionalCueFired(let songId, _, let label, _):
            if isFollowingLive, currentViewedSong?.songId == songId {
                activeDirectionalCue = label
                cueDismissTask?.cancel()
                cueDismissTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    guard !Task.isCancelled else { return }
                    self?.activeDirectionalCue = nil
                }
            }
        case .transportTick(let songId, let playing, let currentTime, let b, let bt, _):
            if let predictedId = predictiveNextSongId, songId != predictedId {
                if !playing {
                    predictiveNextSongId = nil
                    if transportClock.isPlaying { transportClock.isPlaying = false }
                    stopLocalClock()
                    syncViewedSongToLiveIfNeeded()
                }
                return
            }
            if transportClock.isPlaying != playing {
                transportClock.isPlaying = playing
            }
            guard isFollowingLive, currentViewedSong?.songId == songId else {
                stopLocalClock()
                return
            }
            let previousBar = transportClock.bar
            let previousBeat = transportClock.beat
            if transportClock.bar != b { transportClock.bar = b }
            if transportClock.beat != bt { transportClock.beat = bt }
            if playing {
                let effectiveBPM = liveBPM > 20 ? liveBPM : (currentViewedSong?.bpm ?? 120)
                let now = Date()
                transportClock.syncTransportTime(currentTime, at: now)
                transportClock.bpm = effectiveBPM
                transportClock.timeSignatureNumerator = max(1, liveTimeSignatureNumerator)
                transportClock.timeSignatureDenominator = max(1, liveTimeSignatureDenominator)
                if b > previousBar || (b == previousBar && bt > previousBeat) || transportClock.lastBeatDate == .distantPast {
                    transportClock.lastBeatDate = now
                }
                clockAnchor = ClockAnchor(
                    songId: songId,
                    currentTime: currentTime,
                    bar: b,
                    beat: bt,
                    bpm: effectiveBPM,
                    timeSigNumerator: max(1, liveTimeSignatureNumerator),
                    timeSigDenominator: max(1, liveTimeSignatureDenominator),
                    receivedAt: .now
                )
                updateSectionBarProgress()
                startLocalClock()
            } else {
                stopLocalClock()
            }
        case .heartbeat:
            break
        }
    }

    private func handleSocketFailure(_ error: Error) {
        wsHandshakeTimeoutTask?.cancel()
        wsHandshakeTimeoutTask = nil
        pingTask?.cancel()
        pingTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        webSocketTask = nil
        guard shouldAutoReconnect, let host = targetHost else {
            isSilentReconnecting = false
            stopLocalClock()
            connectionState = .error(error.localizedDescription)
            return
        }
        if reconnectStartedAt == nil {
            reconnectStartedAt = Date()
        }
        let startedAt = reconnectStartedAt ?? Date()
        let elapsed = Date().timeIntervalSince(startedAt)
        if elapsed >= Self.reconnectTimeoutSeconds {
            print("[JellySync] Reconnect timed out after \(Int(Self.reconnectTimeoutSeconds))s; switching to offline.")
            shouldAutoReconnect = false
            isSilentReconnecting = false
            stopLocalClock()
            reconnectTask?.cancel()
            reconnectTask = nil
            reconnectStartedAt = nil
            reconnectAttempt = 0
            connectionState = .disconnected
            return
        }

        let wasConnected = connectionState.isConnected || isSilentReconnecting
        let useSilentGrace = wasConnected && elapsed < Self.silentReconnectGraceSeconds
        let rawDelay = Self.reconnectBackoffSeconds[min(reconnectAttempt, Self.reconnectBackoffSeconds.count - 1)]
        let delay = min(rawDelay, max(0.2, Self.reconnectTimeoutSeconds - elapsed))
        reconnectAttempt += 1

        if useSilentGrace {
            isSilentReconnecting = true
        } else {
            isSilentReconnecting = false
            stopLocalClock()
            let remaining = max(1, Int((Self.reconnectTimeoutSeconds - elapsed).rounded()))
            connectionState = .connecting("\(targetDisplayName) (reconnecting, \(remaining)s)")
        }

        reconnectTask?.cancel()
        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self, self.shouldAutoReconnect else { return }
            let currentElapsed = Date().timeIntervalSince(self.reconnectStartedAt ?? Date())
            if currentElapsed >= Self.reconnectTimeoutSeconds {
                print("[JellySync] Reconnect timed out after \(Int(Self.reconnectTimeoutSeconds))s; switching to offline.")
                self.shouldAutoReconnect = false
                self.isSilentReconnecting = false
                self.stopLocalClock()
                self.reconnectTask = nil
                self.reconnectStartedAt = nil
                self.reconnectAttempt = 0
                self.connectionState = .disconnected
                return
            }
            let stillSilent = self.isSilentReconnecting && currentElapsed < Self.silentReconnectGraceSeconds
            if !stillSilent && self.isSilentReconnecting {
                self.isSilentReconnecting = false
                self.stopLocalClock()
                let rem = max(1, Int((Self.reconnectTimeoutSeconds - currentElapsed).rounded()))
                self.connectionState = .connecting("\(self.targetDisplayName) (reconnecting, \(rem)s)")
            }
            self.openWebSocket(host: host, port: self.targetPort, passcode: self.activePasscode, silent: stillSilent)
        }
    }

    private func makeHTTPRequest(path: String) -> URLRequest? {
        guard let host = targetHost,
              let url = URL(string: "http://\(host):\(targetPort)\(path)") else {
            return nil
        }
        var req = URLRequest(url: url)
        if let passcode = activePasscode, !passcode.isEmpty {
            req.setValue(passcode, forHTTPHeaderField: "X-Charts-Passcode")
        }
        return req
    }

    private func fetchSetlistAndCharts() async {
        guard let req = makeHTTPRequest(path: "/api/charts/setlist") else { return }
        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return }
            let decoded = try JSONDecoder().decode(ChartSetlistResponse.self, from: data)
            self.liveSessionSetlist = decoded
            if stageSource == .live {
                self.setlist = decoded
            }
            self.liveSongIndex = decoded.activeSongIndex
            syncViewedSongToLiveIfNeeded()
            store.saveCachedSetlist(decoded)
            if stageSource == .live {
                applySongMetadataDefaults()
                updateSectionBarProgress()
            }

            for song in decoded.songs {
                await ensureChartLoaded(
                    songId: song.songId,
                    revisionHash: song.chartRevisionHash,
                    hasPdfHint: song.hasPdf
                )
                if let activeVar = activeVariant(for: song),
                   (!activeVar.isDefault || activeVar.hasMusicXml) {
                    await ensureVariantLoaded(songId: song.songId, variant: activeVar)
                }
            }
            syncViewedSongToLiveIfNeeded()
        } catch {
            // Keep cached setlist visible if a transient fetch fails
        }
    }

    private func ensureChartLoaded(songId: UUID, revisionHash: String?, hasPdfHint: Bool?) async {
        if let cached = store.loadCachedChart(forSongId: songId, expectedRevisionHash: revisionHash) {
            chartsBySongId[songId] = cached
            if cached.sourceFormat == .pdf, let cachedPdf = store.loadCachedPDF(forSongId: songId) {
                pdfsBySongId[songId] = cachedPdf
                autoSaveToLibraryIfNeeded(songId: songId, chart: cached, pdfData: cachedPdf)
                return
            }
            if cached.sourceFormat == .musicXml, let cachedXml = store.loadCachedMusicXml(forId: songId) {
                musicXmlBySongId[songId] = cachedXml
                autoSaveToLibraryIfNeeded(songId: songId, chart: cached, pdfData: nil, musicXmlData: cachedXml)
                return
            }
            if cached.sourceFormat == .structured {
                autoSaveToLibraryIfNeeded(songId: songId, chart: cached, pdfData: nil)
                return
            }
        }

        guard revisionHash != nil || hasPdfHint == true else { return }
        guard let req = makeHTTPRequest(path: "/api/charts/song/\(songId.uuidString)") else { return }

        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return }
            let chart = try JSONDecoder().decode(SongChart.self, from: data)
            chartsBySongId[songId] = chart
            store.saveCachedChart(chart, forSongId: songId)

            if chart.sourceFormat == .pdf {
                await fetchPDF(songId: songId)
            } else if chart.sourceFormat == .musicXml {
                await fetchMusicXml(songId: songId)
            } else {
                autoSaveToLibraryIfNeeded(songId: songId, chart: chart, pdfData: nil)
            }
        } catch {
            // Ignore transient chart fetch errors
        }
    }

    private func fetchMusicXml(songId: UUID) async {
        guard let req = makeHTTPRequest(path: "/api/charts/song/\(songId.uuidString)/musicxml") else { return }
        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return }
            musicXmlBySongId[songId] = data
            store.saveCachedMusicXml(data, forId: songId)
            if let chart = chartsBySongId[songId] {
                autoSaveToLibraryIfNeeded(songId: songId, chart: chart, pdfData: nil, musicXmlData: data)
            }
        } catch {
            // Ignore transient MusicXML fetch errors
        }
    }

    private func ensureVariantLoaded(songId: UUID, variant: ChartVariantSummary) async {
        if let cached = store.loadCachedChart(forSongId: variant.id, expectedRevisionHash: variant.revisionHash) {
            variantChartsById[variant.id] = cached
            let hasPdf = !variant.hasPdf || store.loadCachedPDF(forSongId: variant.id) != nil
            let hasXml = !variant.hasMusicXml || store.loadCachedMusicXml(forId: variant.id) != nil
            if let pdf = store.loadCachedPDF(forSongId: variant.id) {
                variantPdfsById[variant.id] = pdf
            }
            if let xml = store.loadCachedMusicXml(forId: variant.id) {
                variantMusicXmlById[variant.id] = xml
            }
            if hasPdf && hasXml {
                return
            }
        }

        guard let req = makeHTTPRequest(path: "/api/charts/song/\(songId.uuidString)/variant/\(variant.id.uuidString)") else { return }
        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return }
            let chart = try JSONDecoder().decode(SongChart.self, from: data)
            variantChartsById[variant.id] = chart
            store.saveCachedChart(chart, forSongId: variant.id)

            if variant.hasPdf, let pdfReq = makeHTTPRequest(path: "/api/charts/song/\(songId.uuidString)/variant/\(variant.id.uuidString)/pdf") {
                if let (pdfData, pdfResp) = try? await session.data(for: pdfReq),
                   (pdfResp as? HTTPURLResponse)?.statusCode == 200 {
                    variantPdfsById[variant.id] = pdfData
                    store.saveCachedPDF(pdfData, forSongId: variant.id)
                }
            }
            if variant.hasMusicXml, let xmlReq = makeHTTPRequest(path: "/api/charts/song/\(songId.uuidString)/variant/\(variant.id.uuidString)/musicxml") {
                if let (xmlData, xmlResp) = try? await session.data(for: xmlReq),
                   (xmlResp as? HTTPURLResponse)?.statusCode == 200 {
                    variantMusicXmlById[variant.id] = xmlData
                    store.saveCachedMusicXml(xmlData, forId: variant.id)
                }
            }
        } catch {
            // Ignore transient variant fetch errors
        }
    }

    private func fetchPDF(songId: UUID) async {
        guard let req = makeHTTPRequest(path: "/api/charts/song/\(songId.uuidString)/pdf") else { return }
        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return }
            pdfsBySongId[songId] = data
            store.saveCachedPDF(data, forSongId: songId)
            if let chart = chartsBySongId[songId] {
                autoSaveToLibraryIfNeeded(songId: songId, chart: chart, pdfData: data)
            }
        } catch {
            // Ignore transient PDF fetch errors
        }
    }

    private func autoSaveToLibraryIfNeeded(songId: UUID, chart: SongChart, pdfData: Data?, musicXmlData: Data? = nil) {
        guard settings.autoSaveSyncedChartsToLibrary else { return }
        guard let summary = (liveSessionSetlist?.songs ?? setlist?.songs)?.first(where: { $0.songId == songId }) else {
            return
        }
        libraryStore.upsertSong(from: summary, chart: chart, pdfData: pdfData, musicXmlData: musicXmlData, source: .peanutButterSync)
    }

    private func applySongMetadataDefaults() {
        guard let song = currentViewedSong else { return }
        liveKey = song.effectiveKey
        liveBPM = song.bpm
        liveTimeSignatureNumerator = max(1, song.timeSignatureNumerator)
        liveTimeSignatureDenominator = max(1, song.timeSignatureDenominator)
        liveTimeSignature = "\(song.timeSignatureNumerator)/\(song.timeSignatureDenominator)"
    }

    // MARK: - Local Beat Clock & Section Lookahead

    private func startLocalClock() {
        clockTask?.cancel()
        clockTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.tickLocalClock()
                let delaySeconds = self.nextClockWakeupDelay()
                let delayNs = UInt64(max(15_000_000.0, delaySeconds * 1_000_000_000.0))
                try? await Task.sleep(nanoseconds: delayNs)
            }
        }
    }

    private func stopLocalClock() {
        clockTask?.cancel()
        clockTask = nil
        clockAnchor = nil
        transportClock.resetTimeAnchor()
        if transportClock.sectionBar != 0 { transportClock.sectionBar = 0 }
        if transportClock.sectionTotalBars != 0 { transportClock.sectionTotalBars = 0 }
        if transportClock.activeSectionStartTime != nil { transportClock.activeSectionStartTime = nil }
        if transportClock.activeSectionDuration != nil { transportClock.activeSectionDuration = nil }
    }

    private func updateSectionBarProgress() {
        guard transportClock.isPlaying,
              ((isFollowingLive && stageSource == .live) || isPracticeModeActive),
              let song = currentViewedSong,
              let secId = activeSectionId,
              let sec = song.sections.first(where: { $0.id == secId }) else {
            if transportClock.sectionBar != 0 { transportClock.sectionBar = 0 }
            if transportClock.sectionTotalBars != 0 { transportClock.sectionTotalBars = 0 }
            if transportClock.activeSectionStartTime != nil { transportClock.activeSectionStartTime = nil }
            if transportClock.activeSectionDuration != nil { transportClock.activeSectionDuration = nil }
            return
        }

        if let start = sec.startTime, let end = sec.endTime, end > start {
            let duration = end - start
            if transportClock.activeSectionStartTime != start { transportClock.activeSectionStartTime = start }
            if transportClock.activeSectionDuration != duration { transportClock.activeSectionDuration = duration }
        } else {
            if transportClock.activeSectionStartTime != nil { transportClock.activeSectionStartTime = nil }
            if transportClock.activeSectionDuration != nil { transportClock.activeSectionDuration = nil }
        }

        let totalBars: Int
        let currentSecBar: Int

        if let startBar = sec.startBar, let barCount = sec.barCount, startBar > 0, barCount > 0 {
            // Exact beat-grid bar coordinates from host (tempo-change & time-signature aware).
            totalBars = max(1, barCount)
            currentSecBar = max(1, min(totalBars, transportClock.bar - startBar + 1))
        } else if let start = sec.startTime, let end = sec.endTime, end > start {
            // Fallback for hosts that don't yet send startBar/barCount:
            // Use time elapsed within THIS section (immune to earlier tempo/time-sig changes).
            let bpm = liveBPM > 20 ? liveBPM : (song.bpm > 20 ? song.bpm : 120)
            let tsNum = max(1, liveTimeSignatureNumerator)
            let tsDen = max(1, liveTimeSignatureDenominator)
            let barSec = (60.0 / bpm) * (4.0 / Double(tsDen)) * Double(tsNum)
            guard barSec > 0 else { return }

            totalBars = max(1, Int(((end - start) / barSec).rounded()))
            if isPracticeModeActive {
                let elapsedInSection = max(0.0, practiceEngine.currentTime - start)
                currentSecBar = max(1, min(totalBars, Int(floor((elapsedInSection + 0.08) / barSec)) + 1))
            } else if let anchor = clockAnchor, anchor.songId == song.songId {
                let d = anchor.receivedAt.duration(to: .now)
                let elapsed = max(0.0, Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18)
                let estimatedTime = anchor.currentTime + elapsed
                let elapsedInSection = max(0.0, estimatedTime - start)
                currentSecBar = max(1, min(totalBars, Int(floor((elapsedInSection + 0.08) / barSec)) + 1))
            } else {
                let sectionStartBar = Int((start / barSec).rounded()) + 1
                currentSecBar = max(1, min(totalBars, transportClock.bar - sectionStartBar + 1))
            }
        } else {
            if transportClock.sectionBar != 0 { transportClock.sectionBar = 0 }
            if transportClock.sectionTotalBars != 0 { transportClock.sectionTotalBars = 0 }
            return
        }

        if transportClock.sectionBar != currentSecBar { transportClock.sectionBar = currentSecBar }
        if transportClock.sectionTotalBars != totalBars { transportClock.sectionTotalBars = totalBars }
    }

    private func seamlessTransitionTriggerTime(for song: ChartSetlistSongSummary, bpm: Double) -> TimeInterval? {
        guard let songs = setlist?.songs, liveSongIndex + 1 < songs.count else { return nil }
        guard let tType = song.transitionType,
              tType == "autoLink" || tType == "overlap" || tType == "crossfade",
              let startTime = song.transitionStartTime,
              startTime > 0 else {
            return nil
        }
        let earlyLead: TimeInterval
        if tType == "autoLink", bpm > 20, settings.autoLinkLookaheadBeats > 0 {
            earlyLead = (60.0 / bpm) * Double(settings.autoLinkLookaheadBeats)
        } else {
            earlyLead = 0.0
        }
        return max(0.0, startTime - earlyLead)
    }

    private func beatDuration(for anchor: ClockAnchor) -> TimeInterval {
        guard anchor.bpm > 20 else { return 0.5 }
        return (60.0 / anchor.bpm) * (4.0 / Double(max(1, anchor.timeSigDenominator)))
    }

    private func nextClockWakeupDelay() -> TimeInterval {
        guard let anchor = clockAnchor else { return 0.25 }
        let d = anchor.receivedAt.duration(to: .now)
        let elapsed = max(0.0, Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18)

        var nextDelay: TimeInterval = 0.25
        if anchor.bpm > 20 {
            let bd = beatDuration(for: anchor)
            let nextBeatIndex = floor(max(0.0, elapsed - Self.beatFallbackGraceSeconds) / bd) + 1.0
            let nextBeatTime = nextBeatIndex * bd + Self.beatFallbackGraceSeconds
            nextDelay = min(nextDelay, max(0.015, nextBeatTime - elapsed + 0.003))
        }
        if !isLoopActive,
           enqueuedSectionId == nil,
           let nextId = nextSectionId,
           let sections = currentViewedSong?.sections,
           let nextStart = sections.first(where: { $0.id == nextId })?.startTime {
            let untilSection = nextStart - (anchor.currentTime + elapsed)
            if untilSection > 0.005 {
                nextDelay = min(nextDelay, untilSection + 0.003)
            }
        }
        if predictiveNextSongId == nil,
           !isLoopActive,
           enqueuedSectionId == nil,
           let song = currentViewedSong,
           let triggerTime = seamlessTransitionTriggerTime(for: song, bpm: anchor.bpm) {
            let untilTransition = triggerTime - (anchor.currentTime + elapsed)
            if untilTransition > 0.005 {
                nextDelay = min(nextDelay, untilTransition + 0.003)
            }
        }
        return min(0.5, max(0.015, nextDelay))
    }

    private func tickLocalClock() {
        guard transportClock.isPlaying, isFollowingLive, let anchor = clockAnchor else { return }
        guard currentViewedSong?.songId == anchor.songId else { return }

        let d = anchor.receivedAt.duration(to: .now)
        let elapsed = max(0.0, Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18)

        if anchor.bpm > 20, anchor.timeSigNumerator > 0, elapsed >= Self.beatFallbackGraceSeconds {
            let bd = beatDuration(for: anchor)
            let beatsElapsed = Int(floor((elapsed - Self.beatFallbackGraceSeconds) / bd))
            if beatsElapsed > 0 {
                let totalZeroBasedBeat = max(0, anchor.beat - 1) + beatsElapsed
                let newBar = anchor.bar + (totalZeroBasedBeat / anchor.timeSigNumerator)
                let newBeat = (totalZeroBasedBeat % anchor.timeSigNumerator) + 1
                if transportClock.bar != newBar || transportClock.beat != newBeat {
                    transportClock.lastBeatDate = Date()
                }
                if transportClock.bar != newBar { transportClock.bar = newBar }
                if transportClock.beat != newBeat { transportClock.beat = newBeat }
                updateSectionBarProgress()
            }
        }

        // Predictive Stage 2 flip for Auto-Link, Overlap (count-in start), and Crossfade
        if predictiveNextSongId == nil,
           !isLoopActive,
           enqueuedSectionId == nil,
           let songs = setlist?.songs,
           liveSongIndex + 1 < songs.count,
           let song = currentViewedSong,
           let triggerTime = seamlessTransitionTriggerTime(for: song, bpm: anchor.bpm),
           (anchor.currentTime + elapsed) >= triggerTime {
            let nextLiveIdx = liveSongIndex + 1
            let targetIdx = resolveFollowedSongIndex(for: nextLiveIdx)
            predictiveNextSongId = songs[nextLiveIdx].songId
            stopLocalClock()
            enqueuedSectionId = nil
            enqueuedSectionName = nil
            viewedSongIndex = targetIdx
            applySongMetadataDefaults()
            if targetIdx == nextLiveIdx {
                activeSectionId = songs[nextLiveIdx].sections.first?.id
                nextSectionId = songs[nextLiveIdx].sections.dropFirst().first?.id
            } else {
                activeSectionId = nil
                nextSectionId = nil
            }
            return
        }

        // Zero-lag section lookahead when not looping or manually queued
        if !isLoopActive,
           enqueuedSectionId == nil,
           let nextId = nextSectionId,
           let sections = currentViewedSong?.sections,
           let nextIdx = sections.firstIndex(where: { $0.id == nextId }),
           let nextStart = sections[nextIdx].startTime,
           (anchor.currentTime + elapsed) >= nextStart {
            activeSectionId = nextId
            nextSectionId = (nextIdx + 1 < sections.count) ? sections[nextIdx + 1].id : nil
            updateSectionBarProgress()
        }
    }
}
