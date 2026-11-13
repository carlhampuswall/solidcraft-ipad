import Foundation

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
        let sharedKey = Data(repeating: 0x47, count: 32)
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
        try stranger.start(pairingKey: Data(repeating: 0x48, count: 32), deviceID: strangerID, displayName: "Unpaired")
        let result = done.wait(timeout: .now() + 20)
        first.stop(); second.stop(); stranger.stop()
        queue.sync {}
        guard result == .success, received else {
            throw CheckError.failed("TLS snapshot round trip failed: " + failures.joined(separator: ", "))
        }
        guard !exposedUnpairedDevice else { throw CheckError.failed("Unpaired discovery group leaked into peers") }
        print("PASS invalid pairing secret, disconnected send, authenticated TLS snapshot, duplicate connection arbitration, pairing-group discovery")
    }
}
