import Foundation

private final class TestSyncTransport: ProjectSyncTransport {
    var onEvent: ((ProjectSyncNetwork.Event) -> Void)?
    var queue: DispatchQueue?
    weak var remote: TestSyncTransport?
    var transmitted: [Data] = []
    var pairingKeys: [Data] = []
    var connections: [UUID] = []
    var stops = 0
    var holdOutgoing = false
    var heldMessages: [Data] = []

    func start(pairingKey: Data, deviceID: UUID, displayName: String) throws { pairingKeys.append(pairingKey) }
    func connect(to peerID: UUID) { connections.append(peerID) }
    func stop() { stops += 1 }
    func send(_ payload: Data, completion: @escaping (Result<Void, Error>) -> Void) {
        transmitted.append(payload)
        if holdOutgoing { heldMessages.append(payload); completion(.success(())); return }
        if let remote, let queue = remote.queue { queue.async { remote.onEvent?(.message(payload)) } }
        completion(.success(()))
    }
    func releaseMessages() {
        holdOutgoing = false
        let messages = heldMessages
        heldMessages.removeAll()
        if let remote, let queue = remote.queue {
            for payload in messages { queue.async { remote.onEvent?(.message(payload)) } }
        }
    }
    func emit(_ event: ProjectSyncNetwork.Event) { queue?.async { self.onEvent?(event) } }
}

private final class TestSyncHost {
    let coordinator: ProjectSyncCoordinator
    let transport = TestSyncTransport()
    let root: URL
    let project: UUID
    let working: URL
    var editable = false
    var failures: [String] = []
    var received: [(ProjectSyncRevision, Data)] = []
    var peers: [ProjectSyncNetwork.Peer] = []
    var dirtyPayload: Data?
    var checkpointSucceeds = true
    var prepareSucceeds = true
    var withholdLoad = false
    var loadCompletion: ((Bool) -> Void)?
    var becameEditor: DispatchSemaphore?
    var receivedSignal: DispatchSemaphore?
    var accessObserved: ((Bool) -> Void)?

    init(root: URL, deviceID: UUID, project: UUID) throws {
        self.root = root
        self.project = project
        working = root.appendingPathComponent("working.solidcraft")
        coordinator = try ProjectSyncCoordinator(root: root, deviceID: deviceID, displayName: "Test", transport: transport)
        transport.queue = coordinator.queue
        coordinator.onEvent = { [weak self] event in self?.event(event) }
        coordinator.start(pairingKey: Data(repeating: 0x47, count: 32))
        coordinator.open(projectID: project)
    }

    private func event(_ event: ProjectSyncCoordinator.Event) {
        switch event {
        case .accessChanged(let editable):
            self.editable = editable
            accessObserved?(editable)
            if editable { becameEditor?.signal() }
        case .failed(let error): failures.append(error)
        case .peers(let peers): self.peers = peers
        case .checkpoint(let completion): checkpoint(completion, allowed: checkpointSucceeds)
        case .prepareHandoff(let completion): checkpoint(completion, allowed: prepareSucceeds)
        case .received(let revision, let file, let completion):
            do {
                received.append((revision, try Data(contentsOf: file)))
                if withholdLoad { loadCompletion = completion }
                else { completion(true) }
                receivedSignal?.signal()
            } catch { failures.append(String(describing: error)); completion(false) }
        default: break
        }
    }

    private func checkpoint(_ completion: @escaping (Bool) -> Void, allowed: Bool) {
        guard allowed else { completion(false); return }
        guard let payload = dirtyPayload else { completion(true); return }
        do {
            try payload.write(to: working, options: .atomic)
            dirtyPayload = nil
            coordinator.publish(projectID: project, name: "Bracket", file: working) { result in
                completion((try? result.get()) != nil)
            }
        } catch { failures.append(String(describing: error)); completion(false) }
    }
}

@main
struct ProjectSyncCoordinatorTests {
    enum CheckError: Error { case failed(String) }
    static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw CheckError.failed(message) }
    }
    /// Fake transports enqueue finite protocol messages, so alternating barriers
    /// drain those exchanges without sleeping or depending on real networking.
    private static func drain(_ hosts: TestSyncHost...) {
        for _ in 0..<30 { for host in hosts { host.coordinator.queue.sync {} } }
    }
    static func frame(_ object: [String: Any]) throws -> Data {
        var result = Data([1]); result.append(try JSONSerialization.data(withJSONObject: object)); return result
    }
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("SolidCraft-CoordinatorTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let project = UUID()
        guard let firstID = UUID(uuidString: "00000000-0000-0000-0000-000000000001"),
              let secondID = UUID(uuidString: "00000000-0000-0000-0000-000000000002") else { throw CheckError.failed("Invalid test IDs") }
        let first = try TestSyncHost(root: directory.appendingPathComponent("first"), deviceID: firstID, project: project)
        let second = try TestSyncHost(root: directory.appendingPathComponent("second"), deviceID: secondID, project: project)
        defer { first.coordinator.stop(); second.coordinator.stop(); drain(first, second) }
        drain(first, second)
        try Data("initial project".utf8).write(to: first.working, options: .atomic)
        first.coordinator.publish(projectID: project, name: "Bracket", file: first.working)
        drain(first, second)
        first.transport.remote = second.transport; second.transport.remote = first.transport
        first.transport.emit(.connected(secondID)); second.transport.emit(.connected(firstID))
        drain(first, second)
        try require(first.coordinator.queue.sync { first.editable }, "Deterministic editor arbitration must keep one editor")
        try require(!second.coordinator.queue.sync { second.editable }, "Connected second device must become a viewer")
        try require(second.coordinator.queue.sync { second.received.last?.1 == Data("initial project".utf8) }, "Catalog must load saved project")

        var viewerPublishRejected = false
        try Data("viewer must not publish".utf8).write(to: second.working, options: .atomic)
        second.coordinator.publish(projectID: project, name: "Bracket", file: second.working) { result in
            if case .failure = result { viewerPublishRejected = true }
        }
        drain(first, second)
        try require(viewerPublishRejected, "Connected viewer must not publish a revision")

        // A failed checkpoint must keep the existing editor and allow a later
        // handoff attempt after the source can save again.
        first.coordinator.queue.sync { first.prepareSucceeds = false }
        second.coordinator.requestEditing()
        drain(first, second)
        try require(first.coordinator.queue.sync { first.editable } && !second.coordinator.queue.sync { second.editable }, "Failed handoff checkpoint must preserve the existing editor")
        first.coordinator.queue.sync { first.prepareSucceeds = true }

        // Handoff flushes the final edit before granting. Delayed host loading
        // must keep the destination read-only even after it receives the grant.
        let received = DispatchSemaphore(value: 0)
        second.coordinator.queue.sync { second.withholdLoad = true; second.receivedSignal = received }
        first.coordinator.queue.sync { first.dirtyPayload = Data("final edit before handoff".utf8) }
        second.coordinator.requestEditing()
        try require(received.wait(timeout: .now() + 3) == .success, "Final checkpoint must reach destination")
        drain(first, second)
        try require(!first.coordinator.queue.sync { first.editable }, "Source must revoke editing before destination grant")
        try require(!second.coordinator.queue.sync { second.editable }, "Destination must await model reload acknowledgement")
        let granted = DispatchSemaphore(value: 0)
        second.coordinator.queue.sync {
            second.becameEditor = granted
            second.withholdLoad = false
            second.receivedSignal = nil
            second.loadCompletion?(true); second.loadCompletion = nil
        }
        try require(granted.wait(timeout: .now() + 3) == .success, "Reload acknowledgement must complete handoff")
        drain(first, second)
        try require(second.coordinator.queue.sync { second.received.last?.1 == Data("final edit before handoff".utf8) }, "Final edit must survive handoff")
        try require(!first.coordinator.queue.sync { first.editable } && second.coordinator.queue.sync { second.editable }, "Handoff must leave exactly one active editor")

        // Unexpected or malformed control messages cannot grant editing.
        first.transport.emit(.message(try frame(["version": 1, "kind": "grant", "project": project.uuidString,
            "request": UUID().uuidString, "revision": UUID().uuidString, "editor": firstID.uuidString])))
        first.transport.emit(.message(Data([1, 255])))
        drain(first, second)
        try require(!first.coordinator.queue.sync { first.editable }, "Unsolicited grant must never unlock viewer")
        try require(first.coordinator.queue.sync { first.failures.count >= 2 }, "Malformed protocol input must report errors")

        // Network loss never silently promotes a viewer. Explicit offline work
        // is allowed and must remain an opt-in action.
        first.transport.remote = nil; second.transport.remote = nil
        first.transport.emit(.disconnected); second.transport.emit(.disconnected)
        drain(first, second)
        try require(!first.coordinator.queue.sync { first.editable }, "Disconnected viewer must remain read-only")
        first.coordinator.setOfflineEditing()
        drain(first, second)
        try require(first.coordinator.queue.sync { first.editable }, "Explicit offline editing should unlock local work")
        let reopened = try TestSyncHost(root: second.root, deviceID: secondID, project: project)
        defer { reopened.coordinator.stop(); drain(reopened) }
        drain(reopened)
        try require(reopened.coordinator.queue.sync { reopened.editable }, "Last editor may reopen its own project")
        // Two fast snapshots must be applied in order, with at most one host
        // reload outstanding. A late callback after stop cannot restart work.
        let queued = try TestSyncHost(root: directory.appendingPathComponent("queued"), deviceID: UUID(), project: project)
        defer { queued.coordinator.stop(); drain(queued) }
        let archiveStore = try ProjectSyncStore(root: directory.appendingPathComponent("queued-source"))
        let queuedFirst = try archiveStore.publish(projectID: project, name: "Bracket", payload: Data("queued one".utf8))
        let queuedSecond = try archiveStore.publish(projectID: project, name: "Bracket", payload: Data("queued two".utf8))
        let queuedSignal = DispatchSemaphore(value: 0)
        queued.coordinator.queue.sync { queued.withholdLoad = true; queued.receivedSignal = queuedSignal }
        var queuedFirstFrame = Data([2]); queuedFirstFrame.append(try archiveStore.archive(revisionID: queuedFirst.id, projectID: project))
        var queuedSecondFrame = Data([2]); queuedSecondFrame.append(try archiveStore.archive(revisionID: queuedSecond.id, projectID: project))
        queued.transport.emit(.message(queuedFirstFrame)); queued.transport.emit(.message(queuedSecondFrame))
        try require(queuedSignal.wait(timeout: .now() + 3) == .success, "First queued snapshot must start loading")
        drain(queued)
        try require(queued.coordinator.queue.sync { queued.received.count == 1 }, "Only one model reload may be outstanding")
        queued.coordinator.queue.sync { queued.loadCompletion?(true); queued.loadCompletion = nil }
        try require(queuedSignal.wait(timeout: .now() + 3) == .success, "Acknowledgement must advance queued snapshot")
        drain(queued)
        try require(queued.coordinator.queue.sync { queued.received.map { $0.1 } == [Data("queued one".utf8), Data("queued two".utf8)] }, "Queued snapshots must load in causal order")
        queued.coordinator.stop(); drain(queued)
        queued.coordinator.queue.sync { queued.loadCompletion?(true); queued.loadCompletion = nil }
        queued.transport.emit(.message(queuedFirstFrame)); drain(queued)
        try require(queued.coordinator.queue.sync { queued.received.count == 2 }, "Stopped coordinator must ignore queued callbacks and messages")
        // A process exit after head ingestion but before model acceptance must
        // not make stale working bytes a child of the unaccepted revision.
        let interrupted = try TestSyncHost(root: queued.root, deviceID: UUID(), project: project)
        defer { interrupted.coordinator.stop(); drain(interrupted) }
        drain(interrupted)
        interrupted.coordinator.setOfflineEditing(); drain(interrupted)
        try require(!interrupted.coordinator.queue.sync { interrupted.editable }, "Interrupted reload must remain blocked across restart")
        let rejected = DispatchSemaphore(value: 0)
        try Data("stale local bytes".utf8).write(to: interrupted.working)
        interrupted.coordinator.publish(projectID: project, name: "Bracket", file: interrupted.working) { result in
            if case .failure = result { rejected.signal() }
        }
        try require(rejected.wait(timeout: .now() + 3) == .success, "Stale working bytes must not be republished after interrupted reload")
        interrupted.coordinator.restore(revisionID: queuedSecond.id, projectID: project); drain(interrupted)
        interrupted.coordinator.setOfflineEditing(); drain(interrupted)
        try require(interrupted.coordinator.queue.sync { interrupted.editable }, "Accepted recovery should permit explicit offline editing")
        let recoveredHead = try ProjectSyncStore(root: queued.root).head(projectID: project)?.id
        interrupted.coordinator.backupIfMissing(projectID: project, name: "Bracket", file: interrupted.working); drain(interrupted)
        let afterBackup = try ProjectSyncStore(root: queued.root).head(projectID: project)?.id
        try require(afterBackup == recoveredHead, "Library backup scan must not republish an older working file")
        let checkedStale = DispatchSemaphore(value: 0)
        interrupted.coordinator.open(projectID: project, expectedPayloadHash: ProjectSyncStore.digest(Data("stale local bytes".utf8))) { accepted in
            if !accepted { checkedStale.signal() }
        }
        try require(checkedStale.wait(timeout: .now() + 3) == .success, "Reopening a registered stale file must require choosing a current synced copy")
        let checkedCurrent = DispatchSemaphore(value: 0)
        interrupted.coordinator.open(projectID: project, expectedPayloadHash: queuedSecond.payloadHash) { accepted in
            if accepted { checkedCurrent.signal() }
        }
        try require(checkedCurrent.wait(timeout: .now() + 3) == .success, "Current saved payload may reattach normally")
        // Re-pairing reuses the Mac coordinator. Stopping during a cloud reload
        // must not leave its cloud worker permanently marked busy after restart.
        let cloudProject = UUID()
        let cloudHost = try TestSyncHost(root: directory.appendingPathComponent("cloud-host"), deviceID: UUID(), project: cloudProject)
        defer { cloudHost.coordinator.stop(); drain(cloudHost) }
        let cloudSource = try ProjectSyncStore(root: directory.appendingPathComponent("cloud-source"))
        let cloudFolder = directory.appendingPathComponent("cloud-folder")
        let firstCloud = try cloudSource.publish(projectID: cloudProject, name: "Cloud part", payload: Data("cloud first".utf8))
        guard let firstCloudFile = try cloudSource.archiveURLs().first(where: { $0.deletingPathExtension().lastPathComponent == firstCloud.id.uuidString }) else { throw CheckError.failed("Missing first cloud archive") }
        try ProjectSyncStore.copyCloudArchive(from: firstCloudFile, to: cloudFolder)
        let cloudSignal = DispatchSemaphore(value: 0)
        cloudHost.coordinator.queue.sync { cloudHost.withholdLoad = true; cloudHost.receivedSignal = cloudSignal }
        cloudHost.coordinator.setCloudDirectory(cloudFolder)
        try require(cloudSignal.wait(timeout: .now() + 3) == .success, "Cloud revision must reach its host before restart")
        // A provider pass is now waiting for the host load acknowledgement.
        // Stable Bonjour results must not be required to retry a failed nearby
        // connection, and maintenance must leave the destination read-only.
        let retryPeer = UUID()
        cloudHost.coordinator.connect(peerID: retryPeer); drain(cloudHost)
        let beforeRetry = cloudHost.coordinator.queue.sync { cloudHost.transport.connections.count }
        cloudHost.transport.emit(.failed("test connection failure")); drain(cloudHost)
        cloudHost.coordinator.queue.sync { cloudHost.coordinator.serviceTick() }
        drain(cloudHost)
        try require(cloudHost.coordinator.queue.sync {
            cloudHost.transport.connections.count > beforeRetry && cloudHost.transport.connections.last == retryPeer &&
                cloudHost.received.count == 1 && cloudHost.loadCompletion != nil && !cloudHost.editable
        }, "Periodic maintenance must retry the chosen nearby peer while a cloud reload awaits acknowledgement, without granting editing")
        cloudHost.coordinator.stop(); drain(cloudHost)
        let stoppedRetries = cloudHost.coordinator.queue.sync { cloudHost.transport.connections.count }
        cloudHost.coordinator.queue.sync { cloudHost.coordinator.serviceTick() }
        try require(cloudHost.coordinator.queue.sync { cloudHost.transport.connections.count == stoppedRetries },
                    "Stopped maintenance must not restart nearby connection attempts")
        let secondCloud = try cloudSource.publish(projectID: cloudProject, name: "Cloud part", payload: Data("cloud second".utf8))
        guard let secondCloudFile = try cloudSource.archiveURLs().first(where: { $0.deletingPathExtension().lastPathComponent == secondCloud.id.uuidString }) else { throw CheckError.failed("Missing second cloud archive") }
        try ProjectSyncStore.copyCloudArchive(from: secondCloudFile, to: cloudFolder)
        cloudHost.coordinator.queue.sync { cloudHost.withholdLoad = false; cloudHost.loadCompletion = nil }
        cloudHost.coordinator.start(pairingKey: Data(repeating: 0x47, count: 32))
        try require(cloudSignal.wait(timeout: .now() + 5) == .success, "Cloud sync must resume after stopping during a pending reload")
        drain(cloudHost)
        let thirdCloud = try cloudSource.publish(projectID: cloudProject, name: "Cloud part", payload: Data("cloud third".utf8))
        guard let thirdCloudFile = try cloudSource.archiveURLs().first(where: { $0.deletingPathExtension().lastPathComponent == thirdCloud.id.uuidString }) else { throw CheckError.failed("Missing third cloud archive") }
        try ProjectSyncStore.copyCloudArchive(from: thirdCloudFile, to: cloudFolder)
        cloudHost.coordinator.queue.sync { cloudHost.withholdLoad = true }
        cloudHost.coordinator.setCloudDirectory(cloudFolder)
        try require(cloudSignal.wait(timeout: .now() + 3) == .success, "Third cloud revision must be pending before folder change")
        let replacementFolder = directory.appendingPathComponent("cloud-folder-replacement")
        let fourthCloud = try cloudSource.publish(projectID: cloudProject, name: "Cloud part", payload: Data("cloud fourth".utf8))
        guard let fourthCloudFile = try cloudSource.archiveURLs().first(where: { $0.deletingPathExtension().lastPathComponent == fourthCloud.id.uuidString }) else { throw CheckError.failed("Missing fourth cloud archive") }
        try ProjectSyncStore.copyCloudArchive(from: fourthCloudFile, to: replacementFolder)
        cloudHost.coordinator.setCloudDirectory(replacementFolder)
        cloudHost.coordinator.queue.sync {
            cloudHost.withholdLoad = false
            cloudHost.loadCompletion?(true); cloudHost.loadCompletion = nil
        }
        try require(cloudSignal.wait(timeout: .now() + 3) == .success, "Selecting a new cloud folder must resume pending sync")
        drain(cloudHost)
        // Cloud enrollment feeds verified peer keys into the existing transport.
        // No real Keychain, folder provider or network is used in this case.
        let paired = try TestSyncHost(root: directory.appendingPathComponent("auto-pair-host"), deviceID: UUID(), project: UUID())
        defer { paired.coordinator.stop(); drain(paired) }
        let duplicateID = UUID()
        paired.transport.emit(.peers([.init(id: duplicateID, name: "Wi-Fi"), .init(id: duplicateID, name: "Peer-to-peer")]))
        drain(paired)
        try require(paired.coordinator.queue.sync { paired.peers.count == 1 && paired.peers.first?.id == duplicateID }, "Repeated Bonjour identity across interfaces must be deduplicated safely")
        paired.coordinator.setAutomaticPairing(true); drain(paired)
        let firstPeer = ProjectSyncCloudPairing.Peer(id: UUID(), name: "Mac", publicKey: Data(repeating: 1, count: 32))
        let anotherPeer = ProjectSyncCloudPairing.Peer(id: UUID(), name: "iPad", publicKey: Data(repeating: 2, count: 32))
        let firstKey = Data(repeating: 0x31, count: 32), anotherKey = Data(repeating: 0x32, count: 32)
        paired.coordinator.queue.sync {
            paired.coordinator.acceptCloudPairing(.init(peers: [firstPeer, anotherPeer], rejected: false), keys: [firstPeer.id:firstKey, anotherPeer.id:anotherKey])
        }
        drain(paired)
        try require(paired.coordinator.queue.sync { paired.transport.connections.isEmpty }, "Several cloud devices require an explicit peer choice")
        paired.coordinator.queue.sync {
            paired.coordinator.acceptCloudPairing(.init(peers: [firstPeer], rejected: false), keys: [firstPeer.id:firstKey])
        }
        drain(paired)
        try require(paired.coordinator.queue.sync { paired.transport.pairingKeys.last == firstKey && paired.transport.connections.last == firstPeer.id }, "One cloud counterpart must pair and connect automatically")
        let starts = paired.coordinator.queue.sync { paired.transport.pairingKeys.count }
        paired.coordinator.queue.sync {
            paired.coordinator.acceptCloudPairing(.init(peers: [firstPeer, anotherPeer], rejected: false), keys: [firstPeer.id:firstKey, anotherPeer.id:anotherKey])
        }
        drain(paired)
        try require(paired.coordinator.queue.sync { paired.transport.pairingKeys.count == starts }, "A repeated scan or new device must not disrupt the selected peer")
        let stops = paired.coordinator.queue.sync { paired.transport.stops }
        paired.coordinator.queue.sync { paired.coordinator.acceptCloudPairing(.init(peers: [], rejected: true), keys: [:]) }
        drain(paired)
        try require(paired.coordinator.queue.sync { paired.transport.stops > stops }, "A missing verified record must stop the cached cloud connection")
        paired.coordinator.setAutomaticPairing(false); drain(paired)
        try require(paired.coordinator.queue.sync { paired.transport.pairingKeys.last == Data(repeating: 0x47, count: 32) }, "Manual pairing must remain available after opting out")
        paired.coordinator.queue.sync {
            paired.coordinator.acceptCloudPairing(.init(peers: [firstPeer], rejected: false), keys: [firstPeer.id:firstKey])
        }
        drain(paired)
        try require(paired.coordinator.queue.sync { paired.transport.pairingKeys.last == Data(repeating: 0x47, count: 32) }, "A late cloud scan must not undo manual pairing")
        try recoverOwnerlessPair(directory: directory, firstID: firstID, secondID: secondID)
        print("PASS sync coordinator: deterministic owner, snapshot exchange, checkpointed handoff, reload acknowledgement, hostile controls, explicit offline editing, serialized reloads, stopped callbacks")
    }

    private static func viewerPair(directory: URL, firstID: UUID, secondID: UUID, project: UUID,
                                   seed: Bool = true, blockedFirst: Bool = false) throws -> (TestSyncHost, TestSyncHost) {
        let firstRoot = directory.appendingPathComponent("first"), secondRoot = directory.appendingPathComponent("second")
        for root in [firstRoot, secondRoot] {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try Data().write(to: root.appendingPathComponent("viewer-" + project.uuidString))
        }
        if seed {
            let store = try ProjectSyncStore(root: firstRoot)
            let revision = try store.publish(projectID: project, name: "Recovered part", payload: Data("explicitly selected recovery".utf8))
            let archive = try store.archive(revisionID: revision.id, projectID: project)
            let other = try ProjectSyncStore(root: secondRoot)
            _ = try other.ingest(archive)
            // Recovery selects a head while preserving other branches. Their
            // presence cannot permanently prevent an explicit handoff.
            let branch = try ProjectSyncStore(root: directory.appendingPathComponent("branch"))
            let conflict = try branch.publish(projectID: project, name: "Other branch", payload: Data("preserved conflict".utf8))
            let conflictArchive = try branch.archive(revisionID: conflict.id, projectID: project)
            _ = try store.ingest(conflictArchive); _ = try other.ingest(conflictArchive)
        }
        if blockedFirst { try Data().write(to: firstRoot.appendingPathComponent("blocked-" + project.uuidString)) }
        let first = try TestSyncHost(root: firstRoot, deviceID: firstID, project: project)
        let second = try TestSyncHost(root: secondRoot, deviceID: secondID, project: project)
        drain(first, second)
        first.transport.remote = second.transport; second.transport.remote = first.transport
        first.transport.emit(.connected(secondID)); second.transport.emit(.connected(firstID))
        drain(first, second)
        try require(!first.coordinator.queue.sync { first.editable } && !second.coordinator.queue.sync { second.editable },
                    "Reconnecting persisted viewers must not automatically choose an editor")
        return (first, second)
    }

    private static func recoverOwnerlessPair(directory: URL, firstID: UUID, secondID: UUID) throws {
        let project = UUID()
        let (first, second) = try viewerPair(directory: directory.appendingPathComponent("ownerless"), firstID: firstID, secondID: secondID, project: project)
        defer { first.coordinator.stop(); second.coordinator.stop(); drain(first, second) }
        let received = DispatchSemaphore(value: 0), becameEditor = DispatchSemaphore(value: 0)
        second.coordinator.queue.sync {
            second.withholdLoad = true
            second.receivedSignal = received
            second.becameEditor = becameEditor
        }
        second.coordinator.requestEditing()
        try require(received.wait(timeout: .now() + 3) == .success, "Explicit takeover must deliver the chosen durable recovery")
        drain(first, second)
        try require(!first.coordinator.queue.sync { first.editable } && !second.coordinator.queue.sync { second.editable },
                    "Ownerless takeover must await a real model load acknowledgement")
        try require(first.coordinator.queue.sync { FileManager.default.fileExists(atPath: first.root.appendingPathComponent("viewer-" + project.uuidString).path) },
                    "Grant source must durably remain a viewer before the destination can edit")

        // Crash before acknowledging the destination load. Both instances must
        // still reopen locked; a later explicit request can retry the snapshot.
        first.coordinator.stop(); second.coordinator.stop(); drain(first, second)
        let reopenedFirst = try TestSyncHost(root: first.root, deviceID: firstID, project: project)
        let reopenedSecond = try TestSyncHost(root: second.root, deviceID: secondID, project: project)
        defer { reopenedFirst.coordinator.stop(); reopenedSecond.coordinator.stop(); drain(reopenedFirst, reopenedSecond) }
        drain(reopenedFirst, reopenedSecond)
        try require(!reopenedFirst.coordinator.queue.sync { reopenedFirst.editable } && !reopenedSecond.coordinator.queue.sync { reopenedSecond.editable },
                    "A crash during recovery handoff must not reopen either side as an editor")
        reopenedFirst.transport.remote = reopenedSecond.transport; reopenedSecond.transport.remote = reopenedFirst.transport
        reopenedFirst.transport.emit(.connected(secondID)); reopenedSecond.transport.emit(.connected(firstID))
        drain(reopenedFirst, reopenedSecond)
        let recoveredEditor = DispatchSemaphore(value: 0)
        reopenedSecond.coordinator.queue.sync { reopenedSecond.becameEditor = recoveredEditor }
        reopenedSecond.coordinator.requestEditing()
        try require(recoveredEditor.wait(timeout: .now() + 3) == .success, "Explicit retry after crash must reload the durable head and acquire editing")
        drain(reopenedFirst, reopenedSecond)
        try require(!reopenedFirst.coordinator.queue.sync { reopenedFirst.editable } && reopenedSecond.coordinator.queue.sync { reopenedSecond.editable },
                    "Retried ownerless recovery must leave exactly one editor")
        let conflicts = try ProjectSyncStore(root: reopenedSecond.root).conflicts(projectID: project)
        try require(!conflicts.isEmpty, "Explicit ownerless handoff must preserve recovery conflict branches")

        let concurrentProject = UUID()
        let (low, high) = try viewerPair(directory: directory.appendingPathComponent("concurrent-ownerless"), firstID: firstID, secondID: secondID, project: concurrentProject)
        defer { low.coordinator.stop(); high.coordinator.stop(); drain(low, high) }
        let ownershipLock = NSLock()
        var ownership: [UUID: Bool] = [firstID: false, secondID: false]
        var twoEditors = false
        for (host, id) in [(low, firstID), (high, secondID)] {
            host.coordinator.queue.sync {
                host.accessObserved = { editing in
                    ownershipLock.lock()
                    ownership[id] = editing
                    if ownership.values.filter({ $0 }).count > 1 { twoEditors = true }
                    ownershipLock.unlock()
                }
                host.transport.holdOutgoing = true
            }
        }
        let winner = DispatchSemaphore(value: 0)
        low.coordinator.queue.sync { low.becameEditor = winner }
        low.coordinator.requestEditing(); high.coordinator.requestEditing()
        drain(low, high)
        low.coordinator.queue.sync { low.transport.releaseMessages() }
        high.coordinator.queue.sync { high.transport.releaseMessages() }
        try require(winner.wait(timeout: .now() + 3) == .success, "Simultaneous explicit requests must choose the lower device UUID")
        drain(low, high)
        ownershipLock.lock(); let violated = twoEditors; ownershipLock.unlock()
        try require(!violated && low.coordinator.queue.sync { low.editable } && !high.coordinator.queue.sync { high.editable },
                    "Crossed requests must never enable two editors, including late deny/grant messages")

        let deniedProject = UUID()
        let (deniedSource, deniedTarget) = try viewerPair(directory: directory.appendingPathComponent("denied-ownerless"), firstID: firstID, secondID: secondID, project: deniedProject)
        defer { deniedSource.coordinator.stop(); deniedTarget.coordinator.stop(); drain(deniedSource, deniedTarget) }
        let marker = deniedSource.root.appendingPathComponent("viewer-" + deniedProject.uuidString)
        try FileManager.default.removeItem(at: marker)
        try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: false)
        deniedTarget.coordinator.requestEditing(); drain(deniedSource, deniedTarget)
        try require(deniedTarget.coordinator.queue.sync { deniedTarget.received.isEmpty && !deniedTarget.editable },
                    "Failed durable revocation must deny recovery before any snapshot or editing grant")
        try FileManager.default.removeItem(at: marker)
        try Data().write(to: marker)
        let retry = DispatchSemaphore(value: 0)
        deniedTarget.coordinator.queue.sync { deniedTarget.becameEditor = retry }
        deniedTarget.coordinator.requestEditing()
        try require(retry.wait(timeout: .now() + 3) == .success, "Denied durable revocation must allow an immediate repaired retry")
        drain(deniedSource, deniedTarget)
        let ownerMarker = deniedTarget.root.appendingPathComponent("viewer-" + deniedProject.uuidString)
        try FileManager.default.createDirectory(at: ownerMarker, withIntermediateDirectories: false)
        deniedSource.coordinator.requestEditing(); drain(deniedSource, deniedTarget)
        try require(deniedTarget.coordinator.queue.sync { deniedTarget.editable } && !deniedSource.coordinator.queue.sync { deniedSource.editable },
                    "An existing owner must regain its host gate after durable revocation fails, without granting the viewer")

        for (suffix, seed, blocked) in [("missing", false, false), ("blocked", true, true)] {
            let deniedID = UUID()
            let (source, target) = try viewerPair(directory: directory.appendingPathComponent(suffix + "-ownerless"), firstID: firstID, secondID: secondID,
                                                   project: deniedID, seed: seed, blockedFirst: blocked)
            target.coordinator.requestEditing(); drain(source, target)
            try require(!source.coordinator.queue.sync { source.editable } && !target.coordinator.queue.sync { target.editable },
                        "A missing or unaccepted source head must not grant ownerless editing")
            source.coordinator.stop(); target.coordinator.stop(); drain(source, target)
        }
        print("PASS ownerless recovery: explicit request only, durable chosen head, conflicts retained, load acknowledgement, crash retry, crossed requests and denied revocation")
    }
}
