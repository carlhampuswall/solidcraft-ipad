import Foundation

protocol ProjectSyncTransport: AnyObject {
    var onEvent: ((ProjectSyncNetwork.Event) -> Void)? { get set }
    func start(pairingKey: Data, deviceID: UUID, displayName: String) throws
    func connect(to peerID: UUID)
    func send(_ payload: Data, completion: @escaping (Result<Void, Error>) -> Void)
    func stop()
}
extension ProjectSyncNetwork: ProjectSyncTransport {}

/// One revision graph, delivered through either iCloud files or an authenticated
/// nearby connection. CAD interpretation stays in the Rust host.
final class ProjectSyncCoordinator {
    enum Event {
        case status(String)
        case peers([ProjectSyncNetwork.Peer])
        case accessChanged(Bool)
        case received(ProjectSyncRevision, URL, (Bool) -> Void)
        case prepareHandoff((Bool) -> Void)
        case checkpoint((Bool) -> Void)
        case failed(String)
    }
    private struct Control: Codable {
        var version = 1
        let kind: String
        var project: UUID?
        var revision: UUID?
        var request: UUID?
        var editor: UUID?
        var heads: [ProjectSyncRevision]?
    }
    var onEvent: ((Event) -> Void)?
    let queue = DispatchQueue(label: "SolidCraft.sync.coordinator", qos: .userInitiated)
    private let cloudQueue = DispatchQueue(label: "SolidCraft.sync.cloud", qos: .utility)
    private let store: ProjectSyncStore
    private let deviceID: UUID
    private let displayName: String
    private var injectedTransport: (any ProjectSyncTransport)?
    private lazy var network: any ProjectSyncTransport = injectedTransport ?? ProjectSyncNetwork(queue: queue)
    private var peer: UUID?
    private var selectedPeer: UUID?
    private var remoteEditors: [UUID: UUID] = [:]
    private var project: UUID?
    private var editor: UUID?
    private var granting: UUID?
    private var requesting: UUID?
    private var retiredRequests: [UUID] = []
    private var requestDeadline = Date.distantPast
    private var loading = Set<UUID>()
    private var cloud: URL?
    private var automaticPairing = false
    private var manualPairingKey: Data?
    private var transportPairingKey: Data?
    private var cloudPairingKeys: [UUID: Data] = [:]
    private var cloudPeers: [ProjectSyncNetwork.Peer] = []
    private var nearbyPeers: [ProjectSyncNetwork.Peer] = []
    private var cloudBusy = false
    private var cloudPass: UUID?
    private var timer: DispatchSourceTimer?
    private var stopped = false
    private var generation = UUID()
    private var documentGeneration = UUID()
    private var cloudGeneration = UUID()
    private var loadedRevision: UUID?
    private var blockedProjects = Set<UUID>()
    private struct Incoming {
        let id = UUID()
        let archive: Data
        let revision: ProjectSyncRevision
        let restoring: Bool
        let completion: () -> Void
    }
    private var incoming: [Incoming] = []
    private var activeIncoming: Incoming?
    private var incomingBytes = 0
    private var applying = false

    init(root: URL, deviceID: UUID, displayName: String, transport: (any ProjectSyncTransport)? = nil) throws {
        self.injectedTransport = transport
        store = try ProjectSyncStore(root: root)
        self.deviceID = deviceID
        self.displayName = displayName
        let pendingFiles = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        for file in pendingFiles where file.lastPathComponent.hasPrefix("blocked-") {
            if let projectID = UUID(uuidString: String(file.lastPathComponent.dropFirst(8))) { blockedProjects.insert(projectID) }
        }
        let selection = root.appendingPathComponent("selected-peer.txt")
        if let info = try? selection.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
           info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 65) <= 64,
           let data = try? Data(contentsOf: selection), let text = String(data: data, encoding: .utf8) {
            selectedPeer = UUID(uuidString: text)
        }
    }

    func start(pairingKey: Data) {
        queue.async { [self] in
            self.stopped = false
            self.manualPairingKey = pairingKey
            if self.automaticPairing, self.cloud != nil {
                if let key = self.selectedPeer.flatMap({ self.cloudPairingKeys[$0] }) { self.startTransport(pairingKey: key) }
            } else { self.startTransport(pairingKey: pairingKey) }
            self.startCloudTimer()
        }
    }

    private func startTransport(pairingKey: Data) {
        guard transportPairingKey != pairingKey else { return }
        let token = generation
        network.onEvent = { [weak self] event in
            guard let self, !self.stopped, self.generation == token else { return }
            self.networkEvent(event)
        }
        do {
            try network.start(pairingKey: pairingKey, deviceID: deviceID, displayName: displayName)
            transportPairingKey = pairingKey
        } catch { fail(error) }
    }

    func setAutomaticPairing(_ enabled: Bool) {
        queue.async {
            self.automaticPairing = enabled
            guard !self.stopped else { return }
            if enabled, self.cloud != nil {
                if let key = self.selectedPeer.flatMap({ self.cloudPairingKeys[$0] }) { self.startTransport(pairingKey: key) }
                else { self.network.stop(); self.transportPairingKey = nil }
                self.syncCloud()
            }
            else if let key = self.manualPairingKey { self.startTransport(pairingKey: key) }
            else { self.network.stop(); self.transportPairingKey = nil }
            self.emitPeers()
        }
    }

    func connect(peerID: UUID) {
        queue.async {
            guard !self.stopped else { return }
            self.selectedPeer = peerID
            self.persistSelectedPeer(peerID)
            if self.automaticPairing, self.cloud != nil {
                guard let key = self.cloudPairingKeys[peerID] else { return }
                self.startTransport(pairingKey: key)
            }
            self.network.connect(to: peerID)
        }
    }

    /// Select a user-authorised iCloud Drive folder, retained by the host through
    /// a security-scoped bookmark. No app container entitlement is necessary.
    func setCloudDirectory(_ directory: URL?, automaticPairing: Bool = false) {
        queue.async {
            self.cloudGeneration = UUID()
            self.cloudBusy = false
            self.cloudPass = nil
            self.cloud = directory
            self.automaticPairing = automaticPairing
            self.cloudPairingKeys.removeAll(); self.cloudPeers.removeAll()
            if !automaticPairing || directory == nil, let key = self.manualPairingKey { self.startTransport(pairingKey: key) }
            else { self.network.stop(); self.transportPairingKey = nil }
            self.emitPeers()
            self.startCloudTimer(); self.syncCloud()
        }
    }

    func open(projectID: UUID, expectedPayloadHash: String? = nil, completion: ((Bool) -> Void)? = nil) {
        queue.async {
            guard !self.stopped else { completion?(false); return }
            do {
                if let expectedPayloadHash, let head = try self.store.head(projectID: projectID),
                   head.payloadHash != expectedPayloadHash {
                    completion?(false)
                    return
                }
            } catch { self.fail(error); completion?(false); return }
            guard self.project != projectID else { completion?(true); self.access(self.editor == self.deviceID); return }
            self.documentGeneration = UUID()
            self.project = projectID
            self.requesting = nil
            self.granting = nil
            self.loadedRevision = nil
            self.loading.removeAll()
            // Reconnecting never implicitly grants editing to a former viewer.
            let remote = self.remoteEditors[projectID].flatMap { $0 == self.peer ? $0 : nil }
            self.editor = self.blockedProjects.contains(projectID) ? nil : remote ?? (self.persistedViewer(projectID) ? nil : self.deviceID)
            completion?(true)
            self.access(self.editor == self.deviceID)
            self.send(Control(kind: "open", project: projectID, editor: self.editor))
        }
    }

    func publish(projectID: UUID, name: String, file: URL,
                 completion: ((Result<ProjectSyncRevision, Error>) -> Void)? = nil) {
        queue.async {
            let result = Result {
                guard !self.stopped else { throw Failure.stopped }
                if self.project == projectID, self.editor != self.deviceID { throw Failure.viewer }
                guard !self.blockedProjects.contains(projectID),
                      !(self.applying && self.activeIncoming?.revision.projectID == projectID) else { throw Failure.reloadPending }
                return try self.store.publish(projectID: projectID, name: name, file: file)
            }
            switch result {
            case .success(let revision):
                if self.project == projectID { self.loadedRevision = revision.id }
                self.sendArchive(revision)
                self.onEvent?(.status("ui.sync.saved"))
            case .failure(let error): self.fail(error)
            }
            completion?(result)
        }
    }

    /// Seed existing library designs once. A stale local copy must never become
    /// a new descendant merely because a backup scan ran after cloud delivery.
    func backupIfMissing(projectID: UUID, name: String, file: URL) {
        queue.async {
            guard !self.stopped else { return }
            do {
                guard try self.store.head(projectID: projectID) == nil,
                      !self.persistedViewer(projectID) else { return }
                let revision = try self.store.publish(projectID: projectID, name: name, file: file)
                self.sendArchive(revision)
            } catch { self.fail(error) }
        }
    }

    func requestEditing() {
        queue.async {
            guard !self.stopped, let project = self.project, self.peer != nil,
                  self.editor != self.deviceID, self.requesting == nil, self.loading.isEmpty else { return }
            let request = UUID()
            self.requesting = request
            self.requestDeadline = Date().addingTimeInterval(30)
            let token = self.generation
            self.queue.asyncAfter(deadline: .now() + 30) {
                guard !self.stopped, self.generation == token, self.project == project,
                      self.requesting == request else { return }
                self.retireRequest(request)
                self.requesting = nil
                self.onEvent?(.failed("ui.sync.reload_failed"))
            }
            self.send(Control(kind: "request", project: project, request: request))
            self.onEvent?(.status("ui.sync.handoff_waiting"))
        }
    }

    /// Explicit offline work may fork history. It never steals a connected lease.
    func setOfflineEditing() {
        queue.async {
            guard !self.stopped, self.peer == nil, self.project != nil, self.activeIncoming == nil else { return }
            guard let project = self.project, !self.blockedProjects.contains(project) else {
                self.onEvent?(.failed("ui.sync.reload_failed")); return
            }
            self.editor = self.deviceID
            self.access(true)
            self.onEvent?(.status("ui.sync.offline"))
        }
    }

    func restore(revisionID: UUID, projectID: UUID) {
        queue.async {
            guard !self.stopped, self.peer == nil, self.project == nil || self.project == projectID else { return }
            do {
                self.acceptArchive(try self.store.archive(revisionID: revisionID, projectID: projectID), restoring: true)
            } catch { self.fail(error) }
        }
    }

    func history(completion: @escaping ([ProjectSyncRevision]) -> Void) {
        queue.async {
            do { completion(try self.store.revisions()) }
            catch { self.fail(error); completion([]) }
        }
    }

    func stop() {
        queue.async {
            self.stopped = true
            self.generation = UUID()
            self.documentGeneration = UUID()
            self.cloudGeneration = UUID()
            self.cloudBusy = false
            self.cloudPass = nil
            self.network.stop()
            self.transportPairingKey = nil
            self.nearbyPeers.removeAll()
            self.timer?.cancel(); self.timer = nil
            self.peer = nil
            self.requesting = nil; self.granting = nil
            self.loadedRevision = nil; self.loading.removeAll()
            self.network.onEvent = nil
            let cancelled = self.incoming + (self.activeIncoming.map { [$0] } ?? [])
            self.incoming.removeAll(); self.activeIncoming = nil
            self.incomingBytes = 0; self.applying = false
            for item in cancelled { item.completion() }
        }
    }

    private func networkEvent(_ event: ProjectSyncNetwork.Event) {
        guard !stopped else { return }
        #if DEBUG
        let stage: String
        switch event {
        case .peers: stage = "network.peers"
        case .connected: stage = "network.connected"
        case .disconnected: stage = "network.disconnected"
        case .failed: stage = "network.failed"
        case .message: stage = "network.message"
        }
        projectSyncTrace(safeState(stage))
        defer { projectSyncTrace(safeState(stage + ".complete")) }
        #endif
        switch event {
        case .peers(let peers):
            nearbyPeers = peers
            emitPeers()
            if peer == nil, let selectedPeer, peers.contains(where: { $0.id == selectedPeer }) { network.connect(to: selectedPeer) }
        case .connected(let id):
            peer = id; selectedPeer = id
            persistSelectedPeer(id)
            onEvent?(.status("ui.sync.connected"))
            do { send(Control(kind: "catalog", heads: Array(try store.heads().prefix(1024)))) }
            catch { fail(error) }
            if let project { send(Control(kind: "open", project: project, editor: editor)) }
        case .disconnected:
            peer = nil; requesting = nil; granting = nil
            // A viewer stays a viewer until explicit offline editing is chosen.
            onEvent?(.status("ui.sync.disconnected"))
        case .failed(let message): onEvent?(.failed(message))
        case .message(let data):
            do { try receive(data) } catch { fail(error) }
        }
    }

    private func emitPeers() {
        var peers: [UUID: ProjectSyncNetwork.Peer] = [:]
        for peer in nearbyPeers { peers[peer.id] = peer }
        if automaticPairing { for peer in cloudPeers { peers[peer.id] = peer } }
        onEvent?(.peers(peers.values.sorted { $0.id.uuidString < $1.id.uuidString }))
    }

    func acceptCloudPairing(_ scan: ProjectSyncCloudPairing.Scan, keys: [UUID: Data]) {
        guard automaticPairing else { return }
        cloudPairingKeys = keys
        cloudPeers = scan.peers.map { .init(id: $0.id, name: $0.name) }
        if selectedPeer == nil, scan.peers.count == 1, let id = scan.peers.first?.id {
            selectedPeer = id; persistSelectedPeer(id)
        }
        if let selectedPeer, let key = keys[selectedPeer] {
            startTransport(pairingKey: key)
            if peer == nil { network.connect(to: selectedPeer) }
        } else {
            network.stop(); transportPairingKey = nil
        }
        emitPeers()
        if scan.rejected { onEvent?(.failed("ui.sync.cloud_pairing_rejected")) }
    }

    private func receive(_ data: Data) throws {
        guard let tag = data.first else { throw Failure.protocolError }
        if tag == 2 {
            acceptArchive(Data(data.dropFirst()))
            return
        }
        guard tag == 1, data.count <= 1024 * 1024 else { throw Failure.protocolError }
        let message = try JSONDecoder().decode(Control.self, from: Data(data.dropFirst()))
        guard message.version == 1 else { throw Failure.protocolError }
        switch message.kind {
        case "catalog":
            guard let heads = message.heads, heads.count <= 1024 else { throw Failure.protocolError }
            for revision in heads {
                let local = try store.head(projectID: revision.projectID)
                if local?.id != revision.id {
                    send(Control(kind: "fetch", project: revision.projectID, revision: revision.id))
                }
            }
        case "fetch":
            guard let project = message.project, let revision = message.revision else { throw Failure.protocolError }
            sendArchive(try store.revision(revisionID: revision, projectID: project))
        case "open":
            guard let openedProject = message.project, let peer else { return }
            if message.editor == peer {
                guard remoteEditors[openedProject] != nil || remoteEditors.count < 4096 else { throw Failure.backpressure }
                remoteEditors[openedProject] = peer
                if openedProject != project {
                    try persistAccess(projectID: openedProject, editing: false)
                    return
                }
            } else if message.editor == deviceID { remoteEditors.removeValue(forKey: openedProject) }
            guard openedProject == project else { return }
            if message.editor == peer {
                // If both were offline editors, preserve checkpoints and choose
                // one deterministic owner. Revision conflicts remain explicit.
                if editor == deviceID {
                    if deviceID.uuidString < peer.uuidString {
                        send(Control(kind: "open", project: project, editor: deviceID))
                    } else {
                        freeze { success in
                            if success, self.peer == peer { self.editor = peer; self.access(false) }
                        }
                    }
                } else { editor = peer; access(false) }
            } else if message.editor == nil, editor == deviceID {
                send(Control(kind: "open", project: project, editor: deviceID))
            }
        case "request":
            guard let requestedProject = message.project, let request = message.request, let peer else { throw Failure.protocolError }
            guard !blockedProjects.contains(requestedProject), activeIncoming == nil, incoming.isEmpty,
                  loading.isEmpty, granting == nil else {
                send(Control(kind: "deny", project: requestedProject, request: request))
                return
            }
            // A closed design has no outstanding UI edits. Its last owner can
            // hand over the durable checkpoint without changing the open design.
            if requestedProject != project {
                if !persistedViewer(requestedProject), let head = try store.head(projectID: requestedProject) {
                    do { try grantCheckpoint(head, request: request, to: peer) }
                    catch {
                        send(Control(kind: "deny", project: requestedProject, request: request))
                        throw error
                    }
                } else { send(Control(kind: "deny", project: requestedProject, request: request)) }
                return
            }
            if editor != deviceID {
                // Reconnect never promotes a persisted viewer. An explicit Edit
                // here request may recover a pair with no owner, using only the
                // chosen durable revision and the destination's real reload ack.
                guard editor == nil || editor == peer,
                      let head = try store.head(projectID: requestedProject) else {
                    send(Control(kind: "deny", project: requestedProject, request: request))
                    return
                }
                if let localRequest = requesting {
                    // Simultaneous requests choose one winner independently on
                    // both devices. The losing request can never accept a late
                    // grant after it has granted ownership to the winner.
                    guard peer.uuidString < deviceID.uuidString else {
                        send(Control(kind: "deny", project: requestedProject, request: request))
                        return
                    }
                    retireRequest(localRequest)
                    requesting = nil
                }
                do { try grantCheckpoint(head, request: request, to: peer) }
                catch {
                    send(Control(kind: "deny", project: requestedProject, request: request))
                    throw error
                }
                return
            }
            granting = request
            freeze { success in
                guard self.granting == request, self.peer == peer else { return }
                guard success else {
                    self.granting = nil
                    self.send(Control(kind: "deny", project: requestedProject, request: request))
                    return
                }
                do {
                    guard let project = self.project, let head = try self.store.head(projectID: project) else { throw Failure.protocolError }
                    try self.grantCheckpoint(head, request: request, to: peer)
                } catch {
                    self.send(Control(kind: "deny", project: requestedProject, request: request))
                    if self.editor == self.deviceID { self.access(true) }
                    self.fail(error)
                }
                self.granting = nil
            }
        case "grant":
            if let request = message.request, retiredRequests.contains(request) { return }
            guard message.project == project, message.request == requesting,
                  message.editor == deviceID, let revision = message.revision,
                  project != nil else { throw Failure.protocolError }
            // The host must finish loading the preceding checkpoint first.
            completeGrant(message, revision: revision)
        case "deny":
            if let request = message.request, retiredRequests.contains(request) { return }
            guard message.project == project, message.request == requesting else { throw Failure.protocolError }
            if let request = requesting { retireRequest(request) }
            requesting = nil
            onEvent?(.failed("ui.sync.checkpoint_failed"))
        default: throw Failure.protocolError
        }
    }

    /// Revocation must be durable before publishing the grant. A crash or a
    /// denied filesystem write cannot leave this device reopening as an editor
    /// after it has authorized the other device to edit.
    private func grantCheckpoint(_ head: ProjectSyncRevision, request: UUID, to peer: UUID) throws {
        try persistAccess(projectID: head.projectID, editing: false)
        if head.projectID == project {
            editor = peer
            onEvent?(.accessChanged(false))
        }
        if remoteEditors[head.projectID] != nil || remoteEditors.count < 4096 { remoteEditors[head.projectID] = peer }
        sendArchive(head)
        send(Control(kind: "grant", project: head.projectID, revision: head.id, request: request, editor: peer))
    }

    private func retireRequest(_ request: UUID) {
        guard !retiredRequests.contains(request) else { return }
        if retiredRequests.count >= 32 { retiredRequests.removeFirst() }
        retiredRequests.append(request)
    }

    /// The active item owns the checkpoint/reload acknowledgement until it
    /// finishes. Neither transport may advance another head behind that reload.
    private func acceptArchive(_ archive: Data, restoring: Bool = false, completion: @escaping () -> Void = {}) {
        guard !stopped else { completion(); return }
        do {
            let metadata = try ProjectSyncStore.decode(archive).revision
            let alreadyQueued = activeIncoming?.revision.id == metadata.id || incoming.contains { $0.revision.id == metadata.id }
            if alreadyQueued, !restoring { completion(); return }
            if let stored = try? store.archive(revisionID: metadata.id, projectID: metadata.projectID) {
                guard stored == archive else { throw Failure.protocolError }
                let latest = try store.head(projectID: metadata.projectID)?.id == metadata.id
                let needsLoad = metadata.projectID == project && requesting != nil && loadedRevision != metadata.id &&
                    latest
                if !restoring && !needsLoad { completion(); return }
            }
            guard incoming.count < 8, incomingBytes <= ProjectSyncStore.maximumArchiveBytes * 2 - archive.count else {
                throw Failure.backpressure
            }
            incomingBytes += archive.count
            incoming.append(Incoming(archive: archive, revision: metadata, restoring: restoring, completion: completion))
            pumpIncoming()
        } catch { fail(error); completion() }
    }

    private func pumpIncoming() {
        guard !stopped, activeIncoming == nil, !incoming.isEmpty else { return }
        let item = incoming.removeFirst()
        activeIncoming = item
        let token = generation, documentToken = documentGeneration
        // A viewer has no unsaved editable state to checkpoint. Background
        // library projects do not interrupt the currently open design either.
        if item.revision.projectID == project, editor == deviceID,
           !blockedProjects.contains(item.revision.projectID) {
            guard let onEvent else { finishIncoming(item); return }
            onEvent(.checkpoint { success in
                self.queue.async {
                    guard self.generation == token, !self.stopped, self.activeIncoming?.id == item.id else { return }
                    guard documentToken == self.documentGeneration else {
                        self.finishIncoming(item)
                        return
                    }
                    guard success else {
                        self.onEvent?(.failed("ui.sync.checkpoint_failed"))
                        self.access(self.editor == self.deviceID)
                        self.finishIncoming(item)
                        return
                    }
                    self.ingest(item)
                }
            })
        } else { ingest(item) }
    }

    private func ingest(_ item: Incoming) {
        let previouslyBlocked = blockedProjects.contains(item.revision.projectID)
        do {
            if item.restoring {
                deliver(item)
                return
            }
            // Persist the unapplied state before advancing the durable head.
            // A process exit in between cannot make stale working bytes current.
            try persistBlocked(projectID: item.revision.projectID, blocked: true)
            let receipt = try store.ingest(item.archive)
            let latest = try store.head(projectID: receipt.revision.projectID)?.id == receipt.revision.id
            let needsLoad = receipt.disposition == .advanced ||
                (receipt.disposition == .duplicate && requesting != nil && latest && loadedRevision != receipt.revision.id)
            if needsLoad { deliver(item) }
            else {
                if !previouslyBlocked { try persistBlocked(projectID: item.revision.projectID, blocked: false) }
                if receipt.disposition == .conflict {
                    if item.revision.projectID == project { editor = nil; access(false) }
                    onEvent?(.status("ui.sync.conflict"))
                } else if item.revision.projectID == project { access(editor == deviceID) }
                finishIncoming(item)
            }
        } catch {
            if !previouslyBlocked { try? persistBlocked(projectID: item.revision.projectID, blocked: false) }
            fail(error)
            if item.revision.projectID == project { access(editor == deviceID) }
            finishIncoming(item)
        }
    }

    private func finishIncoming(_ item: Incoming) {
        guard activeIncoming?.id == item.id else { return }
        activeIncoming = nil
        applying = false
        incomingBytes -= item.archive.count
        item.completion()
        pumpIncoming()
    }

    private func completeGrant(_ message: Control, revision: UUID) {
        guard !stopped, peer != nil, message.project == project, requesting == message.request else { return }
        guard Date() < requestDeadline else { requesting = nil; onEvent?(.failed("ui.sync.reload_failed")); return }
        if loadedRevision != revision || loading.contains(revision) || activeIncoming?.revision.projectID == project {
            queue.asyncAfter(deadline: .now() + 0.05) { self.completeGrant(message, revision: revision) }
            return
        }
        guard loadedRevision == revision else {
            onEvent?(.failed("ui.sync.reload_failed")); return
        }
        if let request = requesting { retireRequest(request) }
        requesting = nil; editor = deviceID; access(true)
        send(Control(kind: "open", project: project, editor: deviceID))
    }

    private func deliver(_ item: Incoming) {
        let revision = item.revision
        let token = generation, documentToken = documentGeneration
        do {
            guard let onEvent else { throw Failure.reloadPending }
            let directory = store.root.appendingPathComponent("incoming", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent(revision.id.uuidString + "-" + item.id.uuidString).appendingPathExtension("solidcraft")
            try store.payload(revisionID: revision.id, projectID: revision.projectID).write(to: file, options: .atomic)
            try persistBlocked(projectID: revision.projectID, blocked: true)
            applying = true
            loading.insert(revision.id)
            if revision.projectID == project { access(false) }
            onEvent(.received(revision, file, { success in
                self.queue.async {
                    defer { try? FileManager.default.removeItem(at: file) }
                    guard !self.stopped, self.generation == token, self.activeIncoming?.id == item.id else { return }
                    self.loading.remove(revision.id)
                    let current = documentToken == self.documentGeneration && revision.projectID == self.project
                    if success {
                        do {
                            // A restore selects a historical head only after the
                            // Rust host has actually accepted that snapshot.
                            if item.restoring { try self.store.selectHead(projectID: revision.projectID, revisionID: revision.id) }
                            try self.persistBlocked(projectID: revision.projectID, blocked: false)
                            if current {
                                self.loadedRevision = revision.id
                                self.access(self.editor == self.deviceID)
                            }
                        } catch {
                            self.blockedProjects.insert(revision.projectID)
                            if current { self.editor = nil; self.access(false) }
                            self.fail(error)
                        }
                    } else {
                        self.blockedProjects.insert(revision.projectID)
                        if current { self.editor = nil; self.access(false) }
                        self.onEvent?(.failed("ui.sync.reload_failed"))
                    }
                    self.finishIncoming(item)
                }
            }))
        } catch { fail(error); finishIncoming(item) }
    }

    private func freeze(_ completion: @escaping (Bool) -> Void) {
        guard let onEvent else { completion(false); return }
        let token = generation, documentToken = documentGeneration
        onEvent(.prepareHandoff { success in
            self.queue.async {
                guard !self.stopped, self.generation == token, self.documentGeneration == documentToken else { completion(false); return }
                if !success, self.editor == self.deviceID { self.access(true) }
                completion(success)
            }
        })
    }

    private func sendArchive(_ revision: ProjectSyncRevision) {
        guard peer != nil else { return }
        do {
            var frame = Data([2]); frame.append(try store.archive(revisionID: revision.id, projectID: revision.projectID))
            network.send(frame) { result in if case .failure(let error) = result { self.fail(error) } }
        } catch { fail(error) }
    }

    private func send(_ message: Control) {
        guard peer != nil else { return }
        do {
            var frame = Data([1]); frame.append(try JSONEncoder().encode(message))
            network.send(frame) { result in if case .failure(let error) = result { self.fail(error) } }
        } catch { fail(error) }
    }

    private func access(_ editing: Bool) {
        if let project {
            do {
                try persistAccess(projectID: project, editing: editing)
                onEvent?(.accessChanged(editing))
            } catch { fail(error); onEvent?(.accessChanged(false)) }
        }
    }
    private func persistAccess(projectID: UUID, editing: Bool) throws {
        let file = store.root.appendingPathComponent("viewer-" + projectID.uuidString)
        if editing {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        } else {
            try Data().write(to: file, options: .atomic)
            let output = try FileHandle(forWritingTo: file)
            defer { try? output.close() }
            try output.synchronize()
        }
    }
    private func persistBlocked(projectID: UUID, blocked: Bool) throws {
        let file = store.root.appendingPathComponent("blocked-" + projectID.uuidString)
        if blocked {
            try Data().write(to: file, options: .atomic)
            blockedProjects.insert(projectID)
        } else {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            blockedProjects.remove(projectID)
        }
    }
    private func persistedViewer(_ project: UUID) -> Bool {
        FileManager.default.fileExists(atPath: store.root.appendingPathComponent("viewer-" + project.uuidString).path)
    }
    private func persistSelectedPeer(_ peerID: UUID) {
        do { try Data(peerID.uuidString.utf8).write(to: store.root.appendingPathComponent("selected-peer.txt"), options: .atomic) }
        catch { fail(error) }
    }
    private func fail(_ error: Error) { onEvent?(.failed(String(describing: error))) }
    private enum Failure: Error { case protocolError, stopped, viewer, reloadPending, backpressure }

    private func startCloudTimer() {
        guard timer == nil, !stopped else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2, repeating: 15)
        timer.setEventHandler { [weak self] in self?.serviceTick() }
        self.timer = timer; timer.resume()
    }

    /// Runs on the coordinator queue. Nearby reconnection must not depend on a
    /// provider download or a cloud revision waiting for its host acknowledgement.
    func serviceTick() {
        #if DEBUG
        projectSyncTrace(safeState("tick"))
        #endif
        guard !stopped else { return }
        if peer == nil, let selectedPeer { network.connect(to: selectedPeer) }
        syncCloud()
    }

    #if DEBUG
    private func safeState(_ stage: String) -> String {
        let none = "none"
        let nearby = nearbyPeers.map { $0.id.uuidString }.sorted().joined(separator: ",")
        return "coordinator.\(stage) stopped=\(stopped) generation=\(generation.uuidString)" +
            " peer=\(peer?.uuidString ?? none) selected=\(selectedPeer?.uuidString ?? none)" +
            " nearby=[\(nearby)] cloudPeers=\(cloudPeers.count) transportConfigured=\(transportPairingKey != nil)" +
            " cloudBusy=\(cloudBusy) cloudPass=\(cloudPass?.uuidString ?? none)" +
            " incoming=\(activeIncoming?.revision.id.uuidString ?? none) pending=\(incoming.count)" +
            " applying=\(applying) loading=\(loading.count) requesting=\(requesting != nil) granting=\(granting != nil)" +
            " project=\(project?.uuidString ?? none) editor=\(editor?.uuidString ?? none)"
    }
    #endif

    private func syncCloud() {
        guard !cloudBusy, let cloud, !stopped else { return }
        #if DEBUG
        projectSyncTrace("cloud.begin")
        #endif
        cloudBusy = true
        let pass = UUID(); cloudPass = pass
        let token = generation, cloudToken = cloudGeneration
        let pairAutomatically = automaticPairing
        let archives: [URL]
        do { archives = try store.archiveURLs() }
        catch { cloudBusy = false; fail(error); return }
        cloudQueue.async { [self] in
            let scoped = cloud.startAccessingSecurityScopedResource()
            #if DEBUG
            projectSyncTrace("cloud.scope \(scoped)")
            #endif
            if pairAutomatically {
                do {
                    #if DEBUG
                    projectSyncTrace("cloud.keychain.begin")
                    #endif
                    let key = try ProjectSyncIdentity.cloudPrivateKey(deviceID: deviceID)
                    #if DEBUG
                    projectSyncTrace("cloud.keychain.end")
                    #endif
                    let pairing = try ProjectSyncCloudPairing(privateKey: key, deviceID: deviceID,
                        displayName: displayName, pinDirectory: store.root)
                    #if DEBUG
                    projectSyncTrace("cloud.enrollment.begin")
                    #endif
                    let scan = try pairing.exchange(in: cloud)
                    #if DEBUG
                    projectSyncTrace("cloud.enrollment.end peers=\(scan.peers.count)")
                    #endif
                    var keys: [UUID: Data] = [:]
                    for peer in scan.peers { keys[peer.id] = try pairing.deriveKey(with: peer) }
                    let derived = keys
                    queue.async { [self] in
                        guard !stopped, generation == token, cloudGeneration == cloudToken else { return }
                        acceptCloudPairing(scan, keys: derived)
                    }
                } catch {
                    queue.async { [self] in
                        guard !stopped, generation == token, cloudGeneration == cloudToken else { return }
                        fail(error)
                    }
                }
            }
            do {
                #if DEBUG
                projectSyncTrace("cloud.archives.list.begin")
                #endif
                let remote = try ProjectSyncStore.cloudArchiveURLs(directory: cloud)
                #if DEBUG
                projectSyncTrace("cloud.archives.list.end count=\(remote.count)")
                #endif
                let remoteNames = Set(remote.map(\.lastPathComponent))
                let localNames = Set(archives.map { $0.deletingLastPathComponent().lastPathComponent + "-" + $0.lastPathComponent })
                for archive in archives {
                    guard self.queue.sync(execute: { !self.stopped && self.generation == token && self.cloudGeneration == cloudToken }) else {
                        self.finishCloud(cloud, scoped: scoped, token: token, cloudToken: cloudToken, pass: pass)
                        return
                    }
                    let name = archive.deletingLastPathComponent().lastPathComponent + "-" + archive.lastPathComponent
                    if !remoteNames.contains(name) { try ProjectSyncStore.copyCloudArchive(from: archive, to: cloud) }
                }
                self.importCloudFiles(remote.filter { !localNames.contains($0.lastPathComponent) }, offset: 0,
                                      directory: cloud, scoped: scoped, token: token, cloudToken: cloudToken, pass: pass)
            } catch {
                self.finishCloud(cloud, scoped: scoped, token: token, cloudToken: cloudToken, pass: pass, error: error)
            }
        }
    }

    /// One cloud payload is resident at a time. Its host acknowledgement resumes
    /// this worker, so a folder of backups cannot enqueue unbounded snapshots.
    private func importCloudFiles(_ files: [URL], offset: Int, directory: URL, scoped: Bool,
                                  token: UUID, cloudToken: UUID, pass: UUID) {
        guard offset < files.count,
              queue.sync(execute: { !self.stopped && self.generation == token && self.cloudGeneration == cloudToken }) else {
            finishCloud(directory, scoped: scoped, token: token, cloudToken: cloudToken, pass: pass)
            return
        }
        do {
            #if DEBUG
            projectSyncTrace("cloud.archive.read \(files[offset].lastPathComponent)")
            #endif
            let archive = try ProjectSyncStore.readCloudArchive(files[offset])
            #if DEBUG
            projectSyncTrace("cloud.archive.read.end")
            #endif
            queue.async { [self] in
                guard !self.stopped, self.generation == token, self.cloudGeneration == cloudToken else {
                    self.cloudQueue.async { self.finishCloud(directory, scoped: scoped, token: token, cloudToken: cloudToken, pass: pass) }
                    return
                }
                self.acceptArchive(archive) {
                    self.cloudQueue.async {
                        self.importCloudFiles(files, offset: offset + 1, directory: directory, scoped: scoped,
                                              token: token, cloudToken: cloudToken, pass: pass)
                    }
                }
            }
        } catch { finishCloud(directory, scoped: scoped, token: token, cloudToken: cloudToken, pass: pass, error: error) }
    }

    private func finishCloud(_ directory: URL, scoped: Bool, token: UUID, cloudToken: UUID, pass: UUID, error: Error? = nil) {
        #if DEBUG
        projectSyncTrace("cloud.finish error=\(error.map(String.init(describing:)) ?? "none")")
        #endif
        if scoped { directory.stopAccessingSecurityScopedResource() }
        queue.async { [self] in
            guard !self.stopped, self.generation == token, self.cloudGeneration == cloudToken,
                  self.cloudPass == pass else { return }
            self.cloudBusy = false
            self.cloudPass = nil
            if let error { self.fail(error) } else { self.onEvent?(.status("ui.sync.cloud_saved")) }
        }
    }
}
