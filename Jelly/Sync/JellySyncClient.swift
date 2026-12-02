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

/// Isolated observable clock state so bar/beat updates only redraw the header pill.
@MainActor
public final class JellyTransportClock: ObservableObject {
    @Published public var isPlaying: Bool = false
    @Published public var bar: Int = 1
    @Published public var beat: Int = 1

    public init() {}
}

/// Manages WebSocket + HTTP sync with PeanutButter and offline `.jellyset`/`.jellychart` loading.
@MainActor
public final class JellySyncClient: ObservableObject {
    @Published public private(set) var connectionState: JellyConnectionState = .disconnected
    @Published public private(set) var setlist: ChartSetlistResponse? = nil
    @Published public private(set) var chartsBySongId: [UUID: SongChart] = [:]
    @Published public private(set) var pdfsBySongId: [UUID: Data] = [:]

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

    private let store = OfflineChartStore.shared
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 8
        return URLSession(configuration: config)
    }()

    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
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

    public init() {
        self.settings = OfflineChartStore.shared.loadSettings()
        if let cached = store.loadCachedSetlist() {
            self.setlist = cached
            self.viewedSongIndex = max(0, min(cached.activeSongIndex, max(0, cached.songs.count - 1)))
            for song in cached.songs {
                if let chart = store.loadCachedChart(forSongId: song.songId, expectedRevisionHash: song.chartRevisionHash) {
                    chartsBySongId[song.songId] = chart
                }
                if song.hasPdf, let pdf = store.loadCachedPDF(forSongId: song.songId) {
                    pdfsBySongId[song.songId] = pdf
                }
            }
            applySongMetadataDefaults()
        }
    }

    public var currentViewedSong: ChartSetlistSongSummary? {
        guard let songs = setlist?.songs, viewedSongIndex >= 0, viewedSongIndex < songs.count else {
            return nil
        }
        return songs[viewedSongIndex]
    }

    public var currentViewedChart: SongChart? {
        guard let song = currentViewedSong else { return nil }
        return chartsBySongId[song.songId]
    }

    public var currentViewedPDF: Data? {
        guard let song = currentViewedSong else { return nil }
        return pdfsBySongId[song.songId]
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
        chartsBySongId[song.songId] != nil || song.chartRevisionHash != nil || song.hasPdf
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
        guard isFollowingLive, let songs = setlist?.songs, !songs.isEmpty else { return }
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
    }

    public func connect(toDiscovered host: DiscoveredPeanutButterHost, passcode: String? = nil) {
        connectionState = .connecting(host.name)
        print("[JellySync] Resolving Bonjour host '\(host.name)'...")
        Task {
            do {
                let resolved = try await BonjourHostBrowser.resolveHostAndPort(for: host.endpoint)
                print("[JellySync] Resolved '\(host.name)' -> \(resolved.host):\(resolved.port)")
                connect(host: resolved.host, port: resolved.port, displayName: host.name, passcode: passcode)
            } catch {
                print("[JellySync] Failed to resolve '\(host.name)': \(error.localizedDescription)")
                connectionState = .error("Could not resolve \(host.name): \(error.localizedDescription)")
            }
        }
    }

    public func connect(host: String, port: UInt16, displayName: String? = nil, passcode: String? = nil) {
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
            reconnectTask?.cancel()
            reconnectTask = nil
        }
        receiveTask?.cancel()
        receiveTask = nil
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
    }

    public func returnToLive() {
        predictiveNextSongId = nil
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

    private func openWebSocket(host: String, port: UInt16, passcode: String?) {
        guard let wsURL = URL(string: "ws://\(host):\(port)/ws") else {
            print("[JellySync] Invalid WebSocket URL for host='\(host)' port=\(port)")
            connectionState = .error("Invalid host URL")
            return
        }

        print("[JellySync] Opening WebSocket \(wsURL.absoluteString)")
        connectionState = .connecting(targetDisplayName)
        let task = session.webSocketTask(with: wsURL)
        self.webSocketTask = task
        task.resume()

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
                        self?.handleSocketFailure(error)
                    }
                }
            }
        }

        receiveTask = Task { [weak self] in
            await self?.receiveLoop(task: task)
        }
    }

    private func receiveLoop(task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            do {
                let message = try await task.receive()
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
            } catch {
                if !Task.isCancelled {
                    handleSocketFailure(error)
                }
                return
            }
        }
    }

    private func handleIncomingText(_ text: String) {
        guard let data = text.data(using: .utf8) else { return }

        if let welcome = try? JSONDecoder().decode(ChartServerWelcome.self, from: data),
           welcome.type == "welcome" {
            print("[JellySync] Connected! Welcome from '\(welcome.hostName)'")
            connectionState = .connected(hostName: welcome.hostName)
            isFollowingLive = true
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
                syncViewedSongToLiveIfNeeded()
            }
        case .sectionStarted(let songId, let sectionId, _, _, _):
            if isFollowingLive, currentViewedSong?.songId == songId {
                activeSectionId = sectionId
                if enqueuedSectionId == sectionId {
                    enqueuedSectionId = nil
                    enqueuedSectionName = nil
                }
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
                    clockAnchor = ClockAnchor(
                        songId: songId,
                        currentTime: existing.currentTime,
                        bar: transportClock.bar,
                        beat: transportClock.beat,
                        bpm: bpm > 20 ? bpm : existing.bpm,
                        timeSigNumerator: max(1, tsNum),
                        timeSigDenominator: max(1, tsDen),
                        receivedAt: .now
                    )
                }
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
            if transportClock.bar != b { transportClock.bar = b }
            if transportClock.beat != bt { transportClock.beat = bt }
            if playing {
                let effectiveBPM = liveBPM > 20 ? liveBPM : (currentViewedSong?.bpm ?? 120)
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
                startLocalClock()
            } else {
                stopLocalClock()
            }
        case .heartbeat:
            break
        }
    }

    private func handleSocketFailure(_ error: Error) {
        stopLocalClock()
        receiveTask?.cancel()
        receiveTask = nil
        webSocketTask = nil
        guard shouldAutoReconnect, let host = targetHost else {
            connectionState = .error(error.localizedDescription)
            return
        }
        connectionState = .connecting("\(targetDisplayName) (reconnecting)")
        reconnectTask?.cancel()
        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let self, self.shouldAutoReconnect else { return }
            self.openWebSocket(host: host, port: self.targetPort, passcode: self.activePasscode)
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
            self.setlist = decoded
            self.liveSongIndex = decoded.activeSongIndex
            syncViewedSongToLiveIfNeeded()
            store.saveCachedSetlist(decoded)
            applySongMetadataDefaults()

            for song in decoded.songs {
                await ensureChartLoaded(
                    songId: song.songId,
                    revisionHash: song.chartRevisionHash,
                    hasPdfHint: song.hasPdf
                )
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
                return
            }
            if cached.sourceFormat == .structured {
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
            }
        } catch {
            // Ignore transient chart fetch errors
        }
    }

    private func fetchPDF(songId: UUID) async {
        guard let req = makeHTTPRequest(path: "/api/charts/song/\(songId.uuidString)/pdf") else { return }
        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return }
            pdfsBySongId[songId] = data
            store.saveCachedPDF(data, forSongId: songId)
        } catch {
            // Ignore transient PDF fetch errors
        }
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
                if transportClock.bar != newBar { transportClock.bar = newBar }
                if transportClock.beat != newBeat { transportClock.beat = newBeat }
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
        }
    }
}
