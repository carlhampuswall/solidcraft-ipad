import Foundation
import Network
import CryptoKit
import Security

/// Apple-only, authenticated transport. Project revisions and editor ownership
/// remain in the sync controller; Bonjour advertisements never establish trust.
final class ProjectSyncNetwork {
    struct Peer: Equatable {
        let id: UUID
        let name: String
    }

    enum Event {
        case peers([Peer])
        case connected(UUID)
        case disconnected
        case message(Data)
        case failed(String)
    }

    enum Failure: Error {
        case invalidPairingKey, notConnected, messageTooLarge, backpressure
        case invalidFrame, invalidHello, stopped
        case connectionLimit, retiredIncarnation, staleIncarnation
    }

    // A 128 MiB design, up to 1 MiB revision header, framing and message tag.
    static let maximumMessageBytes = 129 * 1024 * 1024 + 64 * 1024
    private static let service = "_solidcraft-sync._tcp"
    private static let maximumCandidates = 4
    private static let helloPrefix = Data("SolidCraftSync/2\n".utf8)

    /// Set before start. All events and send completions run on `queue`.
    var onEvent: ((Event) -> Void)?
    let queue: DispatchQueue
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var parameters: NWParameters?
    private var deviceID: UUID?
    private var displayName = ""
    private var generation: UInt64 = 0
    private var incarnation: UUID?
    private var attachOrder: UInt64 = 0
    private struct RemoteIncarnation: Equatable {
        let peer: UUID
        let session: UUID
    }
    private var retiredIncarnations: [RemoteIncarnation] = []
    private var latestRemote: (identity: RemoteIncarnation, order: UInt64)?
    private var endpoints: [UUID: NWEndpoint] = [:]
    private var candidates: [UUID: Link] = [:]
    private var active: Link?

    private final class Link {
        let id = UUID()
        let connection: NWConnection
        let outgoing: Bool
        let expectedPeer: UUID?
        var peer: UUID?
        var incarnation: UUID?
        var order: UInt64 = 0
        var ready = false
        var receivingHello = true
        var header = Data()
        var remaining: Int?
        var payload = Data()
        var sends: [(Data, (Result<Void, Error>) -> Void)] = []
        var sending = false
        var queuedBytes = 0

        init(_ connection: NWConnection, outgoing: Bool, expectedPeer: UUID? = nil) {
            self.connection = connection
            self.outgoing = outgoing
            self.expectedPeer = expectedPeer
        }
    }

    init(queue: DispatchQueue = DispatchQueue(label: "SolidCraft.sync.network")) {
        self.queue = queue
    }

    /// The host obtains this random secret through explicit pairing and retains
    /// it in Keychain. Short human-chosen passwords are deliberately rejected.
    func start(pairingKey: Data, deviceID: UUID, displayName: String) throws {
        guard (16...64).contains(pairingKey.count) else { throw Failure.invalidPairingKey }
        let options = NWProtocolTLS.Options()
        let security = options.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(security, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(security, .TLSv12)
        guard let cipher = tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256)) else {
            throw Failure.invalidPairingKey
        }
        sec_protocol_options_append_tls_ciphersuite(security, cipher)
        let key = pairingKey.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data("SolidCraftSync/1".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(security, key as __DispatchData, identity as __DispatchData)
        sec_protocol_options_set_tls_pre_shared_key_identity_hint(security, identity as __DispatchData)
        let params = NWParameters(tls: options, tcp: NWProtocolTCP.Options())
        params.includePeerToPeer = true
        let newListener = try NWListener(using: params)
        let pairingGroup = SHA256.hash(data: pairingKey).prefix(16).map { String(format: "%02x", $0) }.joined()
        let name = String(displayName.prefix(64))
        newListener.service = NWListener.Service(name: deviceID.uuidString, type: Self.service,
            txtRecord: NWTXTRecord(["name": name, "group": pairingGroup]))
        let newBrowser = NWBrowser(for: .bonjourWithTXTRecord(type: Self.service, domain: nil), using: params)

        queue.async { [weak self] in
            guard let self else { return }
            self.stopOnQueue()
            self.deviceID = deviceID
            self.incarnation = UUID()
            self.displayName = name
            self.parameters = params
            self.listener = newListener
            self.browser = newBrowser
            let token = self.generation
            newListener.newConnectionHandler = { [weak self] connection in
                guard let self, self.generation == token,
                      self.candidates.count < Self.maximumCandidates else { connection.cancel(); return }
                self.attach(Link(connection, outgoing: false), token: token)
            }
            newListener.stateUpdateHandler = { [weak self] state in
                guard let self, self.generation == token else { return }
                #if DEBUG
                switch state {
                case .failed(let error), .waiting(let error): self.trace("listener.unavailable code=\(Self.errorCode(error))")
                case .ready: self.trace("listener.ready")
                case .cancelled: self.trace("listener.cancelled")
                case .setup: self.trace("listener.setup")
                @unknown default: self.trace("listener.unknown")
                }
                #endif
                if case .failed(let error) = state { self.onEvent?(.failed(String(describing: error))) }
            }
            newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
                guard let self, self.generation == token else { return }
                var peers: [Peer] = []
                self.endpoints.removeAll()
                for result in results.prefix(128) {
                    guard case .service(let identifier, _, _, _) = result.endpoint,
                          let id = UUID(uuidString: identifier), id != deviceID,
                          case .bonjour(let record) = result.metadata,
                          record["group"] == pairingGroup else { continue }
                    self.endpoints[id] = result.endpoint
                    peers.append(Peer(id: id, name: String((record["name"] ?? identifier).prefix(64))))
                }
                #if DEBUG
                self.trace("browse.updated peers=\(peers.count)")
                #endif
                self.onEvent?(.peers(peers.sorted { $0.id.uuidString < $1.id.uuidString }))
            }
            newBrowser.stateUpdateHandler = { [weak self] state in
                guard let self, self.generation == token else { return }
                #if DEBUG
                switch state {
                case .failed(let error), .waiting(let error): self.trace("browser.unavailable code=\(Self.errorCode(error))")
                case .ready: self.trace("browser.ready")
                case .cancelled: self.trace("browser.cancelled")
                case .setup: self.trace("browser.setup")
                @unknown default: self.trace("browser.unknown")
                }
                #endif
                if case .failed(let error) = state { self.onEvent?(.failed(String(describing: error))) }
            }
            newListener.start(queue: self.queue)
            newBrowser.start(queue: self.queue)
        }
    }

    func stop() { queue.async { [weak self] in self?.stopOnQueue() } }

    private func stopOnQueue() {
        generation &+= 1
        listener?.cancel(); listener = nil
        browser?.cancel(); browser = nil
        let wasConnected = active != nil
        for link in Array(candidates.values) { discard(link, error: Failure.stopped, report: false) }
        active = nil
        parameters = nil
        incarnation = nil
        attachOrder = 0
        latestRemote = nil
        retiredIncarnations.removeAll()
        endpoints.removeAll()
        if wasConnected { onEvent?(.disconnected) }
        onEvent?(.peers([]))
    }

    func connect(to peerID: UUID) {
        queue.async { [weak self] in
            guard let self else { return }
            #if DEBUG
            self.trace("connect.request", target: peerID)
            #endif
            guard self.active?.peer != peerID else {
                #if DEBUG
                self.trace("connect.skip.active", target: peerID)
                #endif
                return
            }
            guard !self.candidates.values.contains(where: { $0.expectedPeer == peerID }) else {
                #if DEBUG
                self.trace("connect.skip.pending", target: peerID)
                #endif
                return
            }
            guard let endpoint = self.endpoints[peerID] else {
                #if DEBUG
                self.trace("connect.skip.no-endpoint", target: peerID)
                #endif
                return
            }
            guard let params = self.parameters, self.candidates.count < Self.maximumCandidates else {
                #if DEBUG
                self.trace("connect.skip.unconfigured-or-full", target: peerID)
                #endif
                return
            }
            let connection = NWConnection(to: endpoint, using: params)
            self.attach(Link(connection, outgoing: true, expectedPeer: peerID), token: self.generation)
        }
    }

    func send(_ payload: Data, completion: @escaping (Result<Void, Error>) -> Void) {
        queue.async { [weak self] in
            guard let self, let link = self.active, link.ready else { completion(.failure(Failure.notConnected)); return }
            guard !payload.isEmpty, payload.count <= Self.maximumMessageBytes else {
                completion(.failure(Failure.messageTooLarge)); return
            }
            guard link.sends.count < 16,
                  link.queuedBytes <= Self.maximumMessageBytes * 2 - payload.count else {
                completion(.failure(Failure.backpressure)); return
            }
            link.queuedBytes += payload.count
            link.sends.append((payload, completion))
            self.drain(link)
        }
    }

    private func attach(_ link: Link, token: UInt64) {
        let next = attachOrder.addingReportingOverflow(1)
        guard !next.overflow else {
            link.connection.cancel()
            onEvent?(.failed(String(describing: Failure.connectionLimit)))
            return
        }
        attachOrder = next.partialValue
        link.order = attachOrder
        candidates[link.id] = link
        link.connection.stateUpdateHandler = { [weak self, weak link] state in
            guard let self, let link, self.generation == token, self.candidates[link.id] != nil else { return }
            #if DEBUG
            self.trace("connection.\(Self.stateName(state))", target: link.expectedPeer ?? link.peer)
            #endif
            switch state {
            case .ready:
                guard let deviceID = self.deviceID, let incarnation = self.incarnation else {
                    self.discard(link, error: Failure.stopped); return
                }
                let hello = Self.helloPrefix + Data((deviceID.uuidString + "\n" + incarnation.uuidString).utf8)
                self.write(hello, to: link) { [weak self, weak link] result in
                    guard let self, let link, self.generation == token, self.candidates[link.id] != nil else { return }
                    switch result {
                    case .success: self.receive(link, token: token)
                    case .failure(let error): self.discard(link, error: error)
                    }
                }
            case .failed(let error): self.discard(link, error: error)
            case .cancelled: self.discard(link, error: Failure.stopped)
            default: break
            }
        }
        link.connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 15) { [weak self, weak link] in
            guard let self, let link, self.generation == token,
                  self.candidates[link.id] != nil, !link.ready else { return }
            self.discard(link, error: Failure.invalidHello)
        }
    }

    private func receive(_ link: Link, token: UInt64) {
        let maximum = link.remaining.map { min($0, 64 * 1024) } ?? (4 - link.header.count)
        guard maximum > 0 else { discard(link, error: Failure.invalidFrame); return }
        link.connection.receive(minimumIncompleteLength: 1, maximumLength: maximum) { [weak self, weak link] data, _, complete, error in
            guard let self, let link, self.generation == token, self.candidates[link.id] != nil else { return }
            if let error { self.discard(link, error: error); return }
            if let data, !data.isEmpty {
                if let remaining = link.remaining {
                    guard data.count <= remaining else { self.discard(link, error: Failure.invalidFrame); return }
                    link.payload.append(data)
                    link.remaining = remaining - data.count
                    if link.remaining == 0 {
                        let payload = link.payload
                        link.payload = Data(); link.remaining = nil; link.header.removeAll(keepingCapacity: true)
                        if link.receivingHello {
                            guard self.acceptHello(payload, link: link) else { return }
                        } else if self.active?.id == link.id { self.onEvent?(.message(payload)) }
                    }
                } else {
                    link.header.append(data)
                    if link.header.count == 4 {
                        let length = link.header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                        let cap = link.receivingHello ? 128 : Self.maximumMessageBytes
                        guard length > 0, length <= cap else { self.discard(link, error: Failure.invalidFrame); return }
                        link.remaining = Int(length)
                    }
                }
            }
            if complete { self.discard(link, error: Failure.stopped); return }
            self.receive(link, token: token)
        }
    }

    /// Version 1 has no incarnation and cannot safely replace a ghost session.
    static func helloIdentity(_ payload: Data) -> (device: UUID, incarnation: UUID)? {
        guard payload.count <= 128, payload.starts(with: Self.helloPrefix),
              let text = String(data: payload.dropFirst(Self.helloPrefix.count), encoding: .utf8) else { return nil }
        let fields = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard fields.count == 2, let deviceText = fields.first, let incarnationText = fields.last,
              deviceText.utf8.count == 36, incarnationText.utf8.count == 36,
              let device = UUID(uuidString: String(deviceText)), let incarnation = UUID(uuidString: String(incarnationText)) else { return nil }
        return (device, incarnation)
    }

    private func acceptHello(_ payload: Data, link: Link) -> Bool {
        guard let identity = Self.helloIdentity(payload),
              let local = deviceID, identity.device != local else {
            discard(link, error: Failure.invalidHello); return false
        }
        let peer = identity.device
        guard link.expectedPeer == nil || link.expectedPeer == peer else {
            discard(link, error: Failure.invalidHello); return false
        }
        link.peer = peer
        link.incarnation = identity.incarnation
        let remote = RemoteIncarnation(peer: peer, session: identity.incarnation)
        guard !retiredIncarnations.contains(remote) else {
            discard(link, error: Failure.retiredIncarnation, report: false); return false
        }
        if let latestRemote, latestRemote.identity.peer == peer, latestRemote.identity != remote,
           link.order <= latestRemote.order {
            discard(link, error: Failure.staleIncarnation, report: false); return false
        }
        link.receivingHello = false
        link.ready = true
        if let current = active, current.id != link.id {
            guard current.peer == peer else {
                discard(link, error: Failure.stopped, report: false); return false
            }
            if current.incarnation == identity.incarnation {
                // Direction resolves duplicates only within one remote start.
                let preferredOutgoing = local.uuidString < peer.uuidString
                guard link.outgoing == preferredOutgoing, current.outgoing != preferredOutgoing else {
                    discard(link, error: Failure.stopped, report: false); return false
                }
            } else {
                // A restarted peer must supersede the old ready TCP connection
                // even when the old direction is the canonical one.
                guard link.order > current.order else {
                    discard(link, error: Failure.staleIncarnation, report: false); return false
                }
            }
            discard(current, error: Failure.stopped, report: false)
        }
        if let latestRemote, latestRemote.identity.peer == peer, latestRemote.identity != remote {
            if retiredIncarnations.count >= 32 { retiredIncarnations.removeFirst() }
            retiredIncarnations.append(latestRemote.identity)
        }
        let previousOrder = latestRemote?.identity == remote ? latestRemote?.order ?? 0 : 0
        latestRemote = (remote, max(link.order, previousOrder))
        active = link
        onEvent?(.connected(peer))
        return true
    }

    private func write(_ payload: Data, to link: Link, completion: @escaping (Result<Void, Error>) -> Void) {
        let length = UInt32(payload.count)
        let header = Data([UInt8((length >> 24) & 255), UInt8((length >> 16) & 255),
                           UInt8((length >> 8) & 255), UInt8(length & 255)])
        link.connection.send(content: header, completion: .contentProcessed { error in
            if let error { completion(.failure(error)); return }
            link.connection.send(content: payload, completion: .contentProcessed { error in
                if let error { completion(.failure(error)) } else { completion(.success(())) }
            })
        })
    }

    private func drain(_ link: Link) {
        guard !link.sending, let next = link.sends.first, candidates[link.id] != nil else { return }
        link.sending = true
        write(next.0, to: link) { [weak self, weak link] result in
            guard let self, let link, self.candidates[link.id] != nil else { return }
            link.sending = false
            guard !link.sends.isEmpty else { return }
            link.sends.removeFirst()
            link.queuedBytes -= next.0.count
            next.1(result)
            if case .failure(let error) = result { self.discard(link, error: error) }
            else { self.drain(link) }
        }
    }

    private func discard(_ link: Link, error: Error, report: Bool = true) {
        guard candidates.removeValue(forKey: link.id) != nil else { return }
        #if DEBUG
        let reason = (error as? NWError).map(Self.errorCode) ?? (error as? Failure).map { String(describing: $0) } ?? "other"
        trace("connection.discard reason=\(reason) report=\(report)", target: link.expectedPeer ?? link.peer)
        #endif
        link.connection.stateUpdateHandler = nil
        link.connection.cancel()
        let sends = link.sends
        link.sends.removeAll(); link.queuedBytes = 0
        for (_, completion) in sends { completion(.failure(error)) }
        if active?.id == link.id {
            active = nil
            if report { onEvent?(.disconnected) }
        } else if report { onEvent?(.failed(String(describing: error))) }
    }

    #if DEBUG
    private func trace(_ stage: String, target: UUID? = nil) {
        let none = "none"
        let endpoints = endpoints.keys.map(\.uuidString).sorted().joined(separator: ",")
        let links = candidates.values.sorted { $0.id.uuidString < $1.id.uuidString }.map {
            "\($0.id.uuidString):expected=\($0.expectedPeer?.uuidString ?? none):peer=\($0.peer?.uuidString ?? none)" +
                ":incarnation=\($0.incarnation?.uuidString ?? none):order=\($0.order)" +
                ":ready=\($0.ready):outgoing=\($0.outgoing):state=\(Self.stateName($0.connection.state))"
        }.joined(separator: ",")
        projectSyncTrace("network.\(stage) local=\(deviceID?.uuidString ?? none) target=\(target?.uuidString ?? none)" +
            " incarnation=\(incarnation?.uuidString ?? none) retired=\(retiredIncarnations.count)" +
            " configured=\(parameters != nil) active=\(active?.peer?.uuidString ?? none)" +
            " endpoints=[\(endpoints)] candidates=[\(links)]")
    }

    private static func stateName(_ state: NWConnection.State) -> String {
        switch state {
        case .setup: return "setup"
        case .preparing: return "preparing"
        case .ready: return "ready"
        case .waiting(let error): return "waiting.\(errorCode(error))"
        case .failed(let error): return "failed.\(errorCode(error))"
        case .cancelled: return "cancelled"
        @unknown default: return "unknown"
        }
    }

    private static func errorCode(_ error: NWError) -> String {
        switch error {
        case .posix(let code): return "posix.\(code.rawValue)"
        case .dns(let code): return "dns.\(code)"
        case .tls(let code): return "tls.\(code)"
        default: return "other"
        }
    }
    #endif
}
