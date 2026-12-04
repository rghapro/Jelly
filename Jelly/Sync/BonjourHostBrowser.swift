import Foundation
import Network

/// A PeanutButter host discovered on the local network via `_peanutbutter._tcp`.
public struct DiscoveredPeanutButterHost: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let endpoint: NWEndpoint
    public let peerUUID: String
    public let requiresPasscode: Bool
    public let protocolVersion: Int
    public var resolvedHost: String?
    public var resolvedPort: UInt16?

    public init(
        id: String,
        name: String,
        endpoint: NWEndpoint,
        peerUUID: String,
        requiresPasscode: Bool,
        protocolVersion: Int,
        resolvedHost: String? = nil,
        resolvedPort: UInt16? = nil
    ) {
        self.id = id
        self.name = name
        self.endpoint = endpoint
        self.peerUUID = peerUUID
        self.requiresPasscode = requiresPasscode
        self.protocolVersion = protocolVersion
        self.resolvedHost = resolvedHost
        self.resolvedPort = resolvedPort
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    public static func == (lhs: DiscoveredPeanutButterHost, rhs: DiscoveredPeanutButterHost) -> Bool {
        lhs.id == rhs.id &&
        lhs.name == rhs.name &&
        lhs.requiresPasscode == rhs.requiresPasscode &&
        lhs.resolvedHost == rhs.resolvedHost &&
        lhs.resolvedPort == rhs.resolvedPort
    }
}

/// Browses `_peanutbutter._tcp` Bonjour services and resolves endpoints to IP/port pairs for HTTP + WebSocket.
@MainActor
public final class BonjourHostBrowser: ObservableObject {
    @Published public private(set) var hosts: [DiscoveredPeanutButterHost] = []
    @Published public private(set) var isScanning: Bool = false
    @Published public private(set) var lastError: String? = nil

    private var browser: NWBrowser?
    private let queue = DispatchQueue(label: "com.peanutbutter.jelly.bonjour", qos: .userInitiated)
    private var resolvedCache: [String: (host: String, port: UInt16)] = [:]
    private var resolvingIds: Set<String> = []

    public init() {}

    public func start() {
        guard browser == nil else { return }
        lastError = nil
        let params = NWParameters.tcp
        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(type: "_peanutbutter._tcp", domain: "local.")
        let nwBrowser = NWBrowser(for: descriptor, using: params)

        nwBrowser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch state {
                case .ready:
                    self.isScanning = true
                case .failed(let error):
                    self.isScanning = false
                    self.lastError = error.localizedDescription
                case .cancelled:
                    self.isScanning = false
                default:
                    break
                }
            }
        }

        nwBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in
                self?.updateHosts(from: results)
            }
        }

        browser = nwBrowser
        nwBrowser.start(queue: queue)
    }

    public func stop() {
        browser?.cancel()
        browser = nil
        isScanning = false
    }

    public func restart() {
        stop()
        hosts = []
        resolvedCache.removeAll()
        resolvingIds.removeAll()
        start()
    }

    private func updateHosts(from results: Set<NWBrowser.Result>) {
        var mapped: [DiscoveredPeanutButterHost] = []
        for result in results {
            let serviceName: String
            switch result.endpoint {
            case .service(let name, _, _, _):
                serviceName = name
            default:
                serviceName = "PeanutButter"
            }

            var nickname = serviceName
            var peerUUID = serviceName
            var requiresPasscode = false
            var proto = 1
            var chartsEnabled = true

            if case .bonjour(let txt) = result.metadata {
                let dict = txt.dictionary
                if let nick = dict["deviceNickname"], !nick.isEmpty {
                    nickname = nick
                }
                if let uuid = dict["peerUUID"], !uuid.isEmpty {
                    peerUUID = uuid
                }
                if let auth = dict["chartsAuth"] {
                    requiresPasscode = (auth == "1" || auth.lowercased() == "true")
                }
                if let pStr = dict["proto"], let pVal = Int(pStr) {
                    proto = pVal
                }
                if let cStr = dict["charts"] {
                    chartsEnabled = (cStr == "1" || cStr.lowercased() == "true")
                }
            }

            guard chartsEnabled else { continue }
            let id = "\(peerUUID)::\(serviceName)"
            let cached = resolvedCache[id]
            mapped.append(DiscoveredPeanutButterHost(
                id: id,
                name: nickname,
                endpoint: result.endpoint,
                peerUUID: peerUUID,
                requiresPasscode: requiresPasscode,
                protocolVersion: proto,
                resolvedHost: cached?.host,
                resolvedPort: cached?.port
            ))
        }
        hosts = mapped.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        for host in mapped where host.resolvedHost == nil && !resolvingIds.contains(host.id) {
            resolvingIds.insert(host.id)
            let hostId = host.id
            let endpoint = host.endpoint
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.resolvingIds.remove(hostId) }
                if let resolved = try? await Self.resolveHostAndPort(for: endpoint) {
                    self.resolvedCache[hostId] = resolved
                    if let idx = self.hosts.firstIndex(where: { $0.id == hostId }) {
                        self.hosts[idx].resolvedHost = resolved.host
                        self.hosts[idx].resolvedPort = resolved.port
                    }
                }
            }
        }
    }

    /// Resolves a Bonjour `NWEndpoint` into a `(host, port)` suitable for `URLSession` HTTP + WebSocket URLs.
    public nonisolated static func resolveHostAndPort(for endpoint: NWEndpoint) async throws -> (host: String, port: UInt16) {
        do {
            return try await resolve(endpoint: endpoint, forceIPv4: true)
        } catch {
            return try await resolve(endpoint: endpoint, forceIPv4: false)
        }
    }

    private final class ResolutionState: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false

        func tryFinish() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !finished else { return false }
            finished = true
            return true
        }
    }

    private nonisolated static func resolve(endpoint: NWEndpoint, forceIPv4: Bool) async throws -> (host: String, port: UInt16) {
        try await withCheckedThrowingContinuation { continuation in
            let params = NWParameters.tcp
            if forceIPv4, let ipOpts = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
                ipOpts.version = .v4
            }
            let connection = NWConnection(to: endpoint, using: params)
            let state = ResolutionState()

            let complete: @Sendable (Result<(host: String, port: UInt16), Error>) -> Void = { result in
                guard state.tryFinish() else { return }
                connection.cancel()
                continuation.resume(with: result)
            }

            let queue = DispatchQueue(label: "com.peanutbutter.jelly.resolve", qos: .userInitiated)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if case .hostPort(let host, let port) = connection.currentPath?.remoteEndpoint {
                        let rawHost: String
                        switch host {
                        case .ipv4(let v4):
                            rawHost = v4.debugDescription.split(separator: "%", maxSplits: 1).first.map(String.init) ?? v4.debugDescription
                        case .ipv6(let v6):
                            let escaped = v6.debugDescription.replacingOccurrences(of: "%", with: "%25")
                            rawHost = "[\(escaped)]"
                        case .name(let name, _):
                            rawHost = name
                        @unknown default:
                            rawHost = "\(host)"
                        }
                        complete(.success((rawHost, port.rawValue)))
                    } else {
                        complete(.failure(URLError(.cannotFindHost)))
                    }
                case .failed(let err):
                    complete(.failure(err))
                default:
                    break
                }
            }

            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 2.5) {
                complete(.failure(URLError(.timedOut)))
            }
        }
    }
}
