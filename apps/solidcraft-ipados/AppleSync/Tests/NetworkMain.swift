import Foundation
import CryptoKit
import Network
import Security

/// An authenticated client whose hello is deliberately delayed until a newer
/// peer has connected. This exercises attach ordering through actual TLS I/O.
private final class DelayedHello {
    let ready = DispatchSemaphore(value: 0)
    let closed = DispatchSemaphore(value: 0)
    private let queue: DispatchQueue
    private var browser: NWBrowser?
    private var connection: NWConnection?

    init(queue: DispatchQueue) { self.queue = queue }

    func start(target: UUID, key: Data) throws {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        guard let cipher = tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256)) else {
            throw ProjectSyncNetworkTests.CheckError.failed("Missing test cipher")
        }
        sec_protocol_options_append_tls_ciphersuite(options, cipher)
        let secret = key.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data("SolidCraftSync/1".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(options, secret as __DispatchData, identity as __DispatchData)
        let parameters = NWParameters(tls: tls, tcp: .init())
        let browser = NWBrowser(for: .bonjour(type: "_solidcraft-sync._tcp", domain: nil), using: .tcp)
        self.browser = browser
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self, self.connection == nil else { return }
            guard let result = results.first(where: {
                if case .service(let name, _, _, _) = $0.endpoint { return name == target.uuidString }
                return false
            }) else { return }
            let connection = NWConnection(to: result.endpoint, using: parameters)
            self.connection = connection
            connection.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready: self.ready.signal(); self.receive()
                case .failed, .cancelled: self.closed.signal()
                default: break
                }
            }
            connection.start(queue: self.queue)
        }
        browser.start(queue: queue)
    }

    func hello(device: UUID, incarnation: UUID) {
        queue.async {
            guard let connection = self.connection else { return }
            let bytes = Data(("SolidCraftSync/2\n" + device.uuidString + "\n" + incarnation.uuidString).utf8)
            let count = UInt32(bytes.count)
            let header = Data([UInt8((count >> 24) & 255), UInt8((count >> 16) & 255), UInt8((count >> 8) & 255), UInt8(count & 255)])
            connection.send(content: header, completion: .contentProcessed { error in
                if error == nil { connection.send(content: bytes, completion: .contentProcessed { _ in }) }
            })
        }
    }

    private func receive() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, complete, error in
            guard let self else { return }
            if complete || error != nil { self.closed.signal() }
            else { self.receive() }
        }
    }

    func stop() { queue.async { self.browser?.cancel(); self.connection?.cancel() } }
}

/// Run with the transport as a standalone macOS executable. This uses real
/// Bonjour and TLS sockets; it does not launch either app or an emulator.
@main
struct ProjectSyncNetworkTests {
    enum CheckError: Error { case failed(String) }

    static func main() throws {
        let queue = DispatchQueue(label: "SolidCraft.sync.network.tests")
        let first = ProjectSyncNetwork(queue: queue)
        let second = ProjectSyncNetwork(queue: queue)
        let stranger = ProjectSyncNetwork(queue: queue)
        let firstID = UUID(), secondID = UUID(), strangerID = UUID()
        let sharedKey = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let payload = Data((0..<(1024 * 1024)).map { UInt8($0 % 251) })
        let done = DispatchSemaphore(value: 0)
        var received = false
        var exposedUnpairedDevice = false
        var failures: [String] = []
        var callbacks = 0

        do {
            try first.start(pairingKey: Data(repeating: 0, count: 8), deviceID: firstID, displayName: "Invalid")
            throw CheckError.failed("Short pairing secret accepted")
        } catch ProjectSyncNetwork.Failure.invalidPairingKey {}

        // A send before any start must fail, without holding on to the payload.
        first.send(Data([1])) { result in
            if case .failure(ProjectSyncNetwork.Failure.notConnected) = result { callbacks += 1 }
            else { failures.append("Disconnected send succeeded") }
        }
        queue.sync {}
        guard callbacks == 1 else { throw CheckError.failed("Disconnected send completion missing") }

        first.onEvent = { event in
            switch event {
            case .peers(let peers):
                exposedUnpairedDevice = exposedUnpairedDevice || peers.contains { $0.id == strangerID }
                if peers.contains(where: { $0.id == secondID }) { first.connect(to: secondID) }
            case .connected(let id):
                if id != secondID { failures.append("Unexpected connected peer") }
                first.send(payload) { result in
                    // Simultaneous connection arbitration may cancel the losing
                    // connection; the winning connection sends another snapshot.
                    if case .failure(let error) = result,
                       !(error is ProjectSyncNetwork.Failure) { failures.append(String(describing: error)) }
                }
            case .failed(let error): failures.append(error)
            default: break
            }
        }
        second.onEvent = { event in
            switch event {
            case .peers(let peers):
                exposedUnpairedDevice = exposedUnpairedDevice || peers.contains { $0.id == strangerID }
                if peers.contains(where: { $0.id == firstID }) { second.connect(to: firstID) }
            case .message(let data):
                if data == payload { received = true; done.signal() }
                else { failures.append("Snapshot bytes changed") }
            case .failed(let error): failures.append(error)
            default: break
            }
        }
        stranger.onEvent = { event in
            if case .peers(let peers) = event, !peers.isEmpty { exposedUnpairedDevice = true }
        }
        try first.start(pairingKey: sharedKey, deviceID: firstID, displayName: "First")
        try second.start(pairingKey: sharedKey, deviceID: secondID, displayName: "Second")
        let strangerKey = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        try stranger.start(pairingKey: strangerKey, deviceID: strangerID, displayName: "Unpaired")
        let result = done.wait(timeout: .now() + 20)
        first.stop(); second.stop(); stranger.stop()
        queue.sync {}
        guard result == .success, received else {
            throw CheckError.failed("TLS snapshot round trip failed: " + failures.joined(separator: ", "))
        }
        guard !exposedUnpairedDevice else { throw CheckError.failed("Unpaired discovery group leaked into peers") }
        print("PASS invalid pairing secret, disconnected send, authenticated TLS snapshot, duplicate connection arbitration, pairing-group discovery")
        try helloValidation()
        try restart(restartingLower: true)
        try restart(restartingLower: false)
    }

    private static func helloValidation() throws {
        let device = UUID(), incarnation = UUID()
        let valid = Data(("SolidCraftSync/2\n" + device.uuidString + "\n" + incarnation.uuidString).utf8)
        guard let parsed = ProjectSyncNetwork.helloIdentity(valid), parsed.device == device, parsed.incarnation == incarnation else {
            throw CheckError.failed("Version2 hello must preserve device and start identities")
        }
        for invalid in [Data(("SolidCraftSync/1\n" + device.uuidString).utf8), valid + Data([10]),
                        Data(repeating: 65, count: 129), Data("SolidCraftSync/2\ninvalid\ninvalid".utf8), valid + Data([255])] {
            guard ProjectSyncNetwork.helloIdentity(invalid) == nil else { throw CheckError.failed("Malformed or legacy hello accepted") }
        }
    }

    private static func restart(restartingLower: Bool) throws {
        let ids = [UUID(), UUID()].sorted { $0.uuidString < $1.uuidString }
        let restartingID = ids[restartingLower ? 0 : 1], stableID = ids[restartingLower ? 1 : 0]
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let queue = DispatchQueue(label: "SolidCraft.sync.restart.tests")
        let old = ProjectSyncNetwork(queue: queue), stable = ProjectSyncNetwork(queue: queue), fresh = ProjectSyncNetwork(queue: queue)
        let delayed = DelayedHello(queue: queue)
        let initial = DispatchSemaphore(value: 0), newSnapshot = DispatchSemaphore(value: 0)
        let oldDisconnected = DispatchSemaphore(value: 0), proof = DispatchSemaphore(value: 0)
        let initialBytes = Data("initial incarnation".utf8), freshBytes = Data("fresh incarnation".utf8)
        let retiredBytes = Data("retired incarnation must not arrive".utf8), proofBytes = Data("fresh connection remains active".utf8)
        var initialPhase = true
        var retiredDelivered = false
        var errors: [String] = []
        old.onEvent = { event in
            switch event {
            case .peers(let peers):
                if initialPhase && restartingLower && peers.contains(where: { $0.id == stableID }) { old.connect(to: stableID) }
            case .connected: old.send(initialPhase ? initialBytes : retiredBytes) { _ in }
            case .disconnected: if !initialPhase { oldDisconnected.signal() }
            case .failed(let error): errors.append(error)
            default: break
            }
        }
        stable.onEvent = { event in
            switch event {
            case .peers(let peers):
                if initialPhase && !restartingLower && peers.contains(where: { $0.id == restartingID }) { stable.connect(to: restartingID) }
            case .message(let bytes):
                if bytes == initialBytes { initial.signal() }
                if bytes == freshBytes { newSnapshot.signal() }
                if bytes == proofBytes { proof.signal() }
                if bytes == retiredBytes { retiredDelivered = true }
            case .failed(let error): errors.append(error)
            default: break
            }
        }
        fresh.onEvent = { event in
            switch event {
            case .peers(let peers): if peers.contains(where: { $0.id == stableID }) { fresh.connect(to: stableID) }
            case .connected: fresh.send(freshBytes) { _ in }
            case .failed(let error): errors.append(error)
            default: break
            }
        }
        defer { old.stop(); stable.stop(); fresh.stop(); delayed.stop(); queue.sync {} }
        try old.start(pairingKey: key, deviceID: restartingID, displayName: "Old test instance")
        try stable.start(pairingKey: key, deviceID: stableID, displayName: "Stable test instance")
        guard initial.wait(timeout: .now() + 15) == .success else { throw CheckError.failed("Initial restart fixture failed: " + errors.joined(separator: ",")) }
        queue.sync { initialPhase = false }
        // Establish an earlier TLS candidate but hold back its unknown start ID.
        try delayed.start(target: stableID, key: key)
        guard delayed.ready.wait(timeout: .now() + 10) == .success else { throw CheckError.failed("Delayed TLS candidate did not become ready") }
        // The old authenticated connection stays alive. Only the new start is
        // allowed to replace it, even if its direction is noncanonical.
        try fresh.start(pairingKey: key, deviceID: restartingID, displayName: "Fresh test instance")
        guard newSnapshot.wait(timeout: .now() + 15) == .success else { throw CheckError.failed("Restarted peer failed to replace incumbent: " + errors.joined(separator: ",")) }
        guard oldDisconnected.wait(timeout: .now() + 5) == .success else { throw CheckError.failed("Superseded connection remained active") }
        delayed.hello(device: restartingID, incarnation: UUID())
        guard delayed.closed.wait(timeout: .now() + 5) == .success else { throw CheckError.failed("Older delayed candidate was not rejected") }
        fresh.send(proofBytes) { _ in }
        guard proof.wait(timeout: .now() + 5) == .success else { throw CheckError.failed("Delayed candidate displaced fresh connection") }
        old.connect(to: stableID)
        guard oldDisconnected.wait(timeout: .now() + 5) == .success else { throw CheckError.failed("Retired incarnation was not rejected on reconnect") }
        fresh.send(proofBytes) { _ in }
        guard proof.wait(timeout: .now() + 5) == .success, !queue.sync(execute: { retiredDelivered }) else {
            throw CheckError.failed("Retired incarnation resurrected or displaced the current session")
        }
        print("PASS restart \(restartingLower ? "lower" : "upper") UUID: incumbent replaced, delayed candidate rejected, retired incarnation rejected, fresh snapshots remain live")
    }
}
